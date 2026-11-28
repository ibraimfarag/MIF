import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';

import 'app_layer_depth.dart';

/// The four emblems that sit above their plates on the ring: L2's radar, L3's
/// sentry, L4's lens and L5's beacon (L1 wears the rig, `app_layer_satellite`).
///
/// Every emblem is drawn in one 132 × 30 band - the rig's own footprint - in the
/// plate's tone, and moves as a phase of the aura's one loop, read at paint time
/// through [AppLayerDepthScope], so the lap rebuilds the emblem's own box and
/// never the plate under it (D-062/D-065/D-068). The figures a plate announces
/// are the engine's own (the blocked-domain count, the guard's rules, the scan
/// schedule, the incident list); these drawings are the *shape* of each layer,
/// and none of them invents a figure.

/// The band every emblem is drawn in: the rig's own footprint, so the five nodes
/// on the ring are balanced alike around their plates.
const double appLayerMarkWidth = 132;
const double appLayerMarkHeight = 30;

/// How many times the aura's own loop turns while the ring makes one lap: the
/// lap is thirty aura cycles exactly, so a sweep that runs once per aura cycle
/// runs thirty times per lap.
const int auraCyclesPerLap = 30;

/// The radar beam's position at [lapPhase] (0..1), in turns - the beam sweeps
/// once per aura cycle, so a turn takes about four seconds and reads as
/// sweeping, not as flickering. Pure so the tests hold it.
double radarBeamTurns(double lapPhase) {
  final double t = lapPhase * auraCyclesPerLap;
  return t - t.floorToDouble();
}

/// A slow breath at [lapPhase] (0..1), peaking half-way through the lap. Pure so
/// the tests hold it; the sentry's eye and the beacon's glow share it.
double breathAt(double lapPhase) => 0.5 + 0.5 * math.cos(2 * math.pi * lapPhase);

/// Where the scanning line has reached at [lapPhase] (0..1): out and back, so
/// the line crosses the surface and returns. Pure so the tests hold it.
double scanReachAt(double lapPhase) {
  // Out and back: the beam reaches the far end at exactly half the lap, and
  // returns along the same track. The doubled phase is the triangle itself, so
  // no fractional wrap can fold the return into the rise.
  final double x = lapPhase * 2;
  return x <= 1 ? x : 2 - x;
}

/// L2's radar: a dome over the plate, a range ring inside it, and the beam
/// sweeping the dome's open half. The beam is the layer's clock; the figure the
/// plate announces is the blocked-domain count, and nothing is plotted as an
/// "attack" - no such feed exists.
class AppLayerRadar extends StatelessWidget {
  const AppLayerRadar({super.key, required this.tone, required this.running});

  final Color tone;

  /// Whether this layer is actually on. The emblem draws the same shape either
  /// way - what changes is the motion - because a moving radar over a stopped
  /// layer would be claiming work nobody did.
  final bool running;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: appLayerMarkWidth,
        height: appLayerMarkHeight,
        child: CustomPaint(
          painter: _RadarPainter(
            tone: tone,
            loss: AppLayerDepthScope.of(context),
            phase: AppLayerDepthScope.phaseOf(context),
            running: running,
          ),
        ),
      );
}

/// L3's sentry: a tower whose eye breathes once per lap. The eye's ink is the
/// pulse; nothing about the tower moves.
class AppLayerSentry extends StatelessWidget {
  const AppLayerSentry({super.key, required this.tone, required this.running});

  final Color tone;

  /// Whether this layer is actually on - see [AppLayerRadar.running].
  final bool running;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: appLayerMarkWidth,
        height: appLayerMarkHeight,
        child: CustomPaint(
          painter: _SentryPainter(
            tone: tone,
            loss: AppLayerDepthScope.of(context),
            phase: AppLayerDepthScope.phaseOf(context),
            running: running,
          ),
        ),
      );
}

/// L4's lens: a surface the scan runs along, with the beam crossing it and a
/// faint band travelling with the beam, out and back over the lap.
class AppLayerLens extends StatelessWidget {
  const AppLayerLens({super.key, required this.tone, required this.running});

