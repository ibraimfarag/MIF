import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

class GuardEvent {
  final String type;
  final String severity;
  final String ruleId;
  final String ruleName;
  final int pid;
  final String process;
  final String detail;
  final int at;
  GuardEvent({
    required this.type,
    required this.severity,
    required this.ruleId,
    required this.ruleName,
    required this.pid,
    required this.process,
    required this.detail,
    required this.at,
  });

  /// The event types the Guard screen shows. The engine's `event`
  /// stream also carries job_finished / activate pushes; mapping those
  /// through here produced empty rows stamped 02:00 (epoch in Cairo).
  static const Set<String> guardTypes = <String>{
    'process_suspicious',
    'canary_triggered',
    'canary_read',
    'wfp_tamper',
  };

  /// One pushed payload, or null when it is not a guard event.
  /// Service mode wraps the event as `{type, data}`; stdio mode and the
  /// incidents timeline carry the event itself. Accept both shapes.
  static GuardEvent? tryFromPayload(Map<String, dynamic> payload) {
    final data =
        (payload['data'] as Map?)?.cast<String, dynamic>() ?? payload;
    final type = data['type'] as String? ?? payload['type'] as String? ?? '';
    if (!guardTypes.contains(type)) return null;
    return GuardEvent.fromJson(data);
  }

  factory GuardEvent.fromJson(Map<String, dynamic> j) => GuardEvent(
    type: j['type'] as String? ?? '',
    severity: j['severity'] as String? ?? 'high',
    ruleId: j['rule_id'] as String? ?? '',
    ruleName: j['rule_name'] as String? ?? '',
    pid: (j['pid'] as num?)?.toInt() ?? 0,
    process: j['process'] as String? ?? '',
    detail: j['detail'] as String? ?? '',
    at: (j['at'] as num?)?.toInt() ?? 0,
  );

  DateTime get time =>
      DateTime.fromMillisecondsSinceEpoch(at * 1000, isUtc: true).toLocal();
}

class GuardRule {
  final String id;
  final String name;
  final String severity;
  final String action;
  GuardRule({
    required this.id,
    required this.name,
    required this.severity,
    required this.action,
  });
  factory GuardRule.fromJson(Map<String, dynamic> j) => GuardRule(
    id: j['id'] as String? ?? '',
    name: j['name'] as String? ?? '',
    severity: j['severity'] as String? ?? 'high',
    action: j['action'] as String? ?? 'alert',
  );
}

class GuardUiState {
  final bool running;
  final List<GuardRule> rules;
  final List<GuardEvent> events;
  final Map<String, bool> muteSuggested; // category -> suggested
  GuardUiState({
    this.running = false,
    this.rules = const [],
    this.events = const [],
    this.muteSuggested = const {},
  });
}

final guardProvider = NotifierProvider<GuardNotifier, GuardUiState>(
  GuardNotifier.new,
);

class GuardNotifier extends Notifier<GuardUiState> {
  StreamSubscription? _eventsSub;

  @override
  GuardUiState build() {
    // Subscribe to pushed engine events once.
    _eventsSub ??= ref
        .read(engineIpcProvider)
        .eventStream
        .map(GuardEvent.tryFromPayload)
        .where((ev) => ev != null)
        .cast<GuardEvent>()
        .listen((ev) {
          state = GuardUiState(
            running: state.running,
            rules: state.rules,
            events: [ev, ...state.events].take(100).toList(),
            muteSuggested: state.muteSuggested,
          );
        });
    ref.onDispose(() => _eventsSub?.cancel());
    return GuardUiState();
  }

  Future<void> refresh() async {
    try {
      final ipc = ref.read(engineIpcProvider);
      final st = await ipc.request('guard.status');
      final map = st as Map;
      state = GuardUiState(
        running: map['running'] as bool? ?? false,
        rules: (map['rules'] as List? ?? [])
            .map((r) => GuardRule.fromJson(r as Map<String, dynamic>))
            .toList(),
        events: state.events,
      );
    } catch (_) {}
  }

  /// Records a dismissal; surfaces the mute offer at 5 dismissals.
  Future<void> dismiss(GuardEvent ev) async {
    final category = '${ev.type}:${ev.ruleId}';
    state = GuardUiState(
      running: state.running,
      rules: state.rules,
      events: state.events,
      muteSuggested: state.muteSuggested,
    );
    try {
      final ipc = ref.read(engineIpcProvider);
      final res = await ipc.request('guard.event.dismiss', {
        'category': category,
      });
      final suggested = (res as Map)['mute_suggested'] as bool? ?? false;
      if (suggested) {
        state = GuardUiState(
          running: state.running,
          rules: state.rules,
          events: state.events,
          muteSuggested: {...state.muteSuggested, category: true},
        );
      }
    } catch (_) {}
  }

  Future<void> mute(String category) async {
    try {
      await ref.read(engineIpcProvider).request('noise.mute', {
        'category': category,
      });
      state = GuardUiState(
        running: state.running,
        rules: state.rules,
        events: state.events,
        muteSuggested: {...state.muteSuggested, category: false},
      );
    } catch (_) {}
  }

  Future<void> toggle() async {
    final ipc = ref.read(engineIpcProvider);
    await ipc.request(state.running ? 'guard.stop' : 'guard.start');
    await refresh();
  }
}

class GuardScreen extends ConsumerStatefulWidget {
  const GuardScreen({super.key});

  @override
  ConsumerState<GuardScreen> createState() => _GuardScreenState();
}

