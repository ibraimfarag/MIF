// The natural alert card, drawn once for both surfaces that show it
// (D-024, D-073): the desktop alert window, which is where a card lives
// now, and the in-app corner overlay, which is only the fallback for a
// desktop surface that could not start.
//
// The engine decides and words the card (`notify/alert.rs`); this paints
// it and reports the two actions. It reads no provider and no language
// pack: the labels arrive resolved, because the desktop window is a
// second process that holds no settings of its own.
import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/alert_card.dart';
import 'package:mics_app/widgets/app_text.dart';
import 'package:mics_app/widgets/brand_shield.dart';

/// The card's own words, resolved by whichever surface shows it.
class AlertCardLabels {
  const AlertCardLabels({
    required this.open,
    required this.dismiss,
    required this.dismissTooltip,
    required this.crashNotSent,
  });

  final String open;
  final String dismiss;
  final String dismissTooltip;
  final String crashNotSent;
}

class AlertCardTile extends StatelessWidget {
  const AlertCardTile({
    super.key,
    required this.card,
    required this.labels,
    required this.onOpen,
    required this.onDismiss,
    this.animateEntrance = true,
  });

  final AlertCard card;
  final AlertCardLabels labels;

  /// Open the screen that explains this class of alert.
  final VoidCallback onOpen;

  /// Close this card. The record stays in the notification centre.
  final VoidCallback onDismiss;

  /// Whether the card slides in itself. The desktop window slides as a
  /// whole, so its cards arrive still; the in-app overlay has no window
  /// to move, so the card does the arriving.
  final bool animateEntrance;

  /// The wash the logo sits on: the severity's own ground, so the circle
  /// carries the same signal the strip at the foot of the card does.
  Color get _wash => switch (card.severity) {
        'critical' => AppColors.errorWash,
        'high' || 'medium' => AppColors.warningWash,
        _ => AppColors.accentWash,
      };

  @override
  Widget build(BuildContext context) {
    final color = card.severityColor;
    final bugId = card.bugId;
    final rtl = Directionality.of(context) == TextDirection.rtl;

    // The natural card: the raised navy (cream in light mode) ground, the
    // softest corner in the system, the brand shield in a severity-tinted
    // circle at the start side, and the two actions under the words — Open
    // filled, Dismiss outlined, in reading order, so in Arabic Open sits
    // right of Dismiss. The strip at the foot is the severity, not a
    // countdown: a card never auto-hides (D-024), so a draining bar would
    // promise an expiry that never comes.
    final cardBody = Material(
      color: AppColors.surfaceRaised,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
        side: BorderSide(color: AppColors.border.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: AppSpace.xl,
              top: AppSpace.xl,
              end: AppSpace.xl,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: _wash,
                          shape: BoxShape.circle,
                        ),
                        child: const BrandLogo(size: Size(24, 30)),
                      ),
                      // The kind's glyph gave way to the logo, so the
                      // severity rides on a dot at the circle's foot.
                      PositionedDirectional(
                        end: 0,
                        bottom: 0,
                        child: Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: AppColors.surfaceRaised,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                AppSpace.gapHLg,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InkWell(
                        onTap: onOpen,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              card.title,
                              style: context.textTheme.titleLarge,
                            ),
                            if (bugId != null) ...[
                              AppSpace.gapXs,
                              // The bug id is the one thing a user reads
                              // out to whoever supports the build, so it is
                              // monospaced and selectable.
                              Directionality(
                                textDirection: TextDirection.ltr,
                                child: SelectableText(
                                  bugId,
                                  style: AppTheme.mono(
                                    size: 11,
                                    color: AppColors.text,
                                  ),
                                ),
                              ),
                            ],
                            AppSpace.gapXs,
                            Text(
                              card.body,
                              style: context.textTheme.bodyMedium,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (card.detail != null &&
                                card.detail!.trim().isNotEmpty) ...[
                              AppSpace.gapXs,
                              // The technical line stands alone and reads
                              // left-to-right, so a path cannot scramble
                              // the Arabic sentence above it.
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: SelectableText(
                                    card.detail!,
                                    style: AppTheme.mono(
                                      size: 11,
                                      color: AppColors.muted,
                                    ),
                                    maxLines: 3,
                                  ),
                                ),
                              ),
                            ],
                            if (card.kind == 'crash') ...[
                              AppSpace.gapXs,
                              AppText.caption(labels.crashNotSent),
                            ],
                          ],
                        ),
                      ),
                      AppSpace.gapLg,
                      // Flexible, so a long translation shrinks a label
                      // instead of pushing the card wider than its corner.
                      Row(
                        children: [
                          Flexible(
                            child: FilledButton(
                              onPressed: onOpen,
                              style: FilledButton.styleFrom(
                                shape: const RoundedRectangleBorder(
                                  borderRadius: AppRadius.borderLg,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpace.xl,
                                ),
                                minimumSize: const Size(0, 38),
                              ),
                              child: Text(
                                labels.open,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          AppSpace.gapHMd,
                          Flexible(
                            child: Tooltip(
                              message: labels.dismissTooltip,
                              child: OutlinedButton(
                                onPressed: onDismiss,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppColors.muted,
                                  side: BorderSide(
                                    color: AppColors.border
                                        .withValues(alpha: 0.65),
                                  ),
                                  shape: const RoundedRectangleBorder(
                                    borderRadius: AppRadius.borderLg,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpace.xl,
                                  ),
                                  minimumSize: const Size(0, 38),
                                ),
                                child: Text(
                                  labels.dismiss,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: AppSpace.xl,
              end: AppSpace.xl,
              top: AppSpace.lg,
              bottom: AppSpace.lg,
            ),
            child: Container(
              height: 4,
              decoration: BoxDecoration(
                color: color,
                borderRadius: AppRadius.borderPill,
              ),
            ),
          ),
        ],
      ),
    );

    if (!animateEntrance) return cardBody;
    // Slide in from the corner the card lives in — the end side, right in
    // LTR and left in RTL. The tile's key is the card itself, so a card
    // already on screen does not slide again when a newer one lands.
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.of(context, AppMotion.calm),
      curve: AppMotion.standard,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset((rtl ? -1 : 1) * (1 - t) * 56, 0),
          child: child,
        ),
      ),
      child: cardBody,
    );
  }
}

/// The brand shield at small size: the owner's art replayed from
/// `brand_shield.dart` — the same shapes the score dial paints faint
/// through its glass, here at full strength because this is the logo.
/// The alert card and the tray's Quick Control header both wear it.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, required this.size});

  final Size size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: size, painter: const _BrandLogoPainter());
}

class _BrandLogoPainter extends CustomPainter {
  const _BrandLogoPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / kBrandShieldWidth;
    canvas
      ..save()
      ..scale(scale)
      ..translate(
        -(kBrandShieldCentreX - kBrandShieldWidestHalfWidth),
        -kBrandShieldTop,
      );
    final path = Path();
    for (final shape in kBrandShieldShapes) {
      path.reset();
      addBrandPath(path, shape.ops);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.fill
          ..color = Color(shape.argb).withValues(alpha: shape.opacity),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BrandLogoPainter oldDelegate) => false;
}