  final Color tone;

  /// Whether this layer is actually on - see [AppLayerRadar.running].
  final bool running;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: appLayerMarkWidth,
        height: appLayerMarkHeight,
        child: CustomPaint(
          painter: _LensPainter(
            tone: tone,
            loss: AppLayerDepthScope.of(context),
            phase: AppLayerDepthScope.phaseOf(context),
            running: running,
          ),
        ),
      );
}

/// L5's beacon: a mast whose lamp and glow breathe once per lap.
class AppLayerBeacon extends StatelessWidget {
  const AppLayerBeacon({super.key, required this.tone, required this.running});

  final Color tone;

  /// Whether this layer is actually on - see [AppLayerRadar.running].
  final bool running;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: appLayerMarkWidth,
        height: appLayerMarkHeight,
        child: CustomPaint(
          painter: _BeaconPainter(
            tone: tone,
            loss: AppLayerDepthScope.of(context),
            phase: AppLayerDepthScope.phaseOf(context),
            running: running,
          ),
        ),
      );
}

/// L2's face: a half-disc standing on the plate, a range ring inside it, and the
/// beam sweeping the disc's open half.
class _RadarPainter extends CustomPainter {
  const _RadarPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;
  final double phase;

  /// The motion terms below are multiplied by this, so a stopped layer's emblem
  /// holds its beam instead of sweeping.
  final bool running;

  @override
  void paint(Canvas canvas, Size size) {
    final Color cued = Color.lerp(tone, AppColors.background, loss)!;
    Paint ink(double share, [double width = 1]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = cued.withValues(alpha: share);

    final Offset centre = Offset(size.width / 2, size.height - 4);
    const double radius = 18;

    // The face: the dome's outline and one range ring inside it.
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius),
      math.pi,
      math.pi,
      false,
      ink(0.35, 1.2),
    );
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius * 0.55),
      math.pi,
      math.pi,
      false,
      ink(0.18),
    );

    // The beam: one radius, at the angle the lap phase gives it. A line rather
    // than a fan, because a fan that wide would read as a wedge of light rather
    // than as a direction being swept.
    final double angle = math.pi + radarBeamTurns(running ? phase : 0) * math.pi;
    canvas.drawLine(
      centre,
      centre + Offset(math.cos(angle) * radius, math.sin(angle) * radius),
      ink(0.55, 1.4),
    );

    // The pivot, where the beam is seated.
    canvas.drawCircle(centre, 2, Paint()..color = cued.withValues(alpha: 0.6));
  }

  @override
  bool shouldRepaint(covariant _RadarPainter old) =>
      old.tone != tone || old.loss != loss || old.phase != phase;
}

/// L3's tower: a tapered column, a crown of ticks, and the eye breathing at its
/// head. The eye's ink is the pulse; nothing about the tower moves.
class _SentryPainter extends CustomPainter {
  const _SentryPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;
  final double phase;

  /// The motion terms below are multiplied by this - see [_RadarPainter.running].
  final bool running;

