import 'package:flutter/material.dart';

/// The geometry, motion and type-size half of the design system.
///
/// Colours live in `AppColors` (`app_theme.dart`) because they are mode-switched
/// statics; the tokens here are the same in both modes, so nothing in this file
/// has to be re-applied when the theme flips. Screens must read these instead of
/// writing raw numbers: a `16` in a screen file is how the old UI ended up with
/// eight slightly different page paddings. Nothing automated catches that — the
/// QA sweep walks screens and controls, not numbers — so the rule is held by
/// review, and `test/ui_type_scale_test.dart` pins the scale that a screen is
/// supposed to be reading from.
///
/// The spacing grid is 4 px with 8 px as the working step. Radii step up with
/// the surface's "height": [AppRadius.md] for controls, [AppRadius.lg] for
/// cards, [AppRadius.xl] for floating panels.
///
/// Keep this file colour-free: `app_theme.dart` imports it to build both
/// `ThemeData`s, and an import back the other way would be a cycle.
class AppSpace {
  const AppSpace._();

  /// 2 — hairline separation inside a control.
  static const double xxs = 2;

  /// 4 — the grid unit.
  static const double xs = 4;

  /// 6 — icon-to-label.
  static const double sm = 6;

  /// 8 — the working step: rows, chips, dense stacks.
  static const double md = 8;

  /// 12 — inside a card, between related controls.
  static const double lg = 12;

  /// 16 — card padding, between groups.
  static const double xl = 16;

  /// 20 — section padding.
  static const double xxl = 20;

  /// 24 — page padding, between sections.
  static const double xxxl = 24;

  /// 32 — between a page's major blocks.
  static const double huge = 32;

  /// 40 — above a hero.
  static const double giant = 40;

  /// Padding inside a page body, matching the page header's own padding.
  static const EdgeInsets page = EdgeInsets.fromLTRB(xxxl, xxl, xxxl, huge);

  /// Padding inside a card.
  static const EdgeInsets card = EdgeInsets.all(xl);

  /// Padding inside a dense card (a list row, a settings group row).
  static const EdgeInsets cardTight = EdgeInsets.symmetric(
    horizontal: xl,
    vertical: lg,
  );

  /// The gap between a stack's children when they are one thought.
  static const SizedBox gapXs = SizedBox(height: xs);

  /// The gap between a stack's children.
  static const SizedBox gapSm = SizedBox(height: sm);

  /// The gap between a stack's children that are separate controls.
  static const SizedBox gapMd = SizedBox(height: md);

  /// The gap between labelled groups.
  static const SizedBox gapLg = SizedBox(height: lg);

  /// The gap between a page's blocks.
  static const SizedBox gapXl = SizedBox(height: xl);

  /// The gap between two cards in a column.
  static const SizedBox gapXxl = SizedBox(height: xxl);

  /// The horizontal twin of [gapMd], for icon-beside-text rows.
  static const SizedBox gapHMd = SizedBox(width: md);

  /// The horizontal twin of [gapLg].
  static const SizedBox gapHLg = SizedBox(width: lg);
}

/// Corner radii. A surface's radius rises with how far it floats above the page.
class AppRadius {
  const AppRadius._();

  /// 6 — a chip, a badge, a small tag.
  static const double xs = 6;

  /// 8 — a tiny control, an inline code span.
  static const double sm = 8;

  /// 10 — an input, a button, a list row.
  static const double md = 10;

  /// 14 — a card or a panel that sits on the page.
  static const double lg = 14;

  /// 18 — a floating surface: dialog, command palette, popup menu.
  static const double xl = 18;

  /// A fully round capsule: pills, the score ring, avatars.
  static const double pill = 999;

  /// [xs] as a `BorderRadius`.
  static const BorderRadius borderXs = BorderRadius.all(Radius.circular(xs));

  /// [sm] as a `BorderRadius`.
  static const BorderRadius borderSm = BorderRadius.all(Radius.circular(sm));

  /// [md] as a `BorderRadius`, the control default.
  static const BorderRadius borderMd = BorderRadius.all(Radius.circular(md));

  /// [lg] as a `BorderRadius`, the card default.
  static const BorderRadius borderLg = BorderRadius.all(Radius.circular(lg));

