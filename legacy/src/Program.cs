using System;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("MICS Legacy")]
[assembly: AssemblyDescription("MICS — Machine Intel Cyber Security, legacy UI for Windows 7+ (.NET Framework 4.5)")]
[assembly: AssemblyCompany("KullWorks")]
[assembly: AssemblyProduct("MICS")]
[assembly: AssemblyCopyright("© 2026 KullWorks")]
[assembly: AssemblyVersion("0.2.0.0")]
[assembly: AssemblyFileVersion("0.2.0.0")]

namespace MicsLegacy
{
    internal static class Program
    {
        /// <summary>
        /// Entry point. `--scan &lt;path&gt;` (the Explorer verb) opens the
        /// Scanner on that path; `--selftest` attaches to a running engine,
        /// pings it, writes the verdict to %TEMP%\mics-legacy-selftest.txt
        /// and exits 0/1 without showing a window or starting anything.
        /// </summary>
        [STAThread]
        private static int Main(string[] args)
        {
            string scanPath = null;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--selftest") return SelfTest();
                if (args[i] == "--scan" && i + 1 < args.Length) scanPath = args[++i];
                else if (scanPath == null && !args[i].StartsWith("-")) scanPath = args[i];
            }

            bool first;
            using (var mutex = new Mutex(true, "MICS-Legacy-UI", out first))
            {
                if (!first)
                {
                    // A second launch hands itself to the window that is
                    // already open through the engine (app.activate), the
                    // same handover the main UI uses, then ends.
                    if (!HandOver(scanPath))
                        MessageBox.Show("MICS Legacy is already running.\n" +
                            "النسخة الخفيفة من MICS تعمل بالفعل.",
                            "MICS Legacy", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return 0;
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new MainForm(scanPath));
                GC.KeepAlive(mutex);
            }
            return 0;
        }

        private static bool HandOver(string scanPath)
        {
            using (var rpc = new RpcClient())
            {
                string error;
                if (!rpc.TryConnect(false, out error)) return false;
                var done = new ManualResetEvent(false);
                bool delivered = false;
                rpc.Call("app.activate",
                    scanPath == null ? null : J.Obj("path", scanPath),
                    3000, delegate(object result, Exception err)
                    {
                        // The engine only hands over to mics_app.exe (or a
                        // same-signer image / MICS_APP_PATH), so a legacy
                        // second launch is normally refused here; the caller
                        // says so instead of pretending the window came up.
                        delivered = err == null && J.Bool(result, "delivered", false);
                        done.Set();
                    });
                done.WaitOne(3500);
                return delivered;
            }
        }

        private static int SelfTest()
        {
            string report = Path.Combine(Path.GetTempPath(), "mics-legacy-selftest.txt");
            try
            {
                // JSON round-trip through the same serializer the RPC uses.
                var parsed = J.Parse(J.Stringify(J.Obj("a", 1, "b", "نص")));
                if (J.Long(parsed, "a", 0) != 1 || J.Str(parsed, "b") != "نص")
                    throw new Exception("json round-trip failed");

                using (var rpc = new RpcClient())
                {
                    string error;
                    if (!rpc.TryConnect(false, out error))
                    {
                        File.WriteAllText(report, "FAIL connect: " + error);
                        return 1;
                    }
                    var done = new ManualResetEvent(false);
                    string verdict = "FAIL ping: no answer";
                    int code = 1;
                    rpc.Call("ping", null, 5000, delegate(object result, Exception err)
                    {
                        if (err == null && J.Text(result) == "pong")
                        {
                            verdict = "OK pipe=" + rpc.PipeName + " ping=pong";
                            code = 0;
                        }
                        else if (err != null) verdict = "FAIL ping: " + err.Message;
                        done.Set();
                    });
                    done.WaitOne(6000);
                    File.WriteAllText(report, verdict);
                    return code;
                }
            }
            catch (Exception ex)
            {
                try { File.WriteAllText(report, "FAIL " + ex.Message); } catch { }
                return 1;
            }
        }
    }
}
