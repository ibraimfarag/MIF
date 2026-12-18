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
/// ([AppIconSize.sm]) inside the same rounded tile, and each icon carries one
/// moving element — no more. They are the card icons — the identity the
/// five-card spec once drew as floating emblems above the plates, redrawn to
/// sit *in* the panel they belong to — and they read at the size a card header
/// holds, because that is the only size a card header has.
///
/// **The one thing that moves.** Each icon has exactly one moving element, and
/// it is a phase of the shared clock, never a ticker of its own (D-062/D-065):
/// the ring's lap publishes its phase through [AppLayerDepthScope.phaseOf], the
/// tile reads it at paint time, and the painter places the moving element as a
/// pure function of that phase — so a still frame is exactly phase 0, which is
/// the pose each icon was drawn in. The radar sweeps its face once an aura
/// cycle ([radarSweepAt], thirty cycles to a lap) and the gate's leaf slides
/// with it — the two layers whose work is traffic, checking in the loop's own
/// rhythm; the sentry's pupil, the lens's scan and the beacon's rings breathe
/// once per lap, the slower life of the layers that watch. All five stand
/// still when the layer they belong to is not running: a sweeping radar over a
/// stopped layer claims work nobody did, so the plate hands down whether the
/// layer's own state word says it is working (`appLayerMoving`), and the
/// motion terms are drawn behind that gate. Outside a ring there is no lap and
/// no clock, so a card in the stacked list holds the rest pose; with
/// [AppAura.looping] off — the suites and the captures — the whole set is
/// still at phase 0, which is the pose it was approved in.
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

/// Thirty — how many of the aura's cycles one lap of the ring is
/// (`AppOrbit.revolution` is thirty [AppAura.period]s exactly; the orbit test
/// holds the tokens to it). The radar and the gate fold the lap phase down to
/// the current cycle with [auraPhaseAt], so their rhythm follows the tokens
/// instead of carrying its own clock.
const int auraCyclesPerLap = 30;

/// Where the lap's current aura cycle stands (0..1) at [lapPhase] (0..1): the
/// lap phase folded down by [auraCyclesPerLap], so one value of it is one
/// breath of the hero's light — about four seconds. Pure so the tests hold it.
double auraPhaseAt(double lapPhase) {
  final double t = lapPhase * auraCyclesPerLap;
  return t - t.floorToDouble();
}

/// Where the scan's out-and-back has reached at [phase] (0..1): out to the far
/// end at exactly half, and back along the same track. Pure so the tests hold
/// it; the lens's chord rides it over the lap and the gate's leaf over an aura
/// cycle.
double scanReachAt(double phase) {
  // Out and back: the doubled phase is the triangle itself, so no fractional
  // wrap can fold the return into the rise.
  final double x = phase * 2;
  return x <= 1 ? x : 2 - x;
}

/// How many turns of the face the radar's beam has swept at [lapPhase] — one
/// sweep per aura cycle, so a turn takes about four seconds and reads as
/// sweeping, not flickering. Zero when the layer is not running: a sweeping
/// radar over a stopped layer claims work nobody did. Pure so the tests hold
/// it.
double radarSweepAt(double lapPhase, {required bool running}) =>
    running ? auraPhaseAt(lapPhase) : 0;

/// How far the gate's leaf has slid at [lapPhase], 0..1 of its few pixels —
/// out and back once an aura cycle, the gate checking. Zero when the layer is
/// not running, for the same honesty as the radar's. Pure so the tests hold it.
double gateSlideAt(double lapPhase, {required bool running}) =>
    running ? scanReachAt(auraPhaseAt(lapPhase)) : 0;

/// A slow breath at [lapPhase] (0..1), one per lap: 0 at the rest pose the
/// icons were drawn in, full half-way through the lap, and back. Zero when the
/// layer is not running. The sentry's pupil and the beacon's rings share it.
/// Pure so the tests hold it.
double breathAt(double lapPhase, {required bool running}) => running
    ? 0.5 - 0.5 * math.cos(2 * math.pi * lapPhase)
    : 0;

