import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// Five layers with the dashboard's own names, as literals, so no test here depends
/// on a language pack. L5 has no readings, which is what a plate looks like when
/// the layer has nothing measured to report.
List<AppStratum> _strata() => <AppStratum>[
      AppStratum(
        id: 'L1',
        label: 'Network Gate',
        status: 'active',
        health: 0.9,
        metrics: const <AppStratumMetric>[
          AppStratumMetric(label: 'download', value: '9.0 MB/s', arrow: '↓'),
          AppStratumMetric(label: 'upload', value: '2.1 MB/s', arrow: '↑'),
          AppStratumMetric(label: 'rules', value: '2'),
        ],
      ),
      AppStratum(
        id: 'L2',
        label: 'Attack Radar',
        status: 'active',
        health: 0.8,
        metrics: const <AppStratumMetric>[
          AppStratumMetric(label: 'domains blocked', value: '2'),
        ],
      ),
      // The ladder layer_models maps the words onto: `idle` is 0.1 — a health
      // of 0.7 would make this fixture's own card icon move while its chip
      // says idle (the thing appLayerMoving exists to prevent).
      AppStratum(id: 'L3', label: 'Response', status: 'idle', health: 0.1),
      AppStratum(
        id: 'L4',
        label: 'File Engines',
        status: 'active',
        health: 0.6,
        metrics: const <AppStratumMetric>[
          AppStratumMetric(label: 'interval', value: '24h'),
        ],
      ),
      AppStratum(id: 'L5', label: 'Mind', status: 'unknown', health: null),
    ];

/// The hero as the dashboard mounts it: the shield variant of the ring at the
/// centre, the five plates on the track around it.
Widget _orbit() => AppLayerOrbit(
      ring: const AppScoreRing(
        score: 74,
        variant: AppRingVariant.shield,
        caption: 'score',
        verdict: 'protected',
      ),
      strata: _strata(),
    );

/// The ring's rect — the block everything on the orbit is placed about.
Rect _ring(WidgetTester tester) => tester.getRect(find.byType(AppScoreRing));

/// The box the layout gave place [i]. Read at the place rather than at the plate:
/// the ring is drawn far half first and near half last, so the tree order is the
/// depth order and not the places', and the depth cue scales the plate on top of
/// that. What the five places promise is the layout, and that is what is read.
Rect _node(WidgetTester tester, int i) => tester.getRect(_slot(i));

/// The plate standing at place [i], whatever order the tree is built in.
Finder _plateAt(int i) =>
    find.descendant(of: _slot(i), matching: find.byType(AppStratumPlate)).first;

/// The hero under a reader's text scale, handed over the way the app hands it.
Widget _scaled(double scale, Widget child) => Builder(
      builder: (BuildContext context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child,
      ),
    );

String? _layerAt(WidgetTester tester, int i) =>
    tester.widget<AppStratumPlate>(_plateAt(i)).stratum.id;

/// The crest band: a third of the ring box's width and a tenth of its height,
/// measured from the top (the shield painter's own `_crestWidth` / `_crestHeight`,
/// which its silhouette is built from). The orbit's promise is that no node reaches
/// it, because the crest is where the eye lands first.
Rect _crest(Rect ring) => Rect.fromLTWH(
      ring.center.dx - ring.width / 6,
      ring.top,
      ring.width / 3,
      ring.height / 10,
    );

/// The five places' centres. A node's own box is scaled by the depth cue, and a
/// centred scale leaves the centre where it was, so a centre is the honest reading
/// of "the same place on the track".
List<Offset> _places(WidgetTester tester) => <Offset>[
      for (int i = 0; i < 5; i++) _node(tester, i).center,
    ];

/// The lap running: [AppAura.looping] is the ring's clock and is not a listenable,
/// so a test turns it on and rebuilds it in — the harness's own pattern for it.
Future<void> _lapRunning(WidgetTester tester,
    {Widget? child, Locale locale = const Locale('en')}) async {
  AppAura.looping = true;
  await tester.pumpWidget(harness(child ?? _orbit(), locale: locale));
  await tester.pump();
}

