import 'dart:async';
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
  final ScanReport? report;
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

  /// Re-attaches to a scan that was already running (engine restart, or a job
  /// that the service resumed while this screen was closed).
  Future<void> attachRunningJob() async {
    try {
      final jobs = await ref.read(engineIpcProvider).request('job.list', {
        'limit': 10,
      });
      final running = (jobs as List).cast<Map<String, dynamic>>().firstWhere(
        (j) => const {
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
    state = ScannerState(
      report: state.report,
      jobId: job['job_id'] as String?,
      jobState: job['state'] as String?,
      total: total,
      scanned: (job['scanned'] as num?)?.toInt() ?? 0,
      findingsCount: (job['findings_count'] as num?)?.toInt() ?? 0,
      pct: total == 0 ? 0 : ((processed / total) * 100).round(),
      quarantine: state.quarantine,
    );
  }

  Future<void> scan(String path, bool quarantine) async {
    state = ScannerState(
      report: state.report,
      jobState: 'running',
      quarantine: state.quarantine,
    );
    try {
      final res = await ref.read(engineIpcProvider).request('scan.start', {
        'path': path,
        'quarantine': quarantine,
      });
      final jobId = (res as Map)['job_id'] as String?;
      state = ScannerState(
        report: state.report,
        jobId: jobId,
        jobState: (res)['state'] as String? ?? 'running',
        quarantine: state.quarantine,
      );
      await refreshQuarantine();
    } catch (e) {
      state = ScannerState(
        report: state.report,
        quarantine: state.quarantine,
        error: e.toString(),
      );
    }
  }

  void _onProgress(Map<String, dynamic> p) {
    if (p['job_id'] != state.jobId) return;
    state = ScannerState(
      report: state.report,
      jobId: state.jobId,
      jobState: p['state'] as String? ?? state.jobState,
      pct: (p['pct'] as num?)?.toInt() ?? state.pct,
      scanned: (p['scanned'] as num?)?.toInt() ?? state.scanned,
      total: (p['total'] as num?)?.toInt() ?? state.total,
      findingsCount: (p['findings'] as num?)?.toInt() ?? state.findingsCount,
      quarantine: state.quarantine,
    );
  }

  void _onEvent(Map<String, dynamic> e) {
    if (e['type'] != 'job_finished') return;
    final data = (e['data'] as Map?)?.cast<String, dynamic>() ?? {};
    if (data['job_id'] != state.jobId) return;
    _loadCompletedJob(data['job_id'] as String);
  }

  /// Pulls the persisted job (works even if the engine restarted mid-scan).
  Future<void> _loadCompletedJob(String jobId) async {
    try {
      final res = await ref.read(engineIpcProvider).request('job.get', {
        'job_id': jobId,
      });
      final map = (res as Map).cast<String, dynamic>();
      final job = (map['job'] as Map).cast<String, dynamic>();
      final findings = (map['findings'] as List? ?? [])
          .map((f) => ScanFinding.fromJson((f as Map).cast<String, dynamic>()))
          .toList();
      final durationMs =
          (((job['updated_at'] as num?)?.toInt() ?? 0) * 1000) -
          (((job['created_at'] as num?)?.toInt() ?? 0) * 1000);
      state = ScannerState(
        jobId: jobId,
        jobState: job['state'] as String?,
        pct: 100,
        total: (job['total'] as num?)?.toInt() ?? 0,
        scanned: (job['scanned'] as num?)?.toInt() ?? 0,
        findingsCount: findings.length,
        quarantine: state.quarantine,
        report: ScanReport(
          path: job['root'] as String? ?? '',
          filesScanned: (job['scanned'] as num?)?.toInt() ?? 0,
          filesSkipped: (job['skipped'] as num?)?.toInt() ?? 0,
          durationMs: durationMs < 0 ? 0 : durationMs,
          stopped: job['state'] == 'cancelled',
          findings: findings,
        ),
      );
      await refreshQuarantine();
    } catch (e) {
      state = ScannerState(
        report: state.report,
        jobId: state.jobId,
        quarantine: state.quarantine,
        error: 'cannot load job $jobId: $e',
      );
    }
  }

  Future<void> stop() async {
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
    state = ScannerState(
      report: state.report,
      jobId: state.jobId,
      jobState: state.jobState,
      pct: state.pct,
      scanned: state.scanned,
      total: state.total,
      findingsCount: state.findingsCount,
      quarantine: quarantine ?? state.quarantine,
      error: error,
    );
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
  final _pathController = TextEditingController();
  bool _quarantine = true;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    final handed = ref.read(handedScanProvider)?.path;
    _pathController.text =
        handed ??
        (Platform.isWindows
            ? '${Platform.environment['USERPROFILE'] ?? ''}\\Downloads'
            : '${Platform.environment['HOME'] ?? ''}/Downloads');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(scannerProvider.notifier).refreshQuarantine();
      // A scan may already be running (engine restart or the service resuming
      // a job) — show its live progress instead of an empty screen.
      ref.read(scannerProvider.notifier).attachRunningJob();
    });
  }

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A handover (the Explorer verb, or a second launch carrying `--scan`)
    // shows the folder it brought, not the previous one (D-041).
    ref.listen(handedScanProvider, (_, next) {
      if (next != null) _pathController.text = next.path;
    });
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
                  icon: const Icon(Icons.bug_report),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(context.tr('scanner.tabQuarantine')),
                  icon: const Icon(Icons.lock_outline),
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
              pathController: _pathController,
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

class _ScanTab extends ConsumerWidget {
  const _ScanTab({
    required this.st,
    required this.pathController,
    required this.quarantine,
    required this.onQuarantineChanged,
  });
  final ScannerState st;
  final TextEditingController pathController;
  final bool quarantine;
  final ValueChanged<bool?> onQuarantineChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final report = st.report;
    final profile = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    final sep = Platform.isWindows ? '\\' : '/';
    final presets = <(String, String, String)>[
      // (title key, kind key, the real folder the card points the scan at)
      (
        'scanner.presetDownloads',
        'scanner.quickScan',
        '$profile${sep}Downloads'
      ),
      ('scanner.presetDesktop', 'scanner.quickScan', '$profile${sep}Desktop'),
      (
        'scanner.presetFullDrive',
        'scanner.deepScan',
        Platform.isWindows
            ? '${Platform.environment['SystemDrive'] ?? 'C:'}\\'
            : '/',
      ),
    ];
    return Column(
      children: <Widget>[
        // The owner's preset cards (scanner-dark / scanner-light): each one
        // points the folder below at a real place; Start does the scanning.
        // There is no folder-picker dependency in the project, so the folder
        // card keeps the editable path instead of a fake Browse button.
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: pathController,
          builder: (context, value, _) {
            final current = value.text.trim().toLowerCase();
            return Row(
              children: <Widget>[
                for (var i = 0; i < presets.length; i++) ...<Widget>[
                  if (i > 0) AppSpace.gapHMd,
                  _PresetCard(
                    titleKey: presets[i].$1,
                    kindKey: presets[i].$2,
                    selected: current == presets[i].$3.toLowerCase(),
                    onTap: () => pathController.text = presets[i].$3,
                  ),
                ],
              ],
            );
          },
        ),
        AppSpace.gapLg,
        Material(
          color:
              AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
          clipBehavior: Clip.antiAlias,
          shape: const RoundedRectangleBorder(
            borderRadius: AppRadius.borderXxl,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xxl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(context.tr('scanner.folder'),
                    style: context.textTheme.titleMedium),
                AppSpace.gapMd,
                AppTextField(
                  hint: r'C:\Users\...\Downloads',
                  controller: pathController,
                ),
              ],
            ),
          ),
        ),
        AppSpace.gapLg,
        Row(
          children: <Widget>[
            // `busy` is the action in flight: it disables the button and swaps
            // the play arrow for a spinner, so the old inline spinner is gone.
            AppButton(
              labelKey: 'scanner.start',
              icon: Icons.play_arrow,
              busy: st.scanning,
              onPressed: () => ref
                  .read(scannerProvider.notifier)
                  .scan(pathController.text.trim(), quarantine),
            ),
            if (st.scanning) ...<Widget>[
              AppSpace.gapHMd,
              AppButton.secondary(
                context.tr('scanner.stop'),
                icon: Icons.stop,
                onPressed: () => ref.read(scannerProvider.notifier).stop(),
              ),
            ],
            AppSpace.gapHLg,
            Expanded(
              child: AppSwitchRow(
                labelKey: 'scanner.autoQuarantine',
                value: quarantine,
                onChanged: (v) => onQuarantineChanged(v),
              ),
            ),
          ],
        ),
        if (st.error != null) ...<Widget>[
          AppSpace.gapXl,
          AppInlineNotice(message: st.error!, tone: AppNoticeTone.error),
        ],
        if (st.scanning) ...<Widget>[AppSpace.gapXl, _ScanProgress(st: st)],
        if (report != null) ...<Widget>[
          AppSpace.gapXl,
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
              icon: Icons.check_circle,
              tone: AppNoticeTone.success,
            )
          else
            for (final f in report.findings) ...<Widget>[
              _FindingTile(finding: f),
              AppSpace.gapMd,
            ],
        ],
      ],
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
    final job = st.jobId;
    return AppCard(
      borderColor: AppColors.cyan,
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.radar, size: AppIconSize.xs, color: AppColors.cyan),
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
            job == null ? findings : '$findings · $job',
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
      icon: Icons.delete_forever,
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
                  icon: Icons.undo,
                  color: AppColors.green,
                  tooltip: context.tr('scanner.restore'),
                  onPressed: () =>
                      ref.read(scannerProvider.notifier).restore(entry.blobId),
                ),
                AppIconAction(
                  icon: Icons.delete_forever,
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
            icon: Icons.refresh,
            onPressed: () =>
                ref.read(scannerProvider.notifier).refreshQuarantine(),
          ),
        ),
        AppSpace.gapLg,
        if (items.isEmpty)
          AppCard(
            child: AppEmptyState(
              icon: Icons.lock_outline,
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

/// One scan preset on the tile ground: the place, and whether pointing the
/// scan there is a quick look or the deep whole-drive pass. The selected
/// card wears a teal wash; tapping only fills the folder field.
class _PresetCard extends StatelessWidget {
  const _PresetCard({
    required this.titleKey,
    required this.kindKey,
    required this.selected,
    required this.onTap,
  });

  final String titleKey;
  final String kindKey;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: selected
            ? AppColors.accentWash
            : (AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.borderXxl,
          side: BorderSide.none,
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xxl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(context.tr(titleKey),
                    style: context.textTheme.titleLarge),
                AppSpace.gapMd,
                Text(
                  context.tr(kindKey),
                  style: context.textTheme.bodyMedium!
                      .copyWith(color: AppColors.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

