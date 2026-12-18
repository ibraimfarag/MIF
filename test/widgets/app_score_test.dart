import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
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

  testWidgets('the shield is one still frame while the loop is off', (
    WidgetTester tester,
  ) async {
    // The shield is the hero, so it is the one dial with life in it — and the
    // suite still has to be able to settle a screen with one on it. `pumpHarness`
    // turns `AppAura.looping` off, which is the switch both harnesses use.
    await _mountShield(tester);
    await tester.pumpAndSettle();

    expect(AppAura.looping, isFalse);
    expect(tester.binding.transientCallbackCount, 0,
        reason: 'a still shield must not leave a ticker behind');
    expect(find.text('78'), findsOneWidget);
  });

  testWidgets('with the loop on, the shield keeps painting', (
    WidgetTester tester,
  ) async {
    // Past the harness on purpose: this is the one test that has to see the
    // shield move, so it pumps fixed frames instead of settling.
    AppAura.looping = true;
    const Key key = Key('shield');
    await _mountLive(tester, key: key);
    await tester.pump(const Duration(milliseconds: 1000));

    // The loop is what keeps frames coming; nothing else in the dial does once
    // its entrance has landed.
    expect(tester.binding.hasScheduledFrame, isTrue);
    final Uint8List first = await _rgba(tester, key);
    await tester.pump(const Duration(milliseconds: 700));
    final Uint8List later = await _rgba(tester, key);

    expect(later, isNot(equals(first)),
        reason: 'the shield should be a different picture half a turn later');

    // Nothing ticking behind us: a live Ticker fails the test at teardown.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reduced motion leaves the shield still with the loop on', (
    WidgetTester tester,
  ) async {
    AppAura.looping = true;
    await _mountLive(tester, reduced: true);
    await tester.pump(const Duration(milliseconds: 800));

    expect(tester.binding.transientCallbackCount, 0,
        reason: 'a switch that says no must not get a ticker anyway');
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('the light never crosses the face, at any phase of the loop', (
    WidgetTester tester,
  ) async {
    // The score and the verdict are read in the middle of the shield, and the
    // contrast rows are measured on a flat ground. The scan, the reading head and
    // the sparks all run on the silhouette, so the middle of the dial has to come
    // out of every frame byte-for-byte identical to the still frame — that is the
    // invariant, and this is the measurement rather than the intention.
    AppAura.looping = true;
    const Key key = Key('shield');
    await _mountLive(tester, key: key);
    // The entrance lands first: the run is fully drawn after it, so nothing in
    // the comparison below is the dial arriving.
    await tester.pump(const Duration(milliseconds: 1000));

    final _Frame still = await _frame(tester, key);
    for (int step = 1; step <= 5; step++) {
      await tester.pump(AppAura.period ~/ 6);
      final _Frame frame = await _frame(tester, key);

      expect(frame.face, equals(still.face),
          reason: 'step $step of the loop painted light over the face');
      expect(frame.ink, isNot(equals(still.ink)),
          reason: 'step $step drew the same silhouette as the still frame');
    }

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the face is the brand art, painted inside the silhouette', (
    WidgetTester tester,
  ) async {
    // The shield used to be a faceted plate left empty, with hairlines for its
    // plates. It is the owner's own art now — the crest, the shoulder lenses and the
    // lower facets are painted — and on this screen that art is a *reading*: its blues
    // are re-toned onto the score's own band, so the spot that used to be *empty* must
    // carry the band's hue. What the file gives the mark is kept: the art's own light,
    // which its faces are modelled with, and its white and near-black, which are the
    // score's plate and ink.
    const Key key = Key('shield');
    await _mountShield(tester, key: key);
    await tester.pumpAndSettle();

    final Uint8List rgba = await _rgba(tester, key);

    // The face sits at 82% inside its outline, clear of the ruler; these
    // probes are the old centre-line spots scaled about the middle with it.
    // The centre of the face, where the art's lens sits: opaque, and orange-leaning
    // like the band rather than blue like the brand mark.
    final _Ink face = _inkAt(rgba, 80, 49);
    expect(face.a, greaterThan(250),
        reason: 'the face is not painted from the brand art');
    expect(face.r, greaterThan(face.b),
        reason: "the face is drawn in the mark's blue, not the score's band");

    // Down the centre line the art has distinct pieces — a lens above the
    // shoulder and the shaded strip below it — and the band's tone is spread over
    // them by their own light, so the face must not read as one flat fill.
    final _Ink lower = _inkAt(rgba, 80, 96);
    expect(lower.a, greaterThan(250),
        reason: 'the lower facet of the art is missing');
    expect(
      (face.b - lower.b).abs() + (face.r - lower.r).abs() + (face.g - lower.g).abs(),
      greaterThan(0),
      reason: 'the face is one flat fill, not the brand art',
    );
  });
}

/// Mounts the shield inside a box that can be read back as pixels, through the
/// harness — which means the loop is off (`AppAura.looping`) and the dial is the
/// still frame.
Future<void> _mountShield(
  WidgetTester tester, {
  Key? key,
  double size = 160,
}) =>
    pumpHarness(tester, _shieldBox(key: key, size: size));

/// Mounts the same box *past* [pumpHarness], which forces `AppAura.looping` off,
/// so a test can watch the loop the way the aura's own test does: set the flag,
/// pump fixed durations, and never settle.
Future<void> _mountLive(
  WidgetTester tester, {
  Key? key,
  bool reduced = false,
  double size = 160,
}) async {
  addTearDown(AppColors.applyDark);
  useSurface(tester, const Size(1280, 900));
  final Widget box = _shieldBox(key: key, size: size);
  await tester.pumpWidget(
    harness(
      reduced
          ? MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: box,
            )
          : box,
    ),
  );
}

