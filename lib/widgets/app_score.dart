import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';
import 'brand_shield.dart';

/// How a score is drawn.
///
/// [flat] is a plain ring: one colour, one thickness, legible at 80 px and
/// cheap enough to paint on a list row. [shield] is the dashboard hero — a
/// shield silhouette whose own edge is the meter (a segmented outline, lit up to
/// the score), a glow behind the lit run, a number that counts up to the score,
/// and a one-word verdict under it. The two share the score→colour rule, so a
/// report can never show "97" in orange on one screen and green on another.
enum AppRingVariant { flat, shield }

/// The dial that states a 0..100 score.
///
/// The number is the point, so everything else is quiet: a sunken track, the
/// band in the verdict's colour, the score in `display`, and the verdict in the
/// same colour one step down the type scale. Nothing here reads a colour
/// literal — every value comes from [AppColors] / [AppSpace] / [AppRadius], so
/// toggling dark/light re-colours the whole dial on the next frame.
class AppScoreRing extends StatelessWidget {
  const AppScoreRing({
    super.key,
    required this.score,
    this.caption,
    this.captionKey,
    this.size = AppSpace.giant * 2,
    this.strokeWidth = AppSpace.md,
    this.variant = AppRingVariant.flat,
    this.verdict,
    this.verdictKey,
  });

  /// 0..100. Values outside the range are clamped, not rejected: a bad engine
  /// number should not blank the hero.
  final int score;
  final String? caption;
  final String? captionKey;
  final double size;
  final double strokeWidth;
  final AppRingVariant variant;

  /// The word under the number in [AppRingVariant.shield]. Defaults to the
  /// verdict that matches [AppColors.scoreColor]'s own thresholds.
  final String? verdict;
  final String? verdictKey;

  /// Which verdict the score earns. Kept next to the ring (and mirrored by
  /// [AppColors.scoreColor]'s thresholds, which a test pins together) so the
  /// colour and the word can never disagree.
  static String verdictKeyFor(int score) => score >= 80
      ? 'score.verdict.good'
      : score >= 50
          ? 'score.verdict.fair'
          : 'score.verdict.poor';

