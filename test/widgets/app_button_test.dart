import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('the tones map onto the themed Material buttons', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const Column(
        children: <Widget>[
          AppButton.primary('Run', onPressed: null),
          AppButton.secondary('Export', onPressed: null),
          AppButton.ghost('Cancel', onPressed: null),
        ],
      ),
    );

    expect(find.byType(FilledButton), findsOneWidget);
    expect(find.byType(OutlinedButton), findsOneWidget);
    expect(find.byType(TextButton), findsOneWidget);
  });

  testWidgets('danger is the one tone that names a fill', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppButton.danger('Delete', onPressed: () {}),
    );

    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    final style = button.style!;
    expect(style.backgroundColor!.resolve(<WidgetState>{}), AppColors.red);
  });

  testWidgets('busy disables the action and shows a spinner', (
    WidgetTester tester,
  ) async {
    int taps = 0;
    await pumpHarness(
      tester,
      AppButton.primary('Run', busy: true, onPressed: () => taps++),
    );

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
    await tester.tap(find.text('Run'), warnIfMissed: false);
    expect(taps, 0);
  });

  testWidgets('an icon sits before the label', (WidgetTester tester) async {
    await pumpHarness(
      tester,
      AppButton.primary('Run', icon: FluentIcons.play_24_regular, onPressed: () {}),
    );
    expect(find.byIcon(FluentIcons.play_24_regular), findsOneWidget);
  });

  testWidgets('a tooltip wraps the button instead of replacing it', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppButton.ghost('Reset', tooltip: 'Reset filters', onPressed: () {}),
    );
    expect(find.byType(Tooltip), findsOneWidget);
    expect(find.text('Reset'), findsOneWidget);
  });

  testWidgets('AppIconAction keeps a 20 px glyph and its tooltip', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppIconAction(
        icon: FluentIcons.arrow_sync_24_regular,
        tooltip: 'Refresh',
        onPressed: null,
      ),
    );
    expect(tester.widget<Icon>(find.byIcon(FluentIcons.arrow_sync_24_regular)).size,
        AppIconSize.sm);
    expect(find.byType(Tooltip), findsOneWidget);
  });
}
