import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/network_models.dart';
import 'package:mics_app/widgets/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

final vulnProvider = NotifierProvider<VulnNotifier, VulnState>(
  VulnNotifier.new,
);

/// Live state of the vulnerability scan: it is a job (NVD rate-limits it to
/// minutes), so the screen shows progress and can cancel instead of sitting on
/// a spinner it cannot stop.
class VulnState {
  /// The current scan's results — only ever the latest job's findings.
  final List<SoftwareVulns> results;

  /// The previous completed scan's results, kept apart from [results] so an
  /// old reading never passes for the current one. Shown under its own
  /// dated heading, including while a new scan runs.
  final List<SoftwareVulns> previousResults;
  final DateTime? previousAt;
  final DateTime? currentAt;

  /// True while the cached previous scan is being read on first open.
  final bool loadingPrevious;
  final String? jobId;
  final String? jobState;
  final int pct;
  final int checked;
  final int total;
  final int cveCount;
  final String? current;
  final String? error;

  const VulnState({
    this.results = const <SoftwareVulns>[],
    this.previousResults = const <SoftwareVulns>[],
    this.previousAt,
    this.currentAt,
    this.loadingPrevious = false,
    this.jobId,
    this.jobState,
    this.pct = 0,
    this.checked = 0,
    this.total = 0,
    this.cveCount = 0,
    this.current,
    this.error,
  });

  /// A job is in flight while its state is not terminal.
  bool get scanning =>
      jobState == 'running' ||
      jobState == 'queued' ||
      jobState == 'interrupted';

  bool get cancelled => jobState == 'cancelled';
  bool get failed => jobState == 'failed';
}

class VulnNotifier extends Notifier<VulnState> {
  /// A previous scan older than this is stale: opening the screen starts a
  /// fresh background scan instead of presenting it as current.
  static const Duration staleAfter = Duration(days: 7);

  bool _opened = false;

  VulnState _carry({
    List<SoftwareVulns>? results,
    List<SoftwareVulns>? previousResults,
    DateTime? previousAt,
    DateTime? currentAt,
    bool? loadingPrevious,
    String? jobId,
    String? jobState,
    int? pct,
    int? checked,
    int? total,
    int? cveCount,
    String? current,
    String? error,
    bool clearCurrent = false,
  }) =>
      VulnState(
        results: results ?? state.results,
        previousResults: previousResults ?? state.previousResults,
        previousAt: previousAt ?? state.previousAt,
        currentAt: currentAt ?? state.currentAt,
        loadingPrevious: loadingPrevious ?? state.loadingPrevious,
        jobId: jobId ?? state.jobId,
        jobState: jobState ?? state.jobState,
        pct: pct ?? state.pct,
        checked: checked ?? state.checked,
        total: total ?? state.total,
        cveCount: cveCount ?? state.cveCount,
        current: clearCurrent ? null : (current ?? state.current),
        error: error,
      );

  StreamSubscription<Map<String, dynamic>>? _progressSub;
  StreamSubscription<Map<String, dynamic>>? _eventSub;

  @override
  VulnState build() {
    final ipc = ref.read(engineIpcProvider);
    // Progress arrives as an engine push; the screen never polls.
    _progressSub = ipc.progressStream.listen(_onProgress);
    _eventSub = ipc.eventStream.listen(_onEvent);
    ref.onDispose(() {
      _progressSub?.cancel();
      _eventSub?.cancel();
    });
    return const VulnState();
  }

