// Engine IPC client: named pipe on Windows, unix domain socket on
// macOS/Linux. Same framing and contract on both (see below).
//
// Why this is not `Process.start` + stdio:
//  * the engine is a single long-lived process (one instance per machine), so
//    the UI must be able to attach to an engine that is already running —
//    started by autostart, or left behind by a previous app session;
//  * closing the UI must not kill the engine or lose an in-flight scan;
//  * the engine pushes `progress` / `event` notifications on the same channel.
//
// Dart has no named-pipe API in `dart:io`, so the handle is opened with
// `CreateFileW` and read/written from two dedicated isolates:
//   - the reader isolate blocks in `ReadFile` and forwards complete lines;
//   - the writer isolate receives strings and blocks in `WriteFile`.
// Two isolates are required: a blocking `ReadFile` would otherwise stop the
// same isolate from ever handling a write.
//
// Framing: UTF-8, one JSON document per line (spec section 5).
//
// On unix, Dart's `Socket` speaks unix domain sockets natively, so no
// FFI is needed: the socket lives in the per-user runtime directory
// (`$XDG_RUNTIME_DIR`, else `$TMPDIR`) as `mics_engine.sock`, mode
// 0600, and the engine checks the peer uid from the socket itself.
// The path resolution here mirrors `platform::unix::pipe` in the
// engine; the two must agree or the UI finds no engine.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

const int _genericRead = 0x80000000;
const int _genericWrite = 0x40000000;
const int _openExisting = 3;

/// `ERROR_FILE_NOT_FOUND` / `ERROR_PIPE_BUSY` are retried; the rest are fatal.
const int _errorFileNotFound = 2;
const int _errorAccessDenied = 5;
const int _errorPipeBusy = 231;

class PipeConnection {
  PipeConnection._(this._handle, this.path, [this._socket]);

  /// Win32 pipe handle; 0 on unix, where [_socket] carries the link.
  final int _handle;
  final Socket? _socket;
  final String path;

  static bool get _isWindows => Platform.isWindows;

  static const String defaultPath = r'\\.\pipe\mics_engine';

  /// Fallback pipe for a UI-owned engine when the main pipe is served by the
  /// LocalSystem boot watchdog, whose ACL names SYSTEM only. On unix
  /// there is no watchdog-owned socket, so this is the same socket.
  static String get uiPath => _isWindows ? r'\\.\pipe\mics_engine_ui' : resolvedPath;

  /// Win32 error from the last failed [tryConnect] (5 = access denied).
  static int lastConnectError = 0;

  /// The unix socket path for a configured name, mirroring the
  /// engine: a value containing `/` is a path, a bare name is a
  /// socket file in the runtime directory.
  static String unixSocketPath(String? name) {
    // Mirrors platform::unix::pipe::runtime_dir: a `mics`
    // subdirectory of the runtime dir (the packaged user unit's
    // RuntimeDirectory), ignoring empty values.
    String? nonEmpty(String? v) => (v == null || v.isEmpty) ? null : v;
    final base = nonEmpty(Platform.environment['XDG_RUNTIME_DIR']) ??
        nonEmpty(Platform.environment['TMPDIR']) ??
        '/tmp';
    final runtime = '$base/mics';
    if (name == null || name.trim().isEmpty) return '$runtime/mics_engine.sock';
    final trimmed = name.trim();
    if (trimmed.contains('/')) return trimmed;
    return '$runtime/$trimmed.sock';
  }

