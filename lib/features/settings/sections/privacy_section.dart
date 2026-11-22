import 'package:mics_app/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/sync/sync_status.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';
import '../widgets/settings_layout.dart';
import '../widgets/settings_text_field.dart';

/// Privacy: the feeds the engine reads from the internet, and how often.
///
/// Both secrets go out of this screen and nowhere else — they are the only
/// values here that leave the machine, and the engine's `current()` document is
/// the only reason the app can show them back (secrets are stored apart from
/// `settings.json`).
class PrivacySection extends ConsumerWidget {
  const PrivacySection({
    super.key,
    required this.s,
    required this.highlight,
    required this.ipc,
  });

  final AppSettings s;
  final String? highlight;
  final EngineIpc ipc;

  /// The sync intervals the picker offers, in hours.
  static const List<int> _syncHours = <int>[1, 3, 6, 12, 24, 48, 168];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(settingsProvider.notifier);
    return SettingsCard(
      icon: SettingsSection.privacy.icon,
      titleKey: SettingsSection.privacy.titleKey,
      children: <Widget>[
        settingsField(
          id: 'syncHours',
          highlight: highlight,
          child: AppSelect<int>(
            labelKey: 'settings.syncHours',
            value: _syncHours.contains(s.syncIntervalHours)
                ? s.syncIntervalHours
                : 6,
            items: <AppSelectItem<int>>[
              for (final hours in _syncHours) AppSelectItem<int>(hours, '$hours h'),
            ],
            onChanged: (value) {
              if (value != null) notifier.setSyncHours(value);
            },
          ),
        ),
        settingsField(
          id: 'nvdKey',
          highlight: highlight,
          child: SettingsTextField(
            id: 'nvdKey',
            labelKey: 'settings.nvdKey',
            hint: 'NVD API 2.0 key',
            initial: s.nvdApiKey,
            obscure: true,
            save: notifier.setNvdKey,
            verifyKey: 'nvd_api_key',
          ),
        ),
        settingsField(
          id: 'iocFeedUrl',
          highlight: highlight,
          child: SettingsTextField(
            id: 'iocFeedUrl',
            labelKey: 'settings.iocFeedUrl',
            hint: 'https://.../hashes.csv',
            initial: s.iocFeedUrl,
            save: (url) => notifier.setIocFeed(url, s.iocFeedKey),
            verifyKey: 'ioc_feed_url',
          ),
        ),
        settingsField(
          id: 'iocFeedKey',
          highlight: highlight,
          child: SettingsTextField(
            id: 'iocFeedKey',
            labelKey: 'settings.iocFeedKey',
            hint: 'Auth-Key',
            initial: s.iocFeedKey,
            obscure: true,
            save: (key) => notifier.setIocFeed(s.iocFeedUrl, key),
            verifyKey: 'ioc_feed_key',
          ),
        ),
        AppText.caption(context.tr('settings.iocFeedHint')),
        settingsField(
          id: 'syncNow',
          highlight: highlight,
          child: Row(
            children: <Widget>[
              AppButton.secondary(
                context.tr('settings.syncNow'),
                icon: Icons.sync,
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final done = context.tr('settings.syncDone');
                  try {
                    await ref.read(syncStatusProvider.notifier).syncNow();
                    showSettingsSnack(messenger, done);
                  } catch (e) {
                    showSettingsSnack(messenger, '$e', error: true);
                  }
                },
              ),
              AppSpace.gapMd,
              const SyncLive(),
            ],
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------- moved in place

/// Live connectivity + intel freshness, next to the manual sync button.
class SyncLive extends ConsumerWidget {
  const SyncLive({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider).value ?? SyncStatus.empty;
    final color = status.online ? AppColors.green : AppColors.orange;
    final text = status.neverSynced
        ? context.tr('sync.never')
        : context
            .tr('sync.intel')
            .replaceAll('{age}', status.ageLabel);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      const SizedBox(width: 6),
      Text(
        '${status.online ? context.tr('sync.online') : context.tr('sync.offline')}'
        ' · $text · ${context.tr('sync.hashes').replaceAll('{count}', '${status.iocHashes}')}',
        style: TextStyle(color: AppColors.muted, fontSize: 10.5),
      ),
    ]);
  }
}
