import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';
import '../widgets/settings_layout.dart';

/// Protection: the two switches that change what the app does to the system —
/// a logon entry, and an Explorer right-click entry.
class ProtectionSection extends ConsumerWidget {
  const ProtectionSection({super.key, required this.s, required this.highlight});

  final AppSettings s;
  final String? highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(settingsProvider.notifier);
    return SettingsCard(
      icon: SettingsSection.protection.icon,
      titleKey: SettingsSection.protection.titleKey,
      children: <Widget>[
        settingsField(
          id: 'guardAutostart',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.guardAutostart',
            captionKey: 'settings.guardAutostartHint',
            value: s.guardAutostart,
            onChanged: notifier.setGuardAutostart,
          ),
        ),
        // Opt-in, per-user, no elevation (D-054). The engine writes the keys;
        // turning it off removes exactly the keys it wrote.
        settingsField(
          id: 'explorerMenu',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.explorerMenu',
            captionKey: 'settings.explorerMenuHint',
            value: s.explorerMenu,
            onChanged: notifier.setExplorerMenu,
          ),
        ),
      ],
    );
  }
}
