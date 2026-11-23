import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/audit_models.dart';
import 'package:mics_app/providers/providers.dart';
import 'package:mics_app/widgets/widgets.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

/// Live L1–L5 health fetched from the engine's real subsystem state.
final layersProvider =
    NotifierProvider<LayersNotifier, AsyncValue<Map<String, double>>>(
        LayersNotifier.new);

class LayersNotifier extends Notifier<AsyncValue<Map<String, double>>> {
  @override
  AsyncValue<Map<String, double>> build() =>
      const AsyncValue.data(<String, double>{});

  Future<void> refresh() async {
    try {
      final ipc = ref.read(engineIpcProvider);
      final guard = await ipc.request('guard.status');
      final ids = await ipc.request('ids.status');
      final incidents = await ipc.request('incident.list', {'limit': 10});
      final guardRunning = (guard as Map)['running'] as bool? ?? false;
      final blockedCount =
          ((ids as Map)['blocked_domains'] as List? ?? []).length;
      final incidentCount = (incidents as List? ?? []).length;
      state = AsyncValue.data({
        // L1: audit-derived (vulnerable+warning findings).
        'L1': -1, // filled by caller from report
        // L2: live once the DNS blocklist has entries.
        'L2': blockedCount > 0 ? 1.0 : 0.0,
        // L3: live when the guard loop is running.
        'L3': guardRunning ? 1.0 : 0.0,
        // L4: scanner is built-in — healthy whenever the engine is up.
        'L4': 1.0,
        // L5: correlator has handled at least one incident, else idle-but-ready.
        'L5': incidentCount > 0 ? 1.0 : 0.35,
      });
    } catch (_, st) {
      state = AsyncValue.error('layer state unavailable', st);
    }
  }
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  @override
  void initState() {
    super.initState();
    final audit = ref.read(auditProvider);
    if (audit.report == null && !audit.loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(auditProvider.notifier).runAudit();
      });
    }
    // Safety net: if the first audit never lands (slow engine spawn, raced
    // request), retry after 6 s instead of spinning forever.
    _retryTimer = Timer.periodic(const Duration(seconds: 6), (t) {
      final st = ref.read(auditProvider);
      if (st.report != null) {
        t.cancel();
        ref.read(layersProvider.notifier).refresh();
        return;
      }
      if (!st.loading && t.tick > 1) {
        ref.read(auditProvider.notifier).runAudit();
      }
    });
    // Retry once the engine reconnects (covers cold start races).
    _engineSub = ref.listenManual(engineStateProvider, (prev, next) {
      if (next.value == EngineState.running &&
          ref.read(auditProvider).report == null) {
        ref.read(auditProvider.notifier).runAudit();
      }
    });
    // Refresh the L2–L5 live state the moment a report lands, so the layer
    // meters never sit on "not reporting" until the safety-net timer fires.
    _auditSub = ref.listenManual(auditProvider, (prev, next) {
      if (next.report != null) {
        ref.read(layersProvider.notifier).refresh();
      }
    });
  }

  ProviderSubscription? _engineSub;
  ProviderSubscription? _auditSub;
  Timer? _retryTimer;

  @override
  void dispose() {
    _retryTimer?.cancel();
    _engineSub?.close();
    _auditSub?.close();
    super.dispose();
  }

  /// The engine's own refusal, translated, when this app has one on record.
  ///
  /// The audit's error on its own reads "engine not running" — a symptom. The
  /// client keeps what the engine said on its way down (`lastFailure` in
  /// `ipc_client.dart`) precisely because a refusal like the Low-integrity one is
  /// actionable and the retry button cannot fix it. Read once: this branch only
  /// paints after an audit failed, and a retry re-runs the audit.
  ({String what, String fix})? _engineRefusal(BuildContext context) {
    final kind = classifyEngineFailure(ref.read(engineIpcProvider).lastFailure);
    final suffix = switch (kind) {
      EngineFailureKind.lowIntegrity => 'lowIntegrity',
      EngineFailureKind.dataDirUnwritable => 'dataDir',
      EngineFailureKind.engineMissing => 'missing',
      EngineFailureKind.spawnFailed => 'spawn',
      null => null,
    };
    if (suffix == null) return null;
    return (
      what: context.tr('engine.fail.$suffix'),
      fix: context.tr('engine.fail.$suffix.fix'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(auditProvider);

    return RefreshIndicator(
      onRefresh: () => ref.read(auditProvider.notifier).runAudit(),
      child: AppPage(
        titleKey: 'nav.dashboard',
        subtitleKey: 'app.tagline',
        actions: <Widget>[
          AppButton.secondary(context.tr('common.refresh'),
              icon: Icons.refresh,
              onPressed: () => ref.read(auditProvider.notifier).runAudit()),
          AppButton(
              labelKey: 'reports.exportNow',
              icon: Icons.file_download_outlined,
              onPressed: () => context.go('/reports')),
        ],
        child: _DashboardBody(
          state: state,
          refusal: _engineRefusal(context),
          onRetry: () => ref.read(auditProvider.notifier).runAudit(),
        ),
      ),
    );
  }
}

/// The dashboard's four states behind one switch: not-yet-checked and running
/// both paint the same skeleton, a failure paints the error panel, and a report
/// paints the console.
class _DashboardBody extends StatelessWidget {
  const _DashboardBody({
    required this.state,
    required this.refusal,
    required this.onRetry,
  });

  final AuditState state;
  final ({String what, String fix})? refusal;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final report = state.report;
    if (report == null) {
      if (state.error == null) return const _DashboardSkeleton();
      final symptom = state.error!;
      final refusal = this.refusal;
      return AppErrorState(
        title: refusal?.what,
        titleKey: refusal == null ? 'audit.error' : null,
        reason: '${context.tr('engine.fail.detail')}: $symptom',
        fix: refusal?.fix,
        retry: onRetry,
        retryLabelKey: 'common.refresh',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AppSplit(
                // The depth agrees with the reading it surrounds — the ring's
                // own colour feeds the glow — and the report is the turn, so a
                // fresh audit blooms once and the same one never re-blooms.
                primary: AppHeroDepth(
                  accent: AppColors.scoreColor(report.score),
                  turn: report,
                  child: Center(
                    child: AppScoreRing(
                      score: report.score,
                      captionKey: 'score.title',
                      variant: AppRingVariant.shield,
                      size: AppSpace.giant * 4,
                      strokeWidth: AppSpace.lg,
                    ),
                  ),
                ),
                secondary: _LayerHealth(report: report),
              ),
              AppSpace.gapXl,
              Container(
                height: 1,
                color: AppColors.border.withValues(alpha: 0.22),
              ),
              AppSpace.gapXl,
              AppText.title(context.tr('dashboard.actions')),
              AppSpace.gapMd,
              // The three places a report usually sends someone, plus a re-run.
              // Labels and icons are the rail's own, so a tile reads as the
              // destination it opens.
              AppActionBar(
                actions: <Widget>[
                  AppActionTile(
                    labelKey: 'nav.scanner',
                    icon: Icons.bug_report_outlined,
                    accent: AppColors.cyan,
                    onTap: () => context.go('/scanner'),
                  ),
                  AppActionTile(
                    labelKey: 'nav.vulns',
                    icon: Icons.gpp_maybe_outlined,
                    accent: AppColors.red,
                    onTap: () => context.go('/vulns'),
                  ),
                  AppActionTile(
                    labelKey: 'nav.audit',
                    icon: Icons.analytics_outlined,
                    accent: AppColors.orange,
                    onTap: () => context.go('/audit'),
                  ),
                  AppActionTile(
                    labelKey: 'common.refresh',
                    icon: Icons.refresh,
                    accent: AppColors.green,
                    onTap: onRetry,
                  ),
                ],
              ),
            ],
          ),
        ),
        AppSpace.gapXl,
        _FindingsSummary(report: report),
        AppSpace.gapXl,
        _WhatNow(top: report.topAction),
        AppSpace.gapXl,
        _Findings(report: report),
      ],
    );
  }
}

