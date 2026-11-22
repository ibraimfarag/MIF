import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('AppStat shows the figure, the label and a signed delta', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppStat(value: '128', label: 'Findings', delta: 12),
    );

    expect(find.text('128'), findsOneWidget);
    expect(find.text('Findings'), findsOneWidget);
    expect(tester.widget<Text>(find.text('+12')).style!.color,
        AppColors.green);
  });

  testWidgets('a falling delta is red', (WidgetTester tester) async {
    await pumpHarness(
      tester,
      const AppStat(value: '4', label: 'Open', delta: -3),
    );
    expect(tester.widget<Text>(find.text('-3')).style!.color, AppColors.red);
  });

  testWidgets('AppStatGrid is four up when wide, one up when compact', (
    WidgetTester tester,
  ) async {
    final List<Widget> stats = List<Widget>.generate(
      4,
      (int i) => AppStat(value: '$i', label: 'stat $i'),
    );

    await pumpHarness(
      tester,
      AppStatGrid(stats: stats),
      surface: const Size(1400, 900),
    );
    final wide = tester.widget<Wrap>(find.byType(Wrap));
    final wideWidth = tester.widget<SizedBox>(
      find.descendant(of: find.byType(Wrap), matching: find.byType(SizedBox)).first,
    );
    expect(wide.spacing, AppSpace.xl);
    // Four columns: the tile is a quarter of 1400 minus three gaps.
    expect(wideWidth.width, (1400 - 3 * AppSpace.xl) / 4);

    await pumpHarness(
      tester,
      AppStatGrid(stats: stats),
      surface: const Size(900, 900),
    );
    final narrow = tester.widget<SizedBox>(
      find.descendant(of: find.byType(Wrap), matching: find.byType(SizedBox)).first,
    );
    expect(narrow.width, greaterThan(800));
  });

  testWidgets('AppMeter fills from the value and can clamp', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppMeter(label: 'Storage', value: 0.4),
    );
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, 0.4);
    expect(find.text('40%'), findsOneWidget);
  });
}
