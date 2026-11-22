import 'package:flutter/material.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/tokens.dart';

/// The theme, read off a `BuildContext` in one hop.
///
/// A screen that recomputes `Theme.of(context).textTheme.titleMedium` in twenty
/// places is one `ThemeData` change away from twenty different results. These
/// getters are the single spelling the shared widgets use, and the two width
/// getters keep a breakpoint an [AppBreak] token instead of a number.
extension AppThemeContext on BuildContext {
  /// The active `TextTheme`. A widget asks for a slot, never a size.
  TextTheme get textTheme => Theme.of(this).textTheme;

  /// The active `ColorScheme`, for the roles this UI does read (`onError`).
  ColorScheme get scheme => Theme.of(this).colorScheme;

  /// True below [AppBreak.compact]: the sidebar collapses and grids stack.
  bool get isCompact => MediaQuery.sizeOf(this).width < AppBreak.compact;

  /// True below [AppBreak.medium]: a two-column page drops to one column. The
  /// bands overlap on purpose, so a caller cascades compact, then medium, then
  /// the wide layout.
  bool get isMedium => MediaQuery.sizeOf(this).width < AppBreak.medium;

  /// True when the platform asks for reduced motion. Durations still go through
  /// [AppMotion.of]; this exists for the rare widget that must branch on the
  /// flag rather than shorten a single duration.
  bool get reducesMotion => MediaQuery.disableAnimationsOf(this);
}

/// Resolves a caller-supplied label. An explicit [text] wins, otherwise [key] is
/// read through the app's translator. Widgets accept both so a screen can keep
/// every string in the language packs while a test, or a value already
/// translated upstream, passes a plain string.
String appLabel(BuildContext context, {String? key, String? text}) {
  if (text != null) return text;
  assert(key != null, 'a label needs a literal or a translation key');
  return key == null ? '' : context.tr(key);
}

/// [appLabel] for a label that is genuinely optional — a field's hint, a
/// dropdown's placeholder. Resolves to null when the caller supplied neither a
/// literal nor a key, so the control simply has no hint instead of asserting.
String? appLabelOrNull(BuildContext context, {String? key, String? text}) {
  if (text == null && key == null) return null;
  return appLabel(context, key: key, text: text);
}

/// The type slots. A caller says *what* a line is and the theme decides how big
/// it is. [displayMedium] is separate from [display] only so a score ring's
/// figure can sit one step below a hero number; [display] is the hero.
enum AppTextSlot {
  display,
  displayMedium,
  headline,
  title,
  subtitle,
  body,
  caption,
  label,
  micro,
}

/// Maps a slot to the `TextTheme` name the design document records. Kept beside
/// the enum so a new slot cannot be added without deciding its size.
TextStyle _slotStyle(TextTheme theme, AppTextSlot slot) => switch (slot) {
      AppTextSlot.display => theme.displayLarge!,
      AppTextSlot.displayMedium => theme.displayMedium!,
      AppTextSlot.headline => theme.headlineMedium!,
      AppTextSlot.title => theme.titleLarge!,
      AppTextSlot.subtitle => theme.titleMedium!,
      AppTextSlot.body => theme.bodyMedium!,
      AppTextSlot.caption => theme.bodySmall!,
      AppTextSlot.label => theme.labelLarge!,
      AppTextSlot.micro => theme.labelSmall!,
    };

/// A `Text` that takes a slot from the theme instead of a size.
///
/// `AppText.body` is body copy; `AppText.title` is a card title. The colour
/// comes from the slot (headings are `textStrong`, captions `muted`), and
/// [color] is the one escape hatch for a hue a slot cannot know — a severity, a
/// delta.
class AppText extends StatelessWidget {
  /// Body copy: the slot an unstyled line resolves to.
  const AppText(
    this.text, {
    super.key,
    this.slot = AppTextSlot.body,
    this.color,
    this.maxLines,
    this.overflow,
    this.textAlign,
    this.softWrap,
  });

  /// Body copy, spelled out: the same slot the default constructor uses.
  const AppText.body(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.body;

  /// The hero number of a dashboard.
  const AppText.display(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.display;

  /// A screen's dominant figure.
  const AppText.displayMedium(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.displayMedium;

  /// A page title.
  const AppText.headline(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.headline;

  /// A section or card title.
  const AppText.title(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.title;

  /// A subtitle, or a row's primary line.
  const AppText.subtitle(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.subtitle;

  /// Secondary text: a timestamp, a unit.
  const AppText.caption(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.caption;

  /// A button or chip label.
  const AppText.label(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.label;

  /// An overline or a rail label.
  const AppText.micro(this.text, {super.key, this.color, this.maxLines, this.overflow, this.textAlign, this.softWrap})
      : slot = AppTextSlot.micro;

  final AppTextSlot slot;
  final String text;
  final Color? color;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;
  final bool? softWrap;

  @override
  Widget build(BuildContext context) {
    final style = _slotStyle(context.textTheme, slot);
    return Text(
      text,
      style: color == null ? style : style.copyWith(color: color),
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
      softWrap: softWrap,
    );
  }
}

/// A number set in tabular figures so its digits keep the same width as the
/// value changes — a counter that jitters as it climbs is the reason this type
/// exists.
///
/// The run is forced LTR: digits and `%`/`/` are read left to right even when
/// the surrounding layout is RTL, the same rule the dashboard's `/100` follows.
class AppNumber extends StatelessWidget {
  const AppNumber(
    this.text, {
    super.key,
    this.slot = AppTextSlot.body,
    this.color,
    this.maxLines,
    this.overflow,
    this.textAlign,
  });

  final AppTextSlot slot;
  final String text;
  final Color? color;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final base = _slotStyle(context.textTheme, slot);
    final style = (color == null ? base : base.copyWith(color: color)).copyWith(
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        text,
        style: style,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: textAlign,
      ),
    );
  }
}