class _DashboardSkeleton extends StatelessWidget {
  const _DashboardSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(children: const <Widget>[
          Expanded(flex: 2, child: AppSkeleton(height: 220)),
          SizedBox(width: AppSpace.xxxl),
          Expanded(child: AppSkeleton(height: 220)),
        ]),
        AppSpace.gapXl,
        const Row(children: <Widget>[
          Expanded(child: AppSkeleton(height: 96)),
          AppSpace.gapHMd,
          Expanded(child: AppSkeleton(height: 96)),
          AppSpace.gapHMd,
          Expanded(child: AppSkeleton(height: 96)),
          AppSpace.gapHMd,
          Expanded(child: AppSkeleton(height: 96)),
        ]),
        AppSpace.gapXl,
        const AppSkeleton(height: 168),
      ],
    );
  }
}

/// The four finding buckets, one stat each. Tapping a bucket opens the Audit
/// screen, which owns the list behind the number.
class _FindingsSummary extends StatelessWidget {
  const _FindingsSummary({required this.report});
  final AuditReport report;

  @override
  Widget build(BuildContext context) {
    void openAudit() => context.go('/audit');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppText.title(context.tr('dashboard.summary')),
        AppSpace.gapSm,
        AppStatGrid(
          stats: <AppStat>[
            AppStat(
              value: '${report.countByStatus('Vulnerable')}',
              labelKey: 'common.vulnerable',
              accent: AppColors.red,
              icon: Icons.dangerous_outlined,
              onTap: openAudit,
            ),
            AppStat(
              value: '${report.countByStatus('Warning')}',
              labelKey: 'common.warning',
              accent: AppColors.orange,
              icon: Icons.warning_amber_outlined,
              onTap: openAudit,
            ),
            AppStat(
              value: '${report.countByStatus('Secure')}',
              labelKey: 'common.secure',
              accent: AppColors.green,
              icon: Icons.verified_outlined,
              onTap: openAudit,
            ),
            AppStat(
              value: '${report.countByStatus('Unknown')}',
              labelKey: 'common.unknown',
              accent: AppColors.muted,
              icon: Icons.help_outline,
              onTap: openAudit,
            ),
          ],
        ),
      ],
    );
  }
}

