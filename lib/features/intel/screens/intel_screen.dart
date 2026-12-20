// Intelligence & sync (D-012): what the engine actually has, per source.
//
// The screen is deliberately a report, not a control panel: freshness, what a
// source produced, when it is due next, and the last error when it is failing.
// A single aggregate "last synced" number is exactly the thing that used to hide
// a feed that had been dead for weeks.

import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/sync/sync_status.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

class IntelScreen extends ConsumerStatefulWidget {
  const IntelScreen({super.key});

  @override
  ConsumerState<IntelScreen> createState() => _IntelScreenState();
}

class _IntelScreenState extends ConsumerState<IntelScreen> {
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The provider polls once a minute; opening the screen should not show a
      // snapshot that is up to 60 s stale.
      ref.read(syncStatusProvider.notifier).refresh();
    });
  }

  Future<void> _syncNow() async {
    setState(() => _syncing = true);
    final messenger = ScaffoldMessenger.of(context);
    final done = context.tr('intel.done');
    final failed = context.tr('intel.syncFailed');
    try {
      await ref.read(syncStatusProvider.notifier).syncNow();
      _snack(messenger, done);
    } catch (e) {
      _snack(messenger, failed.replaceAll('{error}', '$e'), error: true);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _snack(
    ScaffoldMessengerState messenger,
    String text, {
    bool error = false,
  }) {
    // Only the failure case recolours the bar; a success message keeps the
    // theme's own colours. Overriding the background alone is what made this
    // message invisible in light mode (white text on the white surface it used
    // to set) — see `docs/CONTRAST.md`.
    messenger.showSnackBar(
      SnackBar(
        content: Text(text, style: error ? TextStyle(color: AppColors.red) : null),
        backgroundColor: error ? AppColors.errorWash : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(syncStatusProvider);
    final st = async.value ?? SyncStatus.empty;
    final totals = context.tr('intel.age').replaceAll('{age}', st.ageLabel);

    return AppPage(
      titleKey: 'intel.title',
      subtitle: st.neverSynced ? context.tr('sync.never') : totals,
      actions: <Widget>[
        _OnlineChip(online: st.online),
        AppButton.primary(
          context.tr('intel.syncNow'),
          icon: FluentIcons.arrow_sync_24_regular,
          busy: _syncing,
          onPressed: _syncing ? null : _syncNow,
        ),
      ],
      child: Column(
        children: <Widget>[
          if (!st.online) ...<Widget>[
            AppInlineNotice(
              messageKey: 'intel.offline',
              tone: AppNoticeTone.warning,
              icon: FluentIcons.cloud_off_24_regular,
            ),
            AppSpace.gapXl,
          ],
          // Current vs previous, said out loud: while a sync runs, the
          // numbers below are still the previous sync's; when idle they are
          // the current data, dated by the last completed sync.
          Row(
            children: <Widget>[
              Icon(
                _syncing ? FluentIcons.arrow_sync_24_regular : FluentIcons.history_24_regular,
                size: AppIconSize.sm,
                color: _syncing ? AppColors.cyan : AppColors.muted,
              ),
              AppSpace.gapHMd,
              Expanded(
                child: Text(
                  _syncing
                      ? context.tr('intel.currentSyncRunning')
                      : st.neverSynced
                          ? context.tr('intel.noPreviousSync')
                          : context
                              .tr('intel.previousData')
                              .replaceAll('{age}', st.ageLabel),
                  style: context.textTheme.titleMedium!.copyWith(
                    color: _syncing ? AppColors.textStrong : AppColors.muted,
                  ),
                ),
              ),
              if (_syncing)
                const SizedBox(
                  width: AppIconSize.xs,
                  height: AppIconSize.xs,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (!st.neverSynced)
                AppBadge(
                  label: context.tr('intel.oldResults'),
                  tone: AppBadgeTone.warning,
                ),
            ],
          ),
          AppSpace.gapMd,
          _TotalsCard(st: st),
          AppSpace.gapSm,
          for (var i = 0; i < st.sources.length; i++) ...<Widget>[
            if (i > 0) AppSpace.gapSm,
            _SourceCard(source: st.sources[i]),
          ],
          AppSpace.gapMd,
          AppText.caption(context.tr('intel.hint'), color: AppColors.muted),
        ],
      ),
    );
  }
}

/// The online/offline pill beside the page title: the same wash a status
/// badge uses, so the operator reads connectivity the way they read a state.
class _OnlineChip extends StatelessWidget {
  const _OnlineChip({required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) {
    return AppBadge(
      label: online ? context.tr('sync.online') : context.tr('sync.offline'),
      tone: online ? AppBadgeTone.success : AppBadgeTone.warning,
    );
  }
}

/// What the counters add up to across sources — the answer to "what do I
/// actually have on this machine?" — as the owner's stat cards
/// (intel-dark / intel-light), grouped thousands and all.
class _TotalsCard extends StatelessWidget {
  const _TotalsCard({required this.st});
  final SyncStatus st;

  static String _grouped(int n) {
    final digits = '$n';
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
      buf.write(digits[i]);
    }
    return buf.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Row(
          children: <Widget>[
            _Stat(value: _grouped(st.iocDomains), labelKey: 'intel.statDomains'),
            AppSpace.gapHMd,
            _Stat(value: _grouped(st.kevTotal), labelKey: 'intel.statKev'),
            AppSpace.gapHMd,
            _Stat(value: _grouped(st.cveCacheTotal), labelKey: 'intel.statNvd'),
          ],
        ),
        AppSpace.gapMd,
        Row(
          children: <Widget>[
            _Stat(value: _grouped(st.iocHashes), labelKey: 'intel.statHashes'),
            AppSpace.gapHMd,
            _Stat(
              value: _grouped(st.geoipCountries),
              labelKey: 'intel.statGeoip',
            ),
            AppSpace.gapHMd,
            const Expanded(child: SizedBox.shrink()),
          ],
        ),
        AppSpace.gapMd,
        Text(
          context
              .tr('sync.every')
              .replaceAll('{hours}', '${st.intervalHours}'),
          style: AppTheme.mono(
            size: AppTypography.micro,
            color: AppColors.muted,
          ),
        ),
      ],
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.labelKey});
  final String value;
  final String labelKey;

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

class _SourceCard extends StatelessWidget {
  const _SourceCard({required this.source});
  final SyncSource source;

  @override
  Widget build(BuildContext context) {
    final color = _stateColor(source.state);
    final items = _itemsLine(context, source);
    final next = source.onDemand
        ? context.tr('intel.onDemand')
        : source.nextDueSeconds == null
        ? context.tr('intel.onDemand')
        : context
              .tr('intel.nextDue')
              .replaceAll('{age}', SyncSource.shortAge(source.nextDueSeconds));
    final last = source.ageSeconds == null
        ? context.tr('intel.state.never')
        : context
              .tr('sync.intel')
              .replaceAll('{age}', SyncSource.shortAge(source.ageSeconds));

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
                child: Text(
                  _sourceLabel(context, source.source),
                  style: context.textTheme.titleMedium,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              AppSpace.gapMd,
              Text(
                _stateLabel(context, source.state),
                style:
                    context.textTheme.titleSmall!.copyWith(color: color),
              ),
            ],
          ),
          AppSpace.gapMd,
          Text(
            items,
            style: AppTheme.mono(
              size: AppTypography.caption,
              color: AppColors.text,
            ),
          ),
          if (source.detail != null && source.detail!.isNotEmpty) ...<Widget>[
            AppSpace.gapXs,
            AppText.caption(source.detail!, color: AppColors.muted),
          ],
          AppSpace.gapSm,
          Text(
            '$last · $next',
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
          ),
          if (source.hasError) ...<Widget>[
            AppSpace.gapSm,
            AppInlineNotice(
              message: context
                  .tr('intel.error')
                  .replaceAll('{error}', source.lastError!),
              tone: AppNoticeTone.error,
            ),
          ],
        ],
        ),
      ),
    );
  }

  static Color _stateColor(String state) => switch (state) {
    'ok' => AppColors.green,
    'failed' => AppColors.red,
    'not_configured' => AppColors.orange,
    _ => AppColors.muted,
  };

  static String _sourceLabel(BuildContext context, String id) => switch (id) {
    'ioc_hashes' => context.tr('intel.source.ioc_hashes'),
    'ioc_domains' => context.tr('intel.source.ioc_domains'),
    'kev' => context.tr('intel.source.kev'),
    'geoip_blocklists' => context.tr('intel.source.geoip_blocklists'),
    'nvd' => context.tr('intel.source.nvd'),
    _ => id,
  };

  static String _stateLabel(BuildContext context, String state) =>
      switch (state) {
        'ok' => context.tr('intel.state.ok'),
        'failed' => context.tr('intel.state.failed'),
        'not_configured' => context.tr('intel.state.notConfigured'),
        _ => context.tr('intel.state.never'),
      };

  /// The unit matters: 76k domains, 1.7k CVEs and 3 country lists are all
  /// "items", but reading them as the same kind of number would be a lie.
  static String _itemsLine(BuildContext context, SyncSource source) {
    final count = '${source.items}';
    return switch (source.source) {
      'ioc_domains' =>
        context.tr('intel.countDomains').replaceAll('{count}', count),
      'ioc_hashes' =>
        context.tr('intel.countHashes').replaceAll('{count}', count),
      'kev' => context.tr('intel.countCves').replaceAll('{count}', count),
      'nvd' => context.tr('intel.countCves').replaceAll('{count}', count),
      'geoip_blocklists' =>
        context.tr('intel.countRanges').replaceAll('{count}', count),
      _ => count,
    };
  }
}
