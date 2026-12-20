import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/handoff.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

// ---------- models (engine JSON mirrors) ----------

class ScanFinding {
  final String path;
  final String sha256;
  final String reason;
  final String severity;
  ScanFinding({
    required this.path,
    required this.sha256,
    required this.reason,
    required this.severity,
  });
  factory ScanFinding.fromJson(Map<String, dynamic> j) => ScanFinding(
    path: j['path'] as String? ?? '',
    sha256: j['sha256'] as String? ?? '',
    reason: j['reason'] as String? ?? '',
    severity: j['severity'] as String? ?? 'high',
  );
}

class ScanReport {
  final String path;
  final int filesScanned;
  final int filesSkipped;
  final List<ScanFinding> findings;
  final int durationMs;
  final bool stopped;
  ScanReport({
    required this.path,
    required this.filesScanned,
    required this.filesSkipped,
    required this.findings,
    required this.durationMs,
    required this.stopped,
  });
  factory ScanReport.fromJson(Map<String, dynamic> j) => ScanReport(
    path: j['path'] as String? ?? '',
    filesScanned: (j['files_scanned'] as num?)?.toInt() ?? 0,
    filesSkipped: (j['files_skipped'] as num?)?.toInt() ?? 0,
    durationMs: (j['duration_ms'] as num?)?.toInt() ?? 0,
    stopped: j['stopped'] as bool? ?? false,
    findings: (j['findings'] as List? ?? [])
        .map((f) => ScanFinding.fromJson(f as Map<String, dynamic>))
        .toList(),
  );
}

/// The machine-readable tail of a quarantine row: the engine's reason, the
/// size and the blob id. Mono, because a blob id is a value, not prose.
class _QuarantineMeta extends StatelessWidget {
  const _QuarantineMeta({required this.entry});
  final QuarantineEntry entry;

  @override
  Widget build(BuildContext context) {
    final size = context
        .tr('scanner.bytes')
        .replaceAll('{size}', '${entry.size}');
    return Text(
      '${entry.reason} · $size · ${entry.blobId.substring(0, 12)}...',
      style: AppTheme.mono(size: AppTypography.micro, color: AppColors.muted),
    );
  }
}

class QuarantineEntry {
  final String blobId;
  final String originalPath;
  final String reason;
  final int size;
  final bool restored;
  QuarantineEntry({
    required this.blobId,
    required this.originalPath,
    required this.reason,
    required this.size,
    required this.restored,
  });
  factory QuarantineEntry.fromJson(Map<String, dynamic> j) => QuarantineEntry(
    blobId: j['blob_id'] as String? ?? '',
    originalPath: j['original_path'] as String? ?? '',
    reason: j['reason'] as String? ?? '',
    size: (j['size'] as num?)?.toInt() ?? 0,
    restored: j['restored'] as bool? ?? false,
  );
}

// ---------- state ----------

final scannerProvider = NotifierProvider<ScannerNotifier, ScannerState>(
  ScannerNotifier.new,
);

class ScannerState {
  /// The current run's latest finished target report.
  final ScanReport? report;

  /// Every target finished in the current run, in order — a multi-target
  /// scan (partitions, several folders) is one run with several reports,
  /// never merged into the previous scan.
  final List<ScanReport> reports;
  final DateTime? currentAt;

  /// The previous completed scan, dated, shown apart from the current run.
  final ScanReport? previousReport;
  final DateTime? previousAt;

  /// The target being scanned now and how many are still queued behind it.
  final String? currentTarget;
  final int queuedTargets;
  final String? jobId;
  final String? jobState;
  final int pct;
  final int scanned;
  final int total;
  final int findingsCount;
  final List<QuarantineEntry> quarantine;
  final String? error;

  const ScannerState({
    this.report,
    this.reports = const <ScanReport>[],
    this.currentAt,
    this.previousReport,
    this.previousAt,
    this.currentTarget,
    this.queuedTargets = 0,
    this.jobId,
    this.jobState,
    this.pct = 0,
    this.scanned = 0,
    this.total = 0,
    this.findingsCount = 0,
    this.quarantine = const [],
    this.error,
  });

  /// A job is in flight when its state is not terminal.
  bool get scanning =>
      jobState == 'running' ||
      jobState == 'queued' ||
      jobState == 'interrupted';
}

class ScannerNotifier extends Notifier<ScannerState> {
  final List<String> _queue = <String>[];
  bool _quarantine = true;
  bool _deep = false;
  bool _opened = false;