  /// `MICS_PIPE_NAME` isolates a test/dev engine from the real one.
  /// Windows pipe path for a configured name, mirroring the engine: a
  /// bare name is a pipe under `\\.\pipe\`, a full path is used as-is.
  static String windowsPipePath(String? name) {
    if (name == null || name.trim().isEmpty) return defaultPath;
    final trimmed = name.trim();
    if (trimmed.startsWith(r'\\.\pipe\')) return trimmed;
    return '\\\\.\\pipe\\$trimmed';
  }

  static String get resolvedPath => _isWindows
      ? windowsPipePath(Platform.environment['MICS_PIPE_NAME'])
      : unixSocketPath(Platform.environment['MICS_PIPE_NAME']);

  final _lines = StreamController<String>.broadcast();
  final _closed = StreamController<String>.broadcast();
  SendPort? _writerPort;
  Isolate? _reader;
  Isolate? _writer;
  final _inbox = ReceivePort();
  bool _disposed = false;

  /// Complete JSON lines received from the engine.
  Stream<String> get lines => _lines.stream;

  /// Fires once when the connection drops (payload: reason).
  Stream<String> get onClosed => _closed.stream;

  /// Tries to connect, retrying briefly while the engine is still starting.
  ///
  /// Returns `null` when nothing is listening on the pipe.
  static Future<PipeConnection?> tryConnect({
    String? path,
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    if (!_isWindows) return _tryConnectUnix(path, timeout);
    final target = path ?? resolvedPath;
    final deadline = DateTime.now().add(timeout);
    var lastError = 0;
    do {
      final handle = _openPipe(target, (e) => lastError = e);
      if (handle != null && !_serverIsEngine(handle)) {
        // Someone else created the pipe name first. Never send requests
        // (or read answers) from a process that is not the engine.
        stderr.writeln('pipe server is not mics-engine.exe - refusing it');
        _closeHandle(handle);
        return null;
      }
      if (handle != null) {
        final conn = PipeConnection._(handle, target);
        if (await conn._start()) return conn;
        conn.close();
        return null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    } while (DateTime.now().isBefore(deadline));
    lastConnectError = lastError;
    // Keep the last error visible to callers through the returned null.
    if (lastError == _errorAccessDenied) {
      stderr.writeln('pipe access denied — sandbox or ACL blocks the pipe');
    }
    return null;
  }

  /// Unix connect: retry briefly while the engine starts, then hand
  /// the socket to the line splitter. There is no server-image check
  /// here (Dart exposes no peer credentials for a socket); the socket
  /// is 0600 in the per-user runtime directory and the engine checks
  /// *our* uid from its end, which is the half that grants anything.
  static Future<PipeConnection?> _tryConnectUnix(
      String? path, Duration timeout) async {
    final target = path ?? resolvedPath;
    final deadline = DateTime.now().add(timeout);
    while (true) {
      try {
        final socket = await Socket.connect(
          InternetAddress(target, type: InternetAddressType.unix),
          0,
          timeout: const Duration(milliseconds: 500),
        );
        final conn = PipeConnection._(0, target, socket);
        conn._startUnix();
        return conn;
      } on SocketException {
        if (DateTime.now().isAfter(deadline)) return null;
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }
  }

  void _startUnix() {
    final socket = _socket!;
    var pending = <int>[];
    socket.listen(
      (data) {
        pending.addAll(data);
        var end = pending.indexOf(10);
        while (end >= 0) {
          final raw = pending.sublist(0, end);
          pending = pending.sublist(end + 1);
          final line = utf8.decode(raw, allowMalformed: true).trim();
          if (line.isNotEmpty && !_lines.isClosed) _lines.add(line);
          end = pending.indexOf(10);
        }
        if (pending.length > 4 * 1024 * 1024) {
          if (!_closed.isClosed) {
            _closed.add('line over the 4 MB limit');
          }
          close();
        }
      },
      onError: (Object e) {
        if (!_closed.isClosed) _closed.add('socket-error $e');
      },
      onDone: () {
        if (!_closed.isClosed) _closed.add('eof');
      },
    );
  }

  /// Spawns both isolates and waits until the writer is ready to accept data
  /// (otherwise the first request could be dropped before the handshake).
  Future<bool> _start() async {
    final ready = Completer<bool>();
    _inbox.listen((message) {
      if (message is SendPort) {
        _writerPort = message;
        if (!ready.isCompleted) ready.complete(true);
        return;
      }
      if (message is String) {
        _lines.add(message);
        return;
      }
      if (message is Map && message['closed'] == true) {
        if (!_closed.isClosed) _closed.add('${message['reason'] ?? 'closed'}');
      }
    });

    _reader = await _spawn(_readerMain, [_handle, _inbox.sendPort]);
    _writer = await _spawn(_writerMain, [_handle, _inbox.sendPort]);
    return ready.future.timeout(const Duration(seconds: 2), onTimeout: () => false);
  }

  static Future<Isolate> _spawn(
          void Function(List<Object?>) entry, List<Object?> args) =>
      Isolate.spawn(entry, args, errorsAreFatal: false);

  /// Writes one JSON line. No-op after close.
  void send(String line) {
    if (_socket != null) {
      if (!_disposed) _socket.add(utf8.encode('$line\n'));
      return;
    }
    _writerPort?.send(line);
  }

  void close() {
    if (_disposed) return;
    _disposed = true;
    _writerPort?.send(null);
    _reader?.kill(priority: Isolate.immediate);
    _writer?.kill(priority: Isolate.immediate);
    _socket?.destroy();
    if (_handle != 0) _closeHandle(_handle);
    _inbox.close();
    _lines.close();
    _closed.close();
  }
}

// ---------------- Win32 ----------------

int? _openPipe(String path, void Function(int) onError) {
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final createFileW = kernel32.lookupFunction<
      IntPtr Function(
          Pointer<Utf16>, Uint32, Uint32, IntPtr, Uint32, Uint32, IntPtr),
      int Function(
          Pointer<Utf16>, int, int, int, int, int, int)>('CreateFileW');
  final getLastError =
      kernel32.lookupFunction<Uint32 Function(), int Function()>('GetLastError');

  final name = path.toNativeUtf16();
  final handle =
      createFileW(name, _genericRead | _genericWrite, 0, 0, _openExisting, 0, 0);
  final err = getLastError();
  malloc.free(name);
  if (handle == -1 || handle == 0) {
    onError(err);
    // Not-found and busy are normal while the engine boots; anything else is
    // reported once by tryConnect.
    if (err == _errorFileNotFound || err == _errorPipeBusy) return null;
    return null;
  }
  return handle;
}

/// True when the process serving this pipe is `mics-engine.exe`, read from
/// the pipe itself (GetNamedPipeServerProcessId + image name), so a squatter
/// on the pipe name cannot impersonate the engine to the UI.
bool _serverIsEngine(int handle) {
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final serverPid = kernel32.lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)>('GetNamedPipeServerProcessId');
  final openProcess = kernel32.lookupFunction<
      IntPtr Function(Uint32, Int32, Uint32),
      int Function(int, int, int)>('OpenProcess');
  final imageName = kernel32.lookupFunction<
      Int32 Function(IntPtr, Uint32, Pointer<Utf16>, Pointer<Uint32>),
      int Function(int, int, Pointer<Utf16>, Pointer<Uint32>)>(
      'QueryFullProcessImageNameW');
  final closeHandle = kernel32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  final getLastError =
      kernel32.lookupFunction<Uint32 Function(), int Function()>('GetLastError');
  final pid = malloc<Uint32>();
  final buffer = malloc<Uint16>(1024);
  final size = malloc<Uint32>()..value = 1024;
  try {
    if (serverPid(handle, pid) == 0 || pid.value == 0) return false;
    // PROCESS_QUERY_LIMITED_INFORMATION
    final process = openProcess(0x1000, 0, pid.value);
    if (process == 0) {
      // The boot watchdog engine runs as LocalSystem in session 0: a medium
      // UI cannot open it to read its image name. Access denied here means
      // the server is more privileged than this app, which a same-or-lower
      // integrity squatter cannot fake (its process would open and be
      // rejected by name below), so attach to it.
      return getLastError() == _errorAccessDenied;
    }
    try {
      if (imageName(process, 0, buffer.cast<Utf16>(), size) == 0) {
        return getLastError() == _errorAccessDenied;
      }
      final path =
          String.fromCharCodes(buffer.asTypedList(size.value)).toLowerCase();
      return path.endsWith(r'\mics-engine.exe');
    } finally {
      closeHandle(process);
    }
  } finally {
    malloc.free(pid);
    malloc.free(buffer);
    malloc.free(size);
  }
}

// Lazily initialised by Dart, and only ever read on Windows (the
// unix path never closes a Win32 handle), so this never opens
// kernel32 on macOS/Linux.
final _kernel32 = DynamicLibrary.open('kernel32.dll');
final _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

// ---------------- isolates ----------------

/// Reads UTF-8 lines forever; sends `{closed: true}` when the pipe ends.
///
/// A synchronous pipe handle cannot have a blocking `ReadFile` and a
/// `WriteFile` in flight at the same time: the pending read holds the file
/// object and the write never completes (this is exactly the deadlock the
/// first version hit). So the reader *peeks* first — `PeekNamedPipe` never
/// blocks — and only issues `ReadFile` when bytes are already available, which
/// makes it return immediately and leave the handle free for writes.
void _readerMain(List<Object?> args) {
  final handle = args[0] as int;
  final out = args[1] as SendPort;
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final readFile = kernel32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, IntPtr),
        int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, int)>('ReadFile');
    final peekNamedPipe = kernel32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>,
            Pointer<Uint32>, Pointer<Uint32>),
        int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint32>,
            Pointer<Uint32>)>('PeekNamedPipe');
    final getLastError = kernel32
        .lookupFunction<Uint32 Function(), int Function()>('GetLastError');