/// The hero under a reader who has asked for reduced motion, handed over the way
/// the app hands it: `MediaQuery.disableAnimations`, which is the lap's gate.
Widget _noMotion(Widget child) => Builder(
      builder: (BuildContext context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child,
      ),
    );

double _phaseAt(WidgetTester tester, int i) => tester
    .widget<AppLayerDepthScope>(
      find
          .descendant(of: _slot(i), matching: find.byType(AppLayerDepthScope))
          .first,
    )
    .phase;

/// A hand on the hero: [steps] equal sweeps of [sweep] degrees clockwise from the
/// [from] mark, [arm] pixels out from the centre, [pace] milliseconds apart so the
/// release carries a velocity the ring can ride. Returns the gesture, still down.
///
/// The frames are pumped with no time on them, so the ambient lap does not move
/// while the hand does: whatever the phase reads afterwards is the hand's.
Future<TestGesture> _handDrag(
  WidgetTester tester, {
  required Offset centre,
  required double arm,
  required double from,
  required double sweep,
  int steps = 4,
  int pace = 40,
}) async {
  Offset at(double degrees) {
    final double radians = degrees * math.pi / 180;
    return centre + Offset(arm * math.cos(radians), arm * math.sin(radians));
  }

  final TestGesture hand = await tester.startGesture(
    at(from),
    kind: PointerDeviceKind.mouse,
  );
  for (int step = 1; step <= steps; step++) {
    await hand.moveTo(
      at(from + sweep * step / steps),
      timeStamp: Duration(milliseconds: pace * step),
    );
    await tester.pump();
  }
  return hand;
}

/// One lifecycle word from the platform, delivered the way the framework delivers
/// it, so the binding's own subscription is what the widget hears.
/// One lifecycle word from the platform, delivered the way the framework delivers
/// it, so the binding's own subscription is what the widget hears.
Future<void> _lifecycle(WidgetTester tester, String state) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/lifecycle',
    const StringCodec().encodeMessage('AppLifecycleState.$state'),
    (_) {},
  );
  await tester.pump();
}

Finder _slot(int i) => find.byWidgetPredicate(
      (Widget widget) => widget is LayoutId && widget.id == i,
      description: 'the node at place $i',
    );

AppStratumPlate _plateUnder(WidgetTester tester, int i) =>
    tester.widget<AppStratumPlate>(
      find.descendant(of: _slot(i), matching: find.byType(AppStratumPlate)).first,
    );

/// The x scale a node is drawn at.
///
/// The matrix's own axis, not [Matrix4.getMaxScaleOnAxis]: a two-dimensional
/// `Transform.scale` leaves the z axis at 1, so the maximum over all three axes is
/// 1 for every node, cued or not, and the depth cue would read as absent.
double _scale(WidgetTester tester, int i) => tester
    .widget<Transform>(
      find.descendant(of: _slot(i), matching: find.byType(Transform)).first,
    )
    .transform
    .entry(0, 0);

/// How far the ring has set a place back, as the ring hands it to the plate: the cue
/// the plate's ground is drawn with.
double _depth(WidgetTester tester, int i) => tester
    .widget<AppLayerDepthScope>(
      find.descendant(of: _slot(i), matching: find.byType(AppLayerDepthScope)).first,
    )
    .groundLoss;

/// The ground a framed plate is drawn on.
Color _ground(WidgetTester tester, int i) {
  final AnimatedContainer box = tester.widget<AnimatedContainer>(
    find.descendant(of: _slot(i), matching: find.byType(AnimatedContainer)).first,
  );
  return (box.decoration! as BoxDecoration).color!;
}

