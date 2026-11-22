import 'dart:async';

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
        .map((p) => GuardEvent.fromJson(p))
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
            icon: Icons.stop,
            onPressed: () => ref.read(guardProvider.notifier).toggle(),
          )
        else
          AppButton.primary(
            context.tr('guard.start'),
            icon: Icons.play_arrow,
            onPressed: () => ref.read(guardProvider.notifier).toggle(),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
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
            AppCard(
              child: AppText.body(
                context.tr('guard.empty'),
                color: AppColors.muted,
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
                icon: Icons.notifications_off_outlined,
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
    return AppCard(
      tight: true,
      child: Row(
        children: <Widget>[
          Text(
            rule.id,
            style: AppTheme.mono(
              size: AppTypography.caption,
              color: AppColors.cyan,
            ),
          ),
          AppSpace.gapHMd,
          Expanded(child: AppText.body(rule.name)),
          if (rule.action == 'kill')
            Icon(Icons.gavel, size: AppIconSize.xs, color: AppColors.red),
        ],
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
    return AppCard(
      borderColor: color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                ev.type == 'canary_triggered' || ev.type == 'canary_read'
                    ? Icons.egg
                    : Icons.warning_amber_rounded,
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
                icon: Icons.close,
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
    );
  }
}