  /// First open of the screen: read the cached previous scan (with its
  /// date), re-attach to a running job if there is one, and otherwise start
  /// a background scan when there is no previous scan or it is stale. The
  /// previous results stay visible, under their own heading, while the new
  /// scan runs — the two are never merged.
  Future<void> openScreen() async {
    if (_opened) {
      await attachRunningJob();
      return;
    }
    _opened = true;
    state = _carry(loadingPrevious: true);
    try {
      final jobs = await ref.read(engineIpcProvider).request('job.list', {
        'limit': 50,
      });
      final vulnJobs = (jobs as List)
          .cast<Map<String, dynamic>>()
          .where((j) => j['kind'] == 'vuln_scan')
          .toList();
      final running = vulnJobs.where(
        (j) => const {'running', 'queued', 'interrupted'}
            .contains(j['state'] as String?),
      );
      final completed = vulnJobs.where(
        (j) => const {'done', 'cancelled'}.contains(j['state'] as String?),
      );
      // The newest completed job is the previous scan, dated by when it
      // finished (updated_at), not by when it started.
      if (completed.isNotEmpty) {
        await _loadPrevious(completed.first);
      }
      state = _carry(loadingPrevious: false);
      if (running.isNotEmpty) {
        final job = running.first;
        state = _carry(
          jobId: job['job_id'] as String?,
          jobState: job['state'] as String?,
          total: (job['total'] as num?)?.toInt() ?? 0,
          checked: (job['processed'] as num?)?.toInt() ?? 0,
          cveCount: (job['findings_count'] as num?)?.toInt() ?? 0,
        );
        await _restoreProgress(job['job_id'] as String?);
        return;
      }
      final previousAt = state.previousAt;
      final stale = previousAt == null ||
          DateTime.now().difference(previousAt) > staleAfter;
      if (stale) {
        // Background: the screen stays usable and the previous results (if
        // any) stay on show under their date while this runs.
        await scan();
      }
    } catch (_) {
      state = _carry(loadingPrevious: false);
      // No engine yet — the screen still works, it just has nothing cached.
    }
  }

  Future<void> _loadPrevious(Map<String, dynamic> job) async {
    try {
      final res = await ref.read(engineIpcProvider).request('job.get', {
        'job_id': job['job_id'],
      });
      final map = (res as Map).cast<String, dynamic>();
      final findings = (map['findings'] as List? ?? [])
          .map((f) => SoftwareVulns.fromJson((f as Map).cast<String, dynamic>()))
          .toList();
      state = _carry(
        previousResults: findings,
        previousAt: _jobDate(job),
      );
    } catch (_) {
      // A previous scan that cannot be read is simply not shown.
    }
  }

