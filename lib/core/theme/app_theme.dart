import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/tokens.dart';

/// Palette is mutable so toggling dark/light re-colors the whole tree on the
/// next MaterialApp rebuild. Never reference these inside `const` widgets.
class AppColors {
  static Color background = const Color(0xFF0A0E14);
  static Color surface = const Color(0xFF111826);
  static Color border = const Color(0xFF5C6C80);

  /// Whether a plain card draws its own 1 px [border] edge.
  ///
  /// Off in both modes. Dark mode never wanted it: the card is `#111826` on a
  /// `#0A0E14` page, and a full-strength hairline (3.31:1 on the card) reads there
  /// as a bright outline around every block instead of as a boundary. Light mode
  /// had it because `#FFFFFF` on `#F4F7FB` is 1.19:1, so there the edge *was* the
  /// boundary — but a dashboard of outlined boxes is what the outline reads as on
  /// a screen, so the grounds carry the blocks in both modes now.
  ///
  /// [border] itself is unchanged: fields, tables, dialogs and dividers are still
  /// drawn with it, and they are what the 3:1 rows in `docs/CONTRAST.md` measure.
  ///
  /// A card that names its own colour ([AppCard.borderColor] — a state card in
  /// red, green or cyan) keeps its edge in both modes: that edge is information,
  /// not chrome.
  static bool cardEdge = false;

  static Color cyan = const Color(0xFF22D3EE);
  static Color green = const Color(0xFF34D399);
  static Color red = const Color(0xFFFB5F7B);
  static Color orange = const Color(0xFFFB923C);
  static Color yellow = const Color(0xFFEAB308);
  static Color text = const Color(0xFFE2E8F0);
  static Color muted = const Color(0xFF788AA0);

  /// A heading colour, one step brighter than [text] so hierarchy survives on a
  /// dark ground without reaching for a bigger font. Measured on every surface
  /// a heading is painted on, like [text].
  static Color textStrong = const Color(0xFFF8FAFC);

  /// A recessed well: a log view, a table's zebra rows, a code block. Sits
  /// *below* the page in dark mode and below the card in light mode, and only
  /// ever carries [text], [textStrong] or [muted].
  static Color surfaceSunken = const Color(0xFF06090E);

  /// The first surface above a card: a hovered row, a dialog, a popup, the
  /// command palette. Floats on [surface] rather than replacing it.
  static Color surfaceRaised = const Color(0xFF151E2E);

  /// The selected state's wash, and the ground a selected icon or label is read
  /// on: [cyan] at 15 % over [surface], pre-mixed so a widget never recomputes
  /// the blend and no two screens drift apart.
  static Color accentWash = const Color(0xFF143444);

  /// The ground of an error banner or a "blocked" badge: [red] at 8 % over
  /// [surface]. Carries [text] or [red], both of which clear 4.5:1 on it.
  static Color errorWash = const Color(0xFF241E2D);

  /// The ground of a success banner or badge: [green] at 8 % over [surface].
  /// Carries [text] or [green].
  static Color successWash = const Color(0xFF14272F);

  /// The ground of a warning banner or badge: [orange] at 10 % over [surface].
  /// Carries [text] or [orange]; `muted` is too close to it to use as text.
  static Color warningWash = const Color(0xFF282428);

  /// The keyboard focus ring. Deliberately not [cyan]: a focus ring has to be
  /// readable as a ring against the accent wash of a selected row too, so it is
  /// its own token on both modes.
  static Color focusRing = const Color(0xFF67E8F9);

  /// Every token here is measured against WCAG 2.2 on both dark surfaces this UI
  /// paints (`test/dark_contrast_audit_test.dart` pins the ratios, and
  /// `docs/CONTRAST.md` records them). `border` has to clear 3:1 as a boundary
  /// against the card and not only against the page (the card is the lighter of
  /// the two, so it is the binding one), and the accents are text at 10-13 px,
  /// so they have to clear 4.5:1 on both. Do not darken one without re-running
  /// that test.
  static void applyDark() {
    background = const Color(0xFF0A0E14);
    surface = const Color(0xFF111826);
    border = const Color(0xFF5C6C80);
    cardEdge = false;
    cyan = const Color(0xFF22D3EE);
    green = const Color(0xFF34D399);
    red = const Color(0xFFFB5F7B);
    orange = const Color(0xFFFB923C);
    yellow = const Color(0xFFEAB308);
    text = const Color(0xFFE2E8F0);
    muted = const Color(0xFF788AA0);
    textStrong = const Color(0xFFF8FAFC);
    surfaceSunken = const Color(0xFF06090E);
    surfaceRaised = const Color(0xFF151E2E);
    accentWash = const Color(0xFF143444);
    errorWash = const Color(0xFF241E2D);
    successWash = const Color(0xFF14272F);
    warningWash = const Color(0xFF282428);
    focusRing = const Color(0xFF67E8F9);
  }