  /// [xl] as a `BorderRadius`, the floating-surface default.
  static const BorderRadius borderXl = BorderRadius.all(Radius.circular(xl));

  /// [pill] as a `BorderRadius`, for capsule shapes.
  static const BorderRadius borderPill =
      BorderRadius.all(Radius.circular(pill));
}

/// Motion durations and curves.
///
/// Every duration goes through [of] so a widget honors the platform's
/// "reduce motion" switch instead of animating anyway: the shell and the pages
/// are used for long stretches, and an animation that cannot be turned off is a
/// barrier, not polish.
class AppMotion {
  const AppMotion._();

  /// 120 ms — a hover, a colour change, a focus ring.
  static const Duration quick = Duration(milliseconds: 120);

  /// 180 ms — the default: a row expanding, a chip appearing.
  static const Duration base = Duration(milliseconds: 180);

  /// 260 ms — a panel sliding in, a page section arriving.
  static const Duration calm = Duration(milliseconds: 260);

  /// 400 ms — a one-off, page-level transition.
  static const Duration slow = Duration(milliseconds: 400);

  /// Decelerating: the default for something entering the screen.
  static const Curve standard = Curves.easeOutCubic;

  /// Both ends eased: for something moving from one place to another.
  static const Curve emphasized = Curves.easeInOutCubic;

  /// [duration], or zero when the platform asked for reduced motion.
  static Duration of(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;
}

/// The aura behind a hero: one glow that breathes, the embers coming off it,
/// and the one-shot entrance.
///
/// There is no pointer reach here any more. The depth is not steered, it is
/// lit: a hero that shifts because a cursor crossed it is noise, and the only
/// thing in this card that should move is the light. See `docs/DECISIONS.md`
/// D-062 for why the reach was dropped and why this is the one widget in the
/// app allowed a loop.
class AppAura {
  const AppAura._();

  /// 4 s — one turn of the loop. Every ember is born, climbs and is gone inside
  /// it, and the frame at phase 1 is the frame at phase 0, so the loop has no
  /// seam to see.
  static const Duration period = Duration(seconds: 4);

  /// 16 — embers in the air at once. Enough to read as a stream, few enough
  /// that every one of them is a drawn dot rather than a texture.
  static const int embers = 16;

  /// 0.55 — how far up the box an ember climbs, as a fraction of the hero's
  /// shorter side. Embers that cross the whole card read as rain, not sparks.
  static const double rise = 0.55;

  /// 1.7 px — an ember's radius at birth. It narrows as it cools.
  static const double ember = 1.7;

  /// 9 px — the longest streak drawn behind an ember. This is the whole
  /// difference between sparks and dots.
  static const double streak = 9;

  /// 0.42 — how far off the centre an ember is born, as a fraction of the
  /// shorter side. At 0 they come out of the score and hide it; this puts them
  /// in a ring around the reading, which is where a firewall puts them.
  static const double spread = 0.42;

  /// 7 px — how far sideways an ember wanders on its way up.
  static const double wobble = 7;

  /// 0.06 — how far the glow swells and dims over one turn. The breathing is
  /// what makes a still reading look alive; more than this and it blinks.
  static const double pulse = 0.06;

  /// 22 px — the blur the glow is drawn with. The light has to have no edge,
  /// or the hero looks like it is sitting on a painted disc.
  static const double glowBlur = 22;

  /// 0.96 — the scale the hero blooms up from. Small on purpose: starting at
  /// 0.8 is a zoom, and this is a panel arriving.
  static const double bloomScale = 0.96;

  /// Whether the aura may loop.
  ///
  /// The one mutable token in this file, and it is mutable for a reason: a loop
  /// is the one animation in the app that never settles, so the suites that
  /// have to settle — `pumpAndSettle()`, and a QA capture that has to come out
  /// the same twice (`qa/ui/harness.dart`) — need a way to ask for the still
  /// frame that is not "open the widget and hope". Both harnesses set this
  /// false for the length of a test and put it back afterwards; the app never
  /// touches it. Turn it back on inside a test to watch the loop and pump fixed
  /// durations.
  static bool looping = true;
}

/// Window-width breakpoints. Windows can be dragged to any size, so the shell
/// and the multi-column pages decide from these, never from a magic number.
class AppBreak {
  const AppBreak._();

