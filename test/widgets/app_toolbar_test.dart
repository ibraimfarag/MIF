import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('AppSearchField reports what was typed and can clear', (
    WidgetTester tester,
  ) async {
    final List<String> seen = <String>[];
    await pumpHarness(
      tester,
      AppSearchField(hint: 'Search findings', onChanged: seen.add),
    );

    expect(find.text('Search findings'), findsOneWidget);
    expect(find.byIcon(FluentIcons.dismiss_24_regular), findsNothing);

    await tester.enterText(find.byType(TextField), 'tls');
    await tester.pump();
    expect(seen, <String>['tls']);
    // The clear affordance only exists once there is something to clear.
    expect(find.byIcon(FluentIcons.dismiss_24_regular), findsOneWidget);

    await tester.tap(find.byIcon(FluentIcons.dismiss_24_regular));
    await tester.pump();
    expect(seen.last, '');
    expect(find.byIcon(FluentIcons.dismiss_24_regular), findsNothing);
  });

  testWidgets('a single-choice chip row replaces the selection', (
    WidgetTester tester,
  ) async {
    Set<String> selected = <String>{'open'};
    await pumpHarness(
      tester,
      AppFilterChips<String>(
        options: const <AppFilterOption<String>>[
          AppFilterOption<String>('open', 'Open'),
          AppFilterOption<String>('fixed', 'Fixed'),
        ],
        selected: selected,
        onChanged: (Set<String> next) => selected = next,
      ),
    );

    await tester.tap(find.text('Fixed'));
    expect(selected, <String>{'fixed'});
  });

  testWidgets('a multi chip row toggles membership', (
    WidgetTester tester,
  ) async {
    Set<String> selected = <String>{};
    await pumpHarness(
      tester,
      AppFilterChips<String>(
        multi: true,
        options: const <AppFilterOption<String>>[
          AppFilterOption<String>('critical', 'Critical'),
          AppFilterOption<String>('high', 'High'),
        ],
        selected: selected,
        onChanged: (Set<String> next) => selected = next,
      ),
    );

    await tester.tap(find.text('Critical'));
    expect(selected, <String>{'critical'});
  });

  testWidgets('AppToolbar keeps search, filters and actions in one row when '
      'the window is wide', (WidgetTester tester) async {
    await pumpHarness(
      tester,
      AppToolbar(
        search: const AppSearchField(hint: 'Search'),
        filters: AppFilterChips<String>(
          options: const <AppFilterOption<String>>[
            AppFilterOption<String>('all', 'All'),
          ],
          selected: const <String>{'all'},
          onChanged: (_) {},
        ),
        actions: const <Widget>[AppButton.primary('Rescan', onPressed: null)],
      ),
      surface: const Size(1400, 900),
    );

    expect(find.byType(AppSearchField), findsOneWidget);
    expect(find.byType(AppFilterChips<String>), findsOneWidget);
    expect(find.text('Rescan'), findsOneWidget);
  });

  testWidgets('AppToolbar stacks its actions below the search when compact', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppToolbar(
        search: const AppSearchField(hint: 'Search'),
        actions: const <Widget>[AppButton.primary('Rescan', onPressed: null)],
      ),
      surface: const Size(900, 900),
    );

    expect(find.text('Rescan'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Rescan')).dy,
        greaterThan(tester.getTopLeft(find.byType(AppSearchField)).dy));
  });
}
