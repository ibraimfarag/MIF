// Explorer submenu actions (D-081): one verb invocation per selected
// item arrives as a burst of launches; this coalesces same-action
// paths for a beat, then executes once as a batch.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/router/app_router.dart';
import 'package:mics_app/features/scanner/screens/scanner_screen.dart';

const explorerActions = <String>{
  'scan',
  'deep-scan',
  'quarantine',
  'sandbox',
  'hash',
  'exclude',
  'shred',
  'report',
  'properties',
};

final explorerActionsProvider =
    NotifierProvider<ExplorerActionsNotifier, int>(ExplorerActionsNotifier.new);

class ExplorerActionsNotifier extends Notifier<int> {
  final Map<String, List<String>> _pending = {};
  final Map<String, Timer> _timers = {};

  @override
  int build() {
    ref.onDispose(() {
      for (final t in _timers.values) {
        t.cancel();
      }
    });
    return 0;
  }

  /// Queue one handed path; the batch runs 900 ms after the last item
  /// of the same action, which is how a multi-selection becomes one
  /// action instead of N windows.
  void enqueue(String action, String path) {
    if (!explorerActions.contains(action)) return;
    final list = _pending.putIfAbsent(action, () => <String>[]);
    if (!list.contains(path)) list.add(path);
    _timers[action]?.cancel();
    _timers[action] = Timer(const Duration(milliseconds: 900), () {
      final paths = _pending.remove(action) ?? const <String>[];
      _timers.remove(action);
      if (paths.isNotEmpty) unawaited(_run(action, paths));
    });
  }

  EngineIpc get _ipc => ref.read(engineIpcProvider);

  Future<void> _dialog(String title, String body,
      {String? confirmLabel, String? cancelLabel}) async {
    final context = appNavigatorKey.currentContext;
    if (context == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SelectableText(body)),
        actions: [
          if (cancelLabel != null)
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(cancelLabel),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirmLabel ?? 'OK'),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirm(String title, String body, String confirm,
      String cancel) async {
    final context = appNavigatorKey.currentContext;
    if (context == null) return false;
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SelectableText(body)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    return answer ?? false;
  }

  String _tr(String key) {
    final context = appNavigatorKey.currentContext;
    return context?.tr(key) ?? key;
  }

  Future<void> _run(String action, List<String> paths) async {
    state++;
    try {
      switch (action) {
        case 'scan':
        case 'deep-scan':
          appRouter.go('/scanner');
          await ref
              .read(scannerProvider.notifier)
              .scanTargets(paths, true, deep: action == 'deep-scan');
          break;
        case 'quarantine':
          final files = paths
              .where((p) => FileSystemEntity.typeSync(p) ==
                  FileSystemEntityType.file)
              .toList();
          final folders = paths.where((p) => !files.contains(p)).toList();
          for (final file in files) {
            await _ipc.request('quarantine.add', {'path': file});
          }
          if (folders.isNotEmpty) {
            // A folder is quarantined by scanning it with quarantine
            // on: findings move, clean files stay where they belong.
            appRouter.go('/scanner');
            await ref
                .read(scannerProvider.notifier)
                .scanTargets(folders, true);
          } else {
            appRouter.go('/scanner');
            await _dialog(
              _tr('scanner.explorerDone'),
              _tr('scanner.explorerQuarantined')
                  .replaceAll('{paths}', files.join('\n')),
            );
          }
          break;
        case 'sandbox':
          appRouter.go('/lab');
          for (final path in paths) {
            await _ipc.request('lab.open', {'path': path});
          }
          break;
        case 'hash':
        case 'properties':
          final lines = <String>[];
          for (final path in paths) {
            final res = await _ipc.request('file.inspect', {'path': path});
            final m = (res as Map).cast<String, dynamic>();
            final rep = (m['reputation'] as Map?)?.cast<String, dynamic>();
            lines.add([
              path,
              '${m['kind']} · ${m['size_bytes'] ?? '-'} bytes',
              'SHA-256: ${m['sha256'] ?? '-'}',
              'Reputation: ${rep?['verdict'] ?? 'unknown'}'
                  '${rep?['source'] != null ? ' (${rep!['source']})' : ''}',
              'Signer: ${m['signer_thumbprint'] ?? '-'}',
            ].join('\n'));
          }
          await _dialog(_tr('scanner.explorerDone'), lines.join('\n\n'));
          break;
        case 'exclude':
          await ref
              .read(settingsProvider.notifier)
              .addScanExclusions(paths);
          await _dialog(
            _tr('scanner.explorerDone'),
            _tr('scanner.explorerExcluded')
                .replaceAll('{paths}', paths.join('\n')),
          );
          break;
        case 'shred':
          final ok = await _confirm(
            _tr('scanner.explorerShredTitle'),
            _tr('scanner.explorerShredBody')
                .replaceAll('{paths}', paths.join('\n')),
            _tr('scanner.explorerConfirmShred'),
            _tr('scanner.explorerCancel'),
          );
          if (!ok) return;
          final done = <String>[];
          final failed = <String>[];
          for (final path in paths) {
            try {
              await _ipc.request('file.shred', {'path': path});
              done.add(path);
            } catch (e) {
              failed.add('$path — $e');
            }
          }
          await _dialog(
            _tr('scanner.explorerDone'),
            [
              if (done.isNotEmpty) done.join('\n'),
              if (failed.isNotEmpty) failed.join('\n'),
            ].join('\n\n'),
          );
          break;
        case 'report':
          final res = await _ipc.request('report.export');
          appRouter.go('/reports');
          final path = (res as Map)['path'];
          await _dialog(
            _tr('scanner.explorerDone'),
            _tr('scanner.explorerReportReady')
                .replaceAll('{path}', '$path'),
          );
          break;
      }
    } catch (e) {
      await _dialog(_tr('scanner.explorerDone'), '$e');
    }
  }
}
