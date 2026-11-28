import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/layer_models.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// One tile per layer id, mounted the way a card header mounts it.
Widget _tile(String id, {double? health = 1}) {
  final Color tone =
      health == null ? AppColors.muted : AppColors.healthColor(health);
  return Center(
    child: AppLayerIconTile(layer: appLayerIconOf(id), tone: tone),
  );
}

void main() {
  testWidgets('five ids, five icons, and every one of them paints', (
    WidgetTester tester,
  ) async {
    for (final String id in layerIds) {
      await pumpHarness(tester, _tile(id), surface: const Size(120, 120));
      await tester.pumpAndSettle();

      expect(find.byType(AppLayerIconTile), findsOneWidget, reason: id);
      expect(
        find.descendant(
          of: find.byType(AppLayerIconTile),
          matching: find.byType(CustomPaint),
        ),
        findsOneWidget,
        reason: '$id carries its own drawing',
      );
      expect(tester.takeException(), isNull, reason: id);
    }
  });

  testWidgets('the tile is the icon\'s own box, hugged by one grid step', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _tile('L2'), surface: const Size(120, 120));
    await tester.pumpAndSettle();

    // The tile hugs its 20 px drawing with one AppSpace.xs on each side: a
    // header line holds it without the card growing past its two lines.
    final Size tile = tester.getSize(find.byType(AppLayerIconTile));
    expect(tile.width, AppIconSize.sm + AppSpace.xs * 2);
    expect(tile.height, AppIconSize.sm + AppSpace.xs * 2);
    // The painting itself is the icon step, never sized by the text around it.
    final CustomPaint paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(AppLayerIconTile),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(paint.size.width, AppIconSize.sm);
  });

  testWidgets('the icons are still: the header settles and stays settled', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _tile('L5'), surface: const Size(120, 120));

    // A perpetual ticker in an icon would hang this on the aura's own gate
    // logic — the one loop is the hero's, and a card icon owns none.
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  test('the layer ids map onto the five icons, in reading order', () {
    expect(appLayerIconOf('L1'), AppLayerIcon.gate);
    expect(appLayerIconOf('L2'), AppLayerIcon.radar);
    expect(appLayerIconOf('L3'), AppLayerIcon.sentry);
    expect(appLayerIconOf('L4'), AppLayerIcon.lens);
    expect(appLayerIconOf('L5'), AppLayerIcon.beacon);
  });
}
