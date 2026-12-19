using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;

namespace MicsLegacy
{
    internal sealed class RpcError : Exception
    {
        public readonly long Code;
        public RpcError(long code, string message) : base(message) { Code = code; }
    }

    /// <summary>
    /// JSON-RPC 2.0 over the engine's named pipe, one JSON document per line
    /// (the same framing the Flutter UI uses). Attaches to a running engine on
    /// \\.\pipe\mics_engine; when that pipe is refused (the LocalSystem boot
    /// watchdog owns it) it falls back to \\.\pipe\mics_engine_ui and, if
    /// nothing serves either, starts mics-engine.exe itself with
    /// `service --parent &lt;pid&gt;` exactly like the main UI does.
    /// Push traffic arrives as notifications: alert / event / progress.
    /// </summary>
    internal sealed class RpcClient : IDisposable
    {
        public const string MainPipe = "mics_engine";
        public const string UiPipe = "mics_engine_ui";

        public event Action Connected;
        public event Action<string> Disconnected;
        public event Action<string, object> Notification; // method, params

        private readonly object _gate = new object();
        private readonly Dictionary<long, Action<object, Exception>> _pending =
            new Dictionary<long, Action<object, Exception>>();
        private NamedPipeClientStream _pipe;
        private StreamWriter _writer;
        private Thread _reader;
        private Timer _heartbeat;
        private long _nextId;
        private volatile bool _closed;
        private int _spawnedPid;
        private bool _uiPipeMode;

        public bool IsConnected { get { lock (_gate) return _pipe != null && _pipe.IsConnected; } }
        public string PipeName { get; private set; }
        public string LastFailure { get; private set; }
        public bool OwnsEngine { get; private set; }

        // ---------- connection ----------

