import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mics_app/core/format/bytes.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/audit_models.dart';
import 'package:mics_app/models/layer_models.dart';
import 'package:mics_app/models/network_models.dart';
import 'package:mics_app/providers/providers.dart';
import 'package:mics_app/widgets/widgets.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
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
        ref.read(layerPostureProvider.notifier).refresh();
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
    // Refresh the five layers the moment a report lands, so the plates never sit
    // on "unknown" until the safety-net timer fires. The layers are the engine's
    // own state, not the report's — this is only *when* they are read.
    _auditSub = ref.listenManual(auditProvider, (prev, next) {
      if (next.report != null) {
        ref.read(layerPostureProvider.notifier).refresh();
      }
    });
    // The adapter table refreshes on its own cadence, and it has to: the L1
    // plate's rate is the difference between two reads, so the ticker is what
    // makes a rate exist at all. Two seconds, not five: a burst then shows up
    // within a couple of beats the way the task manager's 1 s graph shows it,
    // instead of averaging five seconds of traffic into one flat figure.
    _linkTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      ref.read(networkInterfacesProvider.notifier).refresh();
    });
  }

  ProviderSubscription? _engineSub;
  ProviderSubscription? _auditSub;
  Timer? _retryTimer;
  Timer? _linkTimer;

  @override
  void dispose() {
    _retryTimer?.cancel();
    _engineSub?.close();
    _auditSub?.close();
    _linkTimer?.cancel();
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
        // What to do leads. The report's own worst finding — or the notice that
        // there is nothing to do — is the reason anyone opens this screen, so it
        // sits above the reading it came from. Everything under it explains it:
        // the posture, then the counts, then the whole table.
        _WhatNow(top: report.topAction),
        AppSpace.gapXl,
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // One card, one reading: the score ring leading, and the five
              // layers it is a verdict on stacked after it as cards. The depth
              // agrees with the reading they surround — the ring's own colour
              // feeds the glow — and the report is the turn, so a fresh audit
              // blooms once and the same one never re-blooms.
              AppHeroAura(
                accent: AppColors.scoreColor(report.score),
                turn: report,
                // Room for the aura's own embers: they are born around the ring
                // and climb a fraction of this box, so a box only as tall as the
                // ring would put the sparks straight onto the reading. The
                // padding is spent on the fire, not on air around it.
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpace.giant,
                  ),
                  child: _Posture(report: report),
                ),
              ),
            ],
          ),
        ),
        // The break between the reading and the counts is air, not a rule: the
        // dashboard draws no chrome lines, so the gap does the separating.
        AppSpace.gapXl,
        _FindingsSummary(report: report),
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
          // No outline: the section's own heading and the zebra grounds already
          // separate the rows from the page, so an edge here is only a coloured
          // box around a table that is not standing on anything.
          edge: BorderSide.none,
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

/// The score ring and the five layers it is a verdict on, in one card.
///
/// Two readings of one device: the ring comes from the report, the plates from
/// the engine's own status calls (`layerPostureProvider`). Neither is derived
/// from the other, which is the point — the old card turned a boolean per layer
/// into a share so the bars had something to fill.
class _Posture extends ConsumerWidget {
  const _Posture({required this.report});

  final AuditReport report;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final LayerPostureState posture = ref.watch(layerPostureProvider);
    final NetworkInterfacesState link = ref.watch(networkInterfacesProvider);
    // The primary link: the first real adapter the table reports, in the table's
    // own order. Its throughput is what the L1 card prints, both directions.
    NetworkInterfaceCounters? primary;
    for (final row in link.interfaces) {
      if (row.operational && !row.loopback) {
        primary = row;
        break;
      }
    }
    final InterfaceThroughput? rate =
        primary == null ? null : link.throughput[primary.name];
    return AppPostureBlock(
      score: report.score,
      captionKey: 'score.title',
      strata: <AppStratum>[
        for (final LayerPosture layer in posture.layers)
          AppStratum(
            id: layer.id,
            labelKey: 'layer.${layer.id.toLowerCase()}',
            statusKey: layer.state.statusKey,
            health: layer.health,
            metrics: <AppStratumMetric>[
              // The live link's two measured rates, both printed even at zero —
              // a measured zero is a reading. With no primary adapter up there
              // is no link to read, so the rates are omitted, not zeroed. The
              // engine counts bytes; the reading is printed in bits (× 8),
              // because the reference the owner compares a live rate against is
              // the task manager's graph, which counts bits — a byte rate and
              // the graph of the same link can never agree.
              if (layer.id == 'L1' && rate != null) ...<AppStratumMetric>[
                AppStratumMetric(
                  labelKey: 'layer.download',
                  value: formatBitsPerSecond(rate.receivedBytesPerSecond * 8),
                  arrow: '↓',
                ),
                AppStratumMetric(
                  labelKey: 'layer.upload',
                  value: formatBitsPerSecond(rate.sentBytesPerSecond * 8),
                  arrow: '↑',
                ),
              ],
              // The readings the layer's own status call published, word values
              // resolved here where the pack lives.
              for (final LayerMetric metric in layer.metrics)
                AppStratumMetric(
                  labelKey: metric.labelKey,
                  value: metric.valueKey != null
                      ? context.tr(metric.valueKey!)
                      : metric.value!,
                ),
            ],
            onTap: () => context.go(_layerRoute(layer.id)),
          ),
      ],
      // Before the first read the plates are five unknowns and the note says
      // why. After it, only a layer the engine would not answer for is unknown,
      // so the note narrows to that.
      note: !posture.fetched
          ? const AppInlineNotice(messageKey: 'dashboard.layersPending')
          : posture.anyUnknown
              ? const AppInlineNotice(messageKey: 'dashboard.layersUnknown')
              : null,
    );
  }
}

/// Where a layer's state comes from, and so where a tap on its plate lands: L1
/// the firewall, L2 the IDS blocklist, L3 the guard loop, L4 the file engines,
/// L5 the incident correlator.
String _layerRoute(String id) => switch (id) {
      'L1' => '/network',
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