    final buf = malloc<Uint8>(8192);
    final read = malloc<Uint32>();
    final available = malloc<Uint32>();
    var pending = <int>[];

    while (true) {
      // Deliver every complete line already buffered before reading again.
      var end = pending.indexOf(10);
      while (end >= 0) {
        final raw = pending.sublist(0, end);
        pending = pending.sublist(end + 1);
        final line = utf8.decode(raw, allowMalformed: true).trim();
        if (line.isNotEmpty) out.send(line);
        end = pending.indexOf(10);
      }

      final peek = peekNamedPipe(
          handle, nullptr, 0, nullptr, available, nullptr);
      if (peek == 0) {
        out.send({'closed': true, 'reason': 'peek-error ${getLastError()}'});
        break;
      }
      final avail = available.value;
      if (avail == 0) {
        // Idle: yield the isolate briefly. 10 ms keeps latency imperceptible
        // for UI notifications while costing ~100 cheap syscalls per second.
        sleep(const Duration(milliseconds: 10));
        continue;
      }
      final want = avail > 8192 ? 8192 : avail;
      final ok = readFile(handle, buf, want, read, 0);
      if (ok == 0) {
        out.send({'closed': true, 'reason': 'read-error ${getLastError()}'});
        break;
      }
      final n = read.value;
      if (n == 0) {
        out.send({'closed': true, 'reason': 'eof'});
        break;
      }
      pending.addAll(buf.asTypedList(n));
      if (pending.length > 4 * 1024 * 1024) {
        out.send({'closed': true, 'reason': 'line over the 4 MB limit'});
        break;
      }
    }
    malloc.free(buf);
    malloc.free(read);
    malloc.free(available);
  } catch (e) {
    out.send({'closed': true, 'reason': 'reader-init-error $e'});
  }
}

