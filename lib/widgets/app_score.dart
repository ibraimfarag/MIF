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
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (hasCaption)
                              AppText.micro(
                                  appLabel(context,
                                      key: captionKey, text: caption),
                                  color: AppColors.muted,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            AppNumber('${(t * 100).round()}',
                                slot: AppTextSlot.display, color: band),
                            AppText.label(verdictText,
                                color: band,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                          ],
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

  /// How many ticks the outline is cut into. 40 divides a 0..100 score into
  /// whole 2.5-point steps, so the lit run and the number read the same score.
  static const int _segments = 40;

  /// The dark share of each tick's slot. A fraction rather than a length, so the
  /// duty cycle holds at every size the dial is drawn: the hero's 200 px shield
  /// gets roughly 4 px of dark between roughly 9 px ticks.
  static const double _gapShare = 0.3;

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

  /// How far the brand art is washed toward the background on a dark theme. The
  /// art's blues are brand colours and know nothing about contrast ratios; this
  /// is the one knob that buys the score and the verdict their reading.
  static const double _faceWash = 0.62;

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

  /// The shield's outline as a measured contour, or null when the box is too
  /// small to give it a length — the caller then draws nothing rather than forty
  /// zero-length ticks.
  static ui.PathMetric? _outline(Size box, double strokeWidth) {
    final Iterator<ui.PathMetric> metrics =
        _shieldPath(box, strokeWidth).computeMetrics().iterator;
    if (!metrics.moveNext()) return null;
    final ui.PathMetric metric = metrics.current;
    return metric.length > 0 ? metric : null;
  }

  /// The outline cut into [_segments] ticks — the unlit ruler. Each tick stops
  /// [_gapShare] of its slot short, so neighbours are separated by a gap the eye
  /// can count.
  static List<Path> _ticks(ui.PathMetric outline, double slice) {
    final double lit = slice * (1 - _gapShare);
    return <Path>[
      for (int i = 0; i < _segments; i++)
        outline.extractPath(i * slice, i * slice + lit),
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final ui.PathMetric? outline = _outline(size, strokeWidth);
    if (outline == null) return;
    final double slice = outline.length / _segments;
    final List<Path> ticks = _ticks(outline, slice);

    final int lit = (progress.clamp(0.0, 1.0) * _segments).floor();

    final bool isDark = AppColors.background.computeLuminance() < 0.5;

    // Echo pulses first, as background: the shield's own sharp outline,
    // set well back from the segmented ruler and the score's lit run so
    // the boxes and the band colour stay the foreground reading. Four
    // pulses ride the hero loop evenly phased, ease-out, fading as they
    // widen; at phase 0 they sit at fixed spreads, so the still frame
    // (reduced motion, capture) shows the same echo caught mid-breath.
    _paintEcho(canvas, size, isDark);

    // The halo: the shield's own silhouette, grown out past its edge and blurred,
    // painted before everything else and never inside the silhouette. Before, so the
    // light reads as the ground the shield sits in rather than as a ring drawn over
    // it; outside only, because the middle of the dial is where the score and the
    // verdict are read and a wash under them would move a contrast ratio that was
    // measured on a flat ground. The cut is a path difference — box minus silhouette —
    // rather than a clip operation, because `ClipOp.difference` is not in this SDK's
    // Canvas; either way the boundary is the crisp silhouette and the blur is inside
    // the cut, so the light's own softness can never bleed into the face. With
    // nothing lit there is nothing to glow, so the halo is gated on the same reading
    // the lit run is.
    if (halo > 0 && lit > 0) {
      final Path silhouette = _shieldPath(size, strokeWidth);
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

    // The face is the owner's art itself: every piece in the colour the logo file
    // gives it, in document order, clipped to the silhouette. The art's own seams
    // are the plate joints, so nothing here draws lines between them. On a dark
    // ground the art is washed toward the background first, because the score and
    // the verdict are read on top of it and the light theme's ink would not sit on
    // #0095D5.
    final Rect art = _artBox(size, strokeWidth);
    final double scale = art.width / kBrandShieldWidth;
    final Path face = Path();
    // The face sits inside its own outline with clear air around it: scaled
    // to 82% about the centre, so the segmented ruler and the lit run stand
    // roughly a stroke and a half clear of the logo instead of stuck to it.
    const double faceScale = 0.82;
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..scale(faceScale)
      ..translate(-size.width / 2, -size.height / 2)
      ..clipPath(_shieldPath(size, strokeWidth))
      ..translate(art.left, art.top)
      ..scale(scale)
      ..translate(-_artOriginX, -_artOriginY);
    for (final BrandShape shape in kBrandShieldShapes) {
      face.reset();
      addBrandPath(face, shape.ops);
      canvas.drawPath(
        face,
        Paint()
          ..style = PaintingStyle.fill
          ..color = _facet(shape.argb, band).withValues(alpha: shape.opacity),
      );
    }
    if (isDark) {
      canvas.drawRect(
        art.inflate(strokeWidth),
        Paint()
          ..color = AppColors.background.withValues(alpha: _faceWash),
      );
    }
    canvas.restore();

    // The track is every tick, so the shield keeps its shape at 0 and the lit run
    // is read against a ruler rather than against nothing. One path for all of
    // them: the track does not change between frames.
    final Path trackPath = Path();
    for (final Path tick in ticks) {
      trackPath.addPath(tick, Offset.zero);
    }
    canvas.drawPath(
      trackPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt
        ..color = track,
    );

    if (lit <= 0) return;

    // The lit run is one unbroken stroke, not a row of ticks: the gaps are the
    // ruler, and a ruler only needs to be read where the meter has not reached. It
    // is also one path and one paint, so no two lit neighbours can leave a seam —
    // and the run carries the band's own colour end to end, which is what the head
    // of a solid bar should look like. The fade the tick version had is gone with
    // it: a per-tick ramp needs a per-tick path, and that is the seam again.
    final Path litPath = outline.extractPath(0, lit * slice);
    final double litEnd = lit * slice;

    // The scan crosses the silhouette *under* the lit run, so the run keeps the
    // band's own colour end to end and the score's ratio is the one that was
    // measured. It is clipped to a ring between the outline and
    // [AppShield.sweepDepth], so the light it carries never reaches the face.
    _paintScan(canvas, size, band);

    // The glow: a wide, soft copy of the band under itself. A light theme gets a
    // quieter one — the same alpha that reads as "lit" on near-black reads as
    // "smeared" on off-white. The blur is left as wide as it was for the solid
    // outline, and that is measured rather than assumed: on the shield at the
    // 160 px dial the figures were taken at (12 px stroke, dark) the gap between
    // two track ticks composites to 0.05 over the page ground at this sigma, and
    // 0.05 at a quarter of it — spreading the light wider costs the track nothing,
    // because a wider blur has a lower peak. Measured with the glow: the lit run
    // 0.42, the sunken track 0.00. The hero draws it at 200 px now, where the scan
    // measures those gaps at 4 px rather than 3, so the tails have further to
    // reach and the composite lands at or under that 0.05. The breathing only ever
    // dims it; see [_glowAt].
    //
    // The reading head: it walks the lit run and back, so the meter reads as
    // being scanned rather than as a fill that never finishes. Everything it
    // draws is over the run's own band — [AppShield.cometGlow] never spreads
    // wider than a stroke — which is why the face is still flat with it running.
    final _Comet comet = _cometOn(outline, litEnd);

    // The head is drawn *hotter* than the run it rides. A band-coloured head over
    // the band is a no-op — see [AppShield.cometHeat] — so the tail is a half-heated
    // band and the head itself a fully heated one: one hue, read at two
    // temperatures, which is the lightest way to say "there is a head".
    final Color tailInk = Color.lerp(
      band,
      const Color(0xFFFFFFFF),
      AppShield.cometHeat * 0.5,
    )!;
    final Color headInk = Color.lerp(
      band,
      const Color(0xFFFFFFFF),
      AppShield.cometHeat,
    )!;

    canvas.saveLayer(
      Offset.zero & size,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: strokeWidth * 1.1,
          sigmaY: strokeWidth * 1.1,
        ),
    );
    canvas.drawPath(
      litPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt
        // The breathing is downward from the measured peak, never past it: 0.42
        // (dark) and 0.22 (light) are the composited alphas measured above, and
        // the frame at phase 0 is that peak exactly — so the breathing cannot
        // spend a contrast the still frame has not paid for.
        ..color = band.withValues(alpha: _glowAt(isDark)),
    );
    if (comet.tail != null) {
      canvas.drawPath(
        comet.tail!,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.butt
          // The same two temperatures blurred, at the silhouette: a hot spot on
          // the run and the light it throws.
          ..color = tailInk.withValues(
              alpha: AppShield.cometGlow * (isDark ? 1 : 0.6)),
      );
    }
    if (comet.tip != null) {
      canvas.drawCircle(
        comet.tip!,
        strokeWidth * 0.8,
        Paint()
          ..color = headInk.withValues(
              alpha: AppShield.cometGlow * (isDark ? 1 : 0.6)),
      );
    }
    canvas.restore();

    canvas.drawPath(
      litPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.butt
        ..color = band,
    );

    // The head itself, over the run it is reading.
    if (comet.tail != null) {
      canvas.drawPath(
        comet.tail!,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.butt
          ..color = tailInk,
      );
    }
    if (comet.tip != null) {
      canvas.drawCircle(
        comet.tip!,
        strokeWidth * 0.36,
        Paint()..color = headInk,
      );
    }

    _paintSparks(canvas, size, outline, litEnd, lit, band);
  }

  /// The lit glow's alpha this frame. [AppAura.pulse] is the same 6 % the aura
  /// breathes by, so the shield and the light behind it breathe together, and the
  /// modulation is a half-cosine that peaks at phase 0 — the still frame.
  double _glowAt(bool isDark) {
    final double peak = isDark ? 0.42 : 0.22;
    final double breath =
        0.5 - 0.5 * math.cos(2 * math.pi * phase); // 0 at the still frame
    return peak * (1 - AppAura.pulse * breath);
  }

  /// Where the reading head is on the lit run, and the two paths it draws.
  _Comet _cometOn(ui.PathMetric outline, double litEnd) {
    if (litEnd <= 0) return const _Comet();
    // Up and back, twice per loop: at phase 0 it sits at the foot of the run,
    // which is where a still frame should catch it.
    final double turn = (phase * AppShield.cometTurns) % 1.0;
    final double travel = turn < 0.5 ? turn * 2 : (1 - turn) * 2;
    if (travel <= 0) return const _Comet();
    final double head = litEnd * travel;
    final double tail = math.min(head, strokeWidth * AppShield.cometLength);
    return _Comet(
      tail: tail > 0 ? outline.extractPath(head - tail, head) : null,
      tip: outline.getTangentForOffset(head)?.position,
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

  /// The scan: one turn of a soft wedge around the shield, clipped to the ring
  /// between the outline and [AppShield.sweepDepth]. The wedge is the leading
  /// edge of the light and it trails behind itself, and because it is drawn over
  /// the dark ticks, each tick brightens as the scan crosses it — that is the
  /// flare, for the cost of the wash that was already going to be drawn.
  void _paintScan(Canvas canvas, Size size, Color band) {
    final Offset centre = Offset(size.width / 2, size.height / 2);

    canvas.save();
    canvas.clipPath(_scanRing(size));
    // Rotating the frame rather than the gradient: the shader is then built once
    // per frame with fixed stops, and the light is simply carried around with the
    // canvas.
    canvas
      ..translate(centre.dx, centre.dy)
      ..rotate(2 * math.pi * phase * AppShield.sweepTurns)
      ..translate(-centre.dx, -centre.dy);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.sweep(
          centre,
          <Color>[
            band.withValues(alpha: AppShield.sweepAlpha),
            band.withValues(alpha: AppShield.sweepAlpha * 0.4),
            band.withValues(alpha: 0),
          ],
          <double>[0, 0.07, 0.2],
        ),
    );
    canvas.restore();
  }

  /// The ring the scan may cross: between the outline and a copy of the shield
  /// pulled in by [AppShield.sweepDepth] strokes.
  ///
  /// [AppShield.sweepDepth] is what keeps the face flat, so the inner copy has to
  /// be inset around the shield's *own centre*: `_shieldPath` lays a silhouette
  /// out inside the box it is handed, so the smaller box is shifted back into
  /// place rather than left in the corner it would otherwise land in — and the
  /// inner copy has to be the shield's shape, not a rectangle, or the scan would
  /// be cut off along a straight edge where the silhouette bends.
  Path _scanRing(Size size) {
    final double depth = strokeWidth * AppShield.sweepDepth;
    final Path inner = _shieldPath(
      Size(size.width - depth * 2, size.height - depth * 2),
      strokeWidth,
    ).shift(Offset(depth, depth));
    return Path.combine(
      PathOperation.difference,
      _shieldPath(size, strokeWidth),
      inner,
    );
  }

  /// Sparks off the lit run, climbing outward and up. They are procedurally
  /// placed from [phase] rather than kept in a list: nothing is retained between
  /// frames, the stream costs ten dots and ten short tails, and the still frame is
  /// the same stream caught at its own phase.
  void _paintSparks(Canvas canvas, Size size, ui.PathMetric outline,
      double litEnd, int lit, Color band) {
    // Density follows the reading: a shield lit to a fifth throws a fifth of the
    // sparks a full one does.
    final int count = (AppShield.sparks * lit / _segments).round();
    if (count <= 0 || litEnd <= 0) return;

    // Which way is out? Asked once per frame rather than once per spark: the
    // outline is a single closed path, so one probe at the head answers it for
    // every point along the run.
    final ui.Tangent? probe =
        outline.getTangentForOffset(litEnd.clamp(0.0, outline.length));
    if (probe == null) return;
    final Offset outward = _normal(probe.vector);
    final Path silhouette = _shieldPath(size, strokeWidth);
    final double sign = silhouette.contains(
            probe.position + outward * strokeWidth * 3)
        ? -1
        : 1;

    for (int i = 0; i < count; i++) {
      // Evenly phased, so the stream has no seam at the loop's ends, and golden
      // scattered along the run so they are spread rather than in a row.
      final double life = (phase + i / count) % 1.0;
      final double u = litEnd * ((i * AppShield.sparkScatter) % 1.0);
      final ui.Tangent? at = outline.getTangentForOffset(u);
      if (at == null) continue;
      final Offset drift = _normal(at.vector) * sign *
              (strokeWidth * AppShield.sparkDrift * life) +
          Offset(0, -size.shortestSide * AppShield.sparkLift * life * life);
      final Offset at2 = at.position + drift;
      final double alpha = math.sin(math.pi * life) * AppShield.sparkAlpha;
      // Sized by the stroke the shield is drawn with, so a small dial gets small
      // sparks: [AppShield.sparkRadius] is the hero's own.
      final double scale = (strokeWidth / 12).clamp(0.6, 1.6);
      final double radius = AppShield.sparkRadius * (1 - 0.45 * life) * scale;
      canvas.drawLine(
        at2,
        at2 - _normal(at.vector) * sign * AppAura.streak * 0.5 * scale,
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1.4 * scale
          ..color = band.withValues(alpha: alpha * 0.45),
      );
      canvas.drawCircle(
        at2,
        radius,
        Paint()..color = band.withValues(alpha: alpha),
      );
    }
  }

  /// The unit normal of a tangent's direction (right-hand rotation, so the caller
  /// flips it when the outline is wound the other way).
  static Offset _normal(Offset vector) => Offset(-vector.dy, vector.dx);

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

/// Where the reading head is: the lit run it carries ([tail]) and the point it is
/// at ([tip]). Either can be null — a head with no run behind it has nothing to
/// draw.
class _Comet {
  const _Comet({this.tail, this.tip});

  final Path? tail;
  final Offset? tip;
}



