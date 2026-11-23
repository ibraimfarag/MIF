import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// A hero in a fixed box, so every rect read off it is the box and not the
/// layout around it.
Widget _hero({Widget? child}) {
  return SizedBox(
    width: 320,
    height: 320,
    child: AppHeroDepth(
      accent: AppColors.scoreColor(45),
      child: child ?? AppText.body('45'),
    ),
  );
}

void main() {
  testWidgets('the child is the anchor: the depth never moves it', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _hero());
    await tester.pumpAndSettle();

    expect(
      tester.getRect(find.byType(AppText)).center,
      tester.getRect(find.byType(AppHeroDepth)).center,
    );
  });

  testWidgets('a pointer crossing it repaints, and then it settles', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _hero());
    await tester.pumpAndSettle();

    final Finder hero = find.byType(AppHeroDepth);
    final TestGesture pointer = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await pointer.addPointer(location: tester.getCenter(hero));
    addTearDown(pointer.removePointer);
    await tester.pump();

    await pointer.moveTo(tester.getTopLeft(hero) + const Offset(12, 12));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // The ratchet behind "the pointer is the clock": a perpetual animation would
    // never settle, so this line is what a ticker in here would break first.
    await tester.pumpAndSettle();
  });

  testWidgets('reduced motion still draws the depth', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _hero(),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(AppHeroDepth), findsOneWidget);
  });

  testWidgets('a turn re-runs the entrance once and stops', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _hero());
    await tester.pumpAndSettle();

    // Same `turn` twice is the same hero: the entrance is keyed on the reading,
    // not on the build.
    await pumpHarness(tester, _hero());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await pumpHarness(
      tester,
      SizedBox(
        width: 320,
        height: 320,
        child: AppHeroDepth(
          accent: AppColors.scoreColor(72),
          turn: 1,
          child: AppText.body('72'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