  ScannerState _carry({
    ScanReport? report,
    List<ScanReport>? reports,
    DateTime? currentAt,
    ScanReport? previousReport,
    DateTime? previousAt,
    String? currentTarget,
    int? queuedTargets,
    String? jobId,
    String? jobState,
    int? pct,
    int? scanned,
    int? total,
    int? findingsCount,
    List<QuarantineEntry>? quarantine,
    String? error,
  }) =>
      ScannerState(
        report: report ?? state.report,
        reports: reports ?? state.reports,
        currentAt: currentAt ?? state.currentAt,
        previousReport: previousReport ?? state.previousReport,
        previousAt: previousAt ?? state.previousAt,
        currentTarget: currentTarget ?? state.currentTarget,
        queuedTargets: queuedTargets ?? state.queuedTargets,
        jobId: jobId ?? state.jobId,
        jobState: jobState ?? state.jobState,
        pct: pct ?? state.pct,
        scanned: scanned ?? state.scanned,
        total: total ?? state.total,
        findingsCount: findingsCount ?? state.findingsCount,
        quarantine: quarantine ?? state.quarantine,
        error: error,
      );

  StreamSubscription<Map<String, dynamic>>? _progressSub;
  StreamSubscription<Map<String, dynamic>>? _eventSub;

  @override
  ScannerState build() {
    final ipc = ref.read(engineIpcProvider);
    // Progress arrives as an engine push; the screen never polls.
    _progressSub = ipc.progressStream.listen(_onProgress);
    _eventSub = ipc.eventStream.listen(_onEvent);
    // A handover scans on its own: the window that receives one is already
    // open, and its scanner screen may not be built yet (D-041). Reading the
    // current value covers "the handover arrived before this notifier existed";
    // the listener covers every handover after it.
    //
    // That read is acted on in a microtask, not here: `scan` reads and writes
    // `state`, and riverpod has not initialised it while `build` is still
    // running. Acting inline throws "tried to read the state of an
    // uninitialized provider" and the handed path is never scanned at all.
    ref.listen(handedScanProvider, (_, next) => _scanHanded(next));
    final arrivedBefore = ref.read(handedScanProvider);
    if (arrivedBefore != null) {
      Future.microtask(() => _scanHanded(arrivedBefore));
    }
    ref.onDispose(() {
      _progressSub?.cancel();
      _eventSub?.cancel();
    });
    return const ScannerState();
  }

  /// The last handover acted on, by identity: the same path scanned twice from
  /// Explorer is two handovers, and a provider that has not been rebuilt must
  /// not scan it a third time.
  HandedScan? _handedDone;

  void _scanHanded(HandedScan? handed) {
    if (handed == null || identical(handed, _handedDone)) return;
    _handedDone = handed;
    // Quarantine matches the screen's default switch: a scan the user did not
    // configure behaves like one they would have started by hand.
    unawaited(scan(handed.path, true));
  }

  /// First open: load the previous completed scan (dated, apart from any
  /// current run) and re-attach to a running scan job if there is one.
  Future<void> openScreen() async {
    if (_opened) {
      await attachRunningJob();
      return;
    }
    _opened = true;
    try {
      final jobs = await ref.read(engineIpcProvider).request('job.list', {
        'limit': 50,
      });
      final scanJobs = (jobs as List)
          .cast<Map<String, dynamic>>()
          .where((j) => j['kind'] == 'scan')
          .toList();
      final completed = scanJobs.where(
        (j) => const {'done', 'cancelled'}.contains(j['state'] as String?),
      );
      if (completed.isNotEmpty) {
        final previous = await _fetchReport(completed.first);
        if (previous != null) {
          state = _carry(
            previousReport: previous.$1,
            previousAt: previous.$2,
          );
        }
      }
      final running = scanJobs.where(
        (j) => const {'running', 'queued', 'interrupted'}
            .contains(j['state'] as String?),
      );
      if (running.isNotEmpty) _adoptJob(running.first);
    } catch (_) {
      // No engine yet — the screen still works, it just has nothing cached.
    }
  }

