import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

BoxDecoration _pill(WidgetTester tester) {
  final container = tester.widget<Container>(
    find
        .descendant(of: find.byType(AppBadge), matching: find.byType(Container))
        .first,
  );
  return container.decoration! as BoxDecoration;
}

void main() {
  testWidgets('a badge is a wash ground with the family hue as ink', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, const AppBadge.error('Failed'));

    expect(_pill(tester).color, AppColors.errorWash);
    expect(tester.widget<Text>(find.text('Failed')).style!.color,
        AppColors.red);
  });

  testWidgets('every tone reads its ground and ink from the palette', (
    WidgetTester tester,
  ) async {
    for (final AppBadgeTone tone in AppBadgeTone.values) {
      await pumpHarness(
        tester,
        AppBadge(label: tone.name, tone: tone),
      );
      expect(_pill(tester).color, AppBadge.groundFor(tone),
          reason: '${tone.name} ground');
      expect(tester.widget<Text>(find.text(tone.name)).style!.color,
          AppBadge.inkFor(tone),
          reason: '${tone.name} ink');
    }
  });

  testWidgets('a severity badge follows the CVSS bands', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      Column(
        children: <Widget>[
          AppBadge.severity('Critical', severity: 'Critical'),
          AppBadge.severity('High', severity: 'High'),
          AppBadge.severity('Medium', severity: 'Medium'),
          AppBadge.severity('Low', severity: 'Low'),
        ],
      ),
    );

    expect(tester.widget<Text>(find.text('Critical')).style!.color,
        AppColors.red);
    expect(tester.widget<Text>(find.text('High')).style!.color,
        AppColors.orange);
    expect(tester.widget<Text>(find.text('Medium')).style!.color,
        AppColors.yellow);
    expect(tester.widget<Text>(find.text('Low')).style!.color, AppColors.muted);

    // Medium has no wash of its own: it sits on the sunken well.
    final pills = tester
        .widgetList<Container>(find.descendant(
          of: find.byType(AppBadge),
          matching: find.byType(Container),
        ))
        .toList();
    expect((pills[2].decoration! as BoxDecoration).color,
        AppColors.surfaceSunken);
  });

  testWidgets('an icon sits before the label', (WidgetTester tester) async {
    await pumpHarness(
      tester,
      const AppBadge.info('Live', icon: FluentIcons.circle_24_filled),
    );
    expect(find.byIcon(FluentIcons.circle_24_filled), findsOneWidget);
  });
}
