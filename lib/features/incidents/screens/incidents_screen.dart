import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart'
    show GuardEvent;
import 'package:mics_app/widgets/widgets.dart';

class Incident {
  final int incidentId;
  final String title;
  final String severity;
  final int openedAt;
  final List<GuardEvent> timeline;
  final bool closed;
  Incident({
    required this.incidentId,
    required this.title,
    required this.severity,
    required this.openedAt,
    required this.timeline,
    required this.closed,
  });

  factory Incident.fromJson(Map<String, dynamic> j) => Incident(
    incidentId: (j['incident_id'] as num?)?.toInt() ?? 0,
    title: j['title'] as String? ?? '',
    severity: j['severity'] as String? ?? 'high',
    openedAt: (j['opened_at'] as num?)?.toInt() ?? 0,
    closed: j['closed'] as bool? ?? false,
    timeline: (j['timeline'] as List? ?? [])
        .map((e) => GuardEvent.fromJson(e as Map<String, dynamic>))
        .toList(),
  );

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(
    openedAt * 1000,
    isUtc: true,
  ).toLocal();
}

final incidentsProvider = NotifierProvider<IncidentsNotifier, List<Incident>>(
  IncidentsNotifier.new,
);

class IncidentsNotifier extends Notifier<List<Incident>> {
  @override
  List<Incident> build() => const [];

  Future<void> refresh() async {
    try {
      final res = await ref.read(engineIpcProvider).request('incident.list', {
        'limit': 50,
      });
      state = (res as List)
          .map((i) => Incident.fromJson(i as Map<String, dynamic>))
          .toList();
    } catch (_) {}
  }

  Future<void> close(int id) async {
    await ref.read(engineIpcProvider).request('incident.close', {
      'incident_id': id,
    });
    await refresh();
  }
}

class IncidentsScreen extends ConsumerStatefulWidget {
  const IncidentsScreen({super.key});

  @override
  ConsumerState<IncidentsScreen> createState() => _IncidentsScreenState();
}

class _IncidentsScreenState extends ConsumerState<IncidentsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(incidentsProvider.notifier).refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final incidents = ref.watch(incidentsProvider);
    return AppPage(
      titleKey: 'nav.incidents',
      subtitleKey: 'incidents.intro',
      actions: <Widget>[
        AppButton.secondary(
          context.tr('common.refresh'),
          icon: FluentIcons.arrow_sync_24_regular,
          onPressed: () => ref.read(incidentsProvider.notifier).refresh(),
        ),
      ],
      child: Column(
        children: <Widget>[
          // The owner's summary cards (incidents-dark / incidents-light):
          // total, the worst open severity, the latest incident's date.
          _IncidentsSummary(incidents: incidents),
          AppSpace.gapXl,
          if (incidents.isEmpty)
            AppInlineNotice(
              messageKey: 'incidents.empty',
              tone: AppNoticeTone.success,
              icon: FluentIcons.shield_checkmark_24_filled,
            )
          else
            for (var i = 0; i < incidents.length; i++) ...<Widget>[
              if (i > 0) AppSpace.gapSm,
              _IncidentCard(inc: incidents[i]),
            ],
        ],
      ),
    );
  }
}

class _IncidentCard extends ConsumerStatefulWidget {
  const _IncidentCard({required this.inc});
  final Incident inc;

  @override
  ConsumerState<_IncidentCard> createState() => _IncidentCardState();
}

class _IncidentCardState extends ConsumerState<_IncidentCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final inc = widget.inc;
    final critical = inc.severity == 'critical';
    final color = inc.closed
        ? AppColors.muted
        : critical
            ? AppColors.red
            : AppColors.orange;
    final summary = context
        .tr('incidents.summary')
        .replaceAll('{count}', '${inc.timeline.length}')
        .replaceAll('{severity}', inc.severity);
    final closedSuffix =
        inc.closed ? ' · ${context.tr('incidents.closed')}' : '';
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: InkWell(
        onTap: () => setState(() => _open = !_open),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.xl,
            vertical: AppSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  AppSpace.gapHLg,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          inc.title,
                          style: context.textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '$summary · #${inc.incidentId} · ${inc.time}$closedSuffix',
                          style: AppTheme.mono(
                            size: AppTypography.micro,
                            color: AppColors.muted,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  AppSpace.gapHMd,
                  Icon(
                    _open ? FluentIcons.chevron_down_24_regular : FluentIcons.chevron_right_24_regular,
                    size: AppIconSize.sm,
                    color: AppColors.muted,
                  ),
                  if (!inc.closed) ...<Widget>[
                    AppSpace.gapHMd,
                    AppButton.ghost(
                      context.tr('incidents.markHandled'),
                      onPressed: () => ref
                          .read(incidentsProvider.notifier)
                          .close(inc.incidentId),
                    ),
                  ],
                ],
              ),
              if (_open && inc.timeline.isNotEmpty) ...<Widget>[
                AppSpace.gapMd,
                for (final (i, ev) in inc.timeline.indexed)
                  Padding(
                    padding:
                        EdgeInsetsDirectional.only(start: i * AppSpace.lg),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          FluentIcons.chevron_right_24_regular,
                          size: AppIconSize.xs,
                          color: AppColors.muted,
                        ),
                        AppSpace.gapXs,
                        Expanded(
                          child: Text(
                            '${ev.ruleId} · ${ev.process.isEmpty ? ev.ruleName : ev.process} · ${ev.detail}',
                            style: AppTheme.mono(
                              size: AppTypography.micro,
                              color: AppColors.muted,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _IncidentsSummary extends StatelessWidget {
  const _IncidentsSummary({required this.incidents});
  final List<Incident> incidents;

  @override
  Widget build(BuildContext context) {
    final open = incidents.where((i) => !i.closed);
    final worst = open.any((i) => i.severity == 'critical')
        ? 'critical'
        : open.any((i) => i.severity == 'high')
            ? 'high'
            : open.isEmpty
                ? null
                : open.first.severity;
    final latest = incidents.isEmpty
        ? null
        : incidents
            .map((i) => i.time)
            .reduce((a, b) => a.isAfter(b) ? a : b);
    return Row(
      children: <Widget>[
        _IncidentStatCard(
          value: '${incidents.length}',
          labelKey: 'incidents.statTotal',
        ),
        AppSpace.gapHMd,
        _IncidentStatCard(
          value: worst == null
              ? '—'
              : context.tr('common.${worst.toLowerCase()}'),
          labelKey: 'incidents.statSeverity',
          colour: worst == 'critical'
              ? AppColors.red
              : worst == null
                  ? null
                  : AppColors.orange,
        ),
        AppSpace.gapHMd,
        _IncidentStatCard(
          value: latest == null
              ? '—'
              : '${latest.day}/${latest.month}/${latest.year}',
          labelKey: 'incidents.statLatest',
        ),
      ],
    );
  }
}

class _IncidentStatCard extends StatelessWidget {
  const _IncidentStatCard({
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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
