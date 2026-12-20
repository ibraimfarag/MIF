import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/features/shell/shell_prefs.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';
import '../widgets/settings_layout.dart';

/// General: the two switches that are about the window, not about protection.
///
/// They used to sit at the bottom of Protection, where nobody looking for
/// «close to tray» would think to look.
class GeneralSection extends ConsumerWidget {
  const GeneralSection({super.key, required this.s, required this.highlight});

  final AppSettings s;
  final String? highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(settingsProvider.notifier);
    return SettingsCard(
      icon: SettingsSection.general.icon,
      titleKey: SettingsSection.general.titleKey,
      captionKey: SettingsSection.general.hintKey,
      children: <Widget>[
        settingsField(
          id: 'closeToTray',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.closeToTray',
            captionKey: 'settings.closeToTrayHint',
            value: s.closeToTray,
            onChanged: notifier.setCloseToTray,
          ),
        ),
        settingsField(
          id: 'guidedTour',
          highlight: highlight,
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    AppText.subtitle(context.tr('settings.tour')),
                    AppSpace.gapXs,
                    AppText.caption(context.tr('settings.tourHint'),
                        color: AppColors.muted),
                  ],
                ),
              ),
              AppSpace.gapMd,
              AppButton.secondary(
                context.tr('settings.tourReplay'),
                icon: FluentIcons.compass_northwest_24_regular,
                onPressed: () => ref
                    .read(welcomeReplayProvider.notifier)
                    .request(),
              ),
            ],
          ),
        ),
        settingsField(
          id: 'autoResume',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.autoResume',
            captionKey: 'settings.autoResumeHint',
            value: s.autoResumeScans,
            onChanged: notifier.setAutoResumeScans,
          ),
        ),
      ],
    );
  }
}
