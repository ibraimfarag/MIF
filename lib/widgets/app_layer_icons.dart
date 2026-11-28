import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_layer_depth.dart';

/// The five layer icons, drawn as line art: the gate (L1), the radar (L2), the
/// sentry (L3), the lens (L4) and the beacon (L5).
///
/// One family, one discipline: every stroke in the set is [_stroke] wide with
/// round caps and round joins, every icon is drawn in the same 20 px box
/// ([AppIconSize.sm]) inside the same rounded tile, and none of them moves.
/// They are the card icons — the identity the five-card spec once drew as
/// floating emblems above the plates, redrawn to sit *in* the panel they
/// belong to — and they read at the size a card header holds, because that is
/// the only size a card header has.
///
/// The tone is the layer's state colour ([AppColors.healthColor] through the
/// caller), so an idle layer's icon is a quiet one and an active layer's
/// carries the hue its state word prints; the state chip beside the name is
/// the word, so colour is never the only signal.
///
/// The depth cue is spent the same way a plate spends it: on the ink's ground
/// (`Color.lerp` toward the page behind), never as an `Opacity` over it. It is
/// read by the tile and handed to the painter, because a painter has no
/// context to inherit with.
enum AppLayerIcon { gate, radar, sentry, lens, beacon }

/// The icon a layer id wears — `L1` through `L5`, in the order the packs, the
/// rail and the routes name them. Shared so a card and a test read one table.
AppLayerIcon appLayerIconOf(String id) => switch (id) {
      'L1' => AppLayerIcon.gate,
      'L2' => AppLayerIcon.radar,
      'L3' => AppLayerIcon.sentry,
      'L4' => AppLayerIcon.lens,
      _ => AppLayerIcon.beacon,
    };

/// One stroke weight for the whole set: heavy enough to survive the tile's
/// ground at a glance, light enough that five of them in a column read as a
/// family rather than five badges.
const double _stroke = 1.4;

/// The icon's ink levels. Primary strokes carry the shape; the middle level is
/// the detail each icon is allowed; the faint one is the ground a shape stands
/// on (the gate's threshold, the beacon's far ring).
const double _inkStrong = 0.9;
const double _inkMid = 0.55;
const double _inkFaint = 0.32;

/// The rounded tile a layer icon sits in, at the head of its card.
///
/// The ground is the palette's raised token, sunk toward the page by the same
/// depth cue the plate around it is sunk by — so a far plate's tile recedes
/// with the plate and a card's tile sits still. The icon inside is drawn in
/// the layer's state tone; the tile stays neutral, because the tone is
/// information and the tile is only the niche it sits in.
class AppLayerIconTile extends StatelessWidget {
  const AppLayerIconTile({
    super.key,
    required this.layer,
    required this.tone,
  });

  /// Which of the five icons to draw — [appLayerIconOf] maps a layer id.
  final AppLayerIcon layer;

  /// The layer's state colour, already resolved by the caller.
  final Color tone;

  @override
  Widget build(BuildContext context) {
    // The tile hugs its icon: one [AppSpace.xs] of niche on each side of the
    // 20 px drawing, the same arithmetic a badge spends on its label.
    final double side = AppIconSize.sm + AppSpace.xs * 2;
    final double loss = AppLayerDepthScope.of(context);
    return SizedBox(
      width: side,
      height: side,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Color.lerp(AppColors.surfaceRaised, AppColors.background, loss),
          borderRadius: AppRadius.borderSm,
        ),
        child: Center(
          child: CustomPaint(
            size: const Size.square(AppIconSize.sm),
            painter: switch (layer) {
              AppLayerIcon.gate => _GatePainter(tone: tone, loss: loss),
              AppLayerIcon.radar => _RadarPainter(tone: tone, loss: loss),
              AppLayerIcon.sentry => _SentryPainter(tone: tone, loss: loss),
              AppLayerIcon.lens => _LensPainter(tone: tone, loss: loss),
              AppLayerIcon.beacon => _BeaconPainter(tone: tone, loss: loss),
            },
          ),
        ),
      ),
    );
  }
}

/// The ink every painter draws with: the state tone, sunk toward the page by
/// the plate's own depth cue, at one of the three set levels, at the one
/// stroke weight, with the one corner language (round caps, round joins).
Paint _ink(Color tone, double loss, double level) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = _stroke
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round
  ..color = Color.lerp(tone, AppColors.background, loss)!
      .withValues(alpha: level);

/// A filled dot — the one solid each icon carries: the radar's pivot, the
/// sentry's pupil, the beacon's lamp. A dot is a point of attention, and one
/// per icon is what keeps the set line art.
Paint _dot(Color tone, double loss, double level) => Paint()
  ..style = PaintingStyle.fill
  ..color = Color.lerp(tone, AppColors.background, loss)!
      .withValues(alpha: level);

/// L1 — the gate: two posts on a threshold, a lintel over them, and the one
/// bar of the gate's own leaf. Straight strokes and a level lintel read as a
/// doorway, which is what the layer is: the doorway the machine's traffic
/// leaves through.
class _GatePainter extends CustomPainter {
  const _GatePainter({required this.tone, required this.loss});

  final Color tone;
  final double loss;

