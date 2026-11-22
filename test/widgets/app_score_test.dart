import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('the ring reads its band from the one score function', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppScoreRing(score: 91, caption: 'A+'),
    );

    final ring = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(ring.value, 0.91);
    expect(ring.color, AppColors.scoreColor(91));
    expect(ring.color, AppColors.green);
    expect(ring.backgroundColor, AppColors.surfaceSunken);
    expect(find.text('91'), findsOneWidget);
    expect(find.text('A+'), findsOneWidget);
  });

  testWidgets('the bands are green at 80, orange at 50, red below', (
    WidgetTester tester,
  ) async {
    for (final (int score, Color expected) in <(int, Color)>[
      (80, AppColors.green),
      (79, AppColors.orange),
      (50, AppColors.orange),
      (49, AppColors.red),
      (0, AppColors.red),
    ]) {
      await pumpHarness(
        tester,
        AppScoreRing(score: score, caption: 'band $score'),
      );
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .color,
        expected,
        reason: 'score $score',
      );
    }
  });

  testWidgets('an out-of-range score is clamped into the ring', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, const AppScoreRing(score: 140));
    final ring = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(ring.value, 1.0);
  });
}
