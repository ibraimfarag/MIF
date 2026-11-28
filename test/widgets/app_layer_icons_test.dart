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

    // A card icon owns no ticker (D-062/D-065): its one moving element rides
    // the ring's lap through the depth scope, and a tile outside a ring has no
    // lap to ride — so the header settles and stays settled.
    await tester.pumpAndSettle(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('under a phase, every icon paints its one moving element', (
    WidgetTester tester,
  ) async {
    // The moving code paths are the ones a stopped pose never reaches: each
    // icon is mounted inside a scope carrying a mid-lap phase, with the layer
    // running, and has to paint without error.
    for (final AppLayerIcon icon in AppLayerIcon.values) {
      await pumpHarness(
        tester,
        AppLayerDepthScope(
          groundLoss: 0,
          phase: 0.25,
          child: Center(
            child: AppLayerIconTile(
              layer: icon,
              tone: AppColors.cyan,
              running: true,
            ),
          ),
        ),
        surface: const Size(120, 120),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: icon.name);
    }
  });

  group('the phase helpers (D-070)', () {
    test('the lap folds into thirty aura cycles, and the tokens agree', () {
      // The constant is the orbit's own cadence, not a second clock: one lap is
      // thirty aura periods exactly, and if a token ever changes this fails
      // before an icon drifts out of the shared rhythm.
      expect(
        auraCyclesPerLap,
        AppOrbit.revolution.inMicroseconds ~/ AppAura.period.inMicroseconds,
      );
      expect(AppOrbit.revolution.inMicroseconds % AppAura.period.inMicroseconds,
          0);
      expect(auraPhaseAt(0), 0);
      expect(auraPhaseAt(1), closeTo(0, 1e-9));
      expect(auraPhaseAt(1 / 60), closeTo(0.5, 1e-9));
      expect(auraPhaseAt(1 / 30), closeTo(0, 1e-9),
          reason: 'one cycle done, the next begins at the rest pose');
    });

    test('the out-and-back triangle reaches the far end exactly half-way', () {
      expect(scanReachAt(0), 0);
      expect(scanReachAt(0.25), closeTo(0.5, 1e-9));
      expect(scanReachAt(0.5), 1);
      expect(scanReachAt(0.75), closeTo(0.5, 1e-9));
      expect(scanReachAt(1), closeTo(0, 1e-9));
    });

    test('the radar sweeps once an aura cycle, and holds when the layer stops',
        () {
      for (int step = 0; step < 60; step++) {
        final double lap = step / 60;
        expect(radarSweepAt(lap, running: false), 0,
            reason: 'a stopped radar holds its beam (lap $lap)');
        expect(radarSweepAt(lap, running: true), auraPhaseAt(lap),
            reason: 'a running radar rides the shared cycle (lap $lap)');
      }
    });

    test('the gate slides out and back inside one aura cycle, and holds', () {
      expect(gateSlideAt(0, running: true), 0);
      expect(gateSlideAt(1 / 60, running: true), 1,
          reason: 'half a cycle in, the leaf is at its full slide');
      expect(gateSlideAt(1 / 30, running: true), closeTo(0, 1e-9),
          reason: 'a cycle done, the leaf is back in its frame');
      for (int step = 0; step < 60; step++) {
        expect(gateSlideAt(step / 60, running: false), 0,
            reason: 'a stopped gate holds its leaf (lap ${step / 60})');
      }
    });

    test('the sentry and the beacon breathe once a lap, held when stopped', () {
      expect(breathAt(0, running: true), closeTo(0, 1e-9));
      expect(breathAt(0.5, running: true), closeTo(1, 1e-9));
      expect(breathAt(1, running: true), closeTo(0, 1e-9));
      for (int step = 0; step <= 10; step++) {
        expect(breathAt(step / 10, running: false), 0,
            reason: 'a stopped layer holds its pose (lap ${step / 10})');
      }
    });

    test('the lens crosses the glass and back over a lap, held when stopped',
        () {
      expect(lensScanAt(0, running: true), 0);
      expect(lensScanAt(0.5, running: true), 1,
          reason: 'half a lap in, the scan is at the far rim');
      expect(lensScanAt(1, running: true), closeTo(0, 1e-9));
      for (int step = 0; step <= 10; step++) {
        expect(lensScanAt(step / 10, running: false), 0,
            reason: 'a stopped scanner rests (lap ${step / 10})');
      }
    });
  });

  test('the layer ids map onto the five icons, in reading order', () {
    expect(appLayerIconOf('L1'), AppLayerIcon.gate);
    expect(appLayerIconOf('L2'), AppLayerIcon.radar);
    expect(appLayerIconOf('L3'), AppLayerIcon.sentry);
    expect(appLayerIconOf('L4'), AppLayerIcon.lens);
    expect(appLayerIconOf('L5'), AppLayerIcon.beacon);
  });
}
