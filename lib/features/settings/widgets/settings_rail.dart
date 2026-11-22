import 'package:flutter/material.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';

/// The list of destinations on a window wide enough to show it beside the
/// content.
class SettingsRail extends StatelessWidget {
  const SettingsRail({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  final SettingsSection selected;
  final ValueChanged<SettingsSection> onSelected;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final section in SettingsSection.values)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.xs),
            child: AppListRow(
              icon: section.icon,
              titleKey: section.titleKey,
              selected: section == selected,
              onTap: () => onSelected(section),
            ),
          ),
      ],
    );
  }
}

/// The same choice, for a window too narrow for a rail: one control that says
/// which section is open, because a list of ten that pushes the content off the
/// screen is not a navigation.
class SettingsSectionPicker extends StatelessWidget {
  const SettingsSectionPicker({
    super.key,
    required this.selected,
    required this.onSelected,
  });

  final SettingsSection selected;
  final ValueChanged<SettingsSection> onSelected;

  @override
  Widget build(BuildContext context) {
    return AppSelect<SettingsSection>(
      labelKey: 'settings.section',
      value: selected,
      items: <AppSelectItem<SettingsSection>>[
        for (final section in SettingsSection.values)
          AppSelectItem<SettingsSection>(section, context.tr(section.titleKey)),
      ],
      onChanged: (value) {
        if (value != null) onSelected(value);
      },
    );
  }
}