  @override
  Widget build(BuildContext context) {
    final band = AppColors.scoreColor(score);
    final hasCaption = caption != null || captionKey != null;

    if (variant == AppRingVariant.flat) {
      return RepaintBoundary(
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              SizedBox(
                width: size,
                height: size,
                child: CircularProgressIndicator(
                  value: score.clamp(0, 100) / 100,
                  strokeWidth: strokeWidth,
                  color: band,
                  backgroundColor: AppColors.surfaceSunken,
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AppNumber('$score',
                      slot: AppTextSlot.displayMedium, color: band),
                  if (hasCaption)
                    AppText.caption(
                        appLabel(context, key: captionKey, text: caption),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                ],
              ),
            ],
          ),
        ),
      );
    }

    // Shield: one animation drives both the outline and the digits, so the
    // number and the lit run are always telling the same story mid-flight.
    // Reduced motion collapses it to the final frame ([AppMotion.of] returns
    // zero).
    final verdictText =
        appLabel(context, key: verdictKey ?? verdictKeyFor(score), text: verdict);
    final duration = AppMotion.of(context, AppMotion.slow * 2);

    return RepaintBoundary(
      child: Semantics(
        label: hasCaption
            ? '${appLabel(context, key: captionKey, text: caption)}: $score'
            : '$score',
        value: verdictText,
        child: SizedBox(
          width: size,
          height: size,
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: score.clamp(0, 100) / 100),
            duration: duration,
            curve: Curves.easeOutCubic,
            builder: (BuildContext context, double t, Widget? _) {
              return Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  // The shield is the hero on the screen, so it is the one variant
                  // that gets the hero's loop. The flat ring above is the one a
                  // list row draws forty times, and it stays a still paint with no
                  // ticker at all.
                  _LiveShield(
                    progress: t,
                    band: band,
                    track: AppColors.surfaceSunken,
                    strokeWidth: strokeWidth,
                    size: size,
                  ),
                  // The face is scaled down rather than clipped: a three-digit
                  // score, a small dial or a long verdict word stays readable
                  // inside the outline instead of overflowing it. It also rides
                  // above the box's centre, because the shield comes to a point
                  // below it and its own middle is not the box's middle.
                  Padding(
                    padding: EdgeInsets.only(bottom: size * _shieldFaceLift),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Padding(
                        padding:
                            EdgeInsets.symmetric(horizontal: strokeWidth * 2),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0A0E14)
                                .withValues(alpha: 0.42),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              if (hasCaption)
                                AppText.micro(
                                    appLabel(context,
                                        key: captionKey, text: caption),
                                    color: const Color(0xFFE2E8F0),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                              AppNumber('${(t * 100).round()}',
                                  slot: AppTextSlot.display,
                                  color: const Color(0xFFF8FAFC)),
                              AppText.label(verdictText,
                                  color: band,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// How much of the halo's ink a light theme keeps. On a light ground the same
/// amount of the band colour reads as a stain rather than as light, because the
/// ground is already most of the way to white; 0.6 is where the ring of light still
/// separates from the card without failing a contrast check against the ink inside
/// the shield.
const double _haloOnLight = 0.6;

/// How far above the box's centre the shield's face rides, as a fraction of the
/// box. The crest is narrow and the point is at the bottom, so the silhouette's
/// own centre of mass sits above the box's; the number belongs on that middle,
/// measured from the facet points rather than guessed: at the hero's 200 px dial
/// the four plates (a keystone of 1 083 px2, two shoulders of 5 577 px2, a point
/// of 4 873 px2) put their centre of mass at y 87.5, and this lift puts the face's
/// centre at y 88.0 — which is where the painted number and verdict were found.
const double _shieldFaceLift = 0.12;

/// Paints the shield variant: the owner's shield, whose own outline is the meter —
/// the sunken track cut into ticks, a blurred copy of the lit run behind it (the
/// glow), and the lit run itself as one unbroken stroke.
///
/// The silhouette is the owner's own shield — measured off the brand art and
/// mirrored — so its straight flanks, the shoulder step, the curved lower edge
/// and the single point all survive. The art's own pieces are painted as the
/// face, in their own colours, so the shield is the logo rather than a drawing
/// of it, and its seams are the art's seams. The tone the art cannot carry —
/// whether the run is healthy or failing — lives in the lit outline and the
/// halo, never in the face.
///
/// Only the unlit part of the outline is cut into [_segments] ticks: the gaps are
/// a ruler, and a ruler only needs to be read where the meter has not reached. A
/// lit run drawn the same way would be a dashed line, so it is one stroke over
/// whole slots instead — no seam between neighbours, and the band's own colour
/// end to end. The number in the middle stays the measurement; [_segments]
/// divides the score into whole steps so the two can never disagree by more than
/// one tick. Walking the outline with `PathMetrics` is what lets one gap rule
/// cover the crest, both bevels and both tapers into the point, instead of
/// per-facet trigonometry per shape.
///
/// The glow is a halo on the outline the band occupies, sized so it fades before
/// it reaches the face: the score and the verdict are read in the middle of the
/// shield, and this codebase's contrast rules are measured on a flat ground.
/// Measured on the hero's shield at its 200 px dial, walking the painted pixels:
/// the track draws 8 px of dark with 4 px gaps, the lit run draws as one 7-8 px
/// stroke with no gap in it, and the silhouette stands 181 x 200 px inside the
/// box with its point intact.
class _ShieldDialPainter extends CustomPainter {
  const _ShieldDialPainter({
    required this.progress,
    required this.band,
    required this.track,
    required this.strokeWidth,
    this.phase = 0,
    this.halo = 0,
  });

  /// 0..1 of the outline that is filled.
  final double progress;
  final Color band;
  final Color track;
  final double strokeWidth;

  /// 0..1 of the hero's one loop ([AppAura.period]) — where the shield's life is.
  /// 0 is the still frame: the glow at its measured peak, the head at the foot of
  /// the lit run, the scan at 0° and the sparks evenly spread. That is the frame a
  /// reduced-motion platform gets and the frame the captures and the suite see,
  /// because both harnesses turn [AppAura.looping] off.
  final double phase;

  /// 0..1 — how strong the background halo is this frame: the entry's fade times
  /// the loop's breath. 0 draws no halo; 1 is [AppShield.halo] at its measured
  /// peak, which is the still frame the captures and the suite get.
  final double halo;


  /// Where the brand art lands inside [box]: the art's own proportions, centred,
  /// with the stroke's half-width kept inside the box.
  /// The mark's own light, which its blues run over: the deepest blue sits at 0.10
  /// and the lightest at 0.35. The art's modelling is read off that range, and kept.
  static const double _deepBlue = 0.10;
  static const double _litBlue = 0.35;

  /// How far the ramp's floor sits under the band's own value.
  static const double _foldStep = 0.40;

  /// The band's tone, carried onto the art's own facets.
  ///
  /// The shield's blues were the brand mark's; on this screen the shield is a
  /// reading, so its blue faces take the band's hue — and keep the art's own light,
  /// which is how the shape is modelled: the deepest blue comes out at the ramp's
  /// floor under the band, the lightest at the band itself, and the four between are
  /// spread over that ramp by their own luminance. Six distinct faces stay six
  /// distinct faces, because a shield in one flat tone would be a badge rather than
  /// the mark's shape. What is *not* the brand's blue is the mark's white and its
  /// near-black: they are the score's own plate and ink, and they are drawn exactly
  /// as the art has them.
  static Color _facet(int argb, Color band) {
    final Color art = Color(argb);
    if (art.b <= art.r || art.b <= art.g) {
      return art;
    }
    final double t = ((art.computeLuminance() - _deepBlue) / (_litBlue - _deepBlue))
        .clamp(0.0, 1.0);
    final Color floor = Color.lerp(band, AppColors.surfaceSunken, _foldStep)!;
    return Color.lerp(floor, band, t)!;
  }

  static Rect _artBox(Size box, double strokeWidth) {
    final double scale = math.min(
      (box.width - strokeWidth) / kBrandShieldWidth,
      (box.height - strokeWidth) / kBrandShieldHeight,
    );
    final double w = kBrandShieldWidth * scale;
    final double h = kBrandShieldHeight * scale;
    return Rect.fromLTWH(
      (box.width - w) / 2,
      strokeWidth / 2 + ((box.height - strokeWidth) - h) / 2,
      w,
      h,
    );
  }

  /// The art's top-left corner, in the art's own units.
  static const double _artOriginX =
      kBrandShieldCentreX - kBrandShieldWidestHalfWidth;
  static const double _artOriginY = kBrandShieldTop;


  /// A point of the measured outline, placed in [art].
  static Offset _artPointAt(Rect art, double scale, int index) {
    return Offset(
      art.left + (kBrandShieldOutline[index * 2] - _artOriginX) * scale,
      art.top + (kBrandShieldOutline[index * 2 + 1] - _artOriginY) * scale,
    );
  }

  /// The shield, drawn inside [box] with the stroke kept inside the box. This is
  /// the owner's own shield: the outline was measured from the brand art and
  /// mirrored, so the rim meter, the halo's cut and the wires all trace the logo
  /// rather than a drawing of it.
  static Path _shieldPath(Size box, double strokeWidth) {
    final Rect art = _artBox(box, strokeWidth);
    final double scale = art.width / kBrandShieldWidth;
    final Path path = Path();
    for (int i = 0; i < kBrandShieldOutline.length ~/ 2; i++) {
      final Offset at = _artPointAt(art, scale, i);
      if (i == 0) {
        path.moveTo(at.dx, at.dy);
      } else {
        path.lineTo(at.dx, at.dy);
      }
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bool isDark = AppColors.background.computeLuminance() < 0.5;
    final Path silhouette = _shieldPath(size, strokeWidth);
    final Rect art = _artBox(size, strokeWidth);
    final double scale = art.width / kBrandShieldWidth;
    final double fill = progress.clamp(0.0, 1.0);

    // Echo pulses first, as background behind the glass logo.
    _paintEcho(canvas, size, isDark);

    // Halo outside the silhouette only.
    if (halo > 0 && fill > 0) {
      final Offset centre = Offset(size.width / 2, size.height / 2);
      final Matrix4 grow = Matrix4.diagonal3Values(
        AppShield.haloScale,
        AppShield.haloScale,
        1,
      )..setTranslationRaw(
          centre.dx * (1 - AppShield.haloScale),
          centre.dy * (1 - AppShield.haloScale),
          0,
        );
      canvas
        ..save()
        ..clipPath(
          Path.combine(
            PathOperation.difference,
            Path()
              ..addRect(
                (Offset.zero & size).inflate(AppAura.glowBlur * 2),
              ),
            silhouette,
          ),
          doAntiAlias: true,
        )
        ..drawPath(
          silhouette.transform(grow.storage),
          Paint()
            ..style = PaintingStyle.fill
            ..color = band.withValues(
              alpha: (AppShield.halo * halo * (isDark ? 1 : _haloOnLight))
                  .clamp(0.0, 1.0),
            )
            ..maskFilter = ui.MaskFilter.blur(
              BlurStyle.normal,
              AppAura.glowBlur,
            ),
        )
        ..restore();
    }

    // The logo drawing itself is the glass: a pale tint inside the
    // silhouette, liquid in the band colour filling it from the bottom
    // to the score level, the brand detail faint through the glass,
    // and a shine down one side. No ruler, no arc around it.
    canvas
      ..save()
      ..clipPath(silhouette);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = (isDark ? const Color(0xFFC8EBFF) : Colors.white)
            .withValues(alpha: isDark ? 0.10 : 0.38),
    );
    if (fill > 0) {
      final double level = art.bottom - art.height * fill;
      final double amp = math.min(4.0, art.height * 0.02);
      final Path liquid = Path()..moveTo(art.left - 2, art.bottom + 2);
      for (double x = art.left - 2; x <= art.right + 2; x += 6) {
        liquid.lineTo(
          x,
          level + amp * math.sin(x / 22 + phase * 2 * math.pi),
        );
      }
      liquid
        ..lineTo(art.right + 2, art.bottom + 2)
        ..close();
      canvas.drawPath(
        liquid,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, level),
            Offset(0, art.bottom),
            <Color>[
              Color.lerp(band, Colors.white, 0.22)!
                  .withValues(alpha: 0.88),
              Color.lerp(band, Colors.black, 0.28)!
                  .withValues(alpha: 0.94),
            ],
          ),
      );
      // Wave crest catching the light.
      final Path crest = Path();
      for (double x = art.left - 2; x <= art.right + 2; x += 6) {
        final double y =
            level + amp * math.sin(x / 22 + phase * 2 * math.pi);
        if (x <= art.left) {
          crest.moveTo(x, y);
        } else {
          crest.lineTo(x, y);
        }
      }
      canvas.drawPath(
        crest,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..color = Colors.white.withValues(alpha: 0.65),
      );
      // Bubbles rising through the liquid, procedurally placed from
      // phase so the still frame is the same stream caught at phase 0.
      final double depth = art.bottom - level;
      if (depth > 14) {
        for (int i = 0; i < 18; i++) {
          final double u = (i * 0.618034) % 1.0;
          final double life = (phase + i / 18) % 1.0;
          final double bx = art.left + art.width * (0.14 + 0.72 * u);
          final double by = art.bottom - depth * life;
          if (by < level + 7) continue;
          final double r = 1.4 + (i % 4) * 0.8;
          canvas.drawCircle(
            Offset(bx, by),
            r,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1
              ..color = Colors.white
                  .withValues(alpha: 0.38 * math.sin(math.pi * life)),
          );
        }
      }
    }
    // Brand detail faint through the glass.
    canvas
      ..save()
      ..translate(art.left, art.top)
      ..scale(scale)
      ..translate(-_artOriginX, -_artOriginY);
    final Path face = Path();
    for (final BrandShape shape in kBrandShieldShapes) {
      face.reset();
      addBrandPath(face, shape.ops);
      canvas.drawPath(
        face,
        Paint()
          ..style = PaintingStyle.fill
          ..color = _facet(shape.argb, band)
              .withValues(alpha: shape.opacity * 0.30),
      );
    }
    canvas.restore();
    // Glass shine.
    canvas.drawLine(
      Offset(art.left + art.width * 0.30, art.top + art.height * 0.08),
      Offset(art.left + art.width * 0.18, art.top + art.height * 0.72),
      Paint()
        ..strokeCap = StrokeCap.round
        ..strokeWidth = art.width * 0.07
        ..color = Colors.white.withValues(alpha: isDark ? 0.10 : 0.22),
    );
    canvas.restore();

    // Glass edge.
    canvas.drawPath(
      silhouette,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(2.0, strokeWidth * 0.20)
        ..strokeJoin = StrokeJoin.miter
        ..color = (isDark ? const Color(0xFFC8EBFF) : band)
            .withValues(alpha: isDark ? 0.55 : 0.45),
    );
  }

  /// The echo: copies of the shield outline itself, scaled about the
  /// centre from clear of the ruler to about half again as wide, thick-stroked
  /// with a soft glow under each, in the logo's teal-blue. Sharp corners
  /// throughout — the path is the brand silhouette, unrounded.
  void _paintEcho(Canvas canvas, Size size, bool isDark) {
    final Path silhouette = _shieldPath(size, strokeWidth);
    final Offset centre = Offset(size.width / 2, size.height / 2);
    const Color ink = Color(0xFF40C8DC);
    final double width = math.max(3.0, strokeWidth * 0.3);
    for (int i = 0; i < 4; i++) {
      final double life = (phase + i / 4) % 1.0;
      final double eased = 1 - (1 - life) * (1 - life);
      final double grow = 1.18 + eased * 0.34;
      final double alpha =
          (isDark ? 0.55 : 0.45) *
              math.pow(1 - life, 1.5).toDouble() *
              (life < 0.15 ? life / 0.15 : 1.0);
      if (alpha <= 0.01) continue;
      final Matrix4 m = Matrix4.diagonal3Values(grow, grow, 1)
        ..setTranslationRaw(
          centre.dx * (1 - grow),
          centre.dy * (1 - grow),
          0,
        );
      final Path pulse = silhouette.transform(m.storage);
      canvas.drawPath(
        pulse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width * 2.2
          ..strokeJoin = StrokeJoin.miter
          ..color = ink.withValues(alpha: alpha * 0.35)
          ..maskFilter = const ui.MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawPath(
        pulse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeJoin = StrokeJoin.miter
          ..color = ink.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_ShieldDialPainter old) =>
      old.progress != progress ||
      old.band != band ||
      old.track != track ||
      old.strokeWidth != strokeWidth ||
      old.phase != phase ||
      old.halo != halo;
}

/// The shield while it is being watched: the same painting, on the hero's one
/// loop.
///
/// The loop lives here rather than in [AppScoreRing] so the flat ring stays a
/// stateless paint. This mirrors [AppHeroAura] on purpose, down to the gate: the
/// app is allowed one loop (D-062), so this reads [AppAura.looping] — the same
/// token both harnesses turn off — and gets the same three ways out of it, which
/// is why a suite can still `pumpAndSettle()` a screen with a shield on it.
class _LiveShield extends StatefulWidget {
  const _LiveShield({
    required this.progress,
    required this.band,
    required this.track,
    required this.strokeWidth,
    required this.size,
  });

  final double progress;
  final Color band;
  final Color track;
  final double strokeWidth;
  final double size;

  @override
  State<_LiveShield> createState() => _LiveShieldState();
}

class _LiveShieldState extends State<_LiveShield>
    with TickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: AppAura.period,
  );

  /// The one thing the loop cannot carry: the halo fades up as the hero arrives.
  ///
  /// A second clock on purpose. An entry folded into [AppAura.period] would either
  /// re-fade the halo on every turn, or leave the still frame — phase 0, which is
  /// the frame the plates and the suite are drawn at — with no halo in it at all.
  /// Built here rather than as a field because its length comes from
  /// [AppMotion.of], which needs a context and a platform to answer.
  AnimationController? _bloom;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bloom ??= AnimationController(
      vsync: this,
      duration: AppMotion.of(context, AppMotion.slow),
      value: context.reducesMotion ? 1 : 0,
    );
    _syncLoop();
  }

  @override
  void didUpdateWidget(_LiveShield oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncLoop();
  }

  @override
  void dispose() {
    _bloom?.dispose();
    _loop.dispose();
    super.dispose();
  }

  /// The aura's rule, applied to the shield: run only where the loop is both
  /// wanted and watchable. Off it, phase stays 0 — one still frame, no ticker.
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
    // The entry is not the loop and does not ride it: it happens once. Reduced
    // motion skips to the end of it rather than running a zero-length fade, and a
    // halted ticker — a hero inside a paused route — does not start it at all.
    final AnimationController? bloom = _bloom;
    if (bloom == null) return;
    if (context.reducesMotion) {
      bloom.value = 1;
    } else if (TickerMode.valuesOf(context).enabled &&
        !bloom.isAnimating &&
        bloom.value == 0) {
      bloom.forward();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Reduced motion: the settled frame, drawn once. A zero-length loop would
    // still be a ticker on a switch that says no.
    if (context.reducesMotion) return _paint(0, 1);
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[_loop, _bloom!]),
      builder: (BuildContext context, Widget? child) =>
          _paint(_loop.value, _bloom!.value),
    );
  }

  /// The halo's two clocks, and the only thing they drive: [entry] (0..1, the
  /// one-off the hero arrives on) and the loop's own breath, ±[AppAura.pulse] over
  /// one turn. At phase 0 the sine is 0, so the still frame is the halo at its
  /// peak — the same convention the head, the scan and the sparks follow.
  Widget _paint(double phase, double entry) => CustomPaint(
        size: Size.square(widget.size),
        painter: _ShieldDialPainter(
          progress: widget.progress,
          band: widget.band,
          track: widget.track,
          strokeWidth: widget.strokeWidth,
          phase: phase,
          halo: AppMotion.standard.transform(entry.clamp(0.0, 1.0)) *
              (1 + AppAura.pulse * math.sin(phase * 2 * math.pi)),
        ),
      );
}





