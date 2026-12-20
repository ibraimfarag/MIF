import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/notify/notification_center.dart';
import 'package:mics_app/providers/providers.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

class HardeningAction {
  final String id;
  final String name;
  final String nameAr;
  final String explanation;
  final bool applied;

  /// A setting with a snapshot to roll back. The Defender quick scan is
  /// a run, not a setting: no rollback, and it is not counted among the
  /// settings applied / still to fix.
  final bool reversible;
  final int? lastAppliedAt;
  final String? lastResult;
  HardeningAction({
    required this.id,
    required this.name,
    required this.nameAr,
    required this.explanation,
    required this.applied,
    this.reversible = true,
    this.lastAppliedAt,
    this.lastResult,
  });
  factory HardeningAction.fromJson(Map<String, dynamic> j) => HardeningAction(
    id: j['id'] as String? ?? '',
    name: j['name'] as String? ?? '',
    nameAr: j['name_ar'] as String? ?? '',
    explanation: j['explanation'] as String? ?? '',
    applied: j['applied'] as bool? ?? false,
    reversible: j['reversible'] as bool? ?? true,
    lastAppliedAt: (j['last_applied_at'] as num?)?.toInt(),
    lastResult: j['last_result'] as String?,
  );
}

final hardeningProvider =
    NotifierProvider<HardeningNotifier, List<HardeningAction>>(
      HardeningNotifier.new,
    );

class HardeningNotifier extends Notifier<List<HardeningAction>> {
  @override
  List<HardeningAction> build() => const [];

  Future<void> refresh() async {
    try {
      final res = await ref.read(engineIpcProvider).request('hardening.list');
      state = (res as List)
          .map((a) => HardeningAction.fromJson(a as Map<String, dynamic>))
          .toList();
    } catch (_) {}
  }