/// Serializes every outgoing line (one blocking `WriteFile` at a time).
void _writerMain(List<Object?> args) {
  final handle = args[0] as int;
  final toParent = args[1] as SendPort;
  final port = ReceivePort();
  toParent.send(port.sendPort);

  final debug = Platform.environment['MICS_IPC_DEBUG'] != null;
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final writeFile = kernel32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, IntPtr),
        int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, int)>(
        'WriteFile');
    final getLastError = kernel32
        .lookupFunction<Uint32 Function(), int Function()>('GetLastError');

    port.listen((message) {
      if (message == null) {
        port.close();
        return;
      }
      if (debug) stderr.writeln('[ipc] writer got: $message');
      final bytes = utf8.encode('${message as String}\n');
      final buf = malloc<Uint8>(bytes.length);
      buf.asTypedList(bytes.length).setAll(0, bytes);
      final written = malloc<Uint32>();
      var offset = 0;
      var failed = 0;
      while (offset < bytes.length) {
        final rest = bytes.length - offset;
        final chunk = buf + offset;
        final ok = writeFile(handle, chunk, rest, written, 0);
        final n = written.value;
        if (debug) {
          stderr.writeln('[ipc] writeFile ok=$ok n=$n err=${getLastError()}');
        }
        if (ok == 0 || n == 0) {
          failed = getLastError();
          break;
        }
        offset += n;
      }
      malloc.free(buf);
      malloc.free(written);
      if (failed != 0) {
        // Surface the failure instead of silently dropping the request.
        toParent.send({'closed': true, 'reason': 'write-error $failed'});
        port.close();
      }
    });
  } catch (e) {
    toParent.send({'closed': true, 'reason': 'writer-init-error $e'});
  }
}
