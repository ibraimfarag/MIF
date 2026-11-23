import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// How a score ring is drawn.
///
/// [flat] is a plain band: one colour, one thickness, legible at 80 px and
/// cheap enough to paint on a list row. [shield] is the dashboard hero — a
/// gradient sweep, a glow on the band's own ring, a number that counts up to
/// the score, and a one-word verdict under it. The two share the score→colour
/// rule, so a report can never show "97" in orange on one screen and green on
/// another.
enum AppRingVariant { flat, shield }

/// The ring that states a 0..100 score.
///
/// The number is the point, so everything else is quiet: a sunken track, the
/// band in the verdict's colour, the score in `display`, and the verdict in the
/// same colour one step down the type scale. Nothing here reads a colour
/// literal — every value comes from [AppColors] / [AppSpace] / [AppRadius], so
/// toggling dark/light re-colours the whole ring on the next frame.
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

    // Shield: one animation drives both the arc and the digits, so the number
    // and the band are always telling the same story mid-flight. Reduced motion
    // collapses it to the final frame ([AppMotion.of] returns zero).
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
                  CustomPaint(
                    size: Size.square(size),
                    painter: _ShieldArcPainter(
                      progress: t,
                      band: band,
                      track: AppColors.surfaceSunken,
                      strokeWidth: strokeWidth,
                    ),
                  ),
                  // The face is scaled down rather than clipped: a three-digit
                  // score, a small ring or a long verdict word stays readable
                  // inside the dial instead of overflowing it.
                  FittedBox(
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
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Paints the shield variant's arc: the sunken track, a blurred copy of the band
/// riding on the band's own ring (the glow), and the band itself as a sweep that
/// fades along its length.
///
/// The glow is deliberately confined to the ring the band occupies — it never
/// washes the middle of the dial, because the score and the verdict are read
/// there and this codebase's contrast rules are measured on a flat ground.
class _ShieldArcPainter extends CustomPainter {
  const _ShieldArcPainter({
    required this.progress,
    required this.band,
    required this.track,
    required this.strokeWidth,
  });

  /// 0..1 of the dial that is filled.
  final double progress;
  final Color band;
  final Color track;
  final double strokeWidth;

  /// Where the arc starts: straight up, so a full score closes at the top and a
  /// rising number reads like a needle.
  static const double _start = -math.pi / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final double radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    if (radius <= 0) return;
    final Rect rect = Rect.fromCircle(center: size.center(Offset.zero), radius: radius);
    final double sweep = 2 * math.pi * progress.clamp(0.0, 1.0);

    final Paint trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawArc(rect, 0, 2 * math.pi, false, trackPaint);

    if (sweep <= 0) return;

    // The glow: a wide, soft copy of the band under itself. A light theme gets a
    // quieter one — the same alpha that reads as "lit" on near-black reads as
    // "smeared" on off-white.
    final bool isDark = AppColors.background.computeLuminance() < 0.5;
    canvas.drawArc(
      rect,
      _start,
      sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..color = band.withValues(alpha: isDark ? 0.34 : 0.16)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, strokeWidth * 0.85),
    );

    final Paint bandPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    if (sweep > 0.02) {
      // A sweep that fades from the band's colour to 55 % of itself: the head of
      // the arc reads as the score, the tail as the road it travelled.
      bandPaint.shader = SweepGradient(
        startAngle: _start,
        endAngle: _start + sweep,
        colors: <Color>[band, band.withValues(alpha: 0.55)],
      ).createShader(rect);
    } else {
      bandPaint.color = band;
    }
    canvas.drawArc(rect, _start, sweep, false, bandPaint);
  }

  @override
  bool shouldRepaint(_ShieldArcPainter old) =>
      old.progress != progress ||
      old.band != band ||
      old.track != track ||
      old.strokeWidth != strokeWidth;
}