  Future<String?> apply(String id) async {
    try {
      await ref.read(engineIpcProvider).request('hardening.apply', {
        'action': id,
      });
      await refresh();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> rollback(String id) async {
    try {
      await ref.read(engineIpcProvider).request('hardening.rollback', {
        'action': id,
      });
      await refresh();
      return null;
    } catch (e) {
      return e.toString();
    }
  }
}

class HardeningScreen extends ConsumerStatefulWidget {
  const HardeningScreen({super.key});

  @override
  ConsumerState<HardeningScreen> createState() => _HardeningScreenState();
}

class _HardeningScreenState extends ConsumerState<HardeningScreen> {
  String? _busy;
  String? _message;
  bool _messageFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(hardeningProvider.notifier).refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final actions = ref.watch(hardeningProvider);
    // Not a direction check: the engine ships two names per action (`name` and
    // `nameAr`), so a screen that shows the human-readable one has to pick a
    // language rather than ask "is this RTL". `AppLang` compares by code, so
    // this keeps working when the language list grows.
    final preferArabicNames = ref.watch(localeProvider) == AppLang.ar;
    return AppPage(
      titleKey: 'nav.hardening',
      subtitleKey: 'hardening.intro',
      child: Column(
        children: <Widget>[
          if (_message != null) ...<Widget>[
            AppInlineNotice(
              message: _message!,
              tone: _messageFailed
                  ? AppNoticeTone.error
                  : AppNoticeTone.success,
            ),
            AppSpace.gapXl,
          ],
          // The owner's summary cards (hardening-dark / hardening-light).
          Row(
            children: <Widget>[
              _HardeningStatCard(
                value: '${actions.where((a) => a.reversible && a.applied).length}',
                labelKey: 'hardening.statApplied',
                colour: AppColors.green,
              ),
              AppSpace.gapHMd,
              _HardeningStatCard(
                value: '${actions.where((a) => a.reversible && !a.applied).length}',
                labelKey: 'hardening.statToFix',
                colour: actions.any((a) => a.reversible && !a.applied)
                    ? AppColors.orange
                    : null,
              ),
              AppSpace.gapHMd,
              _HardeningStatCard(
                value: '${actions.where((a) => a.reversible).length}',
                labelKey: 'hardening.statTotal',
              ),
            ],
          ),
          AppSpace.gapXl,
          for (var i = 0; i < actions.length; i++) ...<Widget>[
            if (i > 0) AppSpace.gapMd,
            _actionCard(actions[i], preferArabicNames),
          ],
        ],
      ),
    );
  }

  /// One hardening verb: its verdict, its explanation and the single control
  /// that either applies it or takes it back.
  Widget _actionCard(HardeningAction a, bool preferArabicNames) {
    final name = preferArabicNames ? a.nameAr : a.name;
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
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: a.reversible
                  ? (a.applied ? AppColors.green : AppColors.orange)
                  : (a.lastAppliedAt != null
                        ? AppColors.green
                        : AppColors.muted),
              shape: BoxShape.circle,
            ),
          ),
          AppSpace.gapHLg,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppText.subtitle(name, color: AppColors.text),
                AppSpace.gapXs,
                AppText.caption(a.explanation, color: AppColors.muted),
                if (!a.reversible) ...<Widget>[
                  AppSpace.gapXs,
                  AppText.caption(
                    a.lastAppliedAt == null
                        ? context.tr('hardening.neverRun')
                        : context
                              .tr('hardening.lastRun')
                              .replaceAll(
                                '{time}',
                                DateTime.fromMillisecondsSinceEpoch(
                                  a.lastAppliedAt! * 1000,
                                  isUtc: true,
                                ).toLocal().toString().substring(0, 16),
                              )
                              .replaceAll('{result}', a.lastResult ?? ''),
                    color: AppColors.muted,
                  ),
                ],
              ],
            ),
          ),
          if (!a.applied || !a.reversible) ...<Widget>[
            AppSpace.gapHLg,
            AppButton.primary(
              a.reversible
                  ? context.tr('common.fix')
                  : context.tr(
                      a.lastAppliedAt == null
                          ? 'hardening.run'
                          : 'hardening.runAgain',
                    ),
              busy: _busy == a.id,
              onPressed: () async {
                final appliedLabel = context.tr('hardening.applied');
                final deltaLabel = context.tr('hardening.scoreDelta');
                final undoHint = context.tr('hardening.undoHint');
                setState(() => _busy = a.id);
                final before = ref.read(auditProvider).report?.score;
                final err = await ref
                    .read(hardeningProvider.notifier)
                    .apply(a.id);
                // Re-read the section this action changes — merged into the
                // full report — so the score delta flashes immediately without
                // re-running every collector.
                await ref.read(auditProvider.notifier).refreshAfterFix(a.id);
                final after = ref.read(auditProvider).report?.score;
                final delta = (after != null && before != null)
                    ? after - before
                    : null;
                final suffix = (delta != null && delta != 0)
                    ? deltaLabel.replaceAll(
                        '{delta}',
                        '${delta > 0 ? "+" : ""}$delta',
                      )
                    : '';
                setState(() {
                  _busy = null;
                  _messageFailed = err != null;
                  _message =
                      err ?? appliedLabel.replaceAll('{name}', name) + suffix;
                });
                // Applying a change is reversible by design (the engine
                // snapshots first), so it raises an undo notice whose inverse
                // is `hardening.rollback` for the same change id.
                if (err == null && mounted && a.reversible) {
                  ref
                      .read(notificationCentreProvider.notifier)
                      .recordNotice(NoticeEntry(
                        at: DateTime.now(),
                        icon: FluentIcons.shield_checkmark_24_filled,
                        title: context.tr('hardening.appliedNotice'),
                        body: undoHint,
                        detail: name,
                        undo: UndoAction(
                          run: () async {
                            final rollbackErr = await ref
                                .read(hardeningProvider.notifier)
                                .rollback(a.id);
                            if (rollbackErr != null) return rollbackErr;
                            // The rollback moved the same section: re-read it
                            // so the audit agrees with the hardening card.
                            await ref
                                .read(auditProvider.notifier)
                                .refreshAfterFix(a.id);
                            return null;
                          },
                        ),
                      ));
                }
              },
            ),
          ],
          if (a.applied && a.reversible) ...<Widget>[
            AppSpace.gapHLg,
            Text(
              context.tr('hardening.appliedWord'),
              style: context.textTheme.titleSmall!
                  .copyWith(color: AppColors.green),
            ),
            AppSpace.gapHMd,
            AppButton.secondary(
              context.tr('hardening.rollback'),
              busy: _busy == a.id,
              onPressed: () async {
                final rolledBackLabel = context.tr('hardening.rolledBack');
                setState(() => _busy = a.id);
                final err = await ref
                    .read(hardeningProvider.notifier)
                    .rollback(a.id);
                // The rollback moves the same section back: re-read it so the
                // audit agrees with the hardening card.
                await ref.read(auditProvider.notifier).refreshAfterFix(a.id);
                setState(() {
                  _busy = null;
                  _messageFailed = err != null;
                  _message = err ?? rolledBackLabel.replaceAll('{name}', name);
                });
              },
            ),
          ],
        ],
        ),
      ),
    );
  }
}

class _HardeningStatCard extends StatelessWidget {
  const _HardeningStatCard({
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
