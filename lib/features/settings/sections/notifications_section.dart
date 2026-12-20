import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/audio/sound_service.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';
import '../widgets/settings_layout.dart';

/// Notifications: whether the app says anything, and how; plus the two buttons
/// that prove it does.
class NotificationsSection extends ConsumerWidget {
  const NotificationsSection({
    super.key,
    required this.s,
    required this.highlight,
    required this.ipc,
  });

  final AppSettings s;
  final String? highlight;
  final EngineIpc ipc;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(settingsProvider.notifier);
    return SettingsCard(
      icon: SettingsSection.notifications.icon,
      titleKey: SettingsSection.notifications.titleKey,
      children: <Widget>[
        settingsField(
          id: 'dnd',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.dnd',
            captionKey: 'settings.dndHint',
            value: s.dndMode,
            onChanged: notifier.setDnd,
          ),
        ),
        settingsField(
          id: 'toasts',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.toasts',
            captionKey: 'settings.toastsHint',
            value: s.toastEnabled,
            onChanged: notifier.setToastEnabled,
          ),
        ),
        settingsField(
          id: 'sounds',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.sounds',
            captionKey: 'settings.soundsHint',
            value: s.soundEnabled,
            onChanged: notifier.setSoundEnabled,
          ),
        ),
        settingsField(
          id: 'alertSound',
          highlight: highlight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.subtitle(context.tr('settings.alertSound')),
              AppSpace.gapXs,
              AppText.caption(context.tr('settings.alertSoundHint')),
              AppSpace.gapSm,
              SegmentedButton<AlertSound>(
                segments: <ButtonSegment<AlertSound>>[
                  ButtonSegment<AlertSound>(
                    value: AlertSound.bell,
                    icon: const Icon(FluentIcons.alert_24_regular,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.alertSound.bell')),
                  ),
                  ButtonSegment<AlertSound>(
                    value: AlertSound.glass,
                    icon: const Icon(FluentIcons.drink_wine_24_regular,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.alertSound.glass')),
                  ),
                  ButtonSegment<AlertSound>(
                    value: AlertSound.soft,
                    icon: const Icon(FluentIcons.speaker_1_24_regular,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.alertSound.soft')),
                  ),
                  ButtonSegment<AlertSound>(
                    value: AlertSound.alert,
                    icon: const Icon(FluentIcons.megaphone_24_regular,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.alertSound.alert')),
                  ),
                ],
                selected: <AlertSound>{s.alertSound},
                onSelectionChanged: s.soundEnabled
                    ? (value) {
                        final sound = value.first;
                        notifier.setAlertSound(sound);
                        // Preview the choice at the chosen volume; a
                        // do-not-disturb that is on stays respected.
                        if (!s.dndMode) {
                          ref
                              .read(soundServiceProvider)
                              .playAlertSound(sound, volume: s.soundVolume);
                        }
                      }
                    : null,
              ),
            ],
          ),
        ),
        settingsField(
          id: 'volume',
          highlight: highlight,
          child: AppSliderRow(
            labelKey: 'settings.volume',
            value: s.soundVolume.toDouble(),
            enabled: s.soundEnabled,
            onChanged: (value) => notifier.setSoundVolume(value.round()),
          ),
        ),
        settingsField(
          id: 'testToast',
          highlight: highlight,
          child: Wrap(
            spacing: AppSpace.md,
            children: <Widget>[
              AppButton.secondary(
                context.tr('settings.testToast'),
                icon: FluentIcons.alert_badge_24_regular,
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final sent = context.tr('settings.toastSent');
                  try {
                    await ipc.request('notify.test');
                    showSettingsSnack(messenger, sent);
                  } catch (e) {
                    showSettingsSnack(messenger, '$e', error: true);
                  }
                },
              ),
              AppButton.secondary(
                context.tr('settings.testSound'),
                icon: FluentIcons.music_note_1_24_regular,
                onPressed: () => ref
                    .read(soundServiceProvider)
                    .playAlertSound(s.alertSound, volume: s.soundVolume),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
