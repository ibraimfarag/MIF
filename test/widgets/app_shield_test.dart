// The dashboard hero's moving parts, tested without an engine — the ring, the
// verdict word, the action tiles and the meters.
//
// Two claims are pinned here, and they fail differently:
//   1. the word under the score and the colour of the band can never disagree
//      (`verdictKeyFor` and `scoreColor` share thresholds, and this file is what
//      notices if one of them is edited alone);
//   2. motion is decoration, not information: the hero still shows its final
//      frame when the platform asked for reduced motion, and a meter with
//      `animate: false` never moves at all.
//
// The ring resolves a translation key through the app's store; these tests pass
// the verdict as a literal instead, which is the `text` branch of `appLabel`.
// The key path is covered where it belongs — the dashboard is mounted inside the
// real scope by `ui_screens_test.dart`.

import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  group('the ring states one verdict', () {
    test('the word follows the band colour the score earns', () {
      // The colour rule, read from the palette itself.
      expect(AppColors.scoreColor(80), AppColors.green);
      expect(AppColors.scoreColor(79), AppColors.orange);
      expect(AppColors.scoreColor(50), AppColors.orange);
      expect(AppColors.scoreColor(49), AppColors.red);

      // The word that has to agree with it.
      expect(AppScoreRing.verdictKeyFor(100), 'score.verdict.good');
      expect(AppScoreRing.verdictKeyFor(80), 'score.verdict.good');
      expect(AppScoreRing.verdictKeyFor(79), 'score.verdict.fair');
      expect(AppScoreRing.verdictKeyFor(50), 'score.verdict.fair');
      expect(AppScoreRing.verdictKeyFor(49), 'score.verdict.poor');
      expect(AppScoreRing.verdictKeyFor(0), 'score.verdict.poor');
    });

    testWidgets('the shield counts up to the score', (WidgetTester tester) async {
      await pumpHarness(
        tester,
        const AppScoreRing(
          score: 97,
          variant: AppRingVariant.shield,
          verdict: 'Good',
        ),
      );

      // First frame: the count-up starts at zero, so the score is not there yet.
      expect(find.text('97'), findsNothing);

      await tester.pumpAndSettle();
      expect(find.text('97'), findsOneWidget);
    });

    testWidgets('reduced motion shows the score at once',
        (WidgetTester tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

      await pumpHarness(
        tester,
        const AppScoreRing(
          score: 42,
          variant: AppRingVariant.shield,
          verdict: 'Poor',
        ),
      );
      await tester.pump();

      // No settle: with motion off the final frame is the first frame.
      expect(find.text('42'), findsOneWidget);
    });

    testWidgets('a score outside 0..100 is clamped, not blank',
        (WidgetTester tester) async {
      await pumpHarness(
        tester,
        const AppScoreRing(
          score: 140,
          variant: AppRingVariant.shield,
          verdict: 'Good',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('100'), findsOneWidget);
    });
  });

  group('the action tiles', () {
    testWidgets('a tile runs its action', (WidgetTester tester) async {
      int taps = 0;
      await pumpHarness(
        tester,
        AppActionTile(
          label: 'Scan',
          icon: FluentIcons.bug_24_regular,
          onTap: () => taps++,
        ),
      );

      await tester.tap(find.byType(AppActionTile));
      await tester.pumpAndSettle();

      expect(taps, 1);
    });

    testWidgets('the tile wears its accent', (WidgetTester tester) async {
      await pumpHarness(
        tester,
        AppActionTile(
          label: 'Vulns',
          icon: FluentIcons.shield_error_24_regular,
          accent: AppColors.red,
        ),
      );

      expect(
        tester.widget<Icon>(find.byIcon(FluentIcons.shield_error_24_regular)).color,
        AppColors.red,
      );
    });

    testWidgets('a tile with no action is inert, not a dead button',
        (WidgetTester tester) async {
      await pumpHarness(
        tester,
        const AppActionTile(label: 'Later', icon: FluentIcons.lock_closed_24_regular),
      );

      // Tapping must not throw: the gesture handler is absent, not failing.
      await tester.tap(find.byType(AppActionTile));
      await tester.pumpAndSettle();

      expect(find.text('Later'), findsOneWidget);
      expect(
        tester.getSemantics(find.byType(AppActionTile)),
        isSemantics(label: 'Later', isButton: true),
      );
    });

    testWidgets('a bar gives every tile the same width',
        (WidgetTester tester) async {
      await pumpHarness(
        tester,
        const AppActionBar(
          actions: <Widget>[
            AppActionTile(label: 'One', icon: FluentIcons.lock_closed_24_regular),
            AppActionTile(label: 'Two', icon: FluentIcons.lock_closed_24_regular),
            AppActionTile(label: 'Three', icon: FluentIcons.lock_closed_24_regular),
          ],
        ),
      );

      final double first =
          tester.getSize(find.byType(AppActionTile).at(0)).width;
      final double last = tester.getSize(find.byType(AppActionTile).at(2)).width;
      expect(last, first);
    });
  });

  group('the meters', () {
    testWidgets('an animated meter fills to its value',
        (WidgetTester tester) async {
      await pumpHarness(
        tester,
        const AppMeter(label: 'L1', value: 0.42, animate: true),
      );

      await tester.pumpAndSettle();
      expect(
        tester
            .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
            .value!
            .toDouble(),
        closeTo(0.42, 0.001),
      );
    });

    testWidgets('a meter without animate is at its value on the first frame',
        (WidgetTester tester) async {
      await pumpHarness(tester, const AppMeter(label: 'L1', value: 0.42));

      expect(
        tester
            .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
            .value!
            .toDouble(),
        closeTo(0.42, 0.001),
      );
    });
  });
}