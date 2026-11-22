import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// A page whose single button opens [open].
Widget _opener(Future<Object?> Function(BuildContext context) open) {
  return Builder(
    builder: (BuildContext context) => AppButton.primary(
      'Open',
      onPressed: () => open(context),
    ),
  );
}

void main() {
  testWidgets('a dialog is a raised, rounded, bordered floating surface', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _opener((BuildContext context) => AppDialog.showConfirm(
            context,
            title: 'Delete this host?',
            message: 'The history goes with it.',
            confirmLabel: 'Delete',
            cancelLabel: 'Cancel',
          )),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
    expect(dialog.backgroundColor, AppColors.surfaceRaised);
    expect(dialog.elevation, 0);
    final shape = dialog.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, AppRadius.borderXl);
    expect(shape.side.color, AppColors.border);
    expect(find.text('Delete this host?'), findsOneWidget);
    expect(find.text('The history goes with it.'), findsOneWidget);
  });

  testWidgets('Enter confirms, Escape cancels', (WidgetTester tester) async {
    Future<bool>? answer;
    await pumpHarness(
      tester,
      _opener((BuildContext context) {
        answer = AppDialog.showConfirm(
          context,
          title: 'Delete this host?',
          confirmLabel: 'Delete',
          cancelLabel: 'Cancel',
        );
        return answer!;
      }),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await answer, isFalse);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  });

  testWidgets('danger is chosen by the dialog, not the caller', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _opener((BuildContext context) => AppDialog.showConfirm(
            context,
            title: 'Wipe the audit log?',
            confirmLabel: 'Wipe',
            cancelLabel: 'Cancel',
            danger: true,
          )),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Wipe'),
    );
    expect(
      confirm.style!.backgroundColor!.resolve(<WidgetState>{}),
      AppColors.red,
    );
  });

  testWidgets('a prompt resolves to what was typed', (
    WidgetTester tester,
  ) async {
    Future<String?>? answer;
    await pumpHarness(
      tester,
      _opener((BuildContext context) {
        answer = AppDialog.showPrompt(
          context,
          title: 'Rename this host',
          hint: 'host name',
          confirmLabel: 'Rename',
          cancelLabel: 'Cancel',
        );
        return answer!;
      }),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'git.internal');
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();

    expect(await answer, 'git.internal');
  });
}
