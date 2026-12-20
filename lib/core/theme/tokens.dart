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

  /// Gaps carry both dimensions so the same token separates children in a
  /// Row and in a Column; a height-only box in a Row is zero width, which
  /// glued icons to their labels.
  ///
  /// The gap between a stack's children when they are one thought.
  static const SizedBox gapXs = SizedBox(width: xs, height: xs);

  /// The gap between a stack's children.
  static const SizedBox gapSm = SizedBox(width: sm, height: sm);

  /// The gap between a stack's children that are separate controls.
  static const SizedBox gapMd = SizedBox(width: md, height: md);

  /// The gap between labelled groups.
  static const SizedBox gapLg = SizedBox(width: lg, height: lg);

  /// The gap between a page's blocks.
  static const SizedBox gapXl = SizedBox(width: xl, height: xl);

  /// The gap between two cards in a column.
  static const SizedBox gapXxl = SizedBox(width: xxl, height: xxl);

  /// The horizontal twin of [gapMd], for icon-beside-text rows.
  static const SizedBox gapHMd = SizedBox(width: md);

  /// The horizontal twin of [gapLg].
  static const SizedBox gapHLg = SizedBox(width: lg);
}

/// The one labelled-button metric every screen shares: a 40 px height, a
/// 112 px minimum width and 20/10 padding, so Refresh, Block, Scan and Cancel
/// line up in a row whatever their label length or language. Icon-only
/// controls are the named exception: a 40x40 square with no minimum width,
/// because a glyph has no label to give room to. Window chrome (the traffic
/// dots) is smaller still and stays outside this scale on purpose.
class AppControl {
  const AppControl._();

  /// 40 — the standard labelled-button height (and the icon-only square).
  static const double height = 40;

  /// 112 — the standard labelled-button minimum width.
  static const double minWidth = 112;

  /// 20 horizontal / 10 vertical — the standard labelled-button padding.
  static const EdgeInsets padding =
      EdgeInsets.symmetric(horizontal: 20, vertical: 10);

  /// The minimum size a labelled button may shrink to.
  static const Size minSize = Size(minWidth, height);

  /// The icon-only exception: exactly [height] square, no [minWidth].
  static const Size iconOnlySize = Size(height, height);
}

/// Corner radii. A surface's radius rises with how far it floats above the page.
class AppRadius {
  const AppRadius._();

  /// 6 — a chip, a badge, a small tag.
  static const double xs = 6;

  /// 8 — a tiny control, an inline code span.
  static const double sm = 8;

  /// 10 — an input, a button, a list row.
  static const double md = 12;

  /// 14 — a card or a panel that sits on the page.
  static const double lg = 20;

  /// 18 — a floating surface: dialog, command palette, popup menu.
  static const double xl = 24;

  /// 24 — the softest corner: a notification card floating over the page,
  /// which should read as a card that arrived, not a panel that was built.
  static const double xxl = 28;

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

  /// [xxl] as a `BorderRadius`, for the notification card.
  static const BorderRadius borderXxl =
      BorderRadius.all(Radius.circular(xxl));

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

/// The lap the five plates make around the shield: how long it takes, and the
/// rhythm of the wires that hold them to it.
///
/// A lap is a whole number of [AppAura] cycles — thirty — so the plates and the
/// light behind them never beat against each other, the gate is [AppAura.looping],
/// and the frame at phase 1 is the frame at phase 0.
///
/// It is not a new kind of motion in the hero. D-062 stands: no light follows a
/// pointer, and nothing here does either. The lap is *where the plates stand*. It
/// used to yield to a resting pointer — the track held still while the cursor was
/// on it — and that hold is what made the five cards read as frozen, because the
/// pointer rests on the hero nearly all the time (D-071). It simply runs now, and
/// the hand that wants the ring can take it: a drag turns it and a release carries
/// its speed on.
class AppOrbit {
  const AppOrbit._();

  /// 120 s — one lap, or thirty of the aura's cycles.
  ///
  /// Slow on purpose: about fifteen pixels a second at the widest card. A reader
  /// should find the plates where the last pass left them, not watch them go by,
  /// and the track is a frame the plates hang in rather than a second animation
  /// beside the shield's own.
  static const Duration revolution = Duration(seconds: 120);

  /// 24 s — how often a wire reaches for its plate. Five reaches to a lap, so the
  /// wires' own rhythm divides the lap evenly and phase 1 is phase 0 again.
  static const Duration wire = Duration(seconds: 24);

  /// 0.28 — how much of its run a wire gives up at the far end of that reach. The
  /// wire is drawn from the port to its plate; at the far end it is pulled back to
  /// 72% of the way, so the line reads as something reaching rather than a spoke
  /// bolted to the ring.
  static const double wireRetract = 0.28;

  /// 0.06 of a cycle — the stagger between neighbouring wires. Without it all five
  /// reach together and the ring blinks; with it the reach travels round the ring
  /// as a wave, one wire after the next.
  static const double wireLag = 0.06;