  static DateTime? _jobDate(Map<String, dynamic> job) {
    final epoch = (job['updated_at'] as num?)?.toInt() ??
        (job['created_at'] as num?)?.toInt();
    if (epoch == null || epoch <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
  }

  /// Progress survives leaving the screen (this provider outlives it) and
  /// restarting the app (the job is re-attached from job.list, and the last
  /// progress snapshot is restored until the next engine push arrives).
  Future<void> _persistProgress() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('vuln.progress.jobId', state.jobId ?? '');
      await prefs.setInt('vuln.progress.pct', state.pct);
      await prefs.setInt('vuln.progress.checked', state.checked);
      await prefs.setInt('vuln.progress.total', state.total);
      await prefs.setInt('vuln.progress.cves', state.cveCount);
      await prefs.setString('vuln.progress.current', state.current ?? '');
    } catch (_) {}
  }

  Future<void> _restoreProgress(String? jobId) async {
    if (jobId == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString('vuln.progress.jobId') != jobId) return;
      state = _carry(
        pct: prefs.getInt('vuln.progress.pct') ?? state.pct,
        checked: prefs.getInt('vuln.progress.checked') ?? state.checked,
        total: prefs.getInt('vuln.progress.total') ?? state.total,
        cveCount: prefs.getInt('vuln.progress.cves') ?? state.cveCount,
        current: prefs.getString('vuln.progress.current'),
      );
    } catch (_) {}
  }

  /// Re-attaches to a scan that is already running (engine restart, or a job
  /// the service kept alive while this screen was closed).
  Future<void> attachRunningJob() async {
    try {
      final jobs = await ref.read(engineIpcProvider).request('job.list', {
        'limit': 10,
      });
      final running = (jobs as List).cast<Map<String, dynamic>>().firstWhere(
        (j) =>
            j['kind'] == 'vuln_scan' &&
            const {
              'running',
              'queued',
              'interrupted',
            }.contains(j['state'] as String?),
        orElse: () => const {},
      );
      if (running.isEmpty) return;
      state = _carry(
        jobId: running['job_id'] as String?,
        jobState: running['state'] as String?,
        total: (running['total'] as num?)?.toInt() ?? 0,
        checked: (running['processed'] as num?)?.toInt() ?? 0,
        cveCount: (running['findings_count'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      // No engine yet — the screen still works, it just has nothing to attach.
    }
  }

  Future<void> scan({int maxApps = 10}) async {
    if (state.scanning) return;
    // What was current becomes previous (with its date); the new scan starts
    // from an empty current, so findings never mix across scans.
    state = _carry(
      previousResults:
          state.results.isNotEmpty ? state.results : state.previousResults,
      previousAt: state.results.isNotEmpty ? state.currentAt : state.previousAt,
      results: const <SoftwareVulns>[],
      jobState: 'running',
      pct: 0,
      checked: 0,
      total: 0,
      cveCount: 0,
      clearCurrent: true,
    );
    try {
      final res = await ref.read(engineIpcProvider).request('vuln.scan.start', {
        'max_apps': maxApps,
      });
      state = _carry(
        jobId: (res as Map)['job_id'] as String?,
        jobState: 'running',
      );
    } catch (e) {
      state = _carry(jobState: 'failed', error: e.toString());
    }
  }

  void _onProgress(Map<String, dynamic> p) {
    if (p['job_id'] != state.jobId) return;
    final detail = p['detail'] as String?;
    final total = (p['total'] as num?)?.toInt() ?? state.total;
    state = _carry(
      jobState: p['state'] as String? ?? state.jobState,
      pct: (p['pct'] as num?)?.toInt() ?? state.pct,
      checked: (p['scanned'] as num?)?.toInt() ?? state.checked,
      total: total,
      cveCount: (p['findings'] as num?)?.toInt() ?? state.cveCount,
      // The first progress notification arrives before NVD has matched any
      // application names, so only keep one once the target list exists.
      current: total > 0 ? detail : null,
      clearCurrent: total <= 0,
    );
    _persistProgress();
  }

  void _onEvent(Map<String, dynamic> e) {
    if (e['type'] != 'job_finished') return;
    final data = (e['data'] as Map?)?.cast<String, dynamic>() ?? {};
    if (data['job_id'] != state.jobId) return;
    _loadCompletedJob(data['job_id'] as String);
  }

  /// Pulls the persisted job: the per-application findings were written as the
  /// scan went, so a cancelled job still shows everything it checked.
  Future<void> _loadCompletedJob(String jobId) async {
    try {
      final res = await ref.read(engineIpcProvider).request('job.get', {
        'job_id': jobId,
      });
      final map = (res as Map).cast<String, dynamic>();
      final job = (map['job'] as Map).cast<String, dynamic>();
      final findings = (map['findings'] as List? ?? [])
          .map(
            (f) => SoftwareVulns.fromJson((f as Map).cast<String, dynamic>()),
          )
          .toList();
      state = _carry(
        results: findings,
        currentAt: _jobDate(job) ?? DateTime.now(),
        jobId: jobId,
        jobState: job['state'] as String?,
        pct: 100,
        total: (job['total'] as num?)?.toInt() ?? 0,
        checked: (job['processed'] as num?)?.toInt() ?? 0,
        cveCount: findings.fold<int>(
          0,
          (sum, item) => sum + item.vulnerabilities.length,
        ),
        clearCurrent: true,
      );
    } catch (e) {
      state = _carry(error: 'cannot load job $jobId: $e');
    }
  }

  Future<void> stop() async {
    final id = state.jobId;
    if (id == null) return;
    try {
      await ref.read(engineIpcProvider).request('job.cancel', {'job_id': id});
    } catch (_) {
      // The job may have finished between the tap and the request.
    }
  }
}

Color cvssColor(double score) {
  if (score >= 9) return AppColors.red;
  if (score >= 7) return AppColors.orange;
  if (score >= 4) return AppColors.yellow;
  return AppColors.muted;
}

class VulnScannerScreen extends ConsumerStatefulWidget {
  const VulnScannerScreen({super.key});

  @override
  ConsumerState<VulnScannerScreen> createState() => _VulnScannerScreenState();
}

class _VulnScannerScreenState extends ConsumerState<VulnScannerScreen> {
  bool _previousOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // First open reads the cached previous scan and, when there is none or
      // it is stale, starts a background scan (see VulnNotifier.openScreen).
      ref.read(vulnProvider.notifier).openScreen();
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
    final st = ref.watch(vulnProvider);
    final hasPrevious = st.previousAt != null || st.previousResults.isNotEmpty;
    // Summary counts follow the current scan when it has produced results,
    // otherwise the previous one — and the heading above them says which.
    final summaryFromPrevious = st.results.isEmpty && hasPrevious;
    return AppPage(
      titleKey: 'nav.vulns',
      subtitleKey: 'vulns.hint',
      actions: <Widget>[
        if (st.scanning || st.results.isNotEmpty || hasPrevious)
          AppButton(
            labelKey: 'vulns.scan',
            icon: FluentIcons.target_24_regular,
            onPressed: st.scanning
                ? null
                : () => ref.read(vulnProvider.notifier).scan(),
          ),
        if (st.scanning)
          AppButton.secondary(
            context.tr('vulns.cancel'),
            icon: FluentIcons.stop_24_regular,
            onPressed: () => ref.read(vulnProvider.notifier).stop(),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _ScanHeading(
            label: summaryFromPrevious
                ? context
                    .tr('vulns.previousScan')
                    .replaceAll('{date}', _date(st.previousAt))
                : context
                    .tr('vulns.currentScan')
                    .replaceAll('{date}', _date(st.currentAt)),
            old: summaryFromPrevious,
          ),
          AppSpace.gapMd,
          _VulnSummary(
            results: summaryFromPrevious ? st.previousResults : st.results,
            checked: summaryFromPrevious ? 0 : st.checked,
            everScanned: summaryFromPrevious ||
                st.jobId != null ||
                st.total > 0 ||
                st.results.isNotEmpty,
          ),
          AppSpace.gapXl,
          if (st.error != null) ...<Widget>[
            AppInlineNotice(message: st.error!, tone: AppNoticeTone.error),
            AppSpace.gapXl,
          ],
          if (st.loadingPrevious) ...<Widget>[
            AppLoadingState(labelKey: 'vulns.loadingPrevious'),
            AppSpace.gapXl,
          ],
          if (st.scanning) ...<Widget>[
            _ScanHeading(
              label: context.tr('vulns.currentRunning'),
              old: false,
            ),
            AppSpace.gapMd,
            _VulnProgress(st: st),
            AppSpace.gapXl,
          ],
          if (st.cancelled) ...<Widget>[
            AppInlineNotice(
              messageKey: 'vulns.cancelled',
              tone: AppNoticeTone.warning,
            ),
            AppSpace.gapXl,
          ],
          if (st.results.isNotEmpty) ...<Widget>[
            _ScanHeading(
              label: context
                  .tr('vulns.currentScan')
                  .replaceAll('{date}', _date(st.currentAt)),
              old: false,
            ),
            AppSpace.gapMd,
            for (final item in st.results) ...<Widget>[
              _SoftwareCard(item: item),
              AppSpace.gapMd,
            ],
            AppSpace.gapLg,
          ] else if (!st.scanning && !st.loadingPrevious && !hasPrevious)
            _VulnEmpty(
              everScanned: st.jobId != null || st.total > 0,
              onScan: () => ref.read(vulnProvider.notifier).scan(),
            ),
          // The previous scan, clearly old and dated, folded until asked for
          // when a current scan is also on screen.
          if (hasPrevious) ...<Widget>[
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
                            .tr('vulns.previousScan')
                            .replaceAll('{date}', _date(st.previousAt)),
                        old: true,
                      ),
                    ),
                    Icon(
                      _previousOpen
                          ? FluentIcons.chevron_down_24_regular
                          : FluentIcons.chevron_right_24_regular,
                      size: AppIconSize.sm,
                      color: AppColors.muted,
                    ),
                  ],
                ),
              ),
            ),
            if (st.scanning)
              AppText.caption(
                context.tr('vulns.previousWhileRunning'),
                color: AppColors.muted,
              ),
            if (_previousOpen || st.results.isEmpty) ...<Widget>[
              AppSpace.gapMd,
              if (st.previousResults.isEmpty)
                AppInlineNotice(
                  messageKey: 'vulns.noneFound',
                  icon: FluentIcons.checkmark_circle_24_filled,
                  tone: AppNoticeTone.success,
                )
              else
                for (final item in st.previousResults) ...<Widget>[
                  _SoftwareCard(item: item),
                  AppSpace.gapMd,
                ],
            ],
          ],
        ],
      ),
    );
  }
}

