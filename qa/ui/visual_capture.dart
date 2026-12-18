// The machinery behind the visual gate: mount a screen the way the app mounts
// it, paint it once, and hand back a PNG.
//
// This is the "look at the UI without launching the app" half of QA. It reuses
// the same fake engine (`fake_engine.dart`) and the same preload-then-mount
// dance as the sweep harness (`harness.dart`), so a screen that renders under
// the ledger also renders here — only the output differs: a sweep reports what
// is tappable, the gate reports what is painted.
//
// It deliberately does not assert on pixels. `matchesGoldenFile` fails a run
// when an intended redesign moves a pixel, which is exactly backwards for a
// gate whose job is to *show* the change; the entry point writes bytes and the
// only thing it checks is that a non-empty PNG came out.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:mics_app/features/shell/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_engine.dart';
import 'harness.dart';

/// The window size every screen and the shell are captured at. 1440×900 is the
/// design's reference desktop and the smallest size `TrayPanelController` lets
/// the app shrink to.
const Size visualViewport = Size(1440, 900);

/// The tray panel's own window size, from `TrayPanelController.panelSize`. The
/// panel is a different window, not a smaller app.
const Size trayViewport = Size(392, 624);

/// Where the gate writes. `build/` is git-ignored on purpose: these PNGs are a
/// review artefact, regenerated on demand, not a committed source of truth.
const String visualOutputDir = 'build/visual';

/// Every route in `lib/core/router/app_router.dart`. Used so a screen that
/// navigates on its own still lands somewhere while it is being captured.
const List<String> _routes = [
  '/dashboard',
  '/audit',
  '/scanner',
  '/network',
  '/ids',
  '/vulns',
  '/guard',
  '/canaries',
  '/hardening',
  '/incidents',
  '/reports',
  '/intel',
  '/settings',
];

/// The palette a capture is painted in. The app is normally dark; light is the
/// second artefact so a redesign cannot quietly assume one mode.
enum VisualMode {
  dark('dark'),
  light('light');

  const VisualMode(this.dir);

  /// The sub-directory the mode's PNGs land in.
  final String dir;
}

bool _visualFontsLoaded = false;

/// Registers the real fonts a capture paints with.
///
/// `flutter test` forces every text run onto a square "Ahem" test font, so a
/// screenshot taken without this shows boxes where the labels are — a gate you
/// cannot read is not a gate. Loading the app's own fonts (and Material's icon
/// font from the Flutter SDK cache) makes the PNG legible. Call once from
/// `setUpAll`, before the first capture.
Future<void> loadVisualFonts() async {
  if (_visualFontsLoaded) return;
  _visualFontsLoaded = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  await _loadFamily('Cairo', 'assets/fonts/Cairo.ttf');
  await _loadFamily('JetBrainsMono', 'assets/fonts/JetBrainsMono.ttf');
  final icons = _materialIcons();
  if (icons != null) await _loadFamily('MaterialIcons', icons);
}

