import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/audio/sound_service.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/explorer_actions.dart';
import 'package:mics_app/core/ipc/handoff.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/notify/alert_card_tile.dart';
import 'package:mics_app/core/notify/alert_cards.dart';
import 'package:mics_app/core/notify/alert_window_app.dart';
import 'package:mics_app/core/notify/desktop_alerts.dart';
import 'package:mics_app/models/alert_card.dart';
import 'package:mics_app/core/router/app_router.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/window/app_identity.dart';
import 'package:mics_app/core/update/update_watcher.dart';
import 'package:mics_app/core/window/quick_control_window.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:mics_app/core/window/window_corners.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  // The desktop alert window (D-073): this same executable, started by
  // the app itself to show the alert stack in its own topmost window at
  // the screen corner. It is a guest — no engine, no tray, no handover
  // — and it ends when the app that started it closes the pipe.
  if (args.contains(quickControlWindowArg)) {
    windowManager.ensureInitialized().then((_) {
      runApp(const ProviderScope(child: QuickControlWindowApp()));
    });
    return;
  }
  if (args.contains(alertWindowArg)) {
    windowManager.ensureInitialized().then((_) {
      runApp(const AlertWindowApp());
    });
    return;
  }
  // Explorer's "Scan with MI CS" verb starts this process with
  // `--scan "<path>"` (D-041); a plain second launch carries nothing and only
  // comes forward.
  final scanPath = AppHandoff.scanPathFrom(args);
  final explorerAction = AppHandoff.explorerActionFrom(args);
  // window_manager must be initialized before runApp for TitleBarStyle.hidden
  // to take effect on the first frame.
  windowManager.ensureInitialized().then((_) {
    runApp(ProviderScope(
        child: Bootstrap(
            scanPath: scanPath,
            explorerAction: explorerAction,
            startHidden: args.contains('--tray'))));
  });
}

/// Boots the window (hidden title bar, rounded corners, sizing), then swaps
/// in the real app once settings + i18n are warm.
class Bootstrap extends ConsumerStatefulWidget {
  const Bootstrap(
      {super.key, this.scanPath, this.explorerAction, this.startHidden = false});

  /// The path this launch was started to scan (`--scan`), or null.
  final String? scanPath;

  /// Explorer submenu action + path (D-081), or null.
  final (String, String)? explorerAction;

  /// Autostart (`--tray`): come up in the tray without showing the
  /// window. The tray panel / a later launch raises it.
  final bool startHidden;

  @override
  ConsumerState<Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends ConsumerState<Bootstrap>
    with WindowListener, TrayListener, WidgetsBindingObserver {
  bool _ready = false;
  AppHandoff? _handoffSub;

  /// Whether this process has shown its window yet, and the startup beat that
  /// shows it if the handover has not answered (D-059).
  bool _shown = false;
  Timer? _showTimer;

  /// The desktop alert window's owner (D-073). Started lazily by the
  /// first card; while it is up the shell's corner overlay stays down.
  late final DesktopAlerts _desktopAlerts = DesktopAlerts(
    onOpen: _openAlertCard,
    onDismiss: (card) =>
        ref.read(alertCardsProvider.notifier).dismiss(card),
    onLiveChanged: (live) {
      if (mounted) {
        ref.read(desktopAlertsLiveProvider.notifier).set(live);
      }
    },
  );

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    trayManager.addListener(this);
    WidgetsBinding.instance.addObserver(this);
    // Explorer drag-and-drop: the Windows runner forwards dropped paths over
    // this channel; they land in the scanner's custom target list.
    const MethodChannel('mics/drop').setMethodCallHandler((call) async {
      if (call.method != 'paths' || !mounted) return null;
      final paths = (call.arguments as List? ?? const [])
          .map((p) => '$p')
          .where((p) => p.trim().isNotEmpty)
          .toList();
      if (paths.isEmpty) return null;
      ref.read(droppedPathsProvider.notifier).drop(paths);
      unawaited(windowManager.show());
      unawaited(windowManager.focus());
      appRouter.go('/scanner');
      return null;
    });
    // The alert stack, its language and its theme, mirrored to the
    // desktop window whenever any of them moves.
    ref.listenManual(alertCardsProvider, (_, _) => _syncDesktopAlerts());
    ref.listenManual(settingsProvider, (_, _) => _syncDesktopAlerts());
    ref.listenManual(i18nProvider, (_, _) => _syncDesktopAlerts());
    _init();
  }