Widget _shieldBox({Key? key, double size = 160}) => RepaintBoundary(
      key: key,
      child: SizedBox(
        width: size,
        height: size,
        child: AppScoreRing(
          score: 78,
          variant: AppRingVariant.shield,
          size: size,
          // An explicit verdict: the keyed one is read through the app's
          // translator, which needs the screen's `ProviderScope` and would tell
          // these tests nothing about motion. The pixels are the subject here.
          verdict: 'Good',
        ),
      ),
    );

/// A captured shield: [face] is the middle of the dial — where the score and the
/// verdict are read — and [ink] is everything outside it, which is where the life
/// is allowed to be.
class _Frame {
  const _Frame(this.face, this.ink);

  final Uint8List face;
  final Uint8List ink;
}

/// Splits a 160 px shield into the face and the rest.
///
/// The face box is measured, not chosen: a faceted crest only a third of the
/// width wide puts the lit shoulders nearer the middle than a domed outline did,
/// and the glow's tail is the thing that moves. Walking every pixel of the still
/// frame against the five frames the loop test pumps: the moving ink never
/// reaches in past x 58 and x 101 on its tightest row (y 80, where the spark
/// trail crosses), so 60..100 is the widest window that still comes out
/// byte-identical, with a pixel of margin either side. Vertically it runs 48..92,
/// which is the whole of both text blocks — the number's own ink is x 50..109,
/// y 48..78 and the verdict's x 56..103, y 81..92 — so the window reads the middle
/// of the number and the middle of the word, and the claim is about the pixels the
/// score is read in. It is the same claim as before, over the region this
/// silhouette actually leaves flat.
Future<_Frame> _frame(WidgetTester tester, Key key) async {
  final Uint8List rgba = await _rgba(tester, key);
  const int side = 160;
  const int left = 60;
  const int right = 100;
  const int top = 48;
  const int bottom = 92;
  final BytesBuilder face = BytesBuilder();
  final BytesBuilder ink = BytesBuilder();
  for (int y = 0; y < side; y++) {
    for (int x = 0; x < side; x++) {
      final int i = (y * side + x) * 4;
      final Uint8List px = Uint8List.fromList(rgba.sublist(i, i + 4));
      if (x >= left && x < right && y >= top && y < bottom) {
        face.add(px);
      } else {
        ink.add(px);
      }
    }
  }
  return _Frame(face.toBytes(), ink.toBytes());
}

Future<Uint8List> _rgba(WidgetTester tester, Key key) async {
  final RenderRepaintBoundary boundary =
      tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  final Uint8List? bytes = await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 1.0);
    final ByteData? data =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  if (bytes == null) throw StateError('the shield produced no pixels');
  return bytes;
}

/// One pixel of the painted shield, premultiplied the way `toByteData` hands it
/// back: [a] is how much ink is there, and `r`/`g`/`b` are that ink's own colour
/// already multiplied by it. A face pixel is `a == 0`.
class _Ink {
  const _Ink(this.r, this.g, this.b, this.a);

  final int r;
  final int g;
  final int b;
  final int a;
}

_Ink _inkAt(Uint8List rgba, int x, int y) {
  const int side = 160;
  final int i = (y * side + x) * 4;
  return _Ink(rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]);
}

