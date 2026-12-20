// Stdio JSON-RPC transport for the contract harness on Linux/macOS, where
// there is no Windows named pipe. The engine's `serve` mode speaks the same
// dispatcher over stdin/stdout lines; this client mirrors PipeClient's
// deadline behaviour so a hung handler fails a case instead of hanging CI.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'pipe.dart';

class StdioRpcClient implements RpcTransport {
  StdioRpcClient(this._process) {
    _sub = _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine, onDone: () => _peerGone = true);
  }

  final Process _process;
  late final StreamSubscription<String> _sub;
  final List<String> _lines = [];
  final List<Completer<void>> _waiters = [];
  int _nextId = 1;
  bool _closed = false;
  bool _peerGone = false;

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    _lines.add(line);
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
  }

  @override
  Future<RpcReply> call(String method,
      {Object? params,
      Duration timeout = const Duration(seconds: 30)}) async {
    if (_closed) throw StateError('stdio transport already closed');
    final id = _nextId++;
    final body = <String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
    };
    if (params != null) body['params'] = params;
    _process.stdin.writeln(jsonEncode(body));
    await _process.stdin.flush();

    final deadline = DateTime.now().add(timeout);
    var scanned = 0;
    while (true) {
      while (scanned < _lines.length) {
        final line = _lines[scanned++];
        dynamic decoded;
        try {
          decoded = jsonDecode(line);
        } catch (_) {
          continue;
        }
        if (decoded is! Map) continue;
        // Progress/event notifications share the stream; they have no id.
        if (decoded['id'] != id) continue;
        _lines.removeRange(0, scanned);
        final error = decoded['error'];
        if (error is Map) {
          return RpcReply.error(
              (error['code'] as num?)?.toInt(), '${error['message']}');
        }
        return RpcReply.ok(decoded['result']);
      }
      if (_peerGone) return const RpcReply.timeout(gone: true);
      final remaining = deadline.difference(DateTime.now());
      if (remaining.isNegative) return const RpcReply.timeout();
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future
          .timeout(remaining, onTimeout: () {})
          .catchError((_) {});
    }
  }

  @override
  Future<List<String>> drain(
      {Duration wait = const Duration(milliseconds: 300)}) async {
    await Future<void>.delayed(wait);
    final lines = List<String>.of(_lines);
    _lines.clear();
    return lines.take(50).toList();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _sub.cancel();
  }
}
