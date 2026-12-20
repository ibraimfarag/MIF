import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';
import '../widgets/settings_layout.dart';

/// Appearance: the theme, the language, and the two facts about a language that
/// a picker cannot show.
///
/// The picker shows every language the app knows, each in its own script — the
/// only way a user who cannot read the current language can find theirs. Two of
/// them can be selected and still not render: one whose pack this build does not
/// carry, and one whose folder is missing from the asset list. Both say so here,
/// next to the control that selected them, instead of leaving the page in English
/// with no explanation.
class AppearanceSection extends ConsumerWidget {
  const AppearanceSection({super.key, required this.s, required this.highlight});

  final AppSettings s;
  final String? highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(settingsProvider.notifier);
    final packs =
        ref.watch(i18nProvider).value ?? const <String, Map<String, String>>{};
    final missingLine = s.langPackMissing
        ? context
            .tr('settings.languageMissing')
            .replaceAll('{tag}', s.storedLangTag)
        : (!packLoaded(packs, s.lang.code)
            ? context
                .tr('settings.languagePackMissing')
                .replaceAll('{language}', s.lang.nativeName)
            : null);
    return SettingsCard(
      icon: SettingsSection.appearance.icon,
      titleKey: SettingsSection.appearance.titleKey,
      children: <Widget>[
        settingsField(
          id: 'theme',
          highlight: highlight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.subtitle(context.tr('settings.theme')),
              AppSpace.gapSm,
              SegmentedButton<ThemeMode>(
                segments: <ButtonSegment<ThemeMode>>[
                  ButtonSegment<ThemeMode>(
                    value: ThemeMode.dark,
                    icon: const Icon(FluentIcons.weather_moon_24_filled,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.theme.dark')),
                  ),
                  ButtonSegment<ThemeMode>(
                    value: ThemeMode.light,
                    icon: const Icon(FluentIcons.weather_sunny_24_filled,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.theme.light')),
                  ),
                  ButtonSegment<ThemeMode>(
                    value: ThemeMode.system,
                    icon: const Icon(FluentIcons.settings_cog_multiple_24_regular,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.theme.system')),
                  ),
                ],
                selected: <ThemeMode>{s.themeMode},
                onSelectionChanged: (value) =>
                    notifier.setThemeMode(value.first),
              ),
            ],
          ),
        ),
        settingsField(
          id: 'heroStyle',
          highlight: highlight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.subtitle(context.tr('settings.heroStyle')),
              AppSpace.gapSm,
              SegmentedButton<HeroStyle>(
                segments: <ButtonSegment<HeroStyle>>[
                  ButtonSegment<HeroStyle>(
                    value: HeroStyle.islands,
                    icon: const Icon(FluentIcons.image_24_regular,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.heroStyle.islands')),
                  ),
                  ButtonSegment<HeroStyle>(
                    value: HeroStyle.plain,
                    icon: const Icon(FluentIcons.cube_24_regular,
                        size: AppIconSize.xs),
                    label: Text(context.tr('settings.heroStyle.plain')),
                  ),
                ],
                selected: <HeroStyle>{s.heroStyle},
                onSelectionChanged: (value) =>
                    notifier.setHeroStyle(value.first),
              ),
            ],
          ),
        ),
        settingsField(
          id: 'language',
          highlight: highlight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppSelect<AppLang>(
                labelKey: 'settings.language',
                value: s.lang,
                items: <AppSelectItem<AppLang>>[
                  for (final lang in AppLang.all)
                    AppSelectItem<AppLang>(lang, lang.nativeName),
                ],
                onChanged: (lang) {
                  if (lang != null) notifier.setLang(lang);
                },
              ),
              if (missingLine != null) ...<Widget>[
                AppSpace.gapSm,
                AppInlineNotice(
                  tone: AppNoticeTone.warning,
                  message: missingLine,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
