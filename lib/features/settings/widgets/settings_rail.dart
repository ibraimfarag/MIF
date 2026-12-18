import 'package:flutter/material.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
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
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: _RailPill(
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

/// One section as the owner's pill (settings-dark / settings-light): tile
/// ground, the selected one filled with the primary teal.
class _RailPill extends StatelessWidget {
  const _RailPill({
    required this.icon,
    required this.titleKey,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String titleKey;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = selected ? context.scheme.onPrimary : AppColors.text;
    return Material(
      color: selected
          ? context.scheme.primary
          : AppTheme.isDark
              ? AppColors.surface
              : AppColors.surfaceSunken,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderLg,
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.lg,
            vertical: AppSpace.lg,
          ),
          child: Row(
            children: <Widget>[
              Icon(icon, size: AppIconSize.sm, color: ink),
              AppSpace.gapHMd,
              Expanded(
                child: Text(
                  context.tr(titleKey),
                  style: context.textTheme.titleSmall!.copyWith(color: ink),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
