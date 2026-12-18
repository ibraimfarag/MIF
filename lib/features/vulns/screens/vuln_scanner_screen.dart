import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/network_models.dart';
import 'package:mics_app/widgets/widgets.dart';

final vulnProvider = NotifierProvider<VulnNotifier, VulnState>(
  VulnNotifier.new,
);

/// Live state of the vulnerability scan: it is a job (NVD rate-limits it to
/// minutes), so the screen shows progress and can cancel instead of sitting on
/// a spinner it cannot stop.
class VulnState {
  final List<SoftwareVulns> results;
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
      state = VulnState(
        results: state.results,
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
    state = VulnState(results: state.results, jobState: 'running');
    try {
      final res = await ref.read(engineIpcProvider).request('vuln.scan.start', {
        'max_apps': maxApps,
      });
      state = VulnState(
        results: state.results,
        jobId: (res as Map)['job_id'] as String?,
        jobState: 'running',
      );
    } catch (e) {
      state = VulnState(results: state.results, error: e.toString());
    }
  }

  void _onProgress(Map<String, dynamic> p) {
    if (p['job_id'] != state.jobId) return;
    final detail = p['detail'] as String?;
    final total = (p['total'] as num?)?.toInt() ?? state.total;
    state = VulnState(
      results: state.results,
      jobId: state.jobId,
      jobState: p['state'] as String? ?? state.jobState,
      pct: (p['pct'] as num?)?.toInt() ?? state.pct,
      checked: (p['scanned'] as num?)?.toInt() ?? state.checked,
      total: total,
      cveCount: (p['findings'] as num?)?.toInt() ?? state.cveCount,
      // The first progress notification arrives before NVD has matched any
      // application names, so only keep one once the target list exists.
      current: total > 0 ? detail : null,
    );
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
      state = VulnState(
        results: findings,
        jobId: jobId,
        jobState: job['state'] as String?,
        pct: 100,
        total: (job['total'] as num?)?.toInt() ?? 0,
        checked: (job['processed'] as num?)?.toInt() ?? 0,
        cveCount: findings.fold<int>(
          0,
          (sum, item) => sum + item.vulnerabilities.length,
        ),
        current: null,
      );
    } catch (e) {
      state = VulnState(
        results: state.results,
        jobId: state.jobId,
        jobState: state.jobState,
        error: 'cannot load job $jobId: $e',
      );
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
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // A scan may already be running (engine restart, or the service resuming
      // a job) — show its live progress instead of an idle screen.
      ref.read(vulnProvider.notifier).attachRunningJob();
    });
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(vulnProvider);
    return AppPage(
      titleKey: 'nav.vulns',
      subtitleKey: 'vulns.hint',
      actions: <Widget>[
        // Starting a scan lives in the header once there are results to
        // scroll past; before the first scan the empty-state card carries
        // the button instead, so the page never shows the same verb twice.
        // Cancelling stays in the header: the NVD job is minutes long, so it
        // must stay reachable wherever the page is scrolled.
        if (st.scanning || st.results.isNotEmpty)
          AppButton(
            labelKey: 'vulns.scan',
            icon: Icons.radar,
            onPressed: st.scanning
                ? null
                : () => ref.read(vulnProvider.notifier).scan(),
          ),
        if (st.scanning)
          AppButton.secondary(
            context.tr('vulns.cancel'),
            icon: Icons.stop,
            onPressed: () => ref.read(vulnProvider.notifier).stop(),
          ),
      ],
      child: Column(
        children: <Widget>[
          // The owner's summary cards (vuln-dark / vuln-light), counted from
          // the real results: critical CVEs, KEV-exploited, apps checked.
          // Before the first scan they are dashes, not invented zeros.
          _VulnSummary(st: st),
          AppSpace.gapXl,
          if (st.error != null) ...<Widget>[
            AppInlineNotice(message: st.error!, tone: AppNoticeTone.error),
            AppSpace.gapXl,
          ],
          if (st.scanning) ...<Widget>[_VulnProgress(st: st), AppSpace.gapXl],
          if (st.cancelled) ...<Widget>[
            AppInlineNotice(
              messageKey: 'vulns.cancelled',
              tone: AppNoticeTone.warning,
            ),
            AppSpace.gapXl,
          ],
          if (st.scanning && st.results.isEmpty)
            AppLoadingState(labelKey: 'vulns.loading')
          else if (st.results.isEmpty)
            _VulnEmpty(
              everScanned: st.jobId != null || st.total > 0,
              onScan: () => ref.read(vulnProvider.notifier).scan(),
            )
          else
            for (final item in st.results) ...<Widget>[
              _SoftwareCard(item: item),
              AppSpace.gapMd,
            ],
        ],
      ),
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
              Icon(Icons.radar, size: AppIconSize.xs, color: AppColors.cyan),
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
  const _VulnSummary({required this.st});
  final VulnState st;

  @override
  Widget build(BuildContext context) {
    final everScanned = st.jobId != null || st.total > 0 || st.results.isNotEmpty;
    final vulns = st.results.expand((r) => r.vulnerabilities);
    final critical = vulns.where((v) => v.cvss >= 9).length;
    final kev = vulns.where((v) => v.knownExploited).length;
    final apps = st.checked > 0 ? st.checked : st.results.length;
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
              icon: Icons.radar,
              onPressed: onScan,
            ),
          ],
        ),
      ),
    );
  }
}
