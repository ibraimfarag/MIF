import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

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
              icon: FluentIcons.arrow_sync_24_regular,
              onPressed: () => ref.read(auditProvider.notifier).runAudit()),
          AppButton(
              labelKey: 'reports.exportNow',
              icon: FluentIcons.arrow_download_24_regular,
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
        // Approved reference layout: hero card leading, system status and
        // what-to-do stacked beside it, five layer cards in one row, then
        // activities beside the counts. Real data only.
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(flex: 13, child: _HeroCard(report: report)),
            const SizedBox(width: AppSpace.xl),
            Expanded(
              flex: 7,
              child: Column(
                children: <Widget>[
                  const _SystemStatus(),
                  AppSpace.gapXl,
                  _WhatNow(top: report.topAction),
                ],
              ),
            ),
          ],
        ),
        AppSpace.gapXxl,
        AppText.title(context.tr('dashboard.layers')),
        AppSpace.gapLg,
        const _LayerCards(),
        AppSpace.gapXxl,
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(flex: 13, child: _Findings(report: report)),
            const SizedBox(width: AppSpace.xl),
            Expanded(flex: 7, child: _FindingsSummary(report: report)),
          ],
        ),
      ],
    );
  }
}

/// Hero card from the approved reference: glass shield score ring beside
/// the verdict, two real check lines, scan + report actions.
class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.report});
  final AuditReport report;
  @override
  Widget build(BuildContext context) {
    final safe = report.score >= 80;
    return AppCard(
      child: AppHeroAura(
        accent: AppColors.scoreColor(report.score),
        turn: report,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.xl),
          child: Row(
            children: <Widget>[
              AppScoreRing(
                score: report.score,
                captionKey: 'score.title',
                variant: AppRingVariant.flat,
                size: 230,
                strokeWidth: 14,
              ),
              const SizedBox(width: AppSpace.xxl),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    AppText.headline(context.tr(safe
                        ? 'dashboard.heroSafe'
                        : 'dashboard.heroAttention')),
                    AppSpace.gapMd,
                    Text(context.tr('dashboard.heroBody'),
                        style: context.textTheme.bodyLarge!
                            .copyWith(color: AppColors.muted)),
                    AppSpace.gapLg,
                    _CheckLine(
                        '${report.countByStatus('Secure')} ${context.tr('common.secure')}'),
                    AppSpace.gapSm,
                    _CheckLine(
                        '${report.countByStatus('Vulnerable')} ${context.tr('common.vulnerable')}'),
                    AppSpace.gapXl,
                    Wrap(spacing: AppSpace.md, runSpacing: AppSpace.md, children: <Widget>[
                      if (!safe) _FixNowButton(report: report),
                      FilledButton.icon(
                        onPressed: () => context.go('/scanner'),
                        icon: const Icon(FluentIcons.search_24_regular),
                        label: Text(context.tr('dashboard.scanNow')),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.cyan,
                          foregroundColor: AppTheme.isDark
                              ? AppColors.background
                              : Colors.white,
                          shape: const RoundedRectangleBorder(
                              borderRadius: AppRadius.borderLg),
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpace.xxl, vertical: AppSpace.lg),
                        ),
                      ),
                      OutlinedButton(
                        onPressed: () => context.go('/reports'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.text,
                          backgroundColor: AppColors.surfaceSunken,
                          side: BorderSide.none,
                          shape: const RoundedRectangleBorder(
                              borderRadius: AppRadius.borderLg),
                          padding: const EdgeInsets.symmetric(
                              horizontal: AppSpace.xxl, vertical: AppSpace.lg),
                        ),
                        child: Text(context.tr('dashboard.report')),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CheckLine extends StatelessWidget {
  const _CheckLine(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Row(children: <Widget>[
        Icon(FluentIcons.checkmark_circle_24_filled, size: 20, color: AppColors.green),
        AppSpace.gapHMd,
        Text(text, style: context.textTheme.bodyLarge),
      ]);
}

/// System status card: three real layer states with pills.
class _SystemStatus extends ConsumerWidget {
  const _SystemStatus();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layers = ref.watch(layerPostureProvider).layers;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(children: <Widget>[
            Icon(FluentIcons.shield_24_regular, color: AppColors.cyan),
            AppSpace.gapHMd,
            Text(context.tr('dashboard.systemStatus'),
                style: context.textTheme.titleLarge),
          ]),
          AppSpace.gapLg,
          for (final layer in layers.take(3)) ...<Widget>[
            Row(children: <Widget>[
              Expanded(
                  child: Text(
                      context.tr('layer.${layer.id.toLowerCase()}'),
                      style: context.textTheme.bodyLarge)),
              AppBadge(
                  label: context.tr(layer.state.statusKey),
                  tone: AppBadgeTone.success),
            ]),
            AppSpace.gapMd,
          ],
        ],
      ),
    );
  }
}

/// Five layer cards in one row, as in the reference.
class _LayerCards extends ConsumerWidget {
  const _LayerCards();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final posture = ref.watch(layerPostureProvider);
    return Column(children: <Widget>[
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (int i = 0; i < posture.layers.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: AppSpace.lg),
            Expanded(
              child: SizedBox(
                height: 150,
                child: AppCard(
                  child: InkWell(
                    onTap: () =>
                        context.go(_layerRoute(posture.layers[i].id)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: AppColors.accentWash,
                            borderRadius: AppRadius.borderLg,
                          ),
                          child: Icon(
                            switch (posture.layers[i].id) {
                              'L1' => FluentIcons.shield_24_regular,
                              'L2' => FluentIcons.target_24_regular,
                              'L3' => FluentIcons.eye_24_regular,
                              'L4' => FluentIcons.folder_24_regular,
                              _ => FluentIcons.brain_24_regular,
                            },
                            color: AppColors.cyan,
                          ),
                        ),
                        AppSpace.gapMd,
                        Text(
                            context.tr(
                                'layer.${posture.layers[i].id.toLowerCase()}'),
                            style: context.textTheme.titleMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        AppSpace.gapSm,
                        AppBadge(
                            label: context
                                .tr(posture.layers[i].state.statusKey),
                            tone: AppBadgeTone.success),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      if (!posture.fetched) ...<Widget>[
        AppSpace.gapMd,
        const AppInlineNotice(messageKey: 'dashboard.layersPending'),
      ] else if (posture.anyUnknown) ...<Widget>[
        AppSpace.gapMd,
        const AppInlineNotice(messageKey: 'dashboard.layersUnknown'),
      ],
    ]);
  }
}

class _DashboardSkeleton extends StatelessWidget {
  const _DashboardSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(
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

/// The four finding buckets, one cream card each (the owner's
/// findings-c design): a status-coloured circle, the count big, the
/// bucket named under it. Dark mode is the same card on the navy tile
/// ground. Tapping a bucket opens the Audit screen, which owns the
/// list behind the number.
class _FindingsSummary extends StatelessWidget {
  const _FindingsSummary({required this.report});
  final AuditReport report;

  @override
  Widget build(BuildContext context) {
    void openAudit() => context.go('/audit');
    return Column(
      children: <Widget>[
        AppText.title(context.tr('dashboard.summary')),
        AppSpace.gapMd,
        Row(
          children: <Widget>[
            _SummaryCard(
              count: report.countByStatus('Vulnerable'),
              labelKey: 'common.vulnerable',
              colour: AppColors.red,
              onTap: openAudit,
            ),
            AppSpace.gapHMd,
            _SummaryCard(
              count: report.countByStatus('Warning'),
              labelKey: 'common.warning',
              colour: AppColors.orange,
              onTap: openAudit,
            ),
            AppSpace.gapHMd,
            _SummaryCard(
              count: report.countByStatus('Secure'),
              labelKey: 'common.secure',
              colour: AppColors.green,
              onTap: openAudit,
            ),
            AppSpace.gapHMd,
            _SummaryCard(
              count: report.countByStatus('Unknown'),
              labelKey: 'common.unknown',
              colour: AppColors.muted,
              onTap: openAudit,
            ),
          ],
        ),
      ],
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.count,
    required this.labelKey,
    required this.colour,
    required this.onTap,
  });

  final int count;
  final String labelKey;
  final Color colour;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadius.borderXxl,
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: colour,
                    shape: BoxShape.circle,
                  ),
                ),
                AppSpace.gapLg,
                Text('$count', style: context.textTheme.displayLarge),
                AppSpace.gapXs,
                Text(
                  context.tr(labelKey),
                  style: context.textTheme.bodyMedium!
                      .copyWith(color: AppColors.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The single highest-impact finding, as the owner's action card
/// (dash-dark / dash-light): a severity circle, the question, one
/// concise line saying what to do, the severity pill, and Review /
/// Details side by side. The full description — a hosts dump can run
/// to dozens of lines — stays behind Details, expandable in place.
class _WhatNow extends StatefulWidget {
  const _WhatNow({required this.top});
  final AuditFinding? top;

  @override
  State<_WhatNow> createState() => _WhatNowState();
}

class _WhatNowState extends State<_WhatNow> {
  bool _detailsOpen = false;

  /// The concise action line: the description's first sentence, capped,
  /// so the card never opens with a raw dump.
  String get _concise {
    final text = widget.top!.description.trim();
    final firstLine = text.split('\n').first.trim();
    final sentenceEnd = firstLine.indexOf('. ');
    var line = sentenceEnd > 0
        ? firstLine.substring(0, sentenceEnd + 1)
        : firstLine;
    if (line.length > 90) line = '${line.substring(0, 87).trimRight()}…';
    return line;
  }

  @override
  Widget build(BuildContext context) {
    final finding = widget.top;
    if (finding == null) {
      return AppCard(
        child: AppInlineNotice(
          messageKey: 'status.secure',
          icon: FluentIcons.shield_checkmark_24_regular,
          tone: AppNoticeTone.success,
        ),
      );
    }
    final severityColour = AppBadge.severityInk(finding.severity);
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xxl),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 48,
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppBadge.groundFor(
                  AppBadge.severity('', severity: finding.severity).tone,
                ),
                shape: BoxShape.circle,
              ),
              child: Text(
                '!',
                style: context.textTheme.headlineMedium!
                    .copyWith(color: severityColour),
              ),
            ),
            AppSpace.gapHLg,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          context.tr('score.whatNow'),
                          style: context.textTheme.headlineMedium,
                        ),
                      ),
                      AppBadge.severity(
                        context.tr(
                            'common.${finding.severity.toLowerCase()}'),
                        severity: finding.severity,
                      ),
                    ],
                  ),
                  AppSpace.gapSm,
                  Text(
                    _concise,
                    style: context.textTheme.bodyLarge!
                        .copyWith(color: AppColors.muted),
                  ),
                  if (_detailsOpen) ...<Widget>[
                    AppSpace.gapMd,
                    Text(
                      '${finding.section} :: ${finding.item}',
                      style: context.textTheme.titleSmall,
                    ),
                    AppSpace.gapXs,
                    Text(
                      finding.description,
                      style: context.textTheme.bodyMedium!
                          .copyWith(color: AppColors.muted),
                    ),
                  ],
                  AppSpace.gapLg,
                  Row(
                    children: <Widget>[
                      FilledButton(
                        onPressed: () => context
                            .go(finding.fixAvailable ? '/hardening' : '/audit'),
                        style: FilledButton.styleFrom(
                          backgroundColor: severityColour,
                          foregroundColor: AppColors.background,
                          shape: const RoundedRectangleBorder(
                            borderRadius: AppRadius.borderLg,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpace.xxl,
                          ),
                          minimumSize: const Size(0, 44),
                        ),
                        child: Text(context.tr('dashboard.review')),
                      ),
                      AppSpace.gapHMd,
                      OutlinedButton(
                        onPressed: () =>
                            setState(() => _detailsOpen = !_detailsOpen),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.muted,
                          side: BorderSide.none,
                          shape: const RoundedRectangleBorder(
                            borderRadius: AppRadius.borderLg,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpace.xxl,
                          ),
                          minimumSize: const Size(0, 44),
                        ),
                        child: Text(context.tr('dashboard.details')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Every finding in the last report, as grouped card rows (the owner's
/// findings-table-a design): a status dot, the item over its section,
/// the severity pill, and the status word in its own colour at the end.
/// A row opens the Audit screen, which owns the same records with the
/// full detail pane.
class _Findings extends StatelessWidget {
  const _Findings({required this.report});
  final AuditReport report;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        AppText.title(context.tr('dashboard.findings')),
        AppSpace.gapMd,
        if (report.findings.isEmpty)
          AppInlineNotice(messageKey: 'dashboard.noFindings')
        else
          for (final finding in report.findings) ...<Widget>[
            _FindingRow(finding: finding),
            AppSpace.gapMd,
          ],
      ],
    );
  }
}

class _FindingRow extends StatelessWidget {
  const _FindingRow({required this.finding});

  final AuditFinding finding;

  @override
  Widget build(BuildContext context) {
    final statusColour = _statusColour(finding.status);
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: InkWell(
        onTap: () => context.go('/audit'),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xl,
            vertical: AppSpace.lg,
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: statusColour,
                  shape: BoxShape.circle,
                ),
              ),
              AppSpace.gapHLg,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      finding.item,
                      style: context.textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      finding.section,
                      style: context.textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              AppSpace.gapHMd,
              AppBadge.severity(
                context.tr('common.${finding.severity.toLowerCase()}'),
                severity: finding.severity,
              ),
              const SizedBox(width: AppSpace.xxl),
              SizedBox(
                width: 100,
                child: Text(
                  context.tr(_statusKey(finding.status)),
                  style: context.textTheme.titleSmall!
                      .copyWith(color: statusColour),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Color _statusColour(String status) => switch (status) {
      'Vulnerable' => AppColors.red,
      'Warning' => AppColors.orange,
      'Secure' => AppColors.green,
      _ => AppColors.muted,
    };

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




/// "Fix now": applies only the safe, reversible hardening fixes in one
/// confirmed batch, then re-audits and explains what remains and why.
///
/// Safe means: a reversible setting with a snapshot (rollback exists),
/// whose change cannot cut the owner off from their own machine. That
/// excludes disabling Remote Desktop (it may be how they reach this
/// PC — their decision, in Hardening) and the Defender quick scan (a
/// run, not a setting). Findings with no automatic fix, and checks the
/// engine could not read, are never guessed at: they are listed as
/// remaining, with the reason.
class _FixNowButton extends ConsumerStatefulWidget {
  const _FixNowButton({required this.report});
  final AuditReport report;

  @override
  ConsumerState<_FixNowButton> createState() => _FixNowButtonState();
}

class _FixNowButtonState extends ConsumerState<_FixNowButton> {
  bool _busy = false;

  static const Set<String> _safeActions = <String>{
    'pua_protection',
    'smbv1_off',
    'uac_on',
  };

  Future<void> _run() async {
    final ipc = ref.read(engineIpcProvider);
    final arabic = ref.read(localeProvider) == AppLang.ar;
    List<Map<String, dynamic>> actions;
    try {
      final res = await ipc.request('hardening.list');
      actions = (res as List)
          .map((a) => (a as Map).cast<String, dynamic>())
          .toList();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${context.tr('dashboard.fixFailed')}: $e')),
      );
      return;
    }
    final toApply = actions
        .where((a) =>
            _safeActions.contains(a['id']) && a['applied'] != true)
        .toList();
    final needsDecision = actions
        .where((a) => a['id'] == 'rdp_off' && a['applied'] != true)
        .length;
    final report = widget.report;
    final manual = report.findings
        .where((f) =>
            (f.status == 'Vulnerable' || f.status == 'Warning') &&
            !f.fixAvailable)
        .length;
    final unknown = report.countByStatus('Unknown');
    if (!mounted) return;
    String nameOf(Map<String, dynamic> a) =>
        (arabic ? a['name_ar'] : a['name'])?.toString() ??
        a['id'].toString();
    final lines = <String>[
      if (toApply.isEmpty)
        context.tr('dashboard.fixNoneSafe')
      else ...<String>[
        context.tr('dashboard.fixWillApply'),
        for (final a in toApply) '• ${nameOf(a)}',
        context.tr('dashboard.fixReversible'),
      ],
      if (needsDecision > 0) context.tr('dashboard.fixRdpDecision'),
      if (manual > 0)
        context
            .tr('dashboard.fixManualRemaining')
            .replaceAll('{count}', '$manual'),
      if (unknown > 0)
        context
            .tr('dashboard.fixUnknownRemaining')
            .replaceAll('{count}', '$unknown'),
    ];
    final confirmed = await AppDialog.showConfirm(
      context,
      titleKey: 'dashboard.fixNow',
      message: lines.join('\n'),
      confirmLabel: context.tr('dashboard.fixNow'),
      cancelLabel: context.tr('common.cancel'),
      icon: FluentIcons.wrench_24_regular,
    );
    if (!confirmed || toApply.isEmpty || !mounted) return;
    setState(() => _busy = true);
    var fixed = 0;
    final failures = <String>[];
    for (final a in toApply) {
      try {
        await ipc.request('hardening.apply', {'action': a['id']});
        fixed++;
      } catch (e) {
        failures.add('${nameOf(a)}: $e');
      }
    }
    await ref.read(auditProvider.notifier).runAudit();
    if (!mounted) return;
    setState(() => _busy = false);
    final after = ref.read(auditProvider).report;
    final remaining = after == null
        ? manual + unknown + needsDecision
        : after.countByStatus('Vulnerable') +
            after.countByStatus('Warning') +
            after.countByStatus('Unknown');
    final resultLines = <String>[
      context
          .tr('dashboard.fixDone')
          .replaceAll('{count}', '$fixed'),
      if (failures.isNotEmpty) ...<String>[
        context.tr('dashboard.fixFailedSome'),
        for (final f in failures) '• $f',
      ],
      if (remaining > 0)
        context
            .tr('dashboard.fixRemaining')
            .replaceAll('{count}', '$remaining'),
      if (needsDecision > 0) context.tr('dashboard.fixRdpDecision'),
      if (manual > 0)
        context
            .tr('dashboard.fixManualRemaining')
            .replaceAll('{count}', '$manual'),
      if (unknown > 0)
        context
            .tr('dashboard.fixUnknownRemaining')
            .replaceAll('{count}', '$unknown'),
    ];
    await AppDialog.showConfirm(
      context,
      titleKey: 'dashboard.fixNow',
      message: resultLines.join('\n'),
      confirmLabel: context.tr('dashboard.details'),
      cancelLabel: context.tr('dashboard.review'),
      icon: FluentIcons.shield_checkmark_24_regular,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: _busy ? null : _run,
      icon: _busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(FluentIcons.wrench_24_regular),
      label: Text(context.tr('dashboard.fixNow')),
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.orange,
        foregroundColor: AppColors.background,
        shape: const RoundedRectangleBorder(
            borderRadius: AppRadius.borderLg),
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xxl, vertical: AppSpace.lg),
      ),
    );
  }
}