  @override
  void dispose() {
    _trayClickTimer?.cancel();
    _desktopAlerts.dispose();
    _showTimer?.cancel();
    _handoffSub?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    // "Follow the system" flipped: the frame colour follows it too.
    if (mounted) _syncFrameColour();
  }

  /// The icon's right-click menu: the native fallback (D-040). It stays two
  /// labels because that is all `AppendMenuW` can draw — the styled surface is
  /// the tray panel a left click opens, and this is what a right click has
  /// always meant on Windows.
  ///
  /// The two labels come from the language packs, not from string literals
  /// (D-053): this is a tray surface the app itself draws, so it is Arabic or
  /// English with every other label. It is re-drawn on a language change; the
  /// tooltip stays [appDisplayName] because that is the product's own name —
  /// the same string the window title and Task Manager use, not copy.
  Future<void> _setupTray() async {
    // tray_manager wants .ico on Windows and a png elsewhere; an .ico
    // path on macOS silently leaves the status item iconless.
    await trayManager.setIcon(
        Platform.isWindows ? 'assets/icons/mics.ico' : 'assets/icons/mics.png');
    await trayManager.setToolTip(appDisplayName);
  }

  /// Closing the window hides MI CS to the tray and leaves the engine running —
  /// the opt-in half of D-039 (Settings → Protection). Off, which is the
  /// default, closing the window is quitting.
  bool get _closeToTray =>
      ref.read(settingsProvider).value?.closeToTray ?? false;

  /// Ends this app on purpose: ask the engine it started to stop, then close
  /// the window. The engine also holds a handle to this process, so an answer
  /// that never arrives still takes it with us. The panel's `Quit` and the
  /// menu's are this same method (D-040), and it is a *full* exit: it stops the
  /// engine rather than parking the app in the tray (D-053).
  Future<void> _quit() => ref.read(trayPanelProvider.notifier).quit();

  /// Mirrors the alert stack to the desktop window, with the buttons'
  /// words resolved here — the guest holds no settings and no packs.
  void _syncDesktopAlerts() {
    final settings = ref.read(settingsProvider).value;
    final lang = settings?.lang ?? AppLang.ar;
    final tables = ref.read(i18nProvider).value ??
        const <String, Map<String, String>>{};
    String label(String key) => lookup(tables, lang, key);
    final mode = settings?.themeMode ?? ThemeMode.dark;
    final dark = mode == ThemeMode.dark ||
        (mode == ThemeMode.system &&
            WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                Brightness.dark);
    unawaited(_desktopAlerts.sync(
      cards: ref.read(alertCardsProvider),
      dark: dark,
      rtl: lang.isRtl,
      labels: AlertCardLabels(
        open: label('card.open'),
        dismiss: label('card.dismissAction'),
        dismissTooltip: label('card.dismiss'),
        crashNotSent: label('card.crashNotSent'),
      ),
    ));
  }

  /// A desktop card's Open: the app comes forward on the screen that
  /// explains the alert, and the card closes — its record stays in the
  /// notification centre.
  void _openAlertCard(AlertCard card) {
    ref.read(alertCardsProvider.notifier).dismiss(card);
    unawaited(ref.read(trayPanelProvider.notifier).showApp());
    appRouter.go(card.route);
  }

  /// The beat a first tray click waits to learn whether it was a double
  /// click: long enough for the second click to land, short enough that
  /// Quick Control still feels like it answered the first.
  static const _doubleClickWindow = Duration(milliseconds: 280);
  Timer? _trayClickTimer;

  @override
  void onTrayIconMouseDown() {
    // One click opens Quick Control, two open the app (D-074). The
    // first click therefore waits one beat: a second click inside it
    // cancels the panel and brings the window forward instead, from
    // minimized or from the tray alike.
    if (_trayClickTimer?.isActive ?? false) {
      _trayClickTimer!.cancel();
      _trayClickTimer = null;
      unawaited(ref.read(trayPanelProvider.notifier).showApp());
      return;
    }
    _trayClickTimer = Timer(_doubleClickWindow, () {
      _trayClickTimer = null;
      if (mounted) unawaited(ref.read(trayPanelProvider.notifier).toggle());
    });
  }

  @override
  void onTrayIconRightMouseDown() {
    // A right click has no double meaning: Quick Control, now.
    _trayClickTimer?.cancel();
    _trayClickTimer = null;
    unawaited(ref.read(trayPanelProvider.notifier).toggle());
  }

