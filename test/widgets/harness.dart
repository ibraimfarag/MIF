import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

/// The theme and localizations a screen runs under, with the palette pinned so
/// a test cannot inherit whatever mode the previous test left in `AppColors`.
///
/// [locale] is the language; Arabic resolves the layout to RTL through
/// `MaterialApp`, which is how the widgets see a right-to-left screen.
Widget harness(
  Widget child, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.dark,
  bool scaffold = true,
}) {
  AppTheme.applyPalette(
      brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: locale,
    supportedLocales: const <Locale>[Locale('en'), Locale('ar'), Locale('fr')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: brightness == Brightness.dark
        ? AppTheme.darkTheme
        : AppTheme.lightTheme,
    home: scaffold ? Scaffold(body: child) : child,
  );
}

/// Pumps [child] through [harness] and puts the dark palette back afterwards.
///
/// The window defaults to a desktop one ([surface]) rather than the test
/// binding's 800x600, which is below [AppBreak.compact] and would silently test
/// the narrow branch of every responsive widget.
Future<void> pumpHarness(
  WidgetTester tester,
  Widget child, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.dark,
  bool scaffold = true,
  Size surface = const Size(1280, 900),
}) async {
  addTearDown(AppColors.applyDark);
  // The aura's loop never settles, so a test that pumps it would hang on
  // `pumpAndSettle()` — the one thing the suite relies on. Off for the length
  // of the test, back on after; a test that wants to watch the loop turns it on
  // itself and pumps fixed durations (`AppAura.looping`).
  AppAura.looping = false;
  addTearDown(() => AppAura.looping = true);
  useSurface(tester, surface);
  await tester.pumpWidget(harness(
    child,
    locale: locale,
    brightness: brightness,
    scaffold: scaffold,
  ));
  await tester.pump();
}

/// Pins the window size so a breakpoint branch ([AppBreak.compact] and friends)
/// can be reached on purpose.
void useSurface(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}