/// "Current scan — {date}" / "Previous scan — {date} (old)": the label that
/// keeps two scans from ever being read as one.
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
            label: context.tr('vulns.oldResults'),
            tone: AppBadgeTone.warning,
          ),
      ],
    );
  }
}

/// Live job progress, driven by engine `progress` notifications (no polling).
class _VulnProgress extends StatelessWidget {
  const _VulnProgress({required this.st});
  final VulnState st;

  @override
  Widget build(BuildContext context) {
    final pct = st.pct.clamp(0, 100);
    final queue = st.total > 0
        ? context
              .tr('vulns.progress')
              .replaceAll('{done}', '${st.checked}')
              .replaceAll('{total}', '${st.total}')
        : context.tr('vulns.loading');
    final cves = context
        .tr('vulns.cvesSoFar')
        .replaceAll('{count}', '${st.cveCount}');
    final current = st.current;
    return AppCard(
      borderColor: AppColors.cyan,
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(FluentIcons.target_24_regular, size: AppIconSize.xs, color: AppColors.cyan),
              AppSpace.gapHMd,
              Expanded(
                child: AppText.body(
                  current == null
                      ? context.tr('vulns.loading')
                      : context
                            .tr('vulns.current')
                            .replaceAll('{app}', current),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          AppSpace.gapLg,
          // The queue position is a labelled ratio, so the shared meter draws
          // it: label, percentage and bar in one place.
          AppMeter(label: queue, value: pct / 100),
          AppSpace.gapSm,
          AppText.caption(cves),
        ],
      ),
    );
  }
}