  Future<(ScanReport, DateTime?)?> _fetchReport(
      Map<String, dynamic> job) async {
    try {
      final res = await ref.read(engineIpcProvider).request('job.get', {
        'job_id': job['job_id'],
      });
      final map = (res as Map).cast<String, dynamic>();
      final full = (map['job'] as Map).cast<String, dynamic>();
      final findings = (map['findings'] as List? ?? [])
          .map((f) => ScanFinding.fromJson((f as Map).cast<String, dynamic>()))
          .toList();
      final created = (full['created_at'] as num?)?.toInt() ?? 0;
      final updated = (full['updated_at'] as num?)?.toInt() ?? 0;
      return (
        ScanReport(
          path: full['root'] as String? ?? '',
          filesScanned: (full['scanned'] as num?)?.toInt() ?? 0,
          filesSkipped: (full['skipped'] as num?)?.toInt() ?? 0,
          durationMs:
              (updated - created) * 1000 < 0 ? 0 : (updated - created) * 1000,
          stopped: full['state'] == 'cancelled',
          findings: findings,
        ),
        updated > 0
            ? DateTime.fromMillisecondsSinceEpoch(updated * 1000)
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Re-attaches to a scan that was already running (engine restart, or a job
  /// that the service resumed while this screen was closed). Only `scan`
  /// jobs: adopting a vulnerability job here would show its progress as a
  /// file scan.
  Future<void> attachRunningJob() async {
    try {
      final jobs = await ref.read(engineIpcProvider).request('job.list', {
        'limit': 10,
      });
      final running = (jobs as List).cast<Map<String, dynamic>>().firstWhere(
        (j) =>
            j['kind'] == 'scan' &&
            const {
              'running',
              'queued',
              'interrupted',
            }.contains(j['state'] as String?),
        orElse: () => const {},
      );
      if (running.isEmpty) return;
      _adoptJob(running);
    } catch (_) {
      // No engine yet — the screen still works, it just has nothing to attach.
    }
  }

  void _adoptJob(Map<String, dynamic> job) {
    final total = (job['total'] as num?)?.toInt() ?? 0;
    final processed = (job['processed'] as num?)?.toInt() ?? 0;
    state = _carry(
      jobId: job['job_id'] as String?,
      jobState: job['state'] as String?,
      currentTarget: job['root'] as String?,
      total: total,
      scanned: (job['scanned'] as num?)?.toInt() ?? 0,
      findingsCount: (job['findings_count'] as num?)?.toInt() ?? 0,
      pct: total == 0 ? 0 : ((processed / total) * 100).round(),
    );
  }

  Future<void> scan(String path, bool quarantine) =>
      scanTargets(<String>[path], quarantine);

  /// One run over several targets (whole PC = every partition, selected
  /// partitions, quick folders, or a custom file/folder list). The engine
  /// scans one root per job, so targets run sequentially and each finished
  /// report joins the current run; the previous scan stays untouched.
  Future<void> scanTargets(List<String> paths, bool quarantine,
      {bool deep = false}) async {
    final targets = paths
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toSet()
        .toList();
    if (targets.isEmpty || state.scanning) return;
    _quarantine = quarantine;
    _deep = deep;
    _queue
      ..clear()
      ..addAll(targets.skip(1));
    state = _carry(
      // The finished run becomes the previous scan, dated; the new run
      // starts empty so reports never mix across runs.
      previousReport: state.report ?? state.previousReport,
      previousAt: state.report != null ? state.currentAt : state.previousAt,
      report: null,
      reports: const <ScanReport>[],
      jobState: 'running',
      pct: 0,
      scanned: 0,
      total: 0,
      findingsCount: 0,
      currentTarget: targets.first,
      queuedTargets: _queue.length,
    );
    // _carry cannot null the report out; rebuild explicitly for that field.
    state = ScannerState(
      reports: state.reports,
      previousReport: state.previousReport,
      previousAt: state.previousAt,
      currentTarget: state.currentTarget,
      queuedTargets: state.queuedTargets,
      jobState: 'running',
      quarantine: state.quarantine,
    );
    await _startTarget(targets.first);
  }

  Future<void> _startTarget(String path) async {
    try {
      final res = await ref.read(engineIpcProvider).request('scan.start', {
        'path': path,
        'quarantine': _quarantine,
        'deep': _deep,
      });
      state = _carry(
        jobId: (res as Map)['job_id'] as String?,
        jobState: (res)['state'] as String? ?? 'running',
        currentTarget: path,
        queuedTargets: _queue.length,
        pct: 0,
        scanned: 0,
        total: 0,
        findingsCount: 0,
      );
      await refreshQuarantine();
    } catch (e) {
      state = _carry(jobState: 'failed', error: e.toString());
      _queue.clear();
    }
  }

  void _onProgress(Map<String, dynamic> p) {
    if (p['job_id'] != state.jobId) return;
    state = _carry(
      jobState: p['state'] as String? ?? state.jobState,
      pct: (p['pct'] as num?)?.toInt() ?? state.pct,
      scanned: (p['scanned'] as num?)?.toInt() ?? state.scanned,
      total: (p['total'] as num?)?.toInt() ?? state.total,
      findingsCount: (p['findings'] as num?)?.toInt() ?? state.findingsCount,
    );
  }

  void _onEvent(Map<String, dynamic> e) {
    if (e['type'] != 'job_finished') return;
    final data = (e['data'] as Map?)?.cast<String, dynamic>() ?? {};
    if (data['job_id'] != state.jobId) return;
    _loadCompletedJob(data['job_id'] as String);
  }

  /// Pulls the persisted job (works even if the engine restarted mid-scan),
  /// adds its report to the current run, and starts the next queued target.
  Future<void> _loadCompletedJob(String jobId) async {
    final fetched = await _fetchReport(<String, dynamic>{'job_id': jobId});
    if (fetched == null) {
      state = _carry(error: 'cannot load job $jobId');
      return;
    }
    final (report, finishedAt) = fetched;
    final reports = <ScanReport>[...state.reports, report];
    if (_queue.isNotEmpty && !report.stopped) {
      final next = _queue.removeAt(0);
      state = _carry(
        report: report,
        reports: reports,
        currentAt: finishedAt ?? DateTime.now(),
        jobState: 'running',
        currentTarget: next,
        queuedTargets: _queue.length,
      );
      await _startTarget(next);
    } else {
      _queue.clear();
      state = _carry(
        report: report,
        reports: reports,
        currentAt: finishedAt ?? DateTime.now(),
        jobId: jobId,
        jobState: report.stopped ? 'cancelled' : 'done',
        pct: 100,
        scanned: report.filesScanned,
        findingsCount: report.findings.length,
        queuedTargets: 0,
      );
    }
    await refreshQuarantine();
  }

  Future<void> stop() async {
    _queue.clear();
    try {
      final id = state.jobId;
      if (id != null) {
        await ref.read(engineIpcProvider).request('job.cancel', {'job_id': id});
      } else {
        await ref.read(engineIpcProvider).request('scan.stop');
      }
    } catch (_) {}
  }

  /// Rebuilds the state while keeping the current job/progress fields.
  void _patch({List<QuarantineEntry>? quarantine, String? error}) {
    state = _carry(quarantine: quarantine, error: error);
  }

  Future<void> refreshQuarantine() async {
    try {
      final res = await ref.read(engineIpcProvider).request('quarantine.list');
      _patch(
        quarantine: (res as List)
            .map((e) => QuarantineEntry.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
    } catch (e) {
      _patch(error: e.toString());
    }
  }

  Future<void> restore(String blobId) async {
    try {
      await ref.read(engineIpcProvider).request('quarantine.restore', {
        'blob_id': blobId,
      });
      await refreshQuarantine();
    } catch (e) {
      _patch(error: e.toString());
    }
  }

  Future<void> delete(String blobId) async {
    try {
      await ref.read(engineIpcProvider).request('quarantine.delete', {
        'blob_id': blobId,
      });
      await refreshQuarantine();
    } catch (e) {
      _patch(error: e.toString());
    }
  }
}

// ---------- screen ----------

class ScannerScreen extends ConsumerStatefulWidget {
  const ScannerScreen({super.key});

  @override
  ConsumerState<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends ConsumerState<ScannerScreen> {
  bool _quarantine = true;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(scannerProvider.notifier).refreshQuarantine();
      // A scan may already be running (engine restart or the service resuming
      // a job) — show its live progress instead of an empty screen.
      ref.read(scannerProvider.notifier).openScreen();
    });
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(scannerProvider);
    return AppPage(
      titleKey: 'nav.scanner',
      subtitleKey: 'scanner.hint',
      child: Column(
        children: <Widget>[
          // The plain scanner and the quarantine are two views of one job, so
          // they are a segmented switch rather than two pages. It stays a
          // `SegmentedButton` (not `AppFilterChips`) because it selects a view,
          // it is not a filter.
          Align(
            alignment: AlignmentDirectional.center,
            child: SegmentedButton<int>(
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(context.tr('nav.scanner')),
                  icon: const Icon(FluentIcons.bug_24_filled),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(context.tr('scanner.tabQuarantine')),
                  icon: const Icon(FluentIcons.lock_closed_24_regular),
                ),
              ],
              selected: <int>{_tab},
              onSelectionChanged: (s) => setState(() => _tab = s.first),
            ),
          ),
          AppSpace.gapXl,
          if (_tab == 0)
            _ScanTab(
              st: st,
              quarantine: _quarantine,
              onQuarantineChanged: (v) =>
                  setState(() => _quarantine = v ?? true),
            )
          else
            _QuarantineTab(st: st),
        ],
      ),
    );
  }
}

enum _ScanMode { wholePc, partitions, quick, custom }

/// The scan tab: choose *what* to scan first (whole PC, selected partitions,
/// quick folders, or a custom file/folder list — drag-and-drop adds to the
/// custom list), then start. Current and previous results are separate,
/// dated sections below.
class _ScanTab extends ConsumerStatefulWidget {
  const _ScanTab({
    required this.st,
    required this.quarantine,
    required this.onQuarantineChanged,
  });
  final ScannerState st;
  final bool quarantine;
  final ValueChanged<bool?> onQuarantineChanged;

  @override
  ConsumerState<_ScanTab> createState() => _ScanTabState();
}

class _ScanTabState extends ConsumerState<_ScanTab> {
  _ScanMode _mode = _ScanMode.quick;
  final Set<String> _partitions = <String>{};
  final Set<String> _quick = <String>{};
  final List<String> _custom = <String>[];
  final _customController = TextEditingController();
  String? _customError;
  bool _previousOpen = false;
  bool _deep = false;
  late final List<String> _drives = _detectDrives();

  static List<String> _detectDrives() {
    if (!Platform.isWindows) return const <String>['/'];
    final drives = <String>[];
    for (var c = 65; c <= 90; c++) {
      final root = '${String.fromCharCode(c)}:\\';
      try {
        if (Directory(root).existsSync()) drives.add(root);
      } catch (_) {
        // A letter that cannot be probed is simply not offered.
      }
    }
    return drives.isEmpty ? const <String>[r'C:\'] : drives;
  }

  String get _profile =>
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
  String get _sep => Platform.isWindows ? '\\' : '/';

  List<(String, String)> get _quickFolders => <(String, String)>[
        ('scanner.presetDownloads', '$_profile${_sep}Downloads'),
        ('scanner.presetDesktop', '$_profile${_sep}Desktop'),
        ('scanner.presetDocuments', '$_profile${_sep}Documents'),
      ];

  @override
  void initState() {
    super.initState();
    _quick.add(_quickFolders.first.$2);
    final handed = ref.read(handedScanProvider)?.path;
    if (handed != null) {
      _mode = _ScanMode.custom;
      _custom.add(handed);
    }
  }

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  List<String> get _targets => switch (_mode) {
        _ScanMode.wholePc => _drives,
        _ScanMode.partitions => _drives.where(_partitions.contains).toList(),
        _ScanMode.quick => _quick.toList(),
        _ScanMode.custom => List<String>.of(_custom),
      };

  void _addCustom(String raw) {
    final path = raw.trim();
    if (path.isEmpty) return;
    final exists =
        File(path).existsSync() || Directory(path).existsSync();
    setState(() {
      if (!exists) {
        _customError = context
            .tr('scanner.pathMissing')
            .replaceAll('{path}', path);
        return;
      }
      _customError = null;
      if (!_custom.contains(path)) _custom.add(path);
      _customController.clear();
    });
  }

  static String _date(DateTime? at) {
    if (at == null) return '—';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.st;
    // Files/folders dropped on the window join the custom list.
    ref.listen(droppedPathsProvider, (_, next) {
      if (next == null || next.paths.isEmpty) return;
      setState(() {
        _mode = _ScanMode.custom;
        for (final path in next.paths) {
          if (!_custom.contains(path)) _custom.add(path);
        }
      });
    });
    ref.listen(handedScanProvider, (_, next) {
      if (next == null) return;
      setState(() {
        _mode = _ScanMode.custom;
        if (!_custom.contains(next.path)) _custom.add(next.path);
      });
    });

    final targets = _targets;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SegmentedButton<_ScanMode>(
          segments: <ButtonSegment<_ScanMode>>[
            ButtonSegment<_ScanMode>(
              value: _ScanMode.wholePc,
              label: Text(context.tr('scanner.modeWholePc')),
              icon: const Icon(FluentIcons.desktop_24_regular),
            ),
            ButtonSegment<_ScanMode>(
              value: _ScanMode.partitions,
              label: Text(context.tr('scanner.modePartitions')),
              icon: const Icon(FluentIcons.database_24_regular),
            ),
            ButtonSegment<_ScanMode>(
              value: _ScanMode.quick,
              label: Text(context.tr('scanner.modeQuick')),
              icon: const Icon(FluentIcons.flash_24_regular),
            ),
            ButtonSegment<_ScanMode>(
              value: _ScanMode.custom,
              label: Text(context.tr('scanner.modeCustom')),
              icon: const Icon(FluentIcons.folder_open_24_regular),
            ),
          ],
          selected: <_ScanMode>{_mode},
          onSelectionChanged: (s) => setState(() => _mode = s.first),
        ),
        AppSpace.gapLg,
        if (_mode == _ScanMode.wholePc)
          _modeCard(
            icon: FluentIcons.desktop_24_regular,
            title: context.tr('scanner.wholePcTitle'),
            body: context
                .tr('scanner.wholePcBody')
                .replaceAll('{drives}', _drives.join('  ·  ')),
          )
        else if (_mode == _ScanMode.partitions) ...<Widget>[
          AppText.caption(
            context.tr('scanner.partitionsHint'),
            color: AppColors.muted,
          ),
          AppSpace.gapMd,
          Wrap(
            spacing: AppSpace.md,
            runSpacing: AppSpace.md,
            children: <Widget>[
              for (final drive in _drives)
                _SelectCard(
                  title: drive,
                  subtitle: context.tr('scanner.partition'),
                  selected: _partitions.contains(drive),
                  onTap: () => setState(() {
                    if (!_partitions.remove(drive)) _partitions.add(drive);
                  }),
                ),
            ],
          ),
        ] else if (_mode == _ScanMode.quick) ...<Widget>[
          AppText.caption(
            context.tr('scanner.quickHint'),
            color: AppColors.muted,
          ),
          AppSpace.gapMd,
          Row(
            children: <Widget>[
              for (var i = 0; i < _quickFolders.length; i++) ...<Widget>[
                if (i > 0) AppSpace.gapHMd,
                Expanded(
                  child: _SelectCard(
                    title: context.tr(_quickFolders[i].$1),
                    subtitle: context.tr('scanner.quickScan'),
                    selected: _quick.contains(_quickFolders[i].$2),
                    onTap: () => setState(() {
                      final path = _quickFolders[i].$2;
                      if (!_quick.remove(path)) _quick.add(path);
                    }),
                  ),
                ),
              ],
            ],
          ),
        ] else ...<Widget>[
          if (Platform.isWindows) ...<Widget>[
            _modeCard(
              icon: FluentIcons.arrow_download_24_regular,
              title: context.tr('scanner.dropTitle'),
              body: context.tr('scanner.dropBody'),
            ),
            AppSpace.gapMd,
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: AppTextField(
                  labelKey: 'scanner.customLabel',
                  hint: r'C:\Users\...\file.exe',
                  controller: _customController,
                  onSubmitted: _addCustom,
                ),
              ),
              AppSpace.gapHMd,
              AppButton.secondary(
                context.tr('scanner.addPath'),
                icon: FluentIcons.add_24_regular,
                onPressed: () => _addCustom(_customController.text),
              ),
            ],
          ),
          if (_customError != null) ...<Widget>[
            AppSpace.gapSm,
            AppText.caption(_customError!, color: AppColors.red),
          ],
          AppSpace.gapMd,
          if (_custom.isEmpty)
            AppText.caption(
              context.tr('scanner.customEmpty'),
              color: AppColors.muted,
            )
          else
            for (final path in _custom) ...<Widget>[
              _CustomPathRow(
                path: path,
                isFolder: Directory(path).existsSync(),
                onRemove: () => setState(() => _custom.remove(path)),
              ),
              AppSpace.gapSm,
            ],
        ],
        AppSpace.gapLg,
        Row(
          children: <Widget>[
            AppButton(
              labelKey: 'scanner.start',
              icon: FluentIcons.play_24_regular,
              busy: st.scanning,
              onPressed: targets.isEmpty
                  ? null
                  : () => ref
                      .read(scannerProvider.notifier)
                      .scanTargets(targets, widget.quarantine, deep: _deep),
            ),
            if (st.scanning) ...<Widget>[
              AppSpace.gapHMd,
              AppButton.secondary(
                context.tr('scanner.stop'),
                icon: FluentIcons.stop_24_regular,
                onPressed: () => ref.read(scannerProvider.notifier).stop(),
              ),
            ],
            AppSpace.gapHLg,
            Expanded(
              child: AppSwitchRow(
                labelKey: 'scanner.autoQuarantine',
                value: widget.quarantine,
                onChanged: (v) => widget.onQuarantineChanged(v),
              ),
            ),
            AppSpace.gapHMd,
            Expanded(
              child: AppSwitchRow(
                labelKey: 'scanner.deepScan',
                value: _deep,
                onChanged: (v) => setState(() => _deep = v),
              ),
            ),
          ],
        ),
        AppSpace.gapSm,
        AppText.caption(
          targets.isEmpty
              ? context.tr('scanner.noTargets')
              : context
                  .tr('scanner.targetsSummary')
                  .replaceAll('{count}', '${targets.length}')
                  .replaceAll('{targets}', targets.join('  ·  ')),
          color: AppColors.muted,
        ),
        if (st.error != null) ...<Widget>[
          AppSpace.gapXl,
          AppInlineNotice(message: st.error!, tone: AppNoticeTone.error),
        ],
        if (st.scanning) ...<Widget>[
          AppSpace.gapXl,
          _ScanHeading(
            label: context.tr('scanner.currentRunning'),
            old: false,
          ),
          AppSpace.gapMd,
          _ScanProgress(st: st),
        ],
        if (st.reports.isNotEmpty) ...<Widget>[
          AppSpace.gapXl,
          _ScanHeading(
            label: context
                .tr('scanner.currentScan')
                .replaceAll('{date}', _date(st.currentAt)),
            old: false,
          ),
          for (final report in st.reports) ...<Widget>[
            AppSpace.gapMd,
            _ReportSection(report: report),
          ],
        ],
        if (st.previousReport != null) ...<Widget>[
          AppSpace.gapXl,
          InkWell(
            onTap: () => setState(() => _previousOpen = !_previousOpen),
            borderRadius: AppRadius.borderMd,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: _ScanHeading(
                      label: context
                          .tr('scanner.previousScan')
                          .replaceAll('{date}', _date(st.previousAt)),
                      old: true,
                    ),
                  ),
                  Icon(
                    _previousOpen ? FluentIcons.chevron_down_24_regular : FluentIcons.chevron_right_24_regular,
                    size: AppIconSize.sm,
                    color: AppColors.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_previousOpen || st.reports.isEmpty) ...<Widget>[
            AppSpace.gapMd,
            _ReportSection(report: st.previousReport!),
          ],
        ],
      ],
    );
  }

  Widget _modeCard({
    required IconData icon,
    required String title,
    required String body,
  }) {
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xxl),
        child: Row(
          children: <Widget>[
            Icon(icon, size: AppIconSize.md, color: AppColors.cyan),
            AppSpace.gapHLg,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(title, style: context.textTheme.titleMedium),
                  AppSpace.gapXs,
                  AppText.caption(body, color: AppColors.muted),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Current scan — {date}" / "Previous scan — {date} (old)".
class _ScanHeading extends StatelessWidget {
  const _ScanHeading({required this.label, required this.old});

  final String label;
  final bool old;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(
          old ? FluentIcons.history_24_regular : FluentIcons.target_24_regular,
          size: AppIconSize.sm,
          color: old ? AppColors.muted : AppColors.cyan,
        ),
        AppSpace.gapHMd,
        Expanded(
          child: Text(
            label,
            style: context.textTheme.titleMedium!.copyWith(
              color: old ? AppColors.muted : AppColors.textStrong,
            ),
          ),
        ),
        if (old)
          AppBadge(
            label: context.tr('scanner.oldResults'),
            tone: AppBadgeTone.warning,
          ),
      ],
    );
  }
}