  /// Below this the sidebar collapses to icons and multi-column grids stack.
  static const double compact = 1024;

  /// Below this a two-column page drops to one column.
  static const double medium = 1320;

  /// At or above this the widest layout is used.
  static const double wide = 1680;
}

/// Icon sizes, so an icon is one of five sizes and never a one-off number.
class AppIconSize {
  const AppIconSize._();

  /// 16 — inside a chip, a badge or a dense row.
  static const double xs = 16;

  /// 20 — beside body text, and the default control icon.
  static const double sm = 20;

  /// 24 — a page or section title icon.
  static const double md = 24;

  /// 32 — a card's leading icon.
  static const double lg = 32;

  /// 40 — the hero icon of an empty state.
  static const double xl = 40;
}

/// The type scale.
///
/// Nine slots, mapped onto Material's own `TextTheme` names so a widget can ask
/// the theme instead of naming a size. The scale is deliberately tight — 10 to
/// 30 px — because a security console is read in long sittings, and because the
/// old UI's loose sizes (10, 10.5, 11, 11.5, 12, 12.5, 13, 13.5, 15, 16, 18)
/// were the visible symptom of having no system at all.
class AppTypography {
  const AppTypography._();

  /// The largest slot: the hero number on a dashboard, 30 px.
  static const double display = 30;

  /// A page title, 21 px.
  static const double headline = 21;

  /// A section or card title, 16 px.
  static const double title = 16;

  /// A subtitle or a list row's primary line, 14 px.
  static const double subtitle = 14;

  /// Body copy, 13 px.
  static const double body = 13;

  /// A button label, 12 px.
  static const double label = 12;

  /// Secondary text: a timestamp, a unit, 11 px.
  static const double caption = 11;

  /// An overline or a rail label, 10 px.
  static const double micro = 10;

  /// The height multiplier body copy is set in — 1.45 opens up Arabic diacritics
  /// and Latin descenders without the line looking loose.
  static const double bodyHeight = 1.45;

  /// The height multiplier for a title.
  static const double titleHeight = 1.25;

  /// The height multiplier for a dense label.
  static const double labelHeight = 1.2;

  /// Builds the `TextTheme` for a mode.
  ///
  /// [strong] carries headings (a step brighter than body copy so hierarchy
  /// survives on a dark ground), [body] is the default, and [muted] is for the
  /// secondary line. Each of those three has to clear WCAG 4.5:1 on every
  /// surface the slot is painted on (`test/dark_contrast_audit_test.dart`).
  static TextTheme textTheme({
    required Color strong,
    required Color body,
    required Color muted,
  }) {
    TextStyle style(
      double size,
      FontWeight weight,
      Color color, {
      double height = labelHeight,
      double letterSpacing = 0,
    }) =>
        TextStyle(
          fontSize: size,
          fontWeight: weight,
          color: color,
          height: height,
          letterSpacing: letterSpacing,
        );

    return TextTheme(
      displayLarge: style(display, FontWeight.w800, strong, height: 1.1),
      displayMedium: style(display - 4, FontWeight.w700, strong, height: 1.15),
      headlineMedium: style(headline, FontWeight.w700, strong,
          height: titleHeight, letterSpacing: -0.2),
      titleLarge: style(title, FontWeight.w700, strong, height: titleHeight),
      titleMedium: style(subtitle, FontWeight.w600, body, height: titleHeight),
      titleSmall: style(subtitle - 1, FontWeight.w600, body),
      bodyLarge: style(subtitle, FontWeight.w400, body, height: bodyHeight),
      // `body` above is the ink; the *size* named `body` has to be qualified
      // because the parameter shadows it here.
      bodyMedium: style(AppTypography.body, FontWeight.w400, body,
          height: bodyHeight),
      bodySmall: style(caption, FontWeight.w400, muted, height: 1.35),
      labelLarge: style(label, FontWeight.w600, body),
      labelMedium: style(caption, FontWeight.w600, muted),
      labelSmall: style(micro, FontWeight.w700, muted, letterSpacing: 0.7),
    );
  }
}