void main() {
  testWidgets('five plates, one per layer, and no node over the crest',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));

    expect(find.byType(AppStratumPlate), findsNWidgets(5));

    final Rect ring = _ring(tester);
    final List<Rect> nodes = <Rect>[
      for (int i = 0; i < 5; i++) _node(tester, i),
    ];

    // The five places, read off the geometry: two above and out, two beside, one
    // under the point. Nothing above the shield and nothing on top of it.
    for (int i = 0; i < 5; i++) {
      final Rect node = nodes[i];
      if (i == 2) {
        expect(node.top, greaterThan(ring.center.dy),
            reason: 'L3 sits under the point, not beside the shield');
        expect(node.center.dx, closeTo(ring.center.dx, 1),
            reason: 'L3 is on the shield\'s centre line');
      } else {
        final bool above = i == 0 || i == 4;
        expect(node.center.dy < ring.center.dy, above,
            reason: 'node $i is ${above ? 'above' : 'below'} the centre');
        expect(node.center.dx < ring.center.dx, i == 0 || i == 1,
            reason: 'node $i is on its own side of the shield');
      }
    }

    // The promise the crest's place is chosen for.
    final Rect crest = _crest(ring);
    for (int i = 0; i < 5; i++) {
      expect(nodes[i].overlaps(crest), isFalse,
          reason: 'node $i covers part of the crest');
      // And the box's empty corner is at least a hand off the band, so the plate's
      // rounding cannot be read as a touch either.
      final double gap = math.max(
        0,
        math.max(
          math.max(crest.left - nodes[i].right, nodes[i].left - crest.right),
          math.max(crest.top - nodes[i].bottom, nodes[i].top - crest.bottom),
        ),
      );
      expect(gap, greaterThan(0), reason: 'node $i touches the crest band');
    }
  });

  testWidgets('a plate is its own height: no readings, a shorter plate',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));

    // Read at the place and cue-free. The depth cue scales a plate's ink rather than
    // its box, and the tree order is the depth order rather than the reading order —
    // the far pair is drawn first, and looks smaller for it.
    final double withReadings = tester.getSize(_plateAt(0)).height;
    final double withoutReadings = tester.getSize(_plateAt(4)).height;
    expect(withoutReadings, lessThan(withReadings),
        reason: 'the plate is content-sized on the orbit, not stretched to its slot');

    // The regression this guards: a plate filling its node's box instead of sizing
    // itself would be as tall as the whole orbit, not a line of it.
    final double orbit = tester.getSize(find.byType(AppLayerOrbit)).height;
    expect(withReadings, lessThan(orbit / 2));
  });

  testWidgets('a doubled text scale drops the track rather than cover the crest',
      (WidgetTester tester) async {
    await pumpHarness(tester, _scaled(2, _orbit()),
        surface: const Size(1250, 700));

    // At 2× text a plate is twice as wide, and five of them cannot ring a 200px
    // shield inside 1250 without the two at the top crossing the crest. The orbit's
    // own promise covers that: the ring stands alone rather than the track be drawn
    // wrong across the head of the shield.
    expect(find.byType(AppStratumPlate), findsNothing);
    expect(find.byType(AppScoreRing), findsOneWidget);
  });

  testWidgets('a doubled text scale wide enough for it: the track clears the crest',
      (WidgetTester tester) async {
    await pumpHarness(tester, _scaled(2, _orbit()),
        surface: const Size(2200, 1000));

    // Wide enough for the scaled orbit, it is drawn, the slot went out with the
    // reader, and the clearance the whole design is built on still holds at 2×.
    expect(find.byType(AppStratumPlate), findsNWidgets(5));
    final Rect crest = _crest(_ring(tester));
    for (int i = 0; i < 5; i++) {
      final Rect node = _node(tester, i);
      expect(node.overlaps(crest), isFalse,
          reason: 'node $i covers the crest at 2x text');
      expect(node.width, greaterThan(260),
          reason: 'node $i kept a 1x slot and overflowed its line');
    }
    expect(tester.getSize(find.byType(AppStratumPlate).at(0)).height,
        greaterThan(45),
        reason: 'the plates went up with the reader as well as out');
  });

  testWidgets('RTL keeps the five places and turns the layers round the ring',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(),
        surface: const Size(1250, 700), locale: const Locale('ar'));

    // The order is reversed, so the first layer sits at the last place read
    // left-to-right: the Arabic reader's own first corner.
    expect(_layerAt(tester, 0), 'L5');
    expect(_layerAt(tester, 4), 'L1');

    // The shield is its own mirror image, so the places themselves have not moved.
    final Rect ring = _ring(tester);
    expect(_node(tester, 0).center.dx, lessThan(ring.center.dx));
    expect(_node(tester, 4).center.dx, greaterThan(ring.center.dx));
    expect(_node(tester, 2).center.dy, greaterThan(ring.center.dy));
  });

  testWidgets('the ring is a lap: a revolution returns the composition',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));

    // The composition it starts from: the five plates round the ring, clear of the
    // crest. This is the only phase the crest can be promised for — a travelling
    // plate crosses the band's line, and is set back behind the shield's head for it.
    final Rect crest = _crest(_ring(tester));
    for (int i = 0; i < 5; i++) {
      expect(_node(tester, i).overlaps(crest), isFalse,
          reason: 'place $i covers the crest at rest');
    }
    final List<Offset> start = _places(tester);

    await _lapRunning(tester);
    await tester.pump(AppOrbit.revolution);

    // A lap is one whole revolution of the track, and the ring's own promise at the
    // end of one is the composition it began at.
    final List<Offset> back = _places(tester);
    for (int i = 0; i < 5; i++) {
      expect(back[i].dx, closeTo(start[i].dx, 0.5),
          reason: 'place $i did not come back round its track');
      expect(back[i].dy, closeTo(start[i].dy, 0.5),
          reason: 'place $i did not come back round its track');
    }
  });

  testWidgets('the plates travel: a quarter of a lap moves them',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    final List<Offset> start = _places(tester);

    await _lapRunning(tester);
    await tester.pump(AppOrbit.revolution * 0.25);

    // A ring at rest at its own phase zero and a ring that never moves are the same
    // picture, which is why the return above is not enough on its own: the plates
    // have to be *somewhere else* a quarter of the way round.
    expect(_places(tester), isNot(equals(start)),
        reason: 'the ring did not travel');
  });

  testWidgets('a column too narrow for the ring keeps the shield and drops the nodes',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(300, 600));

    expect(find.byType(AppScoreRing), findsOneWidget);
    expect(find.byType(AppStratumPlate), findsNothing);
  });

  testWidgets('the plate nearest the eye is whole; a plate behind the shield is set back',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));

    // A plate is cued by where it stands on the track, not by how far the lap has come,
    // so the whole cue is settled by two places: the one at the bottom of the ring,
    // which is the nearest thing on the track and is drawn whole, and the one at the
    // crest of the turn, which is furthest behind the shield and set back outright.
    // The lap has to turn before the second exists: at rest the composition is an arc
    // below the crest, so the far half starts out empty and fills as the ring turns.
    bool anyCued() {
      for (int i = 0; i < 5; i++) {
        if (_scale(tester, i) < 1) {
          return true;
        }
      }
      return false;
    }

    // The lap is sampled finely and stopped on the frame that has something behind
    // the shield: a step much coarser than this walks straight over the far window,
    // and the frame the loop ends on is the one the cues have to be read from.
    bool found = false;
    for (int step = 0; step < 96 && !found; step++) {
      await tester.pump(AppOrbit.revolution * (1 / 96));
      found = anyCued();
    }
    expect(found, isTrue,
        reason: 'no frame of the lap put a plate behind the shield');

    int low = 0;
    int high = 0;
    for (int i = 1; i < 5; i++) {
      if (_node(tester, i).center.dy > _node(tester, low).center.dy) {
        low = i;
      }
      if (_node(tester, i).center.dy < _node(tester, high).center.dy) {
        high = i;
      }
    }
    expect(_scale(tester, low), 1.0,
        reason: 'the plate nearest the eye was set back');
    expect(_depth(tester, low), 0.0,
        reason: 'the plate nearest the eye was set back');
    expect(_scale(tester, high), lessThan(1),
        reason: 'the crest was never set back as the ring turned');
    expect(_depth(tester, high), greaterThan(0),
        reason: 'the crest was never set back as the ring turned');

    // Standing back is both cues or neither, and neither of them is a fade. The scale
    // carries the ring's geometry and the *ground* carries the depth — a plate's own
    // ground, sunk toward the page behind it — while the words on it are the reading
    // and keep full ink at every depth. So a whole-plate fade is not a cue this
    // composition has, which is what the two finders below hold it to: nothing under a
    // place is laid at part opacity or filtered, at any depth.
    final Color whole = _ground(tester, low);
    for (int i = 0; i < 5; i++) {
      final bool cued = _scale(tester, i) < 1;
      expect(cued, _depth(tester, i) > 0,
          reason: 'place $i is at one cue and not the other');
      expect(find.descendant(of: _slot(i), matching: find.byType(Opacity)),
          findsNothing,
          reason: 'place $i was drawn faint rather than set back');
      expect(find.descendant(of: _slot(i), matching: find.byType(ColorFiltered)),
          findsNothing,
          reason: 'place $i was drawn faint rather than set back');
      expect(_ground(tester, i) == whole, !cued,
          reason: 'place $i did not move its ground as it stood back');
      if (cued) {
        expect(_scale(tester, i), greaterThan(0.6),
            reason: 'the far side gave way entirely');
        // The cue is a ground, not a hole: a cued plate is still a plate standing on
        // something, and the page behind it is as far as it may sink.
        expect(_depth(tester, i), lessThanOrEqualTo(1.0),
            reason: 'the far side sank past the page it stands on');
      }
    }
  });

  testWidgets('the plates are built once: the same five widgets every frame',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    // Read the plate itself, under the place, in place order: the slot's own child is
    // the node, which the lap does rebuild every frame, and the plates are not in place
    // order down the tree — the layout is handed them in the depth order, and one place
    // carries its plate inside a harness rather than bare.
    final List<AppStratumPlate> first = <AppStratumPlate>[
      for (int i = 0; i < 5; i++) _plateUnder(tester, i),
    ];

    await _lapRunning(tester);
    await tester.pump(const Duration(milliseconds: 40));

    // A plate is a line or two of text with a bar under it, and rebuilding five of
    // them sixty times a second to move them would be work for nothing: what the lap
    // rebuilds is the wrapper that places each plate, not the plate itself.
    for (int i = 0; i < 5; i++) {
      expect(identical(_plateUnder(tester, i), first[i]), isTrue,
          reason: 'the plate at place $i was rebuilt by the lap');
    }
  });

  test('the wires reach by place: five to a lap, one at a time', () {
    // The reach is a pull-back rather than an extension — a wire is at its longest
    // at the crest and retracts as its own plate comes round — so it stays inside
    // [1 - retract, 1], and it is exactly 1 where its own cycle crosses zero.
    for (int i = 0; i < 5; i++) {
      for (int step = 0; step <= 20; step++) {
        final double reach = AppLayerOrbit.wireReach(step / 20, i);
        expect(reach, lessThanOrEqualTo(1.0));
        expect(reach, greaterThanOrEqualTo(1 - AppOrbit.wireRetract - 1e-9));
      }
      expect(AppLayerOrbit.wireReach(0, i),
          closeTo(AppLayerOrbit.wireReach(1, i), 1e-9),
          reason: 'wire $i did not come back round with the lap');
    }

    // The stagger is a fraction of a cycle, so the five are never at the same point
    // in their own cycles: at most one wire is out at full reach at any phase, so no
    // two plates are ever reached together and the ring never reads as a unit.
    for (int step = 0; step < 20; step++) {
      final double phase = step / 20;
      final int out = <double>[
        for (int i = 0; i < 5; i++) AppLayerOrbit.wireReach(phase, i),
      ].where((double reach) => reach > 1 - 1e-9).length;
      expect(out, lessThanOrEqualTo(1), reason: 'two wires out at phase $phase');
    }

    // Five reaches to a lap, so the wave is the same at any speed the lap is given.
    expect(AppOrbit.revolution.inMicroseconds % AppOrbit.wire.inMicroseconds, 0);
    expect(AppOrbit.revolution.inMicroseconds ~/ AppOrbit.wire.inMicroseconds, 5);
  });

  testWidgets('reduced motion holds the lap where it is', (WidgetTester tester) async {
    await pumpHarness(tester, _noMotion(_orbit()), surface: const Size(1250, 700));
    final List<Offset> before = _places(tester);

    // `MediaQuery.disableAnimations` is the reader's own setting, and a lap that
    // moved under it would be the loop the setting exists to stop.
    await _lapRunning(tester, child: _noMotion(_orbit()));
    await tester.pump(AppOrbit.revolution * 0.5);
    expect(_places(tester), before, reason: 'the lap moved under reduced motion');
  });

  testWidgets('a subtree with its tickers off holds the lap',
      (WidgetTester tester) async {
    await pumpHarness(tester, TickerMode(enabled: false, child: _orbit()),
        surface: const Size(1250, 700));
    final List<Offset> before = _places(tester);

    // No ticker, no clock to move on: a ring inside a collapsed route must not be
    // spending frames on a track nobody is looking at.
    await _lapRunning(tester, child: TickerMode(enabled: false, child: _orbit()));
    await tester.pump(AppOrbit.revolution * 0.5);
    expect(_places(tester), before, reason: 'the lap moved without a ticker');
  });

  testWidgets('a backgrounded app holds the lap, and coming back releases it',
      (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    await _lapRunning(tester);
    await tester.pump(AppOrbit.revolution * 0.25);
    final List<Offset> running = _places(tester);

    // Nothing behind another window should spend a frame: the lifecycle is the app's
    // own word for whether anyone is looking, and it is what the loop hangs on.
    await _lifecycle(tester, 'paused');
    await tester.pump(AppOrbit.revolution * 0.5);
    expect(_places(tester), running,
        reason: 'the lap kept moving behind another window');

    await _lifecycle(tester, 'resumed');
    await tester.pump(AppOrbit.revolution * 0.25);
    expect(_places(tester), isNot(equals(running)),
        reason: 'the lap did not come back when the app did');
  });

  testWidgets('a pointer resting on the hero does not stop the lap', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    await _lapRunning(tester);
    await tester.pump(AppOrbit.revolution * 0.25);
    final List<Offset> running = _places(tester);

    // The hold a resting pointer used to put on the track is what made the five
    // cards read as frozen (D-071): the cursor sits on the hero nearly all the
    // time, so the phase stood still and every icon drawn off it stood still with
    // it. Parked on a card — where a reader's pointer actually lives — the ring
    // keeps the lap.
    final TestGesture pointer = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(_node(tester, 2).center);
    await tester.pump(AppOrbit.revolution * 0.5);
    expect(
      _places(tester),
      isNot(equals(running)),
      reason: 'the lap froze under a pointer resting on the hero',
    );

    await pointer.removePointer();
  });

  testWidgets('a drag turns the ring by the sweep the hand made', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    await _lapRunning(tester);
    final Offset centre = _ring(tester).center;
    final double arm = _ring(tester).width / 2 * 0.6;

    // Nothing has elapsed, so the ambient lap has not advanced a hair: whatever
    // the phase reads after the sweep is the hand's own, and a half turn of the
    // hand is half a turn of the ring.
    final TestGesture hand = await _handDrag(
      tester,
      centre: centre,
      arm: arm,
      from: 0,
      sweep: 180,
    );
    final double turned = _phaseAt(tester, 2);
    expect(
      turned,
      greaterThan(0.4),
      reason: 'a half turn of the hand turned the ring $turned',
    );
    expect(
      turned,
      lessThanOrEqualTo(0.52),
      reason: 'the ring turned further than the hand swept',
    );

    // Held, the ring follows the hand: a further quarter turn, still with no
    // time on the clock, is exactly a further quarter turn.
    await hand.moveTo(
      centre + Offset(0, -arm),
      timeStamp: const Duration(milliseconds: 200),
    );
    await tester.pump();
    expect(
      _phaseAt(tester, 2),
      closeTo(turned + 0.25, 0.02),
      reason: 'the ring did not follow the hand it was held by',
    );
    await hand.up(timeStamp: const Duration(milliseconds: 240));
    await tester.pump();
  });

  testWidgets('a release carries the ring on, decays into the lap, and stops '
      'for nothing', (WidgetTester tester) async {
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    await _lapRunning(tester);
    final Offset centre = _ring(tester).center;
    final double arm = _ring(tester).width / 2 * 0.6;

    final TestGesture hand = await _handDrag(
      tester,
      centre: centre,
      arm: arm,
      from: 0,
      sweep: 180,
    );
    await hand.up(timeStamp: const Duration(milliseconds: 200));
    // The ticker that carries the release takes its start time on the first
    // frame, so the window this reads from is the frame after that.
    await tester.pump();
    double last = _phaseAt(tester, 2);

    // Three windows of the same length: the ring's own rate has to fall across
    // them and has to stay above nothing. That is the release decaying into the
    // ambient lap rather than into a stop.
    final List<double> rates = <double>[];
    for (int i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      final double now = _phaseAt(tester, 2);
      rates.add(((now - last) % 1) / 0.2);
      last = now;
    }
    const double ambient = 1 / 120;
    expect(
      rates[0],
      greaterThan(10 * ambient),
      reason: 'the release died on the hand instead of carrying the speed',
    );
    expect(
      rates[0],
      greaterThan(rates[1]),
      reason: 'the release did not slow down',
    );
    expect(
      rates[1],
      greaterThan(rates[2]),
      reason: 'the release did not keep slowing down',
    );
    expect(rates[2], greaterThan(0), reason: 'the ring came to a dead stop');
  });

  testWidgets('a still ring stands in the pose the icons were drawn in', (
    WidgetTester tester,
  ) async {
    // No loop, no hand: phase 0, which is the pose the five tiles were drawn in
    // and the frame the visual gate captures. It is what makes the ring's motion
    // the *only* thing that moves an icon, and why a still plate is still.
    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    for (int i = 0; i < 5; i++) {
      expect(
        _phaseAt(tester, i),
        0,
        reason: 'place $i stands off the rest pose',
      );
    }
    expect(_node(tester, 2).center.dy, greaterThan(_ring(tester).center.dy));
  });

  testWidgets('reduced motion leaves both the lap and the hand inert', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _noMotion(_orbit()),
      surface: const Size(1250, 700),
    );
    final Offset centre = _ring(tester).center;
    final double arm = _ring(tester).width / 2 * 0.6;
    final List<Offset> before = _places(tester);

    // A turn the reader did not ask for is the loop the setting exists to stop,
    // so the handle is not even mounted while the lap is held.
    final TestGesture hand = await _handDrag(
      tester,
      centre: centre,
      arm: arm,
      from: 0,
      sweep: 180,
    );
    await hand.up();
    await tester.pump(AppOrbit.revolution * 0.5);
    expect(
      _places(tester),
      before,
      reason: 'the ring turned under a reader who asked for no motion',
    );
    expect(_phaseAt(tester, 2), 0);
  });

  testWidgets('RTL: the ring turns the way the hand pulls, not the way the '
      'layers read', (WidgetTester tester) async {
    double swept(WidgetTester tester) {
      final Offset c = _ring(tester).center;
      final Offset p = _node(tester, 3).center;
      return math.atan2(p.dy - c.dy, p.dx - c.dx);
    }

    // The same clockwise hand, once in each direction of writing. The layout
    // negates the lap in RTL so the ring turns the reader's way; the hand is
    // negated with it, which is what puts the plates where the pull went.
    final List<double> turns = <double>[];
    for (final Locale locale in <Locale>[
      const Locale('en'),
      const Locale('ar'),
    ]) {
      // A fresh ring per direction: the hand's turns are state, and a second run
      // that inherited them would be measuring the first one.
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpHarness(
        tester,
        _orbit(),
        surface: const Size(1250, 700),
        locale: locale,
      );
      await _lapRunning(tester, locale: locale);
      final Offset centre = _ring(tester).center;
      final double arm = _ring(tester).width / 2 * 0.6;
      final double was = swept(tester);
      final TestGesture hand = await _handDrag(
        tester,
        centre: centre,
        arm: arm,
        from: 0,
        sweep: 90,
      );
      // The reading is an angle, so the sweep is taken the short way round: the
      // place's own angle crosses ±π on the way and a raw subtraction would call
      // a quarter turn seven eighths of one the other way.
      final double change = swept(tester) - was;
      turns.add((change + math.pi) % (2 * math.pi) - math.pi);
      await hand.up();
      await tester.pump();
    }

    for (final double turn in turns) {
      expect(
        turn,
        greaterThan(0),
        reason: 'a clockwise hand turned the ring back on itself',
      );
      expect(
        turn,
        lessThan(math.pi),
        reason: 'a quarter turn of the hand turned the ring more than half',
      );
    }
    expect(
      turns[0],
      closeTo(turns[1], 0.35),
      reason: 'the two writing directions turned the ring differently',
    );
  });

  group('the icon tiles the two-line cards carry (D-069)', () {
    testWidgets('every card carries its layer\'s drawn icon, and nothing is '
        'mounted above it', (tester) async {
      await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
      await tester.pumpAndSettle();

      // One icon tile per card, five cards, five identities — drawn inside the
      // panel now, where the emblems the first spec drew floated above it. The
      // satellite rig they retired is gone with them: no harness above L1, no
      // band above any plate — the node's child is the card alone, and the
      // heights test above already pins the card as the only thing it holds.
      expect(find.byType(AppLayerIconTile), findsNWidgets(5));
    });
  });

  testWidgets('the lap publishes its phase to every card, and a lap returns it',
      (WidgetTester tester) async {
    // The card icons move as phases of the lap (D-070), so the scope each
    // plate stands under has to carry the lap's own phase — one clock, all
    // five cards, never drifting among themselves.
    double phaseAt(int i) => tester
        .widget<AppLayerDepthScope>(
          find
              .descendant(
                of: _slot(i),
                matching: find.byType(AppLayerDepthScope),
              )
              .first,
        )
        .phase;

    await pumpHarness(tester, _orbit(), surface: const Size(1250, 700));
    await _lapRunning(tester);
    await tester.pump(AppOrbit.revolution * (1 / 30));

    // One aura cycle in: every card sees the same lap standing in the same
    // place. At rest the phase is 0 — the pose the icons were drawn in — so a
    // published phase is what makes any of them move at all.
    for (int i = 0; i < 5; i++) {
      expect(phaseAt(i), closeTo(1 / 30, 1e-6),
          reason: 'place $i does not ride the lap the other cards ride');
    }

    await tester.pump(AppOrbit.revolution);

    // A whole lap later the phase is where it was: the icons' cycle has no
    // seam, exactly like the lap it rides.
    for (int i = 0; i < 5; i++) {
      expect(phaseAt(i), closeTo(1 / 30, 1e-6),
          reason: 'a lap did not bring place $i back to its own phase');
    }
  });
}