/// Where the lens's scan has reached at [lapPhase], 0..1 of its travel across
/// the glass and back over the lap. Zero when the layer is not running — a
/// stopped scanner's chord rests; it does not sweep a scan nobody ran. Pure so
/// the tests hold it.
double lensScanAt(double lapPhase, {required bool running}) =>
    running ? scanReachAt(lapPhase) : 0;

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
    this.running = false,
  });

  /// Which of the five icons to draw — [appLayerIconOf] maps a layer id.
  final AppLayerIcon layer;

  /// The layer's state colour, already resolved by the caller.
  final Color tone;

  /// Whether this layer's own state word says it is working — the gate the
  /// icon's motion is drawn behind (D-070). The plate derives it with
  /// [appLayerMoving]; the default is the rest pose, because a caller that
  /// forgot the flag must not get an icon animating work nobody did — the safe
  /// failure is the still one.
  final bool running;

  @override
  Widget build(BuildContext context) {
    // The tile hugs its icon: one [AppSpace.xs] of niche on each side of the
    // 20 px drawing, the same arithmetic a badge spends on its label.
    final double side = AppIconSize.sm + AppSpace.xs * 2;
    final double loss = AppLayerDepthScope.of(context);
    final double phase = AppLayerDepthScope.phaseOf(context);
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
              AppLayerIcon.gate => _GatePainter(
                  tone: tone,
                  loss: loss,
                  phase: phase,
                  running: running,
                ),
              AppLayerIcon.radar => _RadarPainter(
                  tone: tone,
                  loss: loss,
                  phase: phase,
                  running: running,
                ),
              AppLayerIcon.sentry => _SentryPainter(
                  tone: tone,
                  loss: loss,
                  phase: phase,
                  running: running,
                ),
              AppLayerIcon.lens => _LensPainter(
                  tone: tone,
                  loss: loss,
                  phase: phase,
                  running: running,
                ),
              AppLayerIcon.beacon => _BeaconPainter(
                  tone: tone,
                  loss: loss,
                  phase: phase,
                  running: running,
                ),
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
///
/// The leaf's bar slides a few pixels toward its post and back, once an aura
/// cycle — the gate checking what passes. Nothing else in it moves.
class _GatePainter extends CustomPainter {
  const _GatePainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;

  /// The ring's lap phase, read through the tile. Only the leaf's bar spends
  /// it; everything else is drawn where it was approved.
  final double phase;

  /// The layer's own word for whether it is working — see [radarSweepAt].
  final bool running;

  /// How many pixels the leaf may slide: a few, at 20 px — enough to read as a
  /// leaf moving in its frame, never enough to reach the post it guards with.
  static const double _slide = 2;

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
    // The leaf's bar, stopped short of the lintel: the opening it guards. It
    // slides toward its post and back — at rest it sits mid-frame, which is
    // the pose the icon was drawn and approved in.
    final double x = 10 + _slide * gateSlideAt(phase, running: running);
    canvas.drawLine(
      Offset(x, 16.5),
      Offset(x, 9.5),
      _ink(tone, loss, _inkMid),
    );
  }

  @override
  bool shouldRepaint(covariant _GatePainter old) =>
      old.tone != tone ||
      old.loss != loss ||
      old.phase != phase ||
      old.running != running;
}

/// L2 — the radar: a round face, one radius swept out of it, and the pivot the
/// radius is seated on. The beam is a direction, not a wedge — the honest
/// shape for a layer whose figure is what it has blocked and which plots no
/// "attack" (no such feed exists).
///
/// The beam is the one thing that moves: it sweeps the face once an aura
/// cycle ([radarSweepAt]), from the rest angle the icon was drawn at, and
/// holds that angle when the layer is not running.
class _RadarPainter extends CustomPainter {
  const _RadarPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;

  /// The ring's lap phase, read through the tile — see [_GatePainter.phase].
  final double phase;

  /// The layer's own word for whether it is working — see [radarSweepAt].
  final bool running;

  @override
  void paint(Canvas canvas, Size size) {
    const Offset centre = Offset(10, 11);
    // The face, and the beam at the angle the lap gives it: at rest that is
    // the quarter angle the icon was drawn at, and running it adds the sweep.
    canvas.drawCircle(centre, 6, _ink(tone, loss, _inkStrong));
    const double restAngle = -math.pi / 4;
    final double angle =
        restAngle + 2 * math.pi * radarSweepAt(phase, running: running);
    // The beam's length is the one the rest pose drew (to just inside the
    // rim), so the sweep turns a spoke and never stretches one.
    const double beam = 5.94;
    canvas.drawLine(
      centre,
      centre + Offset(math.cos(angle) * beam, math.sin(angle) * beam),
      _ink(tone, loss, _inkMid),
    );
    // The pivot the beam turns on.
    canvas.drawCircle(centre, 1.7, _dot(tone, loss, _inkStrong));
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) =>
      old.tone != tone ||
      old.loss != loss ||
      old.phase != phase ||
      old.running != running;
}

/// L3 — the sentry: an eye. Two lids meeting at the corners and the pupil
/// between them; nothing about it is a tower or a badge, because what the
/// guard does is watch — instantly, when the kernel events are flowing.
///
/// The pupil is the one thing that moves: its radius and ink breathe once per
/// lap ([breathAt]) — a watcher's slow focus, not a blink.
class _SentryPainter extends CustomPainter {
  const _SentryPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;

  /// The ring's lap phase, read through the tile — see [_GatePainter.phase].
  final double phase;