  @override
  void paint(Canvas canvas, Size size) {
    final Color cued = Color.lerp(tone, AppColors.background, loss)!;
    Paint ink(double share, [double width = 1]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = cued.withValues(alpha: share);

    final double cx = size.width / 2;
    final double base = size.height;
    final double shoulder = size.height - 12;
    final double head = 8;

    // The column: wider at the ground, a tower rather than a pole.
    final Path column = Path()
      ..moveTo(cx - 9, base)
      ..lineTo(cx - 5.5, shoulder)
      ..lineTo(cx + 5.5, shoulder)
      ..lineTo(cx + 9, base)
      ..close();
    canvas.drawPath(
        column, Paint()..color = cued.withValues(alpha: 0.10 + 0.14 * (1 - loss)));
    canvas.drawPath(column, ink(0.30));

    // The crown: three ticks, a crenellation rather than a decoration.
    for (final double dx in <double>[-5, 0, 5]) {
      canvas.drawLine(
        Offset(cx + dx, shoulder),
        Offset(cx + dx, shoulder - 4),
        ink(0.30),
      );
    }

    // The eye, at the head: its ink breathes with the lap. A guard that is
    // watching is the eye being lit; a layer that is off stays dark (the plate's
    // own word says which is which).
    final double breath = running ? breathAt(phase) : 0;
    canvas.drawCircle(
      Offset(cx, head - 2),
      2.6,
      Paint()..color = cued.withValues(alpha: 0.20 + 0.35 * breath),
    );
    canvas.drawCircle(
      Offset(cx, head - 2),
      1.1,
      ink(0.55 + 0.30 * breath, 1.2),
    );
  }

  @override
  bool shouldRepaint(covariant _SentryPainter old) =>
      old.tone != tone || old.loss != loss || old.phase != phase;
}

/// L4's lens: a surface the scan runs along, with the beam crossing it and a
/// faint band travelling with the beam.
class _LensPainter extends CustomPainter {
  const _LensPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;
  final double phase;

  /// The motion terms below are multiplied by this - see [_RadarPainter.running].
  final bool running;

  @override
  void paint(Canvas canvas, Size size) {
    final Color cued = Color.lerp(tone, AppColors.background, loss)!;
    Paint ink(double share, [double width = 1]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = cued.withValues(alpha: share);

    final double left = size.width * 0.14;
    final double right = size.width * 0.86;
    final double midY = size.height / 2;

    // The surface: one line, the scan's track, with a start tick at its left.
    canvas.drawLine(Offset(left, midY), Offset(right, midY), ink(0.30));
    canvas.drawLine(Offset(left, midY - 3), Offset(left, midY + 3), ink(0.35));

    // The beam: where the scan has reached, out and back over the lap - and the
    // beam moves only while the layer is actually on. A stopped scanner's beam
    // rests at the start; it does not sweep a scan nobody ran.
    final double x = running
        ? left + (right - left) * scanReachAt(phase)
        : left;
    canvas.drawLine(
      Offset(x, midY - 5),
      Offset(x, midY + 5),
      ink(0.55, 1.4),
    );
  }

  @override
  bool shouldRepaint(covariant _LensPainter old) =>
      old.tone != tone || old.loss != loss || old.phase != phase;
}

/// L5's beacon: a mast with a lamp whose glow breathes once per lap. The lamp is
/// the one round light in the set, so it reads as a light rather than a dot.
class _BeaconPainter extends CustomPainter {
  const _BeaconPainter({
    required this.tone,
    required this.loss,
    required this.phase,
    required this.running,
  });

  final Color tone;
  final double loss;
  final double phase;

  /// The motion terms below are multiplied by this - see [_RadarPainter.running].
  final bool running;

  @override
  void paint(Canvas canvas, Size size) {
    final Color cued = Color.lerp(tone, AppColors.background, loss)!;
    Paint ink(double share, [double width = 1]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = cued.withValues(alpha: share);

    final double cx = size.width / 2;
    final double base = size.height;
    final double lampY = 8;
    final double breath = running ? breathAt(phase) : 0;

    // The mast, leaning the way a command-post mast leans, and its foot.
    canvas.drawLine(
      Offset(cx - 6, base),
      Offset(cx + 3, lampY),
      ink(0.30, 1.5),
    );
    canvas.drawCircle(Offset(cx - 6, base), 1.6, ink(0.35));

    // The lamp and its glow: the glow is the announcement, and it breathes.
    canvas.drawCircle(
      Offset(cx + 3, lampY),
      3 + 2.5 * breath,
      Paint()..color = cued.withValues(alpha: 0.10 + 0.22 * breath),
    );
    canvas.drawCircle(
      Offset(cx + 3, lampY),
      2,
      Paint()..color = cued.withValues(alpha: 0.35 + 0.35 * breath),
    );
  }

  @override
  bool shouldRepaint(covariant _BeaconPainter old) =>
      old.tone != tone || old.loss != loss || old.phase != phase;
}