  @override
  void paint(Canvas canvas, Size size) {
    // The threshold, under the two posts: at the mid ink, because at the faint
    // level it vanished at 20 px and the gate read as a Roman numeral.
    canvas.drawLine(
      const Offset(4, 16.5),
      const Offset(16, 16.5),
      _ink(tone, loss, _inkMid),
    );
    // The posts, and the lintel that ties them.
    canvas.drawLine(
      const Offset(6.5, 16.5),
      const Offset(6.5, 4.5),
      _ink(tone, loss, _inkStrong),
    );
    canvas.drawLine(
      const Offset(13.5, 16.5),
      const Offset(13.5, 4.5),
      _ink(tone, loss, _inkStrong),
    );
    canvas.drawLine(
      const Offset(4, 4.5),
      const Offset(16, 4.5),
      _ink(tone, loss, _inkStrong),
    );
    // The leaf's bar, stopped short of the lintel: the opening it guards.
    canvas.drawLine(
      const Offset(10, 16.5),
      const Offset(10, 9.5),
      _ink(tone, loss, _inkMid),
    );
  }

  @override
  bool shouldRepaint(covariant _GatePainter old) =>
      old.tone != tone || old.loss != loss;
}

/// L2 — the radar: a round face, one radius swept out of it, and the pivot the
/// radius is seated on. The beam is a direction, not a wedge — the honest
/// shape for a layer whose figure is what it has blocked and which plots no
/// "attack" (no such feed exists).
class _RadarPainter extends CustomPainter {
  const _RadarPainter({required this.tone, required this.loss});

  final Color tone;
  final double loss;

  @override
  void paint(Canvas canvas, Size size) {
    const Offset centre = Offset(10, 11);
    // The face, and the beam at its quarter: the sweep's own angle at rest.
    canvas.drawCircle(centre, 6, _ink(tone, loss, _inkStrong));
    canvas.drawLine(
      centre,
      centre + const Offset(4.2, -4.2),
      _ink(tone, loss, _inkMid),
    );
    // The pivot the beam turns on.
    canvas.drawCircle(centre, 1.7, _dot(tone, loss, _inkStrong));
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) =>
      old.tone != tone || old.loss != loss;
}

/// L3 — the sentry: an eye. Two lids meeting at the corners and the pupil
/// between them; nothing about it is a tower or a badge, because what the
/// guard does is watch — instantly, when the kernel events are flowing.
class _SentryPainter extends CustomPainter {
  const _SentryPainter({required this.tone, required this.loss});

  final Color tone;
  final double loss;

  @override
  void paint(Canvas canvas, Size size) {
    const Offset left = Offset(3.5, 11);
    const Offset right = Offset(16.5, 11);
    final Path lid = Path()
      ..moveTo(left.dx, left.dy)
      ..quadraticBezierTo(10, 4.5, right.dx, right.dy)
      ..moveTo(left.dx, left.dy)
      ..quadraticBezierTo(10, 17.5, right.dx, right.dy);
    canvas.drawPath(lid, _ink(tone, loss, _inkStrong));
    canvas.drawCircle(const Offset(10, 11), 2.2, _dot(tone, loss, _inkStrong));
  }

  @override
  bool shouldRepaint(covariant _SentryPainter old) =>
      old.tone != tone || old.loss != loss;
}

/// L4 — the lens: a magnifier over a surface, with the scan's own chord inside
/// the glass. The handle leaves at the same round angle the set's other
/// diagonals do, so the five read as one hand's drawing.
class _LensPainter extends CustomPainter {
  const _LensPainter({required this.tone, required this.loss});

  final Color tone;
  final double loss;

  @override
  void paint(Canvas canvas, Size size) {
    const Offset centre = Offset(8.8, 8.8);
    // The glass, the chord the scan runs along, and the handle.
    canvas.drawCircle(centre, 5, _ink(tone, loss, _inkStrong));
    canvas.drawLine(
      const Offset(6.3, 10.4),
      const Offset(11.3, 10.4),
      _ink(tone, loss, _inkMid),
    );
    canvas.drawLine(
      const Offset(12.3, 12.3),
      const Offset(16.5, 16.5),
      _ink(tone, loss, _inkStrong),
    );
  }

  @override
  bool shouldRepaint(covariant _LensPainter old) =>
      old.tone != tone || old.loss != loss;
}

/// L5 — the beacon: a lamp on its foot, with two rings of light opening above
/// it. The rings stop short of a full circle, because a beacon announces
/// upward and outward — it is the correlator saying what it correlated.
class _BeaconPainter extends CustomPainter {
  const _BeaconPainter({required this.tone, required this.loss});

  final Color tone;
  final double loss;

  @override
  void paint(Canvas canvas, Size size) {
    const Offset lamp = Offset(10, 13.5);
    // The foot the lamp stands on.
    canvas.drawLine(
      const Offset(6, 17),
      const Offset(14, 17),
      _ink(tone, loss, _inkFaint),
    );
    // The lamp, and the two rings it throws.
    canvas.drawCircle(lamp, 1.8, _dot(tone, loss, _inkStrong));
    canvas.drawArc(
      Rect.fromCircle(center: lamp, radius: 4.5),
      _fromDegrees(195),
      _fromDegrees(150),
      false,
      _ink(tone, loss, _inkMid),
    );
    canvas.drawArc(
      Rect.fromCircle(center: lamp, radius: 7.5),
      _fromDegrees(205),
      _fromDegrees(130),
      false,
      _ink(tone, loss, _inkFaint),
    );
  }

  /// Degrees clockwise from +x, the screen's y pointing down — the top half of
  /// a circle is 180°..360°.
  static double _fromDegrees(double degrees) => degrees * math.pi / 180;

  @override
  bool shouldRepaint(covariant _BeaconPainter old) =>
      old.tone != tone || old.loss != loss;
}
