import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('AppTextField labels the field and reports changes', (
    WidgetTester tester,
  ) async {
    final List<String> seen = <String>[];
    await pumpHarness(
      tester,
      AppTextField(
        label: 'Hostname',
        hint: 'scan.internal',
        onChanged: seen.add,
      ),
    );

    expect(find.text('Hostname'), findsOneWidget);
    expect(find.text('scan.internal'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'git.internal');
    expect(seen, <String>['git.internal']);
  });

  testWidgets('an error is shown on the field itself', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppTextField(label: 'Port', error: 'Port is out of range'),
    );
    expect(find.text('Port is out of range'), findsOneWidget);
  });

  testWidgets('AppSelect paints the theme ground with no border', (
    WidgetTester tester,
  ) async {
    String? picked = 'a';
    await pumpHarness(
      tester,
      AppSelect<String>(
        label: 'Profile',
        value: picked,
        items: const <AppSelectItem<String>>[
          AppSelectItem<String>('a', 'Standard'),
          AppSelectItem<String>('b', 'Aggressive'),
        ],
        onChanged: (String? next) => picked = next,
      ),
    );

    expect(find.text('Standard'), findsOneWidget);
    final box = tester.widget<Container>(
      find
          .descendant(of: find.byType(AppSelect<String>), matching: find.byType(Container))
          .first,
    );
    final decoration = box.decoration! as BoxDecoration;
    final theme = AppTheme.darkTheme.inputDecorationTheme;
    expect(decoration.color, theme.fillColor);
    expect(decoration.border, isNull);
  });

  testWidgets('AppSwitchRow carries the label and toggles', (
    WidgetTester tester,
  ) async {
    bool on = false;
    await pumpHarness(
      tester,
      AppSwitchRow(
        label: 'Deep scan',
        caption: 'Slower, finds more',
        value: on,
        onChanged: (bool next) => on = next,
      ),
    );

    expect(find.text('Deep scan'), findsOneWidget);
    expect(find.text('Slower, finds more'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    expect(on, isTrue);
  });

  testWidgets('AppNumberField steps and clamps into range', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController(text: '9');
    addTearDown(controller.dispose);
    await pumpHarness(
      tester,
      AppNumberField(
        label: 'Threads',
        controller: controller,
        step: 2,
        max: 10,
        onChanged: (_) {},
      ),
    );

    await tester.tap(find.byIcon(FluentIcons.add_24_regular));
    expect(controller.text, '10');
    // 10 is the ceiling: one more step stays there.
    await tester.tap(find.byIcon(FluentIcons.add_24_regular));
    expect(controller.text, '10');
    await tester.tap(find.byIcon(FluentIcons.subtract_24_regular));
    expect(controller.text, '8');
  });

  testWidgets('AppSliderRow shows its value and reports a drag', (
    WidgetTester tester,
  ) async {
    final List<double> seen = <double>[];
    await pumpHarness(
      tester,
      AppSliderRow(
        label: 'Timeout',
        value: 30,
        divisions: 100,
        onChanged: seen.add,
      ),
    );

    expect(find.text('Timeout'), findsOneWidget);
    expect(find.text('30'), findsOneWidget);
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.activeColor, AppColors.cyan);

    await tester.drag(find.byType(Slider), const Offset(50, 0));
    await tester.pump();
    expect(seen, isNotEmpty);
  });
}

