import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/app_text.dart';

/// Where the motes sit in a hero, as fractions of its box.
///
/// A fixed field rather than a scatter from `Random()`: decoration has no news
/// to deliver, so it must never be the reason two runs of the same screen
/// differ — in a diff, in a screenshot, or in a golden.
const List<Offset> _moteField = <Offset>[
  Offset(0.16, 0.20),
  Offset(0.26, 0.74),
  Offset(0.44, 0.11),
  Offset(0.58, 0.86),
  Offset(0.72, 0.30),
  Offset(0.84, 0.62),
  Offset(0.90, 0.16),
];

/// Ambient depth behind a hero: a glow, two counter-tilted orbit rings and a
/// field of motes, each drifting its own distance as the pointer crosses them.
///
/// **No ticker.** A perpetual `AnimationController` would look identical in a
/// screenshot and still be wrong twice over: it hangs every `pumpAndSettle()` in
/// the suite, and it hands each QA capture a different phase (`qa/ui/harness.dart`
/// settles by pumping a fixed 150 ms). So the pointer is the clock — a thing the
/// user is doing anyway — plus one entrance that runs once and stops. Every
/// duration goes through [AppMotion.of], and the state here exists for the
/// pointer, never for a timer.
///
/// The [child] is the anchor: it is never moved. Parallax *behind* a still object
/// reads as depth; parallax *of* the object reads as the window being shaken.
class AppHeroDepth extends StatefulWidget {
  const AppHeroDepth({
    super.key,
    required this.child,
    required this.accent,
    this.turn = 0,
  });

  /// What the depth sits behind — on the dashboard, the score ring.
  final Widget child;

  /// The hue of the glow, the rings and the motes. Passed in rather than
  /// defaulted so the depth agrees with the reading it surrounds instead of
  /// arguing with it in colour.
  final Color accent;

  /// Re-runs the entrance when it changes, so a fresh reading blooms once
  /// instead of sitting there already-bloomed. Any value the caller can hand
  /// over — the dashboard passes the report itself, which is a new object
  /// exactly when there is something new to bloom for.
  final Object? turn;

  @override
  State<AppHeroDepth> createState() => _AppHeroDepthState();
}

class _AppHeroDepthState extends State<AppHeroDepth> {
  /// Where the pointer is, as an alignment: -1..1 per axis, [Alignment.center]
  /// once it has left. An alignment and not an offset, so the painter can scale
  /// each layer's reach without knowing the box.
  Alignment _pointer = Alignment.center;

  void _follow(Size box, Offset at) {
    if (box.isEmpty) return;
    setState(() {
      _pointer = Alignment(
        (at.dx / box.width * 2 - 1).clamp(-1.0, 1.0),
        (at.dy / box.height * 2 - 1).clamp(-1.0, 1.0),
      );
    });
  }

  void _rest() => setState(() => _pointer = Alignment.center);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Reduced motion: one static frame. No entrance to wait out and no
        // parallax — not a zero-length version of both, which would still be two
        // moving layers on a switch that says no.
        if (context.reducesMotion) return _hero(1);

        final Size box = constraints.biggest;
        return MouseRegion(
          opaque: false,
          onHover: (PointerHoverEvent event) =>
              _follow(box, event.localPosition),
          onExit: (PointerExitEvent _) => _rest(),
          child: TweenAnimationBuilder<double>(
            key: ValueKey<Object?>(widget.turn),
            tween: Tween<double>(begin: 0, end: 1),
            duration: AppMotion.calm,
            curve: AppMotion.standard,
            builder: (BuildContext context, double bloom, Widget? child) =>
                _hero(bloom),
          ),
        );
      },
    );
  }

  /// [bloom] 0..1: the hero arriving. 1 is the settled state — the one the
  /// screenshots and the tests see.
  Widget _hero(double bloom) {
    return Opacity(
      opacity: bloom,
      child: Transform.scale(
        scale:
            AppParallax.bloomScale + (1 - AppParallax.bloomScale) * bloom,
        child: RepaintBoundary(
          // The painter repaints on the pointer and on the entrance; this
          // boundary keeps the child (a ring, a title, a table) out of it.
          child: CustomPaint(
            painter: _HeroDepthPainter(
              accent: widget.accent,
              pointer: _pointer,
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Paints the three ambient layers. Drains nothing and stores nothing: every
/// pixel is a function of [accent], [pointer] and the box, which is what makes
/// the layer deterministic and testable by eye.
class _HeroDepthPainter extends CustomPainter {
  const _HeroDepthPainter({required this.accent, required this.pointer});

  final Color accent;
  final Alignment pointer;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Offset center = size.center(Offset.zero);
    final double shortest = size.shortestSide;
    // Wash alphas are read off the surface the depth sits on, the way every
    // other wash in the app is (`docs/CONTRAST.md`): the same 20 % reads as a
    // lit halo on the dark ground and as a stain on the light one.
    final bool onDark = AppColors.background.computeLuminance() < 0.5;

    // The glow, furthest away and so the least travelled. An oval the size of
    // the box, fading from the accent to the accent at zero alpha — never to
    // `transparent`, which is black at zero alpha and tints the bloom grey.
    final Rect glow = Rect.fromCenter(
      center: center + _drift(pointer, AppParallax.glow),
      width: size.width,
      height: size.height,
    );
    canvas.drawOval(
      glow,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            accent.withValues(alpha: onDark ? 0.20 : 0.12),
            accent.withValues(alpha: 0),
          ],
        ).createShader(glow),
    );

    // Two orbit rings, counter-tilted, so the pair reads as one tilted system
    // around the reading instead of two ellipses stacked on it.
    final Offset orbit = center + _drift(pointer, AppParallax.orbit);
    final Paint ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = accent.withValues(alpha: onDark ? 0.20 : 0.14);
    for (final double tilt in <double>[
      AppParallax.orbitTilt,
      -AppParallax.orbitTilt,
    ]) {
      final double span = tilt > 0 ? 1 : 0.78;
      canvas.save();
      canvas.translate(orbit.dx, orbit.dy);
      canvas.rotate(tilt * math.pi / 180);
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset.zero,
          width: size.width * 0.86 * span,
          height: shortest * 0.62 * span,
        ),
        ring,
      );
      canvas.restore();
    }

    // The motes, nearest the viewer and so the furthest travelled. The field is
    // inset by their whole reach plus a gutter, so no pointer position can push
    // one over the card's border.
    final double inset = AppParallax.motes + AppSpace.xl;
    final Rect field = Rect.fromLTRB(
      inset,
      inset,
      size.width - inset,
      size.height - inset,
    );
    if (field.width <= 0 || field.height <= 0) return;
    final Offset drift = _drift(pointer, AppParallax.motes);
    final Paint mote = Paint()
      ..color = accent.withValues(alpha: onDark ? 0.34 : 0.24);
    for (final Offset at in _moteField) {
      canvas.drawCircle(
        Offset(
              field.left + at.dx * field.width,
              field.top + at.dy * field.height,
            ) +
            drift,
        AppParallax.moteSize,
        mote,
      );
    }
  }

  static Offset _drift(Alignment pointer, double reach) =>
      Offset(pointer.x * reach, pointer.y * reach);

  @override
  bool shouldRepaint(covariant _HeroDepthPainter oldDelegate) =>
      oldDelegate.pointer != pointer || oldDelegate.accent != accent;
}