/// One installed application and the CVEs matched against it.
class _SoftwareCard extends StatelessWidget {
  const _SoftwareCard({required this.item});
  final SoftwareVulns item;

  @override
  Widget build(BuildContext context) {
    final vulns = item.vulnerabilities;
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: <Widget>[
          Padding(
            padding: AppSpace.card,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: AppText.title(
                    item.software,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (item.version.isNotEmpty) ...<Widget>[
                  AppSpace.gapHMd,
                  Text(
                    item.version,
                    style: AppTheme.mono(
                      size: AppTypography.caption,
                      color: AppColors.cyan,
                    ),
                  ),
                ],
                AppSpace.gapHMd,
                AppBadge(
                  label: context.tr(
                    item.fromCache ? 'vulns.cache' : 'vulns.live',
                  ),
                  tone: item.fromCache
                      ? AppBadgeTone.neutral
                      : AppBadgeTone.success,
                ),
                AppSpace.gapHMd,
                Text(
                  context
                      .tr('vulns.count')
                      .replaceAll('{count}', '${vulns.length}'),
                  style: AppTheme.mono(
                    size: AppTypography.caption,
                    color: AppColors.muted,
                  ),
                ),
              ],
            ),
          ),
          for (final v in vulns.take(5)) _VulnRow(vuln: v),
        ],
      ),
    );
  }
}

/// One CVE: the id and its score, the exploited-in-the-wild flag, and the
/// description. The 4 px rule on the start edge carries the score's hue.
class _VulnRow extends StatelessWidget {
  const _VulnRow({required this.vuln});
  final Vuln vuln;

