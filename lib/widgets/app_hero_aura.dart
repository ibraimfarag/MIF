import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/app_text.dart';

/// The aura behind a hero: a glow that breathes, with embers coming off it the
/// way a firewall throws sparks.
///
/// **Nothing here follows the pointer.** The depth used to be steered — three
/// layers drifted as the cursor crossed the card. They do not any more: this is
/// light, light does not lean toward a cursor, and a panel that shifts under a
/// mouse the user is only passing over reads as a wobble. The only thing that
/// moves in this card is the aura, and it moves on its own.
///
/// **One loop, and two ways out of it.** A perpetual `AnimationController`
/// hangs every `pumpAndSettle()` in the suite and hands each QA capture a
/// different phase, so this is the one widget in the app allowed to loop and it
/// has to be able to stop: [TickerMode] stops it whenever the hero is not being
/// watched, and the platform's reduce-motion switch leaves a single still
/// frame. A test that pumps the hero and wants `pumpAndSettle` must ask for
/// reduced motion, or settle by pumping a fixed duration the way
/// `qa/ui/harness.dart` does — there is no frame at which a loop has finished.
///
/// The [child] is the anchor: it is never moved. Light behind a still object
/// reads as depth; an object that moves on its own reads as the window being
/// shaken.
class AppHeroAura extends StatefulWidget {
  const AppHeroAura({
    super.key,
    required this.child,
    required this.accent,
    this.turn = 0,
  });

  /// What the aura sits behind — on the dashboard, the score ring.
  final Widget child;

  /// The hue of the glow and of every ember. Passed in rather than defaulted so
  /// the aura agrees with the reading it surrounds instead of arguing with it
  /// in colour.
  final Color accent;

  /// Re-runs the entrance when it changes, so a fresh reading blooms once
  /// instead of sitting there already-bloomed. Any value the caller can hand
  /// over — the dashboard passes the report itself, which is a new object
  /// exactly when there is something new to bloom for.
  final Object? turn;

  @override
  State<AppHeroAura> createState() => _AppHeroAuraState();
}

class _AppHeroAuraState extends State<AppHeroAura>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: AppAura.period,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncLoop();
  }

  @override
  void didUpdateWidget(AppHeroAura oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncLoop();
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  /// Runs the loop only where it is both wanted and watchable. A platform that
  /// asked for reduced motion, a hero that is off screen (a hidden tab, a route
  /// pushed over it), or a suite that has to settle ([AppAura.looping]) gets one
  /// still frame and no ticker.
  void _syncLoop() {
    final bool run = AppAura.looping &&
        !context.reducesMotion &&
        TickerMode.valuesOf(context).enabled;
    if (run && !_loop.isAnimating) {
      _loop.repeat();
    } else if (!run && _loop.isAnimating) {
      _loop
        ..stop()
        ..value = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Reduced motion: the settled frame. Not a zero-length loop, which would
    // still be a ticker on a switch that says no.
    if (context.reducesMotion) return _hero(1, phase: 0);

    return TweenAnimationBuilder<double>(
      key: ValueKey<Object?>(widget.turn),
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.calm,
      curve: AppMotion.standard,
      builder: (BuildContext context, double bloom, Widget? child) =>
          AnimatedBuilder(
        animation: _loop,
        builder: (BuildContext context, Widget? child) =>
            _hero(bloom, phase: _loop.value),
      ),
    );
  }

  /// [bloom] 0..1 — the hero arriving. [phase] 0..1 — where the aura is in its
  /// turn. 1 and 0 is the settled frame the captures and the tests see.
  Widget _hero(double bloom, {required double phase}) {
    return Opacity(
      opacity: bloom,
      child: Transform.scale(
        scale: AppAura.bloomScale + (1 - AppAura.bloomScale) * bloom,
        child: RepaintBoundary(
          // The aura repaints on every frame of its turn; this boundary keeps
          // the child (a ring, a title, a table) out of that.
          child: CustomPaint(
            painter: _AuraPainter(accent: widget.accent, phase: phase),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Paints the aura: one breathing glow, and the embers off it.
///
/// Holds nothing and drains nothing — every pixel is a function of [accent],
/// [phase] and the box, so any frame of the loop can be reasoned about, and
/// photographed, on its own.
class _AuraPainter extends CustomPainter {
  const _AuraPainter({required this.accent, required this.phase});

  final Color accent;

  /// 0..1 — where the loop is in its turn.
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Offset center = size.center(Offset.zero);
    final double shortest = size.shortestSide;
    // Wash alphas are read off the surface the aura sits on, the way every
    // other wash in the app is (`docs/CONTRAST.md`): the same 20 % reads as a
    // lit halo on the dark ground and as a stain on the light one.
    final bool onDark = AppColors.background.computeLuminance() < 0.5;

    _glow(canvas, center, shortest, onDark);
    _embers(canvas, center, shortest, onDark);
  }

  /// The light the card sits in: the accent, brightest at the centre and gone
  /// by the card's edge, swelling and dimming once per turn. This layer is what
  /// makes the reading look lit rather than printed.
  void _glow(Canvas canvas, Offset center, double shortest, bool onDark) {
    final double breath = 0.5 - 0.5 * math.cos(2 * math.pi * phase);
    final double alpha = (onDark ? 0.30 : 0.18) + AppAura.pulse * breath;
    // The box is drawn up to its shorter side, so the light reaches the card's
    // corners on a wide hero and stays round on a square one.
    final double radius = shortest * (0.55 + 0.04 * breath);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            accent.withValues(alpha: alpha),
            accent.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..maskFilter = const MaskFilter.blur(
          BlurStyle.normal,
          AppAura.glowBlur,
        ),
    );
  }

  /// The embers: each one is born off the reading, climbs, cools and goes out
  /// inside one turn, so the loop has no seam and no ember pops in or out.
  void _embers(Canvas canvas, Offset center, double shortest, bool onDark) {
    final double rise = shortest * AppAura.rise;
    final double spread = shortest * AppAura.spread;
    final Paint dot = Paint()
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6);
    final Paint trail = Paint()
      ..strokeCap = StrokeCap.round
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.3);

    for (int i = 0; i < AppAura.embers; i++) {
      final double seed = i / AppAura.embers;
      // Every ember's character is hashed off its index, never randomised: the
      // third frame of the second turn has to be the third frame of the first.
      final double side = _hash(seed) * 2 - 1;
      final double drift = 0.75 + 0.5 * _hash(seed + 0.37);
      final double life = (phase + seed) % 1;
      // Out at both ends: an ember is invisible when it is born and when it
      // dies, which is what lets a phase of 1 be a phase of 0.
      final double alive = math.sin(math.pi * life);
      final double x =
          center.dx +
          spread * side * (0.45 + 0.55 * life) +
          AppAura.wobble * math.sin(2 * math.pi * (2 * life + seed));
      final double y =
          center.dy + shortest * 0.16 - life * rise * drift;
      final double radius = AppAura.ember * (1 - 0.45 * life);
      // Hot at birth, the accent's own colour by the time it is gone.
      final Color hue = Color.lerp(
        Color.lerp(accent, Colors.white, 0.35) ?? accent,
        accent,
        life,
      )!;

      trail
        ..strokeWidth = radius * 1.2
        ..color = hue.withValues(alpha: (onDark ? 0.34 : 0.22) * alive);
      canvas.drawLine(
        Offset(x, y),
        Offset(x, y + AppAura.streak * (1 - life)),
        trail,
      );
      dot.color = hue.withValues(alpha: (onDark ? 0.72 : 0.5) * alive);
      canvas.drawCircle(Offset(x, y), radius, dot);
    }
  }

  /// Deterministic 0..1 from a seed. `Random` here would make every screenshot
  /// a different widget and every rebuild a new sky.
  static double _hash(double seed) {
    final double x = math.sin(seed * 127.1) * 43758.5453;
    return x - x.floorToDouble();
  }

  @override
  bool shouldRepaint(covariant _AuraPainter oldDelegate) =>
      oldDelegate.phase != phase || oldDelegate.accent != accent;
}