  /// Every token here is measured against WCAG 2.2 on both surfaces this UI
  /// paints (`test/light_contrast_audit_test.dart` pins the ratios, and
  /// `docs/CONTRAST.md` records them), which is why the accents are darker than
  /// their dark-mode counterparts: as 10-13 px text they have to clear 4.5:1 on
  /// `#F4F7FB`, and `border` has to clear 3:1 as a boundary. Do not lighten one
  /// without re-running that test.
  static void applyLight() {
    background = const Color(0xFFF4F7FB);
    surface = const Color(0xFFFFFFFF);
    border = const Color(0xFF74849B);
    // No card edge in light mode either: see [cardEdge].
    cardEdge = false;
    cyan = const Color(0xFF0E7490);
    green = const Color(0xFF065F46);
    red = const Color(0xFFBE123C);
    orange = const Color(0xFFB23A0B);
    yellow = const Color(0xFFB45309);
    text = const Color(0xFF0F172A);
    muted = const Color(0xFF5B6B7F);
    textStrong = const Color(0xFF0B1220);
    surfaceSunken = const Color(0xFFE8EEF6);
    surfaceRaised = const Color(0xFFFBFCFE);
    accentWash = const Color(0xFFDBEAEE);
    errorWash = const Color(0xFFFAECEF);
    successWash = const Color(0xFFEBF2F0);
    warningWash = const Color(0xFFF7EBE7);
    focusRing = const Color(0xFF0891B2);
  }

  static Color scoreColor(int score) {
    if (score >= 80) return green;
    if (score >= 50) return orange;
    return red;
  }

  /// The colour a [health] reading is drawn in: [green] once the layer is
  /// healthy, [orange] while it is degraded, [muted] at nothing.
  ///
  /// Two ladders on purpose, and they are not the same ladder. A score is a
  /// report card (80 / 50, and anything above zero still counts); health is a
  /// state (a layer at 40 % is not "fair", it is degraded). The dashboard, the
  /// strata and the plates all read health, so the ladder lives here rather than
  /// in whichever widget learned it first.
  static Color healthColor(double health) {
    if (health >= 0.9) return green;
    if (health > 0) return orange;
    return muted;
  }
}

class AppTheme {
  /// Applies the palette for a mode. Call BEFORE building MaterialApp —
  /// the theme getters below must NOT mutate statics (MaterialApp evaluates
  /// both darkTheme and theme getters, so last-write-wins would flip the
  /// palette back and produce half-dark half-light UI).
  static void applyPalette(ThemeMode mode) {
    final platformDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark;
    final dark = mode == ThemeMode.dark ||
        (mode == ThemeMode.system && platformDark);
    if (dark) {
      AppColors.applyDark();
    } else {
      AppColors.applyLight();
    }
  }

  /// Whether the last-applied palette is dark (for widgets that need it).
  static bool get isDark => AppColors.background == const Color(0xFF0A0E14);

  static ThemeData get darkTheme => _theme(Brightness.dark);

  static ThemeData get lightTheme => _theme(Brightness.light);