  @override
  Widget build(BuildContext context) {
    final color = cvssColor(vuln.cvss);
    final due = vuln.kevDue;
    return Column(
      children: <Widget>[
        AppDivider(),
        Padding(
          padding: AppSpace.cardTight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: AppSpace.xs,
                height: AppIconSize.lg,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: AppRadius.borderXs,
                ),
              ),
              AppSpace.gapHMd,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          vuln.cveId,
                          style: AppTheme.mono(
                            size: AppTypography.caption,
                            color: AppColors.text,
                          ),
                        ),
                        AppSpace.gapHMd,
                        Text(
                          context
                              .tr('vulns.cvss')
                              .replaceAll(
                                '{score}',
                                vuln.cvss.toStringAsFixed(1),
                              ),
                          style: AppTheme.mono(
                            size: AppTypography.micro,
                            color: color,
                          ),
                        ),
                      ],
                    ),
                    if (vuln.knownExploited) ...<Widget>[
                      AppSpace.gapXs,
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Tooltip(
                          message: due == null
                              ? context.tr('vulns.kevTooltipNoDue')
                              : context
                                    .tr('vulns.kevTooltip')
                                    .replaceAll('{due}', due),
                          child: AppBadge.error(context.tr('vulns.kev')),
                        ),
                      ),
                    ],
                    AppSpace.gapXs,
                    AppText.caption(
                      vuln.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The three summary cards over the results. Counts come from the scan
/// itself; with no scan yet every card is a dash.
class _VulnSummary extends StatelessWidget {
  const _VulnSummary({
    required this.results,
    required this.checked,
    required this.everScanned,
  });

  final List<SoftwareVulns> results;
  final int checked;
  final bool everScanned;

  @override
  Widget build(BuildContext context) {
    final vulns = results.expand((r) => r.vulnerabilities);
    final critical = vulns.where((v) => v.cvss >= 9).length;
    final kev = vulns.where((v) => v.knownExploited).length;
    final apps = checked > 0 ? checked : results.length;
    String show(int n) => everScanned ? '$n' : '—';
    return Row(
      children: <Widget>[
        _VulnStatCard(
          value: show(critical),
          labelKey: 'vulns.critical',
          colour: critical > 0 ? AppColors.red : null,
        ),
        AppSpace.gapHMd,
        _VulnStatCard(
          value: show(kev),
          labelKey: 'vulns.kevExploited',
          colour: kev > 0 ? AppColors.orange : null,
        ),
        AppSpace.gapHMd,
        _VulnStatCard(value: show(apps), labelKey: 'vulns.appsChecked'),
      ],
    );
  }
}

class _VulnStatCard extends StatelessWidget {
  const _VulnStatCard({
    required this.value,
    required this.labelKey,
    this.colour,
  });

  final String value;
  final String labelKey;
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadius.borderXxl,
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                value,
                style: context.textTheme.displayMedium!.copyWith(
                  color: colour,
                  fontWeight: FontWeight.w800,
                ),
              ),
              AppSpace.gapSm,
              Text(
                context.tr(labelKey),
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

/// The empty state card: no scan yet (or a clean one), with the real scan
/// button in the middle of it.
class _VulnEmpty extends StatelessWidget {
  const _VulnEmpty({required this.everScanned, required this.onScan});

  final bool everScanned;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xxxl),
        child: Column(
          children: <Widget>[
            Text(
              context.tr(everScanned ? 'vulns.noneFound' : 'vulns.noScanYet'),
              style: context.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            AppSpace.gapMd,
            Text(
              context.tr(
                  everScanned ? 'vulns.noneFoundBody' : 'vulns.noScanBody'),
              style: context.textTheme.bodyMedium!
                  .copyWith(color: AppColors.muted),
              textAlign: TextAlign.center,
            ),
            AppSpace.gapXl,
            AppButton(
              labelKey: 'vulns.scan',
              icon: FluentIcons.target_24_regular,
              onPressed: onScan,
            ),
          ],
        ),
      ),
    );
  }
}
