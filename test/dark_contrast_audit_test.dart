import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/contrast.dart';

import 'contrast_audit_harness.dart';

/// The dark-mode contrast audit (small step 4 of `docs/TODO.md` §0.5).
///
/// The twin of `test/light_contrast_audit_test.dart`: it measures every colour
/// pair the shipped dark UI paints against WCAG 2.2 (4.5:1 body text in
/// §1.4.3, 3:1 UI boundaries and graphics in §1.4.11) and prints the table.
/// The measurement came first — 7 of 29 pairs were below their bar — and the
/// palette fix that followed is recorded in `docs/CONTRAST.md`; every ratio is
/// an assertion, so the numbers there are a floor instead of a report. Both
/// audits share `test/contrast_audit_harness.dart`.
///
/// Reproduce the numbers with:
///   flutter test --no-pub test/dark_contrast_audit_test.dart
void main() {
  // The palette is static and mutable (app_theme.dart), so the mode under audit
  // is pinned before a single colour is read: this file is about dark mode.
  AppColors.applyDark();
  final theme = AppTheme.darkTheme;
  final scheme = theme.colorScheme;
  // No snackBarTheme is configured, so a SnackBar keeps Material's own colours
  // (`snack_bar.dart`: background `inverseSurface`, text `onInverseSurface`).
  // In dark mode that text is near-black, which is why a recoloured bar is
  // measured against the colour it actually paints (the settings error bar).
  // The dark type scale sets [AppColors.text] for body copy, so the notification
  // surface must not be themed until the bars that recolour themselves are
  // migrated with it.
  final snackText =
      theme.snackBarTheme.contentTextStyle?.color ?? scheme.onInverseSurface;

  final onPage = AppColors.background;
  final onCard = AppColors.surface;
  final onRaised = AppColors.surfaceRaised;
  final surfaces = <(String, Color)>[
    ('the page', onPage),
    ('a card', onCard),
  ];

  final pairs = <ContrastPair>[];

  // Palette tokens as text, on both surfaces the UI paints them on.
  for (final (what, token, color) in <(String, String, Color)>[
    ('body text', 'AppColors.text', AppColors.text),
    ('heading text', 'AppColors.textStrong', AppColors.textStrong),
    ('secondary text', 'AppColors.muted', AppColors.muted),
    ('accent text', 'AppColors.cyan', AppColors.cyan),
    ('success text', 'AppColors.green', AppColors.green),
    ('danger text', 'AppColors.red', AppColors.red),
    ('warning text', 'AppColors.orange', AppColors.orange),
    ('medium-severity text', 'AppColors.yellow', AppColors.yellow),
  ]) {
    for (final (label, bg) in surfaces) {
      pairs.add(ContrastPair('$what on $label', '$token / app_theme.dart', color,
          bg, bodyTextBar));
    }
  }

  // The raised panel and the sunken well carry the neutral inks only as text: a
  // severity colour read on a popup or inside a log well is not a pairing this
  // UI paints, so demanding it would test a screen that does not exist. The bar
  // inside a plate is the exception: it fills the sunken well with a tone, and
  // the boundary rows below measure that edge.
  for (final (label, bg) in <(String, Color)>[
    ('a raised panel', onRaised),
    ('a sunken well', AppColors.surfaceSunken),
  ]) {
    for (final (what, token, color) in <(String, String, Color)>[
      ('body text', 'AppColors.text', AppColors.text),
      ('heading text', 'AppColors.textStrong', AppColors.textStrong),
      ('secondary text', 'AppColors.muted', AppColors.muted),
    ]) {
      pairs.add(ContrastPair('$what on $label', '$token / app_theme.dart', color,
          bg, bodyTextBar));
    }
  }

  // The layer bar: a health tone as the fill inside the sunken track, so the
  // fill's own edge is what has to read as a bar at all. `muted` at 0 % is the
  // neutral ink row above; the two tones are the fills it is not.
  for (final (what, token, color) in <(String, String, Color)>[
    ('healthy fill', 'AppColors.green', AppColors.green),
    ('degraded fill', 'AppColors.orange', AppColors.orange),
  ]) {
    pairs.add(ContrastPair('$what on the sunken track',
        '$token / app_theme.dart', color, AppColors.surfaceSunken, boundaryBar));
  }

  // Boundaries: a card or input edge against what it sits on. The card is the
  // lighter of the two surfaces, so it is the binding one for `border`.
  pairs
    ..add(ContrastPair(
        'card border on the page',
        'AppColors.border / app_theme.dart',
        AppColors.border,
        onPage,
        boundaryBar))
    ..add(ContrastPair(
        'card border on a card',
        'AppColors.border / app_theme.dart',
        AppColors.border,
        onCard,
        boundaryBar));

  // Foreground on an accent fill.
  pairs
    ..add(ContrastPair(
        'filled-button label',
        'filledButtonTheme.foregroundColor on primary / app_theme.dart',
        AppColors.background,
        AppColors.cyan,
        bodyTextBar))
    ..add(ContrastPair('declared onPrimary', 'colorScheme.onPrimary on primary',
        scheme.onPrimary, AppColors.cyan, bodyTextBar))
    ..add(ContrastPair(
        'declared onSecondary',
        'colorScheme.onSecondary on secondary',
        scheme.onSecondary,
        AppColors.green,
        bodyTextBar))
    ..add(ContrastPair('declared onError', 'colorScheme.onError on error',
        scheme.onError, AppColors.red, bodyTextBar))
    ..add(ContrastPair('error snackbar text', 'SnackBar text on AppColors.red',
        snackText, AppColors.red, bodyTextBar))
    ..add(ContrastPair(
        'success snackbar text',
        'SnackBar text on the theme bar (inverseSurface) / intel_screen.dart',
        snackText,
        scheme.inverseSurface,
        bodyTextBar))
    ..add(ContrastPair(
        'settings error snackbar text',
        'SnackBar text on AppColors.red at 85 % / settings_screen.dart',
        snackText,
        blendOver(AppColors.red, 0.85, onPage),
        bodyTextBar));

  // Non-text UI: icons and the rail indicator, which WCAG scores at 3:1.
  pairs
    ..add(ContrastPair(
        'selected nav-rail icon',
        'cyan on AppColors.accentWash / app_theme.dart',
        AppColors.cyan,
        AppColors.accentWash,
        boundaryBar))
    ..add(ContrastPair('unselected nav-rail icon',
        'navigationRailTheme.unselectedIconTheme', AppColors.muted, onCard,
        boundaryBar));

  // The keyboard focus ring, against every ground it can surround, and the
  // border of a floating panel, which sits on the raised surface rather than
  // on the page.
  pairs
    ..add(ContrastPair('focus ring on the page',
        'AppColors.focusRing / app_theme.dart', AppColors.focusRing, onPage,
        boundaryBar))
    ..add(ContrastPair('focus ring on a card',
        'AppColors.focusRing / app_theme.dart', AppColors.focusRing, onCard,
        boundaryBar))
    ..add(ContrastPair('focus ring on a raised panel',
        'AppColors.focusRing / app_theme.dart', AppColors.focusRing, onRaised,
        boundaryBar))
    ..add(ContrastPair('floating border on a raised panel',
        'dialogTheme border / app_theme.dart', AppColors.border, onRaised,
        boundaryBar));

  // The state washes: the ground a banner or a badge is painted on, and the ink
  // that goes over it. A wash is only usable if both its body text and its own
  // accent clear the body bar, so both are measured.
  pairs
    ..add(ContrastPair('body text on the error wash',
        'AppColors.text on AppColors.errorWash', AppColors.text,
        AppColors.errorWash, bodyTextBar))
    ..add(ContrastPair('danger ink on the error wash',
        'AppColors.red on AppColors.errorWash', AppColors.red,
        AppColors.errorWash, bodyTextBar))
    ..add(ContrastPair('body text on the success wash',
        'AppColors.text on AppColors.successWash', AppColors.text,
        AppColors.successWash, bodyTextBar))
    ..add(ContrastPair('success ink on the success wash',
        'AppColors.green on AppColors.successWash', AppColors.green,
        AppColors.successWash, bodyTextBar))
    ..add(ContrastPair('body text on the warning wash',
        'AppColors.text on AppColors.warningWash', AppColors.text,
        AppColors.warningWash, bodyTextBar))
    ..add(ContrastPair('warning ink on the warning wash',
        'AppColors.orange on AppColors.warningWash', AppColors.orange,
        AppColors.warningWash, bodyTextBar));

  // Text on the tinted banners, measured as the filled colour they really are.
  pairs
    ..add(ContrastPair(
        'body text on the success banner',
        'text on green 5 % / incidents_screen.dart',
        AppColors.text,
        blendOver(AppColors.green, 0.05, onCard),
        bodyTextBar))
    ..add(ContrastPair(
        'error-banner text',
        'orange on red 8 % / ids_screen.dart, network_monitor_screen.dart',
        AppColors.orange,
        blendOver(AppColors.red, 0.08, onCard),
        bodyTextBar))
    ..add(ContrastPair(
        'block-action badge text',
        'red on red 15 % / network_monitor_screen.dart',
        AppColors.red,
        blendOver(AppColors.red, 0.15, onCard),
        bodyTextBar))
    ..add(ContrastPair(
        'allow-action badge text',
        'green on green 15 % / network_monitor_screen.dart',
        AppColors.green,
        blendOver(AppColors.green, 0.15, onCard),
        bodyTextBar));

  registerFormulaTest();
  registerPaletteIdentityTest(mode: 'dark', expected: const {
    'background': Color(0xFF0A0E14),
    'surface': Color(0xFF111826),
    'border': Color(0xFF5C6C80),
    'cyan': Color(0xFF22D3EE),
    'green': Color(0xFF34D399),
    'red': Color(0xFFFB5F7B),
    'orange': Color(0xFFFB923C),
    'yellow': Color(0xFFEAB308),
    'text': Color(0xFFE2E8F0),
    'muted': Color(0xFF788AA0),
    'textStrong': Color(0xFFF8FAFC),
    'surfaceSunken': Color(0xFF06090E),
    'surfaceRaised': Color(0xFF151E2E),
    'accentWash': Color(0xFF143444),
    'errorWash': Color(0xFF241E2D),
    'successWash': Color(0xFF14272F),
    'warningWash': Color(0xFF282428),
    'focusRing': Color(0xFF67E8F9),
  });
  registerCoverageTest(pairs: pairs, tokens: {
    'background': AppColors.background,
    'surface': AppColors.surface,
    'border': AppColors.border,
    'cyan': AppColors.cyan,
    'green': AppColors.green,
    'red': AppColors.red,
    'orange': AppColors.orange,
    'yellow': AppColors.yellow,
    'text': AppColors.text,
    'muted': AppColors.muted,
    'textStrong': AppColors.textStrong,
    'surfaceSunken': AppColors.surfaceSunken,
    'surfaceRaised': AppColors.surfaceRaised,
    'accentWash': AppColors.accentWash,
    'errorWash': AppColors.errorWash,
    'successWash': AppColors.successWash,
    'warningWash': AppColors.warningWash,
    'focusRing': AppColors.focusRing,
  });
  registerStatusColourTest();
  registerSnackbarRowTests(pairs: pairs, theme: theme);
  registerWcagTableTest(subject: 'MI CS dark palette', pairs: pairs);
}