  static ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final base = ThemeData(
      brightness: brightness,
      scaffoldBackgroundColor: AppColors.background,
      primaryColor: AppColors.cyan,
      colorScheme:
          (dark ? const ColorScheme.dark() : const ColorScheme.light())
              .copyWith(
        primary: AppColors.cyan,
        secondary: AppColors.green,
        surface: AppColors.surface,
        error: AppColors.red,
        onPrimary: dark ? const Color(0xFF0A0E14) : Colors.white,
        onSecondary: dark ? const Color(0xFF0A0E14) : Colors.white,
        onSurface: AppColors.text,
        // A bright accent fill takes the page colour in dark mode: white on
        // `#FB5F7B` is 3.0:1, the page colour is 6.47:1 (measured in
        // `test/dark_contrast_audit_test.dart`).
        onError: dark ? const Color(0xFF0A0E14) : Colors.white,
        outline: Colors.transparent,
      ),
      dividerColor: Colors.transparent,
      fontFamily: 'Cairo',
    );
    return base.copyWith(
      // The type scale. Every slot is set, so a widget asks the theme for a
      // style instead of naming a size; `test/ui_type_scale_test.dart` pins the
      // slots that the shell and the shared widgets rely on.
      textTheme: AppTypography.textTheme(
        strong: AppColors.textStrong,
        body: AppColors.text,
        muted: AppColors.muted,
      ),
      // Floating surfaces (dialogs, menus, the command palette) get their own
      // theme below. `SnackBar` is deliberately *not* themed yet: its ink has to
      // change together with the bars the screens recolour to red, and that
      // migration belongs to the notification surface, not to the palette.
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.borderLg,
          side: BorderSide.none,
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.background,
        elevation: 0,
        centerTitle: false,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: AppColors.surface,
        indicatorColor: AppColors.accentWash,
        selectedIconTheme: IconThemeData(color: AppColors.cyan),
        unselectedIconTheme: IconThemeData(color: AppColors.muted),
      ),
      dividerTheme: DividerThemeData(
        color: Colors.transparent,
        thickness: 0,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: AppColors.muted,
        textColor: AppColors.text,
        titleTextStyle: TextStyle(
          fontSize: AppTypography.subtitle,
          fontWeight: FontWeight.w600,
          color: AppColors.text,
          height: AppTypography.titleHeight,
        ),
        subtitleTextStyle: TextStyle(
          fontSize: AppTypography.caption,
          color: AppColors.muted,
          height: 1.35,
        ),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderMd),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surfaceRaised,
        hintStyle: TextStyle(color: AppColors.muted, fontSize: AppTypography.body),
        enabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.borderMd,
          borderSide: BorderSide.none,
        ),
        border: OutlineInputBorder(
          borderRadius: AppRadius.borderMd,
          borderSide: BorderSide.none,
        ),
        // No border in any state: the raised fill separates the field, and
        // focus is carried by the cursor and the field's own fill change.
        focusedBorder: OutlineInputBorder(
          borderRadius: AppRadius.borderMd,
          borderSide: BorderSide.none,
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: AppRadius.borderMd,
          borderSide: BorderSide.none,
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: AppRadius.borderMd,
          borderSide: BorderSide.none,
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: AppRadius.borderMd,
          borderSide: BorderSide.none,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.cyan,
          foregroundColor: AppColors.background,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderMd),
          textStyle: TextStyle(
            fontSize: AppTypography.label,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.cyan,
          // No side: an outlined secondary action was a `border` box around a
          // cyan label, which is the same bright outline a card edge was. The
          // label and the icon carry the button, and the tone's own overlay still
          // answers hover and press. `AppButton.tone.secondary` is this theme's
          // only real caller, so this is what every secondary action looks like.
          side: BorderSide.none,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderMd),
          textStyle: TextStyle(
            fontSize: AppTypography.label,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.cyan,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderMd),
          textStyle: TextStyle(
            fontSize: AppTypography.label,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: AppColors.text,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderMd),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 400),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.lg,
          vertical: AppSpace.md,
        ),
        textStyle: TextStyle(
          fontSize: AppTypography.caption,
          color: AppColors.text,
          height: 1.3,
        ),
        decoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: AppRadius.borderSm,
          
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.borderXl,
          side: BorderSide.none,
        ),
        titleTextStyle: TextStyle(
          fontSize: AppTypography.title,
          fontWeight: FontWeight.w700,
          color: AppColors.textStrong,
        ),
        contentTextStyle: TextStyle(
          fontSize: AppTypography.body,
          color: AppColors.text,
          height: AppTypography.bodyHeight,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: AppColors.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.borderLg,
          side: BorderSide.none,
        ),
        textStyle: TextStyle(fontSize: AppTypography.body, color: AppColors.text),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStatePropertyAll(AppColors.border),
        radius: const Radius.circular(AppRadius.pill),
        thickness: const WidgetStatePropertyAll(6),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? AppColors.background
                : AppColors.muted),
        trackColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? AppColors.cyan
                : AppColors.surfaceSunken),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      progressIndicatorTheme:
          ProgressIndicatorThemeData(color: AppColors.cyan),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          side: const WidgetStatePropertyAll(BorderSide.none),
          backgroundColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? AppColors.accentWash
                  : AppColors.surfaceRaised),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: AppColors.surface,
        side: BorderSide.none,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.borderPill),
        labelStyle: TextStyle(
          fontSize: AppTypography.caption,
          fontWeight: FontWeight.w600,
          color: AppColors.text,
        ),
      ),
    );
  }

  /// Mono font for hashes/numbers/CVSS.
  static TextStyle mono({double size = 12, Color? color}) => TextStyle(
      fontFamily: 'JetBrainsMono',
      fontSize: size,
      color: color ?? AppColors.text);
}