  /// The layer's own word for whether it is working — see [breathAt].
  final bool running;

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
    // The pupil, breathing in size and ink around the radius it was drawn at. The
    // breath is a whole lap long, so its peak has to be worth watching for: a
    // hair's change reads as a still drawing until the hand takes the ring and
    // drives it fast, which is why the amplitude is what it is rather than a
    // subtlety nobody sees (D-071).
    final double breath = breathAt(phase, running: running);
    canvas.drawCircle(
      const Offset(10, 11),
      2.2 + 1.0 * breath,
      _dot(tone, loss, math.min(_inkStrong + 0.1 * breath, 1)),
    );
  }

  @override
  bool shouldRepaint(covariant _SentryPainter old) =>
      old.tone != tone ||
      old.loss != loss ||
      old.phase != phase ||
      old.running != running;
}

/// L4 — the lens: a magnifier over a surface, with the scan's own chord inside
/// the glass. The handle leaves at the same round angle the set's other
/// diagonals do, so the five read as one hand's drawing.
///
/// The chord is the one thing that moves: it slides across the glass and back
/// over the lap ([lensScanAt]), from the line it was drawn at up to the glass's
/// far rim — clipped to the glass, so it reads as a scan arriving at the edge
/// and never a line escaping it.
class _LensPainter extends CustomPainter {
  const _LensPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;

  /// The ring's lap phase, read through the tile — see [_GatePainter.phase].
  final double phase;

  /// The layer's own word for whether it is working — see [lensScanAt].
  final bool running;

  /// The glass, as drawn: centre and radius in the 20 px box.
  static const Offset _glassCentre = Offset(8.8, 8.8);
  static const double _glassRadius = 5;

  /// Where the chord rests (the line the icon was drawn with) and where the
  /// far rim sits — the travel the scan covers out and back over the lap. The
  /// rim value is a hair inside the tangent, so at the far end the chord is a
  /// short run against the glass's own edge rather than a point.
  static const double _restY = 10.4;
  static const double _farY = 3.95;

  @override
  void paint(Canvas canvas, Size size) {
    // The glass, and the handle.
    canvas.drawCircle(_glassCentre, _glassRadius, _ink(tone, loss, _inkStrong));
    canvas.drawLine(
      const Offset(12.3, 12.3),
      const Offset(16.5, 16.5),
      _ink(tone, loss, _inkStrong),
    );
    // The chord, riding the scan out and back — clipped to the glass so its
    // ends are always *of* the glass, shrinking onto the rim as it arrives.
    final double y =
        _restY - (_restY - _farY) * lensScanAt(phase, running: running);
    canvas.save();
    canvas.clipPath(
      Path()
        ..addOval(Rect.fromCircle(center: _glassCentre, radius: _glassRadius)),
    );
    canvas.drawLine(
      Offset(6.3, y),
      Offset(11.3, y),
      _ink(tone, loss, _inkMid),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LensPainter old) =>
      old.tone != tone ||
      old.loss != loss ||
      old.phase != phase ||
      old.running != running;
}

/// L5 — the beacon: a lamp on its foot, with two rings of light opening above
/// it. The rings stop short of a full circle, because a beacon announces
/// upward and outward — it is the correlator saying what it correlated.
///
/// The rings are the one thing that move: radius and ink breathe outward once
/// per lap ([breathAt]) around the openings they were drawn at.
class _BeaconPainter extends CustomPainter {
  const _BeaconPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;

  /// The ring's lap phase, read through the tile — see [_GatePainter.phase].
  final double phase;

  /// The layer's own word for whether it is working — see [breathAt].
  final bool running;

  @override
  void paint(Canvas canvas, Size size) {
    const Offset lamp = Offset(10, 13.5);
    // The foot the lamp stands on.
    canvas.drawLine(
      const Offset(6, 17),
      const Offset(14, 17),
      _ink(tone, loss, _inkFaint),
    );
    // The lamp, and the two rings it throws — breathing outward in radius and
    // ink around the sizes they were drawn at. A lap-long breath at 20 px is only
    // a pixel of radius at its peak, so the throw is given the width it needs to
    // read as a wave rather than a still pair of arcs (D-071).
    canvas.drawCircle(lamp, 1.8, _dot(tone, loss, _inkStrong));
    final double breath = breathAt(phase, running: running);
    canvas.drawArc(
      Rect.fromCircle(center: lamp, radius: 4.5 + 1.7 * breath),
      _fromDegrees(195),
      _fromDegrees(150),
      false,
      _ink(tone, loss, math.min(_inkMid + 0.25 * breath, 1)),
    );
    canvas.drawArc(
      Rect.fromCircle(center: lamp, radius: 7.5 + 1.9 * breath),
      _fromDegrees(205),
      _fromDegrees(130),
      false,
      _ink(tone, loss, math.min(_inkFaint + 0.28 * breath, 1)),
    );
  }

  /// Degrees clockwise from +x, the screen's y pointing down — the top half of
  /// a circle is 180°..360°.
  static double _fromDegrees(double degrees) => degrees * math.pi / 180;

  @override
  bool shouldRepaint(covariant _BeaconPainter old) =>
      old.tone != tone ||
      old.loss != loss ||
      old.phase != phase ||
      old.running != running;
}