class _GuardScreenState extends ConsumerState<GuardScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(guardProvider.notifier).refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(guardProvider);
    return AppPage(
      titleKey: 'nav.guard',
      subtitle: st.running
          ? context.tr('guard.live')
          : context.tr('guard.stopped'),
      actions: <Widget>[
        if (st.running)
          AppButton.danger(
            context.tr('guard.stop'),
            icon: FluentIcons.stop_24_regular,
            onPressed: () => ref.read(guardProvider.notifier).toggle(),
          )
        else
          AppButton.primary(
            context.tr('guard.start'),
            icon: FluentIcons.play_24_regular,
            onPressed: () => ref.read(guardProvider.notifier).toggle(),
          ),
      ],
      child: Column(
        children: <Widget>[
          // The owner's summary cards (guard-dark / guard-light): guard
          // state, rule count, live event count — the stop/start action
          // stays in the header where it always was.
          Row(
            children: <Widget>[
              _GuardStatCard(
                value: context.tr(st.running ? 'guard.on' : 'guard.off'),
                labelKey: 'guard.statGuard',
                colour: st.running ? AppColors.green : AppColors.orange,
              ),
              AppSpace.gapHMd,
              _GuardStatCard(
                value: '${st.rules.length}',
                labelKey: 'guard.statRules',
              ),
              AppSpace.gapHMd,
              _GuardStatCard(
                value: '${st.events.length}',
                labelKey: 'guard.statEvents',
                colour: st.events.isEmpty ? null : AppColors.orange,
              ),
            ],
          ),
          AppSpace.gapXl,
          AppText.title(
            context
                .tr('guard.rules')
                .replaceAll('{count}', '${st.rules.length}'),
          ),
          AppSpace.gapMd,
          for (var i = 0; i < st.rules.length; i++) ...<Widget>[
            if (i > 0) AppSpace.gapSm,
            _RuleRow(rule: st.rules[i]),
          ],
          AppSpace.gapXl,
          AppText.title(
            context
                .tr('guard.events')
                .replaceAll('{count}', '${st.events.length}'),
          ),
          AppSpace.gapMd,
          if (st.events.isEmpty)
            Material(
              color: AppTheme.isDark
                  ? AppColors.surface
                  : AppColors.surfaceSunken,
              clipBehavior: Clip.antiAlias,
              shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.borderXxl,
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.xxxl),
                child: Text(
                  context.tr('guard.empty'),
                  style: context.textTheme.bodyMedium!
                      .copyWith(color: AppColors.muted),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            for (var i = 0; i < st.events.length; i++) ...<Widget>[
              if (i > 0) AppSpace.gapSm,
              _EventTile(
                ev: st.events[i],
                onDismiss: () =>
                    ref.read(guardProvider.notifier).dismiss(st.events[i]),
              ),
            ],
          for (final entry in st.muteSuggested.entries)
            if (entry.value) ...<Widget>[
              AppSpace.gapMd,
              AppInlineNotice(
                messageKey: 'guard.muteOffer',
                tone: AppNoticeTone.warning,
                icon: FluentIcons.alert_off_24_regular,
                action: AppButton.ghost(
                  context.tr('guard.mute'),
                  onPressed: () =>
                      ref.read(guardProvider.notifier).mute(entry.key),
                ),
              ),
            ],
        ],
      ),
    );
  }
}

/// One hot-reloaded rule: its id in mono, its name, and a gavel when the rule
/// kills rather than alerts.
class _RuleRow extends StatelessWidget {
  const _RuleRow({required this.rule});
  final GuardRule rule;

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
          vertical: AppSpace.lg,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    rule.name,
                    style: context.textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    rule.id,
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
            if (rule.action == 'kill') ...<Widget>[
              AppSpace.gapHMd,
              Text(
                context.tr('guard.killAction'),
                style: context.textTheme.titleSmall!
                    .copyWith(color: AppColors.red),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One live event: its verdict in the severity hue, the time, the dismiss
/// control and the engine's detail line.
class _EventTile extends StatelessWidget {
  const _EventTile({required this.ev, required this.onDismiss});
  final GuardEvent ev;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final critical = ev.severity == 'critical';
    final color = critical ? AppColors.red : AppColors.orange;
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xl,
          vertical: AppSpace.lg,
        ),
        child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                ev.type == 'canary_triggered' || ev.type == 'canary_read'
                    ? FluentIcons.animal_cat_24_regular
                    : FluentIcons.warning_24_regular,
                size: AppIconSize.xs,
                color: color,
              ),
              AppSpace.gapSm,
              Expanded(child: AppText.label(ev.ruleName, color: color)),
              Text(
                '${ev.time.hour.toString().padLeft(2, '0')}:${ev.time.minute.toString().padLeft(2, '0')}:${ev.time.second.toString().padLeft(2, '0')}',
                style: AppTheme.mono(
                  size: AppTypography.micro,
                  color: AppColors.muted,
                ),
              ),
              AppIconAction(
                icon: FluentIcons.dismiss_24_regular,
                tooltip: context.tr('guard.dismiss'),
                onPressed: onDismiss,
              ),
            ],
          ),
          AppSpace.gapXs,
          Text(
            ev.detail,
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        ),
      ),
    );
  }
}

/// One summary card on the tile ground: the reading, then its label.
class _GuardStatCard extends StatelessWidget {
  const _GuardStatCard({required this.value, required this.labelKey, this.colour});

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