/// The single highest-impact finding, with the one action that clears it.
class _WhatNow extends StatelessWidget {
  const _WhatNow({required this.top});
  final AuditFinding? top;

  @override
  Widget build(BuildContext context) {
    final finding = top;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(children: <Widget>[
            Icon(Icons.auto_awesome,
                size: AppIconSize.sm, color: AppColors.cyan),
            AppSpace.gapHMd,
            AppText.title(context.tr('score.whatNow'), color: AppColors.cyan),
          ]),
          AppSpace.gapMd,
          if (finding == null)
            AppInlineNotice(
              messageKey: 'status.secure',
              icon: Icons.verified_outlined,
              tone: AppNoticeTone.success,
            )
          else ...<Widget>[
            AppText.caption(context.tr('score.doFirst')),
            AppSpace.gapSm,
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      AppText.subtitle('${finding.section} :: ${finding.item}'),
                      AppSpace.gapXs,
                      AppText.caption(finding.description),
                    ],
                  ),
                ),
                AppSpace.gapMd,
                AppBadge.severity(
                  context.tr('common.${finding.severity.toLowerCase()}'),
                  severity: finding.severity,
                ),
              ],
            ),
            if (finding.fixAvailable) ...<Widget>[
              AppSpace.gapLg,
              AppButton(
                labelKey: 'common.fix',
                icon: Icons.build_circle_outlined,
                onPressed: () => context.go('/hardening'),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// Every finding in the last report. A row opens the Audit screen, which owns
/// the same records with the full detail pane.
class _Findings extends StatelessWidget {
  const _Findings({required this.report});
  final AuditReport report;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppText.title(context.tr('dashboard.findings')),
        AppSpace.gapSm,
        AppTable(
          columns: <AppColumn>[
            AppColumn(context.tr('dashboard.col.issue'), flex: 3),
            // Pinned, not flexible: a badge is a chip of a fixed metric, and a
            // column that shrinks under it clips the longest label ("Vulnerable"
            // needs 126 px at the caption scale, so 140 leaves the room a wider
            // translation needs).
            AppColumn(context.tr('dashboard.col.severity'),
                fixedWidth: 140),
            AppColumn(context.tr('dashboard.col.status'), fixedWidth: 140),
          ],
          rows: <List<AppTableCell>>[
            for (final finding in report.findings)
              <AppTableCell>[
                AppTableCell.text('${finding.section} :: ${finding.item}'),
                AppTableCell.custom(AppBadge.severity(
                  context.tr('common.${finding.severity.toLowerCase()}'),
                  severity: finding.severity,
                )),
                AppTableCell.badge(
                  context.tr(_statusKey(finding.status)),
                  badgeTone: _statusTone(finding.status),
                ),
              ],
          ],
          emptyLabelKey: 'dashboard.noFindings',
          onTapRow: (_) => context.go('/audit'),
        ),
      ],
    );
  }
}

