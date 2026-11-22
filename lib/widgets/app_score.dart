import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// The score ring: a status band wrapped around a number.
///
/// The band is [AppColors.scoreColor] (`>= 80` green, `>= 50` orange, else red),
/// the same function every other score in the product reads, so the ring can
/// never disagree with the numbers beside it. The track is
/// [AppColors.surfaceSunken] — that is the `backgroundColor` of a determinate
/// `CircularProgressIndicator`, which is why the ring needs no animation and no
/// second painter.
///
/// The figure is [AppTextSlot.displayMedium] and the optional caption sits
/// under it, both inside the ring.
class AppScoreRing extends StatelessWidget {
  const AppScoreRing({
    super.key,
    required this.score,
    this.caption,
    this.captionKey,
    this.size = AppSpace.giant * 2,
    this.strokeWidth = AppSpace.md,
  });

  final int score;
  final String? caption;
  final String? captionKey;
  final double size;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    final band = AppColors.scoreColor(score);
    final hasCaption = caption != null || captionKey != null;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          SizedBox.expand(
            child: CircularProgressIndicator(
              value: score.clamp(0, 100) / 100,
              strokeWidth: strokeWidth,
              strokeCap: StrokeCap.round,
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
    );
  }
}