  @override
  void onWindowFocus() {
    // Focus landed on the surface — a click on it, or a platform that granted
    // the raise. From here a blur means the user went somewhere else.
    ref.read(trayPanelProvider.notifier).markSurfaceFocused();
  }

  @override
  void onWindowBlur() {
    final panel = ref.read(trayPanelProvider);
    // A surface behaves like a flyout: clicking anywhere else puts it away
    // (without quitting — the engine keeps running, which is the whole point of
    // reaching the tray instead of Task Manager).
    if (!panel.open) return;
    // The catch: Windows will not hand focus to a window raised by a tray click,
    // so the first blur arrives while the surface has never been focused — the
    // shell dismissing its own flyout, not the user leaving. Closing on that one
    // would put the menu away in the frame it appeared.
    if (!ref.read(trayPanelProvider.notifier).surfaceHadFocus) return;
    ref.read(trayPanelProvider.notifier).close();
  }

  @override
  void onWindowClose() async {
    if (_closeToTray) {
      await windowManager.hide();
      return;
    }
    await _quit();
  }

  /// The corner shape is the runner's (see `window_corners.dart`): it
  /// rebuilds the region on the native size/DPI/maximize messages, which
  /// arrive after the change — window_manager's Dart events arrive before
  /// it, or not at all for a programmatic resize. Dart only reports the
  /// theme, so the frame borders paint in the surface colour.
  void _syncFrameColour() {
    final mode = ref.read(settingsProvider).value?.themeMode ?? ThemeMode.dark;
    final dark = mode == ThemeMode.dark ||
        (mode == ThemeMode.system &&
            WidgetsBinding.instance.platformDispatcher.platformBrightness ==
                Brightness.dark);
    WindowCorners.apply(dark: dark);
  }

  Future<void> _init() async {
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        title: appDisplayName,
        minimumSize: Size(1100, 700),
        size: Size(1440, 860),
        center: true,
        skipTaskbar: false,
        titleBarStyle: TitleBarStyle.hidden,
      ),
      () async {
        await windowManager.setPreventClose(true);
        await _setupTray();
        _syncFrameColour();
        // Deliberately no `show()` here: the runner no longer shows the window
        // either (D-059), and whether *this* process is the window is decided
        // below by the handover.
      },
    );
    // A launch that is about to hand itself over may not paint nothing for the
    // whole engine wait, so the window appears on its own after a beat even if
    // the handover has not answered yet. A live engine answers in milliseconds,
    // which is the normal case; this only covers an engine that is failing.
    if (!widget.startHidden) {
      _showTimer = Timer(const Duration(milliseconds: 1500), _showWindow);
    }
    // Engines start with the app — no manual engine launch required.
    final ipc = ref.read(engineIpcProvider);
    // Start the sound router once: it maps engine events to cues (D-004).
    ref.read(soundRouterProvider);
    ref.read(updateWatcherProvider);
    ref.listenManual(settingsProvider, (prev, next) {
      final s = next.value;
      if (s != null) ipc.spawnEnv = s.engineEnv();
      // The frame colour follows the theme surface.
      _syncFrameColour();
    });
    final s = ref.read(settingsProvider).value;
    if (s != null) ipc.spawnEnv = s.engineEnv();
    final started = await ipc.ensureRunning();
    if (started && (s?.guardAutostart ?? true)) {
      try {
        await ipc.request('guard.start');
      } catch (_) {}
    }
    if (mounted) setState(() => _ready = true);
    final isWindow = await _handoff(ipc);
    // The decision is in, so the startup beat is over either way: a launch that
    // handed itself over must not flash a window on its way out (D-059).
    _showTimer?.cancel();
    if (!isWindow) return;
    // Pre-warm the hidden Quick Control guest now that this process is
    // the surviving window, so the first tray right-click is a show,
    // not a cold Flutter start (D-080).
    unawaited(ref.read(trayPanelProvider.notifier).prewarm());
    // This process is the window, so now it becomes visible — and not one beat
    // earlier. An autostart launch stays in the tray instead.
    if (!widget.startHidden) await _showWindow();
    if (mounted) {
      // The window that survives owns the Explorer entry (D-054): re-assert it
      // so a copy whose folder moved refreshes the path Explorer would launch.
      // A launch that handed itself over owns nothing and skips this.
      unawaited(ref.read(settingsProvider.notifier).syncExplorerMenu());
    }
  }

  /// Shows the window the runner created hidden (D-059). Called either because
  /// this process is the window, or by the startup beat; once.
  Future<void> _showWindow() async {
    if (_shown || !mounted) return;
    _shown = true;
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {
      // A platform where window_manager is not answering must not throw out of
      // the boot sequence; the window is then whatever the runner left.
    }
  }

  /// The single-instance half of D-041: this launch either hands itself over to
  /// the window that is already open (and ends), or it *is* that window — and
  /// then it scans the path Explorer handed over, if there was one.
  ///
  /// Nothing is visible by now: the runner creates the window hidden and Dart
  /// shows it, so a launch that hands itself over ends without ever opening one
  /// (D-059). The early `ensureRunning` above is what keeps the decision quick —
  /// the engine is attached to, not spawned.
  ///
  /// Returns whether this process *is* the window (false when it handed itself
  /// over and is about to end).
  Future<bool> _handoff(EngineIpc ipc) async {
    final handoff = AppHandoff(ipc: ipc, onActivate: _onActivate);
    _handoffSub = handoff;
    // The window that answers "nobody else is here" is the one that keeps
    // listening for later launches.
    handoff.listen();
    final scanPath = widget.scanPath;
    final explorer = widget.explorerAction;
    final delivered = await handoff.announce(
      path: explorer?.$2 ?? scanPath,
      action: explorer?.$1,
    );
    if (!mounted) return false;
    if (delivered) {
      // Another window has it: leave without touching the engine (a second
      // process never owns the engine it did not start) and without destroying
      // a window nobody saw — that destroy is what made this path die with
      // 0xC000041D instead of exiting (trap 34).
      await ref.read(trayPanelProvider.notifier).endHandedOver();
      return false;
    }
    if (explorer != null) {
      _onActivate(explorer.$2, explorer.$1);
    } else if (scanPath != null) {
      _onActivate(scanPath);
    }
    return true;
  }

  /// Raises this window for a handover, and shows + starts the scan when the
  /// handover carried a path.
  void _onActivate(String? path, [String? action]) {
    if (!mounted) return;
    unawaited(windowManager.show());
    unawaited(windowManager.focus());
    if (path == null) return;
    // Absolute, so the path means what the caller typed: the engine resolves a
    // relative one against its own directory, which is not the user's.
    final absolute = File(path).absolute.path;
    if (action != null && explorerActions.contains(action)) {
      ref.read(explorerActionsProvider.notifier).enqueue(action, absolute);
      return;
    }
    ref.read(handedScanProvider.notifier).handOver(absolute);
    appRouter.go('/scanner');
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        home: Scaffold(backgroundColor: AppColors.background, body: Center(child: CircularProgressIndicator(color: AppColors.cyan))),
      );
    }
    return const MicsApp();
  }
}

