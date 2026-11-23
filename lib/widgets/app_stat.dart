import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_card.dart';
import 'app_text.dart';

/// One figure with its label: the dashboard's unit of "a number that matters".
///
/// The value is a hero ([AppTextSlot.display]) tabular figure, the label a
/// caption, and [delta] an optional signed line coloured `green`/`red`. The
/// figure and its icon take [accent] when given, so a tile can speak in its
/// family's hue.
class AppStat extends StatelessWidget {
  const AppStat({
    super.key,
    required this.value,
    this.label,
    this.labelKey,
    this.delta,
    this.icon,
    this.accent,
    this.onTap,
  }) : assert(label != null || labelKey != null,
            'a stat needs a label or a labelKey');

  final String value;
  final String? label;
  final String? labelKey;
  final num? delta;
  final IconData? icon;
  final Color? accent;
  final VoidCallback? onTap;

  static String _signed(num value) {
    final rounded = value == value.roundToDouble()
        ? value.round().toString()
        : value.toString();
    return value > 0 ? '+$rounded' : rounded;
  }

  @override
  Widget build(BuildContext context) {
    final hue = accent ?? AppColors.text;
    return AppCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: AppIconSize.lg, color: accent ?? AppColors.muted),
                AppSpace.gapSm,
              ],
              AppNumber(value, slot: AppTextSlot.display, color: hue),
            ],
          ),
          AppSpace.gapSm,
          AppText.caption(appLabel(context, key: labelKey, text: label)),
          if (delta != null) ...<Widget>[
            AppSpace.gapXs,
            AppNumber(
              _signed(delta!),
              slot: AppTextSlot.caption,
              color: delta! >= 0 ? AppColors.green : AppColors.red,
            ),
          ],
        ],
      ),
    );
  }
}

/// A responsive row of [AppStat]s: one column below [AppBreak.compact], two
/// below [AppBreak.medium], four above. The gaps are [AppSpace.xl], so the
/// tiles keep their rhythm as the window narrows.
class AppStatGrid extends StatelessWidget {
  const AppStatGrid({super.key, required this.stats});

  final List<Widget> stats;

  @override
  Widget build(BuildContext context) {
    final columns = context.isCompact
        ? 1
        : (context.isMedium ? 2 : 4);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final gaps = (columns - 1) * AppSpace.xl;
        final width = (constraints.maxWidth - gaps) / columns;
        return Wrap(
          spacing: AppSpace.xl,
          runSpacing: AppSpace.xl,
          children: <Widget>[
            for (final stat in stats) SizedBox(width: width, child: stat),
          ],
        );
      },
    );
  }
}

/// A labelled progress bar: [value] in 0..1 on a `surfaceSunken` track, filled
/// with a token colour. The value is `LinearProgressIndicator`'s own, so it is
/// RTL-aware and needs no animation of its own.
///
/// [animate] fills the bar from zero once on first paint. It is off by default:
/// a meter that moves on a screen the user is comparing against another screen
/// is noise, so only the dashboard's hero asks for it.
class AppMeter extends StatelessWidget {
  const AppMeter({
    super.key,
    this.label,
    this.labelKey,
    required this.value,
    this.color,
    this.showValue = true,
    this.animate = false,
  }) : assert(label != null || labelKey != null,
            'a meter needs a label or a labelKey');

  final String? label;
  final String? labelKey;
  final double value;
  final Color? color;
  final bool showValue;
  final bool animate;

  Widget _bar(double value, Color? colour) => LinearProgressIndicator(
        value: value,
        minHeight: AppSpace.sm,
        color: colour ?? AppColors.cyan,
        backgroundColor: AppColors.surfaceSunken,
        borderRadius: AppRadius.borderPill,
      );

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: AppText.body(appLabel(context, key: labelKey, text: label)),
            ),
            if (showValue)
              AppNumber('${(v * 100).round()}%',
                  slot: AppTextSlot.caption, color: AppColors.muted),
          ],
        ),
        AppSpace.gapSm,
        if (animate)
          TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: v),
            duration: AppMotion.of(context, AppMotion.slow),
            curve: Curves.easeOutCubic,
            builder: (BuildContext context, double filled, Widget? _) =>
                _bar(filled, color),
          )
        else
          _bar(v, color),
      ],
    );
  }
}