Future<void> _loadFamily(String family, String path) async {
  final file = File(path);
  if (!file.existsSync()) return;
  final bytes = file.readAsBytesSync();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

/// The icon font lives in the Flutter SDK cache, not the app's assets. If it is
/// not where we expect it, icons render as boxes but text still reads.
String? _materialIcons() {
  final root = Platform.environment['FLUTTER_ROOT'];
  final candidates = <String>[
    if (root != null && root.isNotEmpty)
      '$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    '/h/FlyEnv/PhpWebStudy-Data/env/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
  ];
  for (final path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

/// Captures one screen, mounted inside the real shell at the route it owns.
///
/// [route] is the screen's route (e.g. `/audit`), so the shell's navigation rail
/// highlights the same item the app would.
Future<Uint8List> captureScreenPng(
  WidgetTester tester, {
  required Widget screen,
  required String route,
  required VisualMode mode,
  FakeEngine? engine,
  After? after,
}) =>
    _render(tester,
        mode: mode, size: visualViewport, screen: screen, route: route,
        shell: true, engine: engine, after: after);

/// What a capture does between mounting a screen and painting it: press the
/// control that reveals the surface being reviewed, so a view behind a segment
/// switch can be captured without becoming a route of its own.
///
/// It runs on the mounted, settled frame, and the capture settles once more
/// afterwards, so a callback only has to perform the interaction.
typedef After = Future<void> Function(WidgetTester tester);

/// Captures the shell alone — title bar and navigation rail — with an empty
/// page, so the chrome is reviewed without any one screen under it.
Future<Uint8List> captureShellPng(
  WidgetTester tester, {
  required VisualMode mode,
  FakeEngine? engine,
}) =>
    _render(tester,
        mode: mode,
        size: visualViewport,
        screen: const SizedBox.shrink(),
        route: '/dashboard',
        shell: true,
        engine: engine);

/// Captures the tray flyout at its own window size, outside the shell: it is a
/// surface of its own (D-040), not a route.
Future<Uint8List> captureTrayPng(
  WidgetTester tester, {
  required VisualMode mode,
  FakeEngine? engine,
}) =>
    _render(tester,
        mode: mode,
        size: trayViewport,
        screen: const TrayPanel(),
        route: '/tray',
        shell: false,
        engine: engine);

/// Writes [bytes] to `build/visual/<mode>/<name>.png` and returns the file.
///
/// Deliberately synchronous: `testWidgets` runs its body under `FakeAsync`,
/// where a `dart:io` future never completes, so an `await File.writeAsBytes`
/// would hang the gate. A synchronous write does not.
File writeVisualPng(VisualMode mode, String name, Uint8List bytes) {
  final dir = Directory('$visualOutputDir/${mode.dir}')
    ..createSync(recursive: true);
  final file = File('${dir.path}/$name.png')..writeAsBytesSync(bytes);
  return file;
}

Future<Uint8List> _render(
  WidgetTester tester, {
  required VisualMode mode,
  required Size size,
  required Widget screen,
  required String route,
  required bool shell,
  FakeEngine? engine,
  After? after,
}) async {
  // The steady state: past the first-run welcome, so the captures paint the
  // shell the operator sees on an ordinary start.
  const steadyPrefs = <String, Object>{'shell.onboarded': true};
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues(steadyPrefs);
  mockWindowChannels();

  (mode == VisualMode.dark ? AppColors.applyDark : AppColors.applyLight)();
  addTearDown(AppColors.applyDark);

  // Arabic is the app's real default (`rtlProvider` falls back to `AppLang.ar`),
  // so every capture is laid out right-to-left unless a screen says otherwise.
  final fake = engine ?? FakeEngine(initialLang: 'ar');
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final overrides = [
    engineIpcProvider.overrideWithValue(fake),
    i18nProvider.overrideWith(FixedI18n.new),
  ];

  // Resolve the language packs and the settings document before the frame that
  // is captured, exactly as `openScreen` does: a capture taken mid-resolve
  // paints raw keys (`settings.dnd`) instead of labels.
  await tester.pumpWidget(
      ProviderScope(overrides: overrides, child: const SizedBox.shrink()));
  final container = ProviderScope.containerOf(
      tester.element(find.byType(SizedBox).first));
  for (var i = 0; i < 50; i++) {
    final ready = container.read(i18nProvider).hasValue &&
        container.read(settingsProvider).hasValue;
    if (ready) break;
    await tester.pump(const Duration(milliseconds: 25));
  }

  GoRouter? router;
  if (shell) {
    router = GoRouter(
      initialLocation: route,
      routes: [
        ShellRoute(
          builder: (context, state, child) => AppShell(child: child),
          routes: [
            GoRoute(path: route, builder: (_, _) => screen),
            for (final path in _routes)
              if (path != route)
                GoRoute(path: path, builder: (_, _) => const SizedBox.shrink()),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
  }

  final key = GlobalKey();
  await tester.pumpWidget(ProviderScope(
    overrides: overrides,
    child: RepaintBoundary(
      key: key,
      child: Consumer(builder: (context, ref, _) {
        final lang = ref.watch(settingsProvider).value?.lang ?? AppLang.ar;
        final palette =
            mode == VisualMode.dark ? AppTheme.darkTheme : AppTheme.lightTheme;
        // The theme pins the brand face via `fontFamily`, but the type scale is
        // built colour-only, so the family is re-applied to every slot here:
        // under `flutter test` a null family means the Ahem test font.
        // Button themes carry their own text style with no family, so
        // they need the same re-application or every button label in a
        // capture is Ahem boxes while the app paints Cairo.
        ButtonStyle? withCairo(ButtonStyle? style) => style?.copyWith(
              textStyle: WidgetStatePropertyAll(
                style.textStyle?.resolve(<WidgetState>{})?.copyWith(
                      fontFamily: 'Cairo',
                    ),
              ),
            );
        final theme = palette.copyWith(
          textTheme: palette.textTheme.apply(fontFamily: 'Cairo'),
          primaryTextTheme: palette.primaryTextTheme.apply(fontFamily: 'Cairo'),
          filledButtonTheme: FilledButtonThemeData(
            style: withCairo(palette.filledButtonTheme.style),
          ),
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: withCairo(palette.outlinedButtonTheme.style),
          ),
          textButtonTheme: TextButtonThemeData(
            style: withCairo(palette.textButtonTheme.style),
          ),
        );
        const delegates = [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ];
        final locales = [for (final l in AppLang.all) l.locale];
        final routerConfig = router;
        if (routerConfig != null) {
          return MaterialApp.router(
            theme: theme,
            routerConfig: routerConfig,
            locale: lang.locale,
            supportedLocales: locales,
            localizationsDelegates: delegates,
          );
        }
        return MaterialApp(
          theme: theme,
          locale: lang.locale,
          supportedLocales: locales,
          localizationsDelegates: delegates,
          home: Scaffold(body: screen),
        );
      }),
    ),
  ));

  await settle(tester);
  // The steady state of a running machine: one guard event, so a screen fed by
  // pushed traffic has something to show instead of an empty list.
  fake.goLive();
  await settle(tester);
  // Asset images decode off the fake clock; without a real wait the hero's
  // 3D models paint as empty space in the capture though the app shows them.
  await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 600)));
  await settle(tester);
  if (after != null) {
    await after(tester);
    await settle(tester);
  }

  return _png(tester, key);
}

Future<Uint8List> _png(WidgetTester tester, GlobalKey key) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  // Both halves run inside one `runAsync`: `toImage` and the PNG encoder are
  // engine work that completes off the fake clock, so awaiting them in the test
  // body would hang.
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data?.buffer.asUint8List();
  });
  if (bytes == null) {
    throw StateError('the RepaintBoundary produced no PNG bytes');
  }
  return bytes;
}
