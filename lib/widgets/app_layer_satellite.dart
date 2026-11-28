import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';

import 'app_layer_depth.dart';
import 'app_layer_strata.dart';

/// 132 × 30 px — the rig that marks the L1 plate: two solar wings, a mast, a dish
/// and the beacon at its focus.
///
/// As wide as the wings reach and no wider, so it stands on the plate's own top
/// edge without reaching past the plate's ends. Fixed rather than scaled with the
/// reader's text: it is a drawing, not a line of text, and the plate under it is
/// what carries the words.
const double _rigWidth = 132;
const double _rigHeight = 30;

/// The rig's inks, all of them the plate's own tone: [_hullInk] for the mast, the
/// strut and the panels' edges, [_panelInk] for the cells inside them, [_dishInk]
/// for the dish, and [_beaconInk] for the dot at its focus — the share the wire
/// carries at its port, so the two ends of one wire match.
const double _hullInk = 0.30;
const double _panelInk = 0.22;
const double _dishInk = 0.50;
const double _beaconInk = 0.55;

/// The wash the panels are filled with: a wing is read by its cells and its edge,
/// and a solid fill at this size would be a block, not a panel.
const double _panelFill = 0.08;

/// The beacon's own light, a halo at its centre.
const double _haloInk = 0.14;

/// An L1 plate in its harness: a satellite above it, in the plate's tone.
///
/// Only the first stratum gets one. L1 is the layer the other four name when they
/// report and the one whose own report the shield answers first, so on a ring of
/// five plates it is the plate the composition may not leave anonymous. The rig is
/// the *shape* of that, not a badge: two wings and a dish are read as one object at
/// a glance, where a word or a colour the plate does not otherwise carry would be a
/// claim about the layer's standing — and the ring only says what the plates say
/// themselves.
///
/// The rig stands above the plate with a spacer of its own height below, so the
/// plate is what the track runs through: the ring is rigid, and the L1 node may not
/// sit a rig's height out of line with the other four.
class AppLayerSatellite extends StatelessWidget {
  const AppLayerSatellite({
    super.key,
    required this.stratum,
    required this.tone,
    this.pace = 0,
  });

  /// The layer to draw — handed straight to [AppStratumPlate], since this widget
  /// adds a harness and nothing else.
  final AppStratum stratum;

  /// The plate's tone. [AppStratumPlate] paints the plate with it; the rig is drawn
  /// in it too, at the inks above.
  final Color tone;

  /// The share of this link's own nominal capacity the last measured rate used
  /// (0..1) - the beacon's halo is the one thing it moves, and it moves no
  /// geometry. Zero is a resting link, and the default, because a rate exists
  /// only from a second read on.
  final double pace;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _Rig(tone: tone, pace: pace),
        AppStratumPlate(stratum: stratum),
        // Nothing, at the rig's height: the plate — not the rig — is what is centred
        // on its point on the track.
        const SizedBox(height: _rigHeight),
      ],
    );
  }
}

/// The rig's own widget, because the ring's cue changes every frame.
///
/// The cue is read here rather than in [AppLayerSatellite.build], so that what the lap
/// rebuilds is this box and nothing under it: a build of the satellite's own would hand
/// [AppStratumPlate] a new widget every frame, and the plate under the rig is the one
/// plate the lap may not rebuild — it is the same plate for the whole lap, at every
/// depth. What the cue does to the rig is the same thing it does to a plate's ground:
/// its tone moves toward the page, so a rig on the far side recedes with the plate it
/// stands on while the words on that plate stay at full ink.
class _Rig extends StatelessWidget {
  const _Rig({required this.tone, required this.pace});

  final Color tone;

  /// The measured utilization, painted into the beacon's halo - see
  /// [_RigPainter.pace].
  final double pace;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: _rigWidth,
    height: _rigHeight,
    child: CustomPaint(
      painter: _RigPainter(tone: tone, loss: AppLayerDepthScope.of(context), pace: pace),
    ),
  );
}

