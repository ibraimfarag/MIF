import 'package:flutter/material.dart';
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
          icon: Icons.refresh,
          onPressed: () => ref.read(incidentsProvider.notifier).refresh(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (incidents.isEmpty)
            AppInlineNotice(
              messageKey: 'incidents.empty',
              tone: AppNoticeTone.success,
              icon: Icons.verified_user,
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

class _IncidentCard extends ConsumerWidget {
  const _IncidentCard({required this.inc});
  final Incident inc;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final critical = inc.severity == 'critical';
    final color = inc.closed
        ? AppColors.muted
        : critical
        ? AppColors.red
        : AppColors.orange;
    return AppCard(
      borderColor: color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                inc.closed
                    ? Icons.check_circle_outline
                    : Icons.warning_amber_rounded,
                size: AppIconSize.xs,
                color: color,
              ),
              AppSpace.gapSm,
              Expanded(
                child: AppText.subtitle(
                  inc.title,
                  color: color,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              AppSpace.gapMd,
              AppNumber(
                '#${inc.incidentId}',
                slot: AppTextSlot.micro,
                color: AppColors.muted,
              ),
            ],
          ),
          AppSpace.gapXs,
          Text(
            '${inc.time} · '
            '${context.tr('incidents.summary').replaceAll('{count}', '${inc.timeline.length}').replaceAll('{severity}', inc.severity)}'
            '${inc.closed ? ' · ${context.tr('incidents.closed')}' : ''}',
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
          ),
          if (inc.timeline.isNotEmpty) AppSpace.gapMd,
          for (final (i, ev) in inc.timeline.indexed)
            Padding(
              padding: EdgeInsetsDirectional.only(start: i * AppSpace.lg),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.chevron_right,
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
          if (!inc.closed) ...<Widget>[
            AppSpace.gapSm,
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: AppButton.ghost(
                context.tr('incidents.markHandled'),
                onPressed: () =>
                    ref.read(incidentsProvider.notifier).close(inc.incidentId),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
