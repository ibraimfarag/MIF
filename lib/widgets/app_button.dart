import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// The weight of an action. The theme owns the fill, border and label style;
/// this enum only chooses which of the three Material buttons (or the danger
/// fill) is used.
enum AppButtonTone { primary, secondary, ghost, danger }

/// The shared control height, from the tokens so the theme and this widget
/// can never disagree about it.
const double appControlHeight = AppControl.height;

/// A labelled action.
///
/// The four tones map onto the theme: [AppButtonTone.primary] is the fill,
/// `.secondary` the outline, `.ghost` the bare label — all three read their
/// colours and radius from `filledButtonTheme`/`outlinedButtonTheme`/
/// `textButtonTheme`. `.danger` is the one that names a colour, because the
/// theme has no red button: it fills [AppColors.red] with the scheme's
/// `onError` ink.
///
/// [busy] shows a small spinner where the icon would be and disables the button
/// while the action runs, so a double-click cannot fire it twice.
class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    this.label,
    this.labelKey,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.tooltip,
  })  : tone = AppButtonTone.primary,
        assert(label != null || labelKey != null,
            'a button needs a label or a labelKey');

  const AppButton.primary(this.label,
      {super.key, required this.onPressed, this.icon, this.busy = false, this.tooltip})
      : labelKey = null,
        tone = AppButtonTone.primary;

  const AppButton.secondary(this.label,
      {super.key, required this.onPressed, this.icon, this.busy = false, this.tooltip})
      : labelKey = null,
        tone = AppButtonTone.secondary;

  const AppButton.ghost(this.label,
      {super.key, required this.onPressed, this.icon, this.busy = false, this.tooltip})
      : labelKey = null,
        tone = AppButtonTone.ghost;

  const AppButton.danger(this.label,
      {super.key, required this.onPressed, this.icon, this.busy = false, this.tooltip})
      : labelKey = null,
        tone = AppButtonTone.danger;

  final String? label;
  final String? labelKey;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;
  final String? tooltip;
  final AppButtonTone tone;

  /// The shared control metrics: the tone's colours, plus the [appControlHeight]
  /// floor. A style with only the fields a tone changes leaves the theme's
  /// shape, label and padding in place.
  ButtonStyle _style(BuildContext context) {
    // Height, minimum width and padding all come from AppControl (the theme
    // carries the same values, so a raw Material button matches too).
    if (tone != AppButtonTone.danger) {
      return const ButtonStyle(
        minimumSize: WidgetStatePropertyAll<Size>(AppControl.minSize),
        padding: WidgetStatePropertyAll<EdgeInsets>(AppControl.padding),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );
    }
    return FilledButton.styleFrom(
      backgroundColor: AppColors.red,
      foregroundColor: context.scheme.onError,
      minimumSize: AppControl.minSize,
      padding: AppControl.padding,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = appLabel(context, key: labelKey, text: label);
    final enabled = busy ? null : onPressed;
    final ground = tone == AppButtonTone.danger
        ? context.scheme.onError
        : (tone == AppButtonTone.primary
            ? AppColors.background
            : AppColors.cyan);
    final Widget? leading = busy
        ? SizedBox(
            width: AppIconSize.xs,
            height: AppIconSize.xs,
            child: CircularProgressIndicator(strokeWidth: 2, color: ground),
          )
        : (icon == null ? null : Icon(icon, size: AppIconSize.sm));

    final Widget content = leading == null
        ? Text(text)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[leading, AppSpace.gapHMd, Text(text)],
          );

    final Widget button = switch (tone) {
      AppButtonTone.primary ||
      AppButtonTone.danger =>
        FilledButton(onPressed: enabled, style: _style(context), child: content),
      AppButtonTone.secondary =>
        OutlinedButton(onPressed: enabled, style: _style(context), child: content),
      AppButtonTone.ghost =>
        TextButton(onPressed: enabled, style: _style(context), child: content),
    };
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

/// A bare icon button: one [AppIconSize.sm] glyph, an optional tooltip, and a
/// [AppColors.surfaceRaised] hover ground read from the icon-button theme.
class AppIconAction extends StatelessWidget {
  const AppIconAction({
    super.key,
    required this.icon,
    this.tooltip,
    required this.onPressed,
    this.color,
  });

  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, size: AppIconSize.sm, color: color),
      tooltip: tooltip,
      onPressed: onPressed,
      // Icon-only exception to the labelled standard: a 40x40 square
      // (AppControl.iconOnlySize), never the 112 px labelled minimum width.
      style: IconButton.styleFrom(
        hoverColor: AppColors.surfaceRaised,
        minimumSize: AppControl.iconOnlySize,
        maximumSize: AppControl.iconOnlySize,
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}