/// One finished target: its path, the stats line, and its findings.
class _ReportSection extends StatelessWidget {
  const _ReportSection({required this.report});

  final ScanReport report;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          report.path,
          style: AppTheme.mono(
            size: AppTypography.caption,
            color: AppColors.cyan,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        AppSpace.gapXs,
        Text(
          context
              .tr('scanner.stats')
              .replaceAll('{scanned}', '${report.filesScanned}')
              .replaceAll('{skipped}', '${report.filesSkipped}')
              .replaceAll('{ms}', '${report.durationMs}')
              .replaceAll(
                '{stopped}',
                report.stopped
                    ? ' · ${context.tr('scanner.stoppedSuffix')}'
                    : '',
              ),
          style: AppTheme.mono(
            size: AppTypography.caption,
            color: AppColors.muted,
          ),
        ),
        AppSpace.gapMd,
        if (report.findings.isEmpty)
          AppInlineNotice(
            messageKey: 'scanner.clean',
            icon: FluentIcons.checkmark_circle_24_filled,
            tone: AppNoticeTone.success,
          )
        else
          for (final f in report.findings) ...<Widget>[
            _FindingTile(finding: f),
            AppSpace.gapMd,
          ],
      ],
    );
  }
}

class _CustomPathRow extends StatelessWidget {
  const _CustomPathRow({
    required this.path,
    required this.isFolder,
    required this.onRemove,
  });