/// The rig: two solar wings on a mast, a dish at its head, a beacon at its focus.
///
/// Drawn rather than assembled out of boxes, because at this size a wing is a
/// slanted panel with cells in it: a wing that is a rectangle reads as a bar chart's
/// bar. The dish is the one ∪ in the drawing and the beacon the one round dot, which
/// is what lets four hairlines and two washes be read as a satellite rather than as
/// a diagram.
class _RigPainter extends CustomPainter {
  const _RigPainter({required this.tone, required this.loss, required this.pace});

  final Color tone;

  /// How far the node has been set back on the ring — see [AppLayerDepthScope].
  final double loss;

  /// The measured utilization (0..1), from the same reading the rate text came
  /// from. It moves the beacon's halo, and nothing's geometry: a busier link is
  /// a brighter beacon, not a bigger satellite.
  final double pace;

  @override
  void paint(Canvas canvas, Size size) {
    // One cue for the whole rig: the tone itself moves toward the page while each
    // part keeps its own share of ink.
    final Color cued = Color.lerp(tone, AppColors.background, loss)!;
    Paint ink(double share, [double width = 1]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = cued.withValues(alpha: share);

    final double cx = size.width / 2;
    final double base = size.height; // the plate's own top edge
    const double wingTop = 12;
    const double wingBottom = 24;
    const double wingInner = 13;
    const double wingOuter = 57;
    const double slant = 3; // the outer end sits lower: the panel is seen at an angle
    const double dishCentre = 10;
    const double dishRadius = 6;
    const double strut = (wingTop + wingBottom) / 2;
    const double beacon = 4;

    // The beacon's halo, under everything: the rig's light lands on the dish.
    // Its brightness is the one thing the measured utilization moves - the link
    // working is the beacon working, and no part of the drawing grows for it.
    canvas.drawCircle(
      Offset(cx, beacon),
      3.4,
      Paint()..color = cued.withValues(alpha: _haloInk + pace * 0.36),
    );

    // The mast, from the dish's seat down to the plate, through the strut.
    canvas.drawLine(
      Offset(cx, dishCentre + dishRadius),
      Offset(cx, base),
      ink(_hullInk, 1.5),
    );
    // The strut the wings hang on, and the wings themselves.
    canvas.drawLine(Offset(cx - wingInner, strut), Offset(cx + wingInner, strut),
        ink(_hullInk));
    for (final double side in <double>[-1, 1]) {
      final double inner = cx + side * wingInner;
      final double outer = cx + side * wingOuter;
      final Path panel = Path()
        ..moveTo(outer, wingTop + slant)
        ..lineTo(inner, wingTop)
        ..lineTo(inner, wingBottom)
        ..lineTo(outer, wingBottom - slant)
        ..close();
      canvas.drawPath(panel, Paint()..color = cued.withValues(alpha: _panelFill));
      canvas.drawPath(panel, ink(_hullInk));
      // The cells: three seams across the panel, following its slant.
      for (final double f in <double>[0.25, 0.5, 0.75]) {
        final double x = inner + (outer - inner) * f;
        canvas.drawLine(
          Offset(x, wingTop + slant * f),
          Offset(x, wingBottom - slant * f),
          ink(_panelInk, 0.8),
        );
      }
    }

    // The dish, opening upward away from the body, on its feed.
    canvas.drawArc(
      Rect.fromCircle(center: Offset(cx, dishCentre), radius: dishRadius),
      0,
      math.pi,
      false,
      ink(_dishInk, 1.2),
    );
    canvas.drawLine(Offset(cx, dishCentre), Offset(cx, beacon + 1.2), ink(_hullInk));
    canvas.drawCircle(
      Offset(cx, beacon),
      1.6,
      Paint()..color = cued.withValues(alpha: _beaconInk),
    );
  }

  @override
  bool shouldRepaint(_RigPainter oldDelegate) =>
      oldDelegate.tone != tone || oldDelegate.loss != loss;
}