/// The L1–L5 meters. L1 comes from the audit posture; L2–L5 come from the
/// engine's live subsystem state (`layersProvider` -> guard.status /
/// ids.status / incident.list). A layer the engine has not reported yet is
/// *unknown*, not zero: the meters are replaced by a notice rather than drawn
/// at 0%.
class _LayerHealth extends ConsumerWidget {
  const _LayerHealth({required this.report});
  final AuditReport report;

  static const List<String> _liveIds = <String>['L2', 'L3', 'L4', 'L5'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final live = ref.watch(layersProvider);
    final values = live.value ?? const <String, double>{};
    final vulnerable = report.countByStatus('Vulnerable');
    final warning = report.countByStatus('Warning');
    final l1 = vulnerable + warning > 0 ? 0.6 : 1.0;
    final liveReady = _liveIds.every(values.containsKey);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppText.title(context.tr('dashboard.liveFeed')),
        AppSpace.gapXl,
        if (liveReady)
          // Five plates instead of five bars: same figures, same colours, but
          // each one now names its own destination, so a layer reading low is
          // one tap from whatever measures it.
          AppLayerStrata(
            strata: <AppStratum>[
              for (final id in <String>['L1', ..._liveIds])
                AppStratum(
                  labelKey: 'layer.l${id.substring(1)}',
                  statusKey: _layerStatusKey(id == 'L1' ? l1 : values[id]!),
                  health: id == 'L1' ? l1 : values[id]!,
                  onTap: () => context.go(_layerRoute(id)),
                ),
            ],
          )
        else ...<Widget>[
          AppMeter(
            label: context.tr('layer.l1'),
            value: l1,
            color: AppColors.healthColor(l1),
            animate: true,
          ),
          AppSpace.gapLg,
          const AppInlineNotice(messageKey: 'dashboard.layersPending'),
        ],
      ],
    );
  }
}

/// The word a layer's figure can honestly support: healthy, degraded, or
/// nothing at all. Read off the number alone — each layer's own screen knows
/// why 0.35 is 0.35, and this card only ever holds the number.
String _layerStatusKey(double health) => health >= 0.9
    ? 'layer.active'
    : health > 0
        ? 'layer.partial'
        : 'layer.idle';

/// Where a layer's number comes from, and so where a tap on its plate lands:
/// L1 is the audit posture, L2 the IDS blocklist, L3 the guard loop, L4 the
/// built-in scanner, L5 the incident correlator.
String _layerRoute(String id) => switch (id) {
      'L1' => '/audit',
      'L2' => '/ids',
      'L3' => '/guard',
      'L4' => '/scanner',
      _ => '/incidents',
    };

String _statusKey(String status) => switch (status) {
      'Vulnerable' => 'common.vulnerable',
      'Warning' => 'common.warning',
      'Secure' => 'common.secure',
      _ => 'common.unknown',
    };

AppBadgeTone _statusTone(String status) => switch (status) {
      'Vulnerable' => AppBadgeTone.error,
      'Warning' => AppBadgeTone.warning,
      'Secure' => AppBadgeTone.success,
      _ => AppBadgeTone.neutral,
    };