  final String path;
  final bool isFolder;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xl,
          vertical: AppSpace.md,
        ),
        child: Row(
          children: <Widget>[
            Icon(
              isFolder ? FluentIcons.folder_24_regular : FluentIcons.document_24_regular,
              size: AppIconSize.sm,
              color: AppColors.cyan,
            ),
            AppSpace.gapHMd,
            Expanded(
              child: Text(
                path,
                style: AppTheme.mono(
                  size: AppTypography.caption,
                  color: AppColors.text,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            AppSpace.gapHMd,
            AppBadge(
              label: context.tr(
                  isFolder ? 'scanner.kindFolder' : 'scanner.kindFile'),
              tone: AppBadgeTone.neutral,
            ),
            AppIconAction(
              icon: FluentIcons.dismiss_24_regular,
              tooltip: context.tr('common.remove'),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// A selectable target card (a partition or a quick folder). Multi-select:
/// tapping toggles, the check shows membership.
class _SelectCard extends StatelessWidget {
  const _SelectCard({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppColors.accentWash
          : (AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken),
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(title,
                        style: context.textTheme.titleLarge,
                        overflow: TextOverflow.ellipsis),
                  ),
                  Icon(
                    selected
                        ? FluentIcons.checkmark_circle_24_filled
                        : FluentIcons.circle_24_regular,
                    size: AppIconSize.sm,
                    color: selected ? AppColors.cyan : AppColors.muted,
                  ),
                ],
              ),
              AppSpace.gapMd,
              Text(
                subtitle,
                style: context.textTheme.bodyMedium!
                    .copyWith(color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Live job progress, driven by engine `progress` notifications (no polling).
///
/// Left as a hand-built bar rather than [AppMeter]: a meter is a labelled
/// ratio, and this one is indeterminate ("preparing the queue", no total yet)
/// and carries an icon the meter has no slot for.
class _ScanProgress extends StatelessWidget {
  const _ScanProgress({required this.st});
  final ScannerState st;

  @override
  Widget build(BuildContext context) {
    final pct = st.pct.clamp(0, 100);
    final queue = st.total > 0
        ? context
              .tr('scanner.queue')
              .replaceAll('{scanned}', '${st.scanned}')
              .replaceAll('{total}', '${st.total}')
        : context.tr('scanner.queuePreparing');
    final findings = context
        .tr('scanner.findingsSoFar')
        .replaceAll('{count}', '${st.findingsCount}');
    final target = st.currentTarget;
    final targetLine = target == null
        ? findings
        : '${context.tr('scanner.currentTarget').replaceAll('{path}', target)}'
            '${st.queuedTargets > 0 ? ' · ${context.tr('scanner.queuedTargets').replaceAll('{count}', '${st.queuedTargets}')}' : ''}'
            ' · $findings';
    final job = st.jobId;
    return AppCard(
      borderColor: AppColors.cyan,
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(FluentIcons.target_24_regular, size: AppIconSize.xs, color: AppColors.cyan),
              AppSpace.gapHMd,
              Expanded(
                child: AppText.body(queue, overflow: TextOverflow.ellipsis),
              ),
              AppSpace.gapHMd,
              AppNumber(
                '$pct%',
                slot: AppTextSlot.caption,
                color: AppColors.cyan,
              ),
            ],
          ),
          AppSpace.gapMd,
          LinearProgressIndicator(
            value: st.total > 0 ? pct / 100 : null,
            minHeight: AppSpace.sm,
            color: AppColors.cyan,
            backgroundColor: AppColors.surfaceSunken,
            borderRadius: AppRadius.borderPill,
          ),
          AppSpace.gapMd,
          Text(
            job == null ? targetLine : '$targetLine · $job',
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

/// One finding: the path, the engine's reason as a severity pill, and the hash.
class _FindingTile extends StatelessWidget {
  const _FindingTile({required this.finding});
  final ScanFinding finding;

  @override
  Widget build(BuildContext context) {
    final critical = finding.severity == 'critical';
    final color = critical ? AppColors.red : AppColors.orange;
    return AppCard(
      borderColor: color,
      child: Column(
        children: <Widget>[
          AppText.body(finding.path, overflow: TextOverflow.ellipsis),
          AppSpace.gapSm,
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: AppBadge(
              label: finding.reason,
              tone: critical ? AppBadgeTone.error : AppBadgeTone.warning,
            ),
          ),
          AppSpace.gapSm,
          Text(
            finding.sha256,
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _QuarantineRow extends ConsumerWidget {
  const _QuarantineRow({required this.entry});
  final QuarantineEntry entry;

  /// Deleting a quarantined blob is the one quarantine action that cannot be
  /// taken back — restore is the undo for everything else — so it confirms
  /// and names the file it is about to destroy.
  Future<void> _deleteForever(BuildContext context, WidgetRef ref) async {
    final yes = await AppDialog.showConfirm(
      context,
      titleKey: 'scanner.deleteTitle',
      message: context
          .tr('scanner.deleteBody')
          .replaceAll('{path}', entry.originalPath),
      confirmLabel: context.tr('scanner.deleteForever'),
      cancelLabel: context.tr('common.cancel'),
      danger: true,
      icon: FluentIcons.delete_24_filled,
    );
    if (!yes || !context.mounted) return;
    await ref.read(scannerProvider.notifier).delete(entry.blobId);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppCard(
      tight: true,
      borderColor: entry.restored ? null : AppColors.red,
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: AppText.body(
                  entry.originalPath,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (!entry.restored) ...<Widget>[
                AppIconAction(
                  icon: FluentIcons.arrow_undo_24_regular,
                  color: AppColors.green,
                  tooltip: context.tr('scanner.restore'),
                  onPressed: () =>
                      ref.read(scannerProvider.notifier).restore(entry.blobId),
                ),
                AppIconAction(
                  icon: FluentIcons.delete_24_filled,
                  color: AppColors.red,
                  tooltip: context.tr('scanner.deleteForever'),
                  onPressed: () => _deleteForever(context, ref),
                ),
              ] else
                AppText.caption(context.tr('scanner.restored')),
            ],
          ),
          AppSpace.gapXs,
          _QuarantineMeta(entry: entry),
        ],
      ),
    );
  }
}

class _QuarantineTab extends ConsumerWidget {
  const _QuarantineTab({required this.st});
  final ScannerState st;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = st.quarantine;
    final active = items.where((e) => !e.restored).length;
    return Column(
      children: <Widget>[
        AppSectionHeader(
          title: context
              .tr('scanner.quarantineCount')
              .replaceAll('{count}', '$active'),
          action: AppButton.secondary(
            context.tr('common.refresh'),
            icon: FluentIcons.arrow_sync_24_regular,
            onPressed: () =>
                ref.read(scannerProvider.notifier).refreshQuarantine(),
          ),
        ),
        AppSpace.gapLg,
        if (items.isEmpty)
          AppCard(
            child: AppEmptyState(
              icon: FluentIcons.lock_closed_24_regular,
              titleKey: 'scanner.quarantineEmptyTitle',
              bodyKey: 'scanner.quarantineEmpty',
            ),
          )
        else
          for (final e in items) ...<Widget>[
            _QuarantineRow(entry: e),
            AppSpace.gapMd,
          ],
      ],
    );
  }
}
