import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

/// The design system's contract with the screens.
///
/// `docs/DESIGN.md` says a screen reads a token instead of writing a number.
/// That promise is only worth something if the tokens actually reach the
/// `ThemeData` a screen sees, and if the size a screen gets is the size the
/// document records. This file pins both, for both modes.
void main() {
  final modes = <String, ThemeData Function()>{
    'dark': () {
      AppColors.applyDark();
      return AppTheme.darkTheme;
    },
    'light': () {
      AppColors.applyLight();
      return AppTheme.lightTheme;
    },
  };

  group('the type scale reaches the theme', () {
    for (final entry in modes.entries) {
      final mode = entry.key;

      test('every slot of the $mode scale is set from AppTypography', () {
        final text = entry.value().textTheme;
        final sizes = <String, double?>{
          'displayLarge': text.displayLarge?.fontSize,
          'displayMedium': text.displayMedium?.fontSize,
          'headlineMedium': text.headlineMedium?.fontSize,
          'titleLarge': text.titleLarge?.fontSize,
          'titleMedium': text.titleMedium?.fontSize,
          'titleSmall': text.titleSmall?.fontSize,
          'bodyLarge': text.bodyLarge?.fontSize,
          'bodyMedium': text.bodyMedium?.fontSize,
          'bodySmall': text.bodySmall?.fontSize,
          'labelLarge': text.labelLarge?.fontSize,
          'labelMedium': text.labelMedium?.fontSize,
          'labelSmall': text.labelSmall?.fontSize,
        };
        expect(
          sizes,
          <String, double?>{
            'displayLarge': AppTypography.display,
            'displayMedium': AppTypography.display - 4,
            'headlineMedium': AppTypography.headline,
            'titleLarge': AppTypography.title,
            'titleMedium': AppTypography.subtitle,
            'titleSmall': AppTypography.subtitle - 1,
            'bodyLarge': AppTypography.subtitle,
            'bodyMedium': AppTypography.body,
            'bodySmall': AppTypography.caption,
            'labelLarge': AppTypography.label,
            'labelMedium': AppTypography.caption,
            'labelSmall': AppTypography.micro,
          },
          reason: 'a slot left on Material\'s default is a screen that will '
              'not match the design document',
        );
      });

      test('the $mode scale keeps three inks, not twelve', () {
        final text = entry.value().textTheme;
        expect(text.displayLarge?.color, AppColors.textStrong);
        expect(text.headlineMedium?.color, AppColors.textStrong);
        expect(text.titleLarge?.color, AppColors.textStrong);
        expect(text.bodyLarge?.color, AppColors.text);
        expect(text.bodyMedium?.color, AppColors.text);
        expect(text.labelLarge?.color, AppColors.text);
        expect(text.bodySmall?.color, AppColors.muted);
        expect(text.labelSmall?.color, AppColors.muted);
      });

      test('the $mode component themes are built from tokens', () {
        final theme = entry.value();

        final cardRadius = (theme.cardTheme.shape! as RoundedRectangleBorder)
            .borderRadius as BorderRadius;
        expect(cardRadius.topLeft.x, AppRadius.lg,
            reason: 'a card is the lg radius, per docs/DESIGN.md');

        expect(theme.navigationRailTheme.indicatorColor, AppColors.accentWash,
            reason: 'the rail indicator is the accent wash, not a fresh blend');

        final focused =
            theme.inputDecorationTheme.focusedBorder! as OutlineInputBorder;
        expect(focused.borderSide.color, AppColors.focusRing,
            reason: 'focus is a ring in its own token, never the accent hue');

        expect(theme.dividerTheme.color, AppColors.border);
        expect(theme.dialogTheme.backgroundColor, AppColors.surfaceRaised);
        expect(theme.popupMenuTheme.color, AppColors.surfaceRaised);
      });
    }
  });

  test('the geometry tokens are ordered', () {
    // A grid that is not monotonic is a grid somebody will step outside of.
    expect(
      <double>[
        AppSpace.xxs,
        AppSpace.xs,
        AppSpace.sm,
        AppSpace.md,
        AppSpace.lg,
        AppSpace.xl,
        AppSpace.xxl,
        AppSpace.xxxl,
        AppSpace.huge,
        AppSpace.giant,
      ],
      orderedEquals(<double>[
        AppSpace.xxs,
        AppSpace.xs,
        AppSpace.sm,
        AppSpace.md,
        AppSpace.lg,
        AppSpace.xl,
        AppSpace.xxl,
        AppSpace.xxxl,
        AppSpace.huge,
        AppSpace.giant,
      ]..sort()),
    );
    expect(
      <double>[
        AppRadius.xs,
        AppRadius.sm,
        AppRadius.md,
        AppRadius.lg,
        AppRadius.xl,
        AppRadius.pill,
      ],
      orderedEquals(<double>[
        AppRadius.xs,
        AppRadius.sm,
        AppRadius.md,
        AppRadius.lg,
        AppRadius.xl,
        AppRadius.pill,
      ]..sort()),
    );
  });

  test('the type scale is ordered from micro to display', () {
    expect(
      <double>[
        AppTypography.micro,
        AppTypography.caption,
        AppTypography.label,
        AppTypography.body,
        AppTypography.subtitle,
        AppTypography.title,
        AppTypography.headline,
        AppTypography.display,
      ],
      orderedEquals(<double>[
        AppTypography.micro,
        AppTypography.caption,
        AppTypography.label,
        AppTypography.body,
        AppTypography.subtitle,
        AppTypography.title,
        AppTypography.headline,
        AppTypography.display,
      ]..sort()),
    );
  });

  testWidgets('reduce motion collapses every duration token', (tester) async {
    Future<Duration> read(Duration token, {required bool reduce}) async {
      late Duration seen;
      await tester.pumpWidget(MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Builder(builder: (context) {
          seen = AppMotion.of(context, token);
          return const SizedBox.shrink();
        }),
      ));
      return seen;
    }

    expect(await read(AppMotion.calm, reduce: true), Duration.zero,
        reason: 'a platform that asks for reduced motion must not be animated '
            'anyway');
    expect(await read(AppMotion.calm, reduce: false), AppMotion.calm);
  });
}