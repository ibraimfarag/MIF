import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../settings_sections.dart';
import '../widgets/settings_layout.dart';
import '../widgets/settings_text_field.dart';

/// Detection: what the engine scans, when it scans it on its own, what it does
/// with what it finds, and the folders a canary watches.
class DetectionSection extends ConsumerWidget {
  const DetectionSection({super.key, required this.s, required this.highlight});

  final AppSettings s;
  final String? highlight;

  /// The hours the picker offers, including 0 for «off».
  static const List<int> _scanHours = <int>[0, 6, 12, 24, 72, 168];

  /// A canary list as the engine stores it: one path per line, trimmed, with the
  /// blank lines the user left behind dropped.
  static List<String> canaryLines(String text) => text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(settingsProvider.notifier);
    return SettingsCard(
      icon: SettingsSection.detection.icon,
      titleKey: SettingsSection.detection.titleKey,
      children: <Widget>[
        settingsField(
          id: 'scanHours',
          highlight: highlight,
          child: AppSelect<int>(
            labelKey: 'settings.scanHours',
            hintKey: 'settings.scanHoursHint',
            value: _scanHours.contains(s.scanIntervalHours)
                ? s.scanIntervalHours
                : 0,
            items: <AppSelectItem<int>>[
              for (final hours in _scanHours)
                AppSelectItem<int>(
                  hours,
                  hours == 0
                      ? context.tr('settings.scanOff')
                      : '$hours h',
                ),
            ],
            onChanged: (value) {
              if (value != null) notifier.setScanHours(value);
            },
          ),
        ),
        settingsField(
          id: 'scanTarget',
          highlight: highlight,
          child: SettingsTextField(
            id: 'scanTarget',
            labelKey: 'settings.scanTarget',
            hintKey: 'settings.scanTargetHint',
            initial: s.scanTarget,
            save: notifier.setScanTarget,
            verifyKey: 'scan_target',
          ),
        ),
        settingsField(
          id: 'canaryPaths',
          highlight: highlight,
          child: SettingsTextField(
            id: 'canaryPaths',
            labelKey: 'settings.canaryPaths',
            hintKey: 'settings.canaryPathsHint',
            initial: s.canaryPaths.join('\n'),
            maxLines: 4,
            save: (text) => notifier.setCanaryPaths(canaryLines(text)),
            verifyKey: 'canary_paths',
            verifyValue: (text) => canaryLines(text),
          ),
        ),
        settingsField(
          id: 'autoQuarantine',
          highlight: highlight,
          child: AppSwitchRow(
            labelKey: 'settings.autoQuarantine',
            captionKey: 'settings.autoQuarantineHint',
            value: s.scanQuarantineDefault,
            onChanged: notifier.setScanQuarantineDefault,
          ),
        ),
      ],
    );
  }
}