        /// <summary>Connect (spawning the engine if allowed). Runs on a
        /// background thread; Connected/Disconnected fire from there.</summary>
        public void ConnectAsync(bool maySpawn)
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                string error;
                if (TryConnect(maySpawn, out error))
                {
                    var h = Connected;
                    if (h != null) h();
                }
                else
                {
                    LastFailure = error;
                    var h = Disconnected;
                    if (h != null) h(error);
                }
            });
        }

        public bool TryConnect(bool maySpawn, out string error)
        {
            error = null;
            if (IsConnected) return true;
            _closed = false;

            // 1) An engine may already be running.
            int win32;
            var pipe = OpenPipe(MainPipe, 900, out win32);
            if (pipe != null) { Attach(pipe, MainPipe, 0); return true; }

            // 2) Main pipe refused: the watchdog's SYSTEM-only ACL. A UI-owned
            //    engine serves the UI pipe instead.
            bool refused = win32 == 5; // ERROR_ACCESS_DENIED
            if (refused)
            {
                pipe = OpenPipe(UiPipe, 900, out win32);
                if (pipe != null) { Attach(pipe, UiPipe, 0); return true; }
                _uiPipeMode = true;
            }

            if (!maySpawn)
            {
                error = refused
                    ? "engine pipe access denied and no UI-pipe engine is running"
                    : "no engine is listening on \\\\.\\pipe\\" + MainPipe;
                return false;
            }

            // 3) Start the engine ourselves, detached from our console but
            //    parent-watched by pid, then wait for its pipe.
            string engine = ResolveEnginePath();
            if (engine == null)
            {
                error = "mics-engine.exe was not found next to this app";
                return false;
            }
            int pid;
            try { pid = SpawnEngine(engine, _uiPipeMode); }
            catch (Exception ex)
            {
                error = "the engine could not be started (" + ex.Message + ")";
                return false;
            }
            string target = _uiPipeMode ? UiPipe : MainPipe;
            var deadline = DateTime.UtcNow.AddSeconds(8);
            while (DateTime.UtcNow < deadline)
            {
                pipe = OpenPipe(target, 400, out win32);
                if (pipe != null) { Attach(pipe, target, pid); return true; }
                Thread.Sleep(150);
            }
            error = "the engine started but never answered on the pipe";
            return false;
        }

        private NamedPipeClientStream OpenPipe(string name, int timeoutMs, out int win32)
        {
            win32 = 0;
            var pipe = new NamedPipeClientStream(".", name, PipeDirection.InOut,
                PipeOptions.Asynchronous, TokenImpersonationLevel.None,
                HandleInheritability.None);
            try
            {
                pipe.Connect(timeoutMs);
            }
            catch (Exception ex)
            {
                win32 = Marshal.GetHRForException(ex) & 0xFFFF;
                if (ex is UnauthorizedAccessException) win32 = 5;
                try { pipe.Dispose(); } catch { }
                return null;
            }
            if (!ServerIsEngine(pipe))
            {
                // Someone else created the pipe name first; never talk to it.
                win32 = 5;
                try { pipe.Dispose(); } catch { }
                return null;
            }
            return pipe;
        }

        private void Attach(NamedPipeClientStream pipe, string name, int spawnedPid)
        {
            lock (_gate)
            {
                _pipe = pipe;
                PipeName = name;
                _spawnedPid = spawnedPid;
                OwnsEngine = false;
                _writer = new StreamWriter(pipe, new UTF8Encoding(false));
                _writer.AutoFlush = true;
                _writer.NewLine = "\n";
            }
            _reader = new Thread(ReadLoop) { IsBackground = true, Name = "mics-rpc-reader" };
            _reader.Start(pipe);
            StartHeartbeat();
            if (spawnedPid != 0)
            {
                // Ownership is decided by status.pid: if our spawn lost the
                // single-instance race, the pipe belongs to the engine that
                // was already running and quitting must not stop it.
                Call("status", null, 5000, delegate(object result, Exception err)
                {
                    if (err == null) OwnsEngine = J.Long(result, "pid", -1) == spawnedPid;
                });
            }
        }

        public string ResolveEnginePath()
        {
            string env = Environment.GetEnvironmentVariable("MICS_ENGINE_PATH");
            if (!string.IsNullOrEmpty(env) && File.Exists(env)) return env;
            string exeDir = AppDomain.CurrentDomain.BaseDirectory;
            string beside = Path.Combine(exeDir, "mics-engine.exe");
            if (File.Exists(beside)) return beside;
            // Dev layout: walk up to the repo root.
            var dir = new DirectoryInfo(exeDir);
            for (int i = 0; i < 6 && dir != null; i++, dir = dir.Parent)
            {
                string[] candidates =
                {
                    Path.Combine(dir.FullName, "engine\\target\\release\\mics-engine.exe"),
                    Path.Combine(dir.FullName, "engine\\target\\i686-win7-windows-msvc\\release\\mics-engine.exe"),
                    Path.Combine(dir.FullName, "engine\\target\\x86_64-win7-windows-msvc\\release\\mics-engine.exe"),
                };
                foreach (string c in candidates) if (File.Exists(c)) return c;
            }
            return null;
        }

        private int SpawnEngine(string engine, bool uiPipe)
        {
            var psi = new ProcessStartInfo
            {
                FileName = engine,
                Arguments = "service --parent " + Process.GetCurrentProcess().Id,
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = Path.GetDirectoryName(engine),
            };
            if (uiPipe)
            {
                psi.EnvironmentVariables["MICS_PIPE_NAME"] = UiPipe;
                psi.EnvironmentVariables["MICS_NO_SINGLETON"] = "1";
            }
            var p = Process.Start(psi);
            return p == null ? 0 : p.Id;
        }

        // ---------- requests ----------

        /// <summary>Send one request; the callback runs on a pool thread with
        /// (result, null) or (null, error). Timeout 0 = no timeout (long scans
        /// answer through progress notifications, the reply is immediate).</summary>
        public void Call(string method, object parameters, int timeoutMs,
            Action<object, Exception> callback)
        {
            long id = Interlocked.Increment(ref _nextId);
            var req = new Dictionary<string, object>
            {
                { "jsonrpc", "2.0" }, { "id", id }, { "method", method },
            };
            if (parameters != null) req["params"] = parameters;

            lock (_gate)
            {
                if (_pipe == null || !_pipe.IsConnected)
                {
                    ThreadPool.QueueUserWorkItem(delegate
                    {
                        callback(null, new RpcError(-1, "engine is not connected"));
                    });
                    return;
                }
                _pending[id] = callback;
                try { _writer.WriteLine(J.Stringify(req)); }
                catch (Exception ex)
                {
                    _pending.Remove(id);
                    ThreadPool.QueueUserWorkItem(delegate { callback(null, ex); });
                    return;
                }
            }
            if (timeoutMs > 0)
            {
                var timer = new Timer(delegate(object state)
                {
                    Action<object, Exception> cb;
                    lock (_gate)
                    {
                        if (!_pending.TryGetValue(id, out cb)) return;
                        _pending.Remove(id);
                    }
                    cb(null, new RpcError(-2, method + " timed out"));
                }, null, timeoutMs, Timeout.Infinite);
                // The timer is GC-rooted by the thread pool queue until it fires.
                GC.KeepAlive(timer);
            }
        }

        private void ReadLoop(object state)
        {
            var pipe = (NamedPipeClientStream)state;
            string reason = "connection closed";
            try
            {
                using (var reader = new StreamReader(pipe, Encoding.UTF8))
                {
                    string line;
                    while (!_closed && (line = reader.ReadLine()) != null)
                    {
                        if (line.Trim().Length == 0) continue;
                        HandleLine(line);
                    }
                }
            }
            catch (Exception ex) { reason = ex.Message; }

            List<Action<object, Exception>> stranded;
            lock (_gate)
            {
                if (_pipe == pipe) { _pipe = null; _writer = null; }
                stranded = new List<Action<object, Exception>>(_pending.Values);
                _pending.Clear();
            }
            StopHeartbeat();
            foreach (var cb in stranded)
            {
                var c = cb;
                ThreadPool.QueueUserWorkItem(delegate
                {
                    c(null, new RpcError(-1, "engine connection lost: " + reason));
                });
            }
            if (!_closed)
            {
                var h = Disconnected;
                if (h != null) h(reason);
            }
        }

        private void HandleLine(string line)
        {
            object msg;
            try { msg = J.Parse(line); }
            catch { return; } // non-JSON line: ignore, keep the connection
            var d = J.Dict(msg);
            if (d == null) return;
            object idObj;
            bool hasId = d.TryGetValue("id", out idObj) && idObj != null;
            if (!hasId)
            {
                string method = J.Str(d, "method");
                if (method.Length > 0)
                {
                    var h = Notification;
                    if (h != null) h(method, J.Get(d, "params"));
                }
                return;
            }
            long id;
            try { id = Convert.ToInt64(idObj); } catch { return; }
            Action<object, Exception> cb;
            lock (_gate)
            {
                if (!_pending.TryGetValue(id, out cb)) return;
                _pending.Remove(id);
            }
            object error = J.Get(d, "error");
            if (error != null)
            {
                long code = J.Long(error, "code", -32000);
                string message = J.Str(error, "message");
                cb(null, new RpcError(code, message.Length > 0 ? message : "engine error"));
            }
            else cb(J.Get(d, "result"), null);
        }

        // ---------- heartbeat / shutdown ----------

        private void StartHeartbeat()
        {
            StopHeartbeat();
            _heartbeat = new Timer(delegate
            {
                bool busy;
                lock (_gate) busy = _pending.Count > 0;
                if (busy || !IsConnected) return; // a long job is not a dead engine
                Call("ping", null, 5000, delegate(object result, Exception err)
                {
                    if (err != null && !_closed) ClosePipe();
                });
            }, null, 15000, 15000);
        }

        private void StopHeartbeat()
        {
            var t = _heartbeat;
            _heartbeat = null;
            if (t != null) t.Dispose();
        }

        private void ClosePipe()
        {
            NamedPipeClientStream pipe;
            lock (_gate) { pipe = _pipe; }
            if (pipe != null) { try { pipe.Dispose(); } catch { } }
        }

        /// <summary>Ask an engine this app started to stop; an attached engine
        /// outlives us on purpose. Blocks briefly, call off the UI thread.</summary>
        public void StopOwnEngine()
        {
            if (!OwnsEngine || !IsConnected) return;
            var done = new ManualResetEvent(false);
            Call("shutdown", null, 2000, delegate { done.Set(); });
            done.WaitOne(2500);
            OwnsEngine = false;
        }

        public void Dispose()
        {
            _closed = true;
            StopHeartbeat();
            ClosePipe();
        }

        // ---------- server identity ----------

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetNamedPipeServerProcessId(IntPtr pipe, out uint pid);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool QueryFullProcessImageName(IntPtr process, uint flags,
            StringBuilder buffer, ref uint size);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr handle);

        /// <summary>True when the pipe server is mics-engine.exe. A more
        /// privileged server (the LocalSystem watchdog) cannot be opened by
        /// this UI; access denied there means "more privileged than us",
        /// which a same-or-lower squatter cannot fake.</summary>
        private static bool ServerIsEngine(NamedPipeClientStream pipe)
        {
            uint pid;
            IntPtr handle = pipe.SafePipeHandle.DangerousGetHandle();
            if (!GetNamedPipeServerProcessId(handle, out pid) || pid == 0) return false;
            IntPtr process = OpenProcess(0x1000, false, pid); // QUERY_LIMITED_INFORMATION
            if (process == IntPtr.Zero) return Marshal.GetLastWin32Error() == 5;
            try
            {
                var sb = new StringBuilder(1024);
                uint size = (uint)sb.Capacity;
                if (!QueryFullProcessImageName(process, 0, sb, ref size))
                    return Marshal.GetLastWin32Error() == 5;
                return sb.ToString().EndsWith("\\mics-engine.exe",
                    StringComparison.OrdinalIgnoreCase);
            }
            finally { CloseHandle(process); }
        }
    }
}
