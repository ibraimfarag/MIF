import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('AppPage renders eyebrow, title, subtitle and actions', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppPage(
        eyebrow: 'SECURITY',
        title: 'Findings',
        subtitle: 'Everything the scanner has seen',
        actions: const <Widget>[AppButton.ghost('Export', onPressed: null)],
        child: const AppText.body('body'),
      ),
    );

    expect(find.text('SECURITY'), findsOneWidget);
    expect(find.text('Findings'), findsOneWidget);
    expect(find.text('Everything the scanner has seen'), findsOneWidget);
    expect(find.text('Export'), findsOneWidget);
    expect(find.text('body'), findsOneWidget);
  });

  testWidgets('AppPage owns the page padding', (WidgetTester tester) async {
    await pumpHarness(
      tester,
      const AppPage(title: 'Findings', child: SizedBox.shrink()),
    );

    final scroll = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    expect(scroll.padding, AppSpace.page);
  });

  testWidgets('scroll: false leaves the overflow to the screen', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppPage(
        title: 'Findings',
        scroll: false,
        child: SizedBox.shrink(),
      ),
    );
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(find.text('Findings'), findsOneWidget);
  });

  testWidgets('AppSectionHeader shows its caption and action', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppSectionHeader(
        title: 'Open ports',
        caption: 'Listening on this host',
      ),
    );
    expect(find.text('Open ports'), findsOneWidget);
    expect(find.text('Listening on this host'), findsOneWidget);
  });

  testWidgets('AppSplit sits side by side when wide and stacks when narrow', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppSplit(
        primary: AppText.body('primary'),
        secondary: AppText.body('secondary'),
      ),
      surface: const Size(1400, 900),
    );
    expect(find.byType(Row), findsWidgets);

    await pumpHarness(
      tester,
      const AppSplit(
        primary: AppText.body('primary'),
        secondary: AppText.body('secondary'),
      ),
      surface: const Size(1000, 900),
    );
    final stacked = tester.widget<Column>(
      find
          .ancestor(
            of: find.text('primary'),
            matching: find.byType(Column),
          )
          .first,
    );
    expect(stacked.children.length, 3);
  });
}