class MicsApp extends ConsumerStatefulWidget {
  const MicsApp({super.key});

  @override
  ConsumerState<MicsApp> createState() => _MicsAppState();
}

class _MicsAppState extends ConsumerState<MicsApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    // "Follow the system" must react while the app is open, not only at boot.
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final i18n = ref.watch(i18nProvider);
    final lang = settings.value?.lang ?? AppLang.ar;

    // Warm settings + i18n tables before first paint of real UI (with a
    // bounded wait — a broken pack must never hang the splash).
    if (!settings.hasValue || !i18n.hasValue) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        home: Scaffold(backgroundColor: AppColors.background, body: Center(child: CircularProgressIndicator(color: AppColors.cyan))),
      );
    }

    // Palette must be applied BEFORE MaterialApp builds its themes. In system
    // mode this reads the *current* platform brightness, which is why the
    // observer above forces a rebuild when Windows switches theme.
    AppTheme.applyPalette(settings.value?.themeMode ?? ThemeMode.dark);

    // Keying on mode+lang forces the whole tree (incl. the cached Router
    // pages) to rebuild — statics-based colors switch instantly.
    return MaterialApp.router(
      key: ValueKey('theme-${settings.value?.themeMode}-lang-$lang'),
      title: appDisplayName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: settings.value?.themeMode ?? ThemeMode.dark,
      routerConfig: appRouter,
      // The tray panel paints over whatever route is up, rather than replacing
      // it: same window, same router, so closing the panel returns to the page
      // the user was reading (D-040).
      builder: (context, child) =>
          TrayPanelHost(child: child ?? const SizedBox.shrink()),
      locale: lang.locale,
      supportedLocales: [for (final l in AppLang.all) l.locale],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
    );
  }
}