  /// 1.8 px — the dot at the far end of a wire. Hidden under the plate at full
  /// reach, and it appears as the wire pulls back: the head of the thing reaching.
  static const double wireHead = 1.8;
}

/// The life inside the hero's shield: the score dial's own light.
///
/// It rides the hero's one loop rather than starting a second one — every cycle
/// below divides [AppAura.period], and the gate is [AppAura.looping] with
/// [AppAura.pulse] for the breathing, so the shield and the aura behind it read
/// as one light instead of two animations. Every cycle also divides evenly, so
/// the hero's frame at phase 1 is its frame at phase 0 and the loop has no seam.
///
/// D-062 stands here too: nothing in the shield follows a pointer. The three
/// things that move are the meter's own glow, a reading head that walks the lit
/// run, and a scan that crosses the dark part of the silhouette. The face —
/// where the score and the verdict are read — is off limits to all three, and
/// [sweepDepth] is what holds the scan out of it.
class AppShield {
  const AppShield._();

  /// 2 — turns of the reading head per loop: it walks the lit run and back once
  /// every 2 s, which is slow enough to read as a scan and quick enough to read
  /// as alive.
  static const double cometTurns = 2;

  /// 2.6 — the head's tail, in stroke widths. At the hero's 12 px stroke that is
  /// about 31 px of lit run carried behind the head.
  static const double cometLength = 2.6;

  /// 0.5 — the halo the head throws, as an alpha of the band. It is the most
  /// light the shield puts anywhere, so it is drawn on the outline's own band and
  /// never wider than [strokeWidth] — the face is far enough in that it fades
  /// before it.
  static const double cometGlow = 0.5;

  /// 0.45 — how far the head's ink is lifted toward white from the band it
  /// rides. The run underneath is the band at full strength, so a head drawn *in*
  /// the band composites to nothing: measured on the hero's shield, a band-coloured
  /// head moved the run's own pixels by 2–5 of 765, which is the same as not
  /// drawing it. Lightened, the head is a hot spot on the run, and the light
  /// theme gets the same reading from the pale end.
  static const double cometHeat = 0.45;

  /// 1 — one turn of the scan per loop.
  static const double sweepTurns = 1;

  /// 0.18 — the brightest the scan's wash gets. It is a soft light over the dark
  /// ticks, not a painted wedge: it has to brighten what it crosses without
  /// arguing with the band the score is drawn in.
  static const double sweepAlpha = 0.18;

  /// 2.2 — how far in from the outline the scan may reach, in stroke widths.
  /// This is the token that keeps the face flat: everything the scan touches is
  /// outside this inset, and the score and the verdict sit well inside it.
  static const double sweepDepth = 2.2;

  /// 12 — sparks in the air across the lit run when the shield is fully lit. The
  /// count graduates with the reading, so a shield at 20 carries a sixth of them.
  static const int sparks = 12;

  /// 0.7 — a spark's peak alpha, at the middle of its climb. Ten sparks of the
  /// aura's 1.7 px ember size, measured on the hero, put under ten pixels over
  /// the page ground: the count was there and the ink was not.
  static const double sparkAlpha = 0.7;

  /// 2.4 — a spark's radius in px at the hero's 12 px stroke, scaled by the
  /// stroke so a small dial gets small sparks.
  static const double sparkRadius = 2.4;

  /// 0.32 — the golden-ratio step that scatters the sparks along the run, so they
  /// are spread rather than lined up in a row.
  static const double sparkScatter = 0.618;

  /// 1.6 — how far off the outline a spark drifts before it dies, in stroke
  /// widths. It climbs outward and up, which is why none of them crosses the
  /// face on the way.
  static const double sparkDrift = 1.6;

  /// 0.28 — the share of a spark's climb that is upward rather than outward.
  static const double sparkLift = 0.28;

  /// 0.14 — the background halo's peak alpha, as a share of the band. This is the
  /// light the shield *sits in*, not the light on its edge, so it is drawn as a
  /// blurred copy of the silhouette and clipped to the outside of it: the face
  /// keeps the flat ground its contrast was measured on, and nothing new is
  /// painted under the score or the verdict.
  ///
  /// Deliberately under [cometGlow] (0.5) by more than three: the head on the lit
  /// run has to stay the brightest thing in the picture, and a halo bright enough
  /// to compete with it would move the reading's own emphasis from the score to
  /// the mood.
  static const double halo = 0.14;

  /// 1.08 — how much larger than the silhouette the halo is copied at, about the
  /// box's centre. The blur alone ([AppAura.glowBlur]) would put most of the light
  /// inside the shield's own outline; the scale is what pushes the ring of light
  /// out far enough to be seen around it.
  static const double haloScale = 1.08;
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
          // Named explicitly: ThemeData.fontFamily is lost when this
          // textTheme replaces the default one, so without this the UI
          // silently fell back to the system font (and to tofu boxes in
          // widget-test screenshot renders).
          fontFamily: 'Cairo',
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
