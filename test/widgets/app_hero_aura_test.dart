import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// A hero in a fixed box, so every rect read off it is the box and not the
/// layout around it.
Widget _hero({Widget? child, Object? turn}) {
  return SizedBox(
    width: 320,
    height: 320,
    child: AppHeroAura(
      accent: AppColors.scoreColor(45),
      turn: turn,
      child: child ?? AppText.body('45'),
    ),
  );
}

/// Reduced motion, the way the platform asks for it. Wrapped around the hero
/// rather than the app, because the app's own `MediaQuery` would win.
Widget _still(Widget child) => MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: child,
    );

void main() {
  testWidgets('the child is the anchor: the aura never moves it', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _hero());
    await tester.pumpAndSettle();

    expect(
      tester.getRect(find.byType(AppText)).center,
      tester.getRect(find.byType(AppHeroAura)).center,
    );
  });

  testWidgets('the aura is still, and the harness is what makes it still', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _hero());

    // The ratchet behind "no stray ticker": a loop that ignored
    // [AppAura.looping] would never settle and this line would time out.
    await tester.pumpAndSettle();
    expect(find.byType(CustomPaint), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion draws the aura and schedules no frame', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _still(_hero()));
    await tester.pumpAndSettle();

    expect(find.byType(AppHeroAura), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('with the loop on it runs, and stops for reduced motion', (
    WidgetTester tester,
  ) async {
    // Past the harness on purpose: this is the one test that has to see the
    // loop move, so it pumps a fixed frame instead of settling.
    AppAura.looping = true;
    useSurface(tester, const Size(1280, 900));
    await tester.pumpWidget(harness(_hero()));
    await tester.pump(const Duration(milliseconds: 16));

    // The loop is what keeps frames coming; nothing else in this card does.
    expect(tester.binding.hasScheduledFrame, isTrue);

    // Reduce motion under a running loop: the ticker is stopped, not hidden.
    await tester.pumpWidget(harness(_still(_hero())));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    // Nothing ticking behind us: a live Ticker fails the test at teardown.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a fresh turn blooms the hero once and then stops', (
    WidgetTester tester,
  ) async {
    Finder veil() => find
        .descendant(
          of: find.byType(AppHeroAura),
          matching: find.byType(Opacity),
        )
        .first;

    await pumpHarness(tester, _hero());
    await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(veil()).opacity, 1);

    // A new turn: the entrance runs again, from the start.
    await pumpHarness(tester, _hero(turn: 1, child: AppText.body('80')));
    await tester.pump();
    expect(tester.widget<Opacity>(veil()).opacity, lessThan(1));

    // And then it stops, without a ticker anywhere near it.
    await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(veil()).opacity, 1);
  });
}
