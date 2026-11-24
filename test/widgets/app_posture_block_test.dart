import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// Five layers named by literals, so no test here depends on a language pack.
List<AppStratum> _strata({double? l1 = 0.9}) {
  return <AppStratum>[
    AppStratum(label: 'L1', status: 'active', health: l1),
    AppStratum(label: 'L2', status: 'active', health: 0.8),
    AppStratum(label: 'L3', status: 'idle', health: 0),
    AppStratum(label: 'L4', status: 'active', health: 0.7),
    AppStratum(label: 'L5', status: 'unknown', health: null),
  ];
}

AppPostureBlock _block({Widget? header, Widget? note, double? l1}) {
  return AppPostureBlock(
    score: 74,
    // Literals, not keys: the ring resolves a key through the app's store, and
    // these tests run outside it. The key path is the dashboard's own test.
    caption: 'score',
    verdict: 'protected',
    strata: _strata(l1: l1),
    header: header,
    note: note,
  );
}

double _dx(WidgetTester tester, Finder f) => tester.getCenter(f).dx;
double _dy(WidgetTester tester, Finder f) => tester.getCenter(f).dy;

/// The box the five plates occupy together — the layer stack, whatever shape the
/// block chose to arrange it in.
Rect _plateStack(WidgetTester tester, Finder plates) {
  Rect box = tester.getRect(plates.at(0));
  for (int i = 1; i < 5; i++) {
    box = box.expandToInclude(tester.getRect(plates.at(i)));
  }
  return box;
}

void main() {
  testWidgets('wide: the score sits in the middle, layers flanking it', (
    WidgetTester tester,
  ) async {
    // A window wide enough for the two columns and the ring to share a row.
    await pumpHarness(tester, _block(), surface: const Size(1000, 520));
    await tester.pumpAndSettle();

    final Finder plates = find.byType(AppStratumPlate);
    expect(plates, findsNWidgets(5));

    final Rect block = tester.getRect(find.byType(AppPostureBlock));
    final Finder ring = find.byType(AppScoreRing);

    // The complaint this block answers: the score was in one half of the card.
    // Now, on a wide card, the two plate columns balance around it, so its
    // centre is the block's centre.
    expect(_dx(tester, ring), closeTo(block.center.dx, 1));

    // And it lines up with the middle of the layer stack, not its top: the
    // shorter column is centred against the taller one rather than hanging.
    final Rect stack = _plateStack(tester, plates);
    expect(_dy(tester, ring), closeTo(stack.center.dy, 1));

    // Three layers on one side, two on the other, the ring between them: the
    // score is what the five add up to, so it is drawn where they meet.
    final List<double> xs = <double>[
      for (int i = 0; i < 5; i++) _dx(tester, plates.at(i)),
    ];
    expect(xs[0], closeTo(xs[1], 0.5));
    expect(xs[1], closeTo(xs[2], 0.5));
    expect(xs[3], closeTo(xs[4], 0.5));
    expect(xs[0], lessThan(_dx(tester, ring)));
    expect(xs[3], greaterThan(_dx(tester, ring)));

    // Layer order survives being split into two columns.
    expect(_dy(tester, plates.at(0)), lessThan(_dy(tester, plates.at(1))));
    expect(_dy(tester, plates.at(1)), lessThan(_dy(tester, plates.at(2))));
    expect(_dy(tester, plates.at(3)), lessThan(_dy(tester, plates.at(4))));
  });

  testWidgets('wide, RTL: the leading column moves to the leading side', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _block(),
      surface: const Size(1000, 520),
      locale: const Locale('ar'),
    );
    await tester.pumpAndSettle();

    final Finder plates = find.byType(AppStratumPlate);
    final Finder ring = find.byType(AppScoreRing);

    // Arabic is right to left, so L1–L3 are on the right and the eye crosses the
    // ring to reach L4–L5 — the same walk as the layer numbering, mirrored.
    expect(_dx(tester, plates.at(0)), greaterThan(_dx(tester, ring)));
    expect(_dx(tester, plates.at(3)), lessThan(_dx(tester, ring)));
    expect(_dx(tester, ring),
        closeTo(tester.getRect(find.byType(AppPostureBlock)).center.dx, 1));
  });

  testWidgets('narrow: the ring goes on top and the plates queue under it', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _block(), surface: const Size(420, 900));
    await tester.pumpAndSettle();

    final Finder ring = find.byType(AppScoreRing);
    final Rect block = tester.getRect(find.byType(AppPostureBlock));
    expect(_dx(tester, ring), closeTo(block.center.dx, 1));

    final Finder plates = find.byType(AppStratumPlate);
    expect(plates, findsNWidgets(5));
    for (int i = 0; i < 5; i++) {
      expect(_dx(tester, plates.at(i)), closeTo(block.center.dx, 1),
          reason: 'plate $i should be centred under the ring');
      expect(_dy(tester, plates.at(i)), greaterThan(_dy(tester, ring)));
    }
    // Still one layer above the next, L1 first.
    for (int i = 0; i < 4; i++) {
      expect(_dy(tester, plates.at(i)), lessThan(_dy(tester, plates.at(i + 1))));
    }
  });

  testWidgets('header above, note below, the block between them', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _block(
        header: const AppText.body('header'),
        note: const AppText.body('note'),
      ),
      surface: const Size(1000, 520),
    );
    await tester.pumpAndSettle();

    expect(_dy(tester, find.text('header')),
        lessThan(_dy(tester, find.byType(AppScoreRing))));
    expect(_dy(tester, find.text('note')),
        greaterThan(_dy(tester, find.byType(AppScoreRing))));
  });

  testWidgets('an unknown layer is silent, and the score still reads', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pumpHarness(tester, _block(), surface: const Size(1000, 520));
    await tester.pumpAndSettle();

    // L5 reported nothing: no figure is announced, and the plate says so.
    expect(find.bySemanticsLabel('L5: unknown'), findsOneWidget);
    expect(tester.getSemantics(find.bySemanticsLabel('L5: unknown')).value, '');

    // A silent layer does not blank the ring — the score is the caller's, and
    // this widget only draws it.
    expect(find.text('74'), findsOneWidget);
    handle.dispose();
  });
}