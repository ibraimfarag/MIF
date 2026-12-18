// The tray's styled surfaces (row 15, D-040, D-064, D-072).
//
// Windows draws its own tray menu with `AppendMenuW`: labels, separators and
// check marks, and nothing else — no icons, no colours, no typography (measured
// 2026-11-08 in `tray_manager`'s own C++). So "styled" and "native menu" cannot
// both be true, and a styled menu has to be Flutter's. There are two things a
// click on the icon can ask for, and both are drawn here: the menu, which is
// six rows and answers "what is happening"; and the panel, which is the rest of
// the block — firewall posture, and the guard's rules and last events.
//
// They are the *same window*, resized and moved above the notification area,
// rather than a second one: one process, one Flutter engine, one Riverpod
// container, so both read the very providers the screens do (guard, firewall,
// connections, settings) and are live without any syncing. A second window
// would need another engine and another container to say the same thing — and
// because there is one window, only one of the two can be on screen, which is
// why the menu's own "Open tray panel" swaps the surface rather than stacking.
//
// The menu's *content* is not here: its data, its keys and what each item does
// live in `tray_menu.dart`, and the widget that draws it does too, so that the
// two files do not import each other (D-072). What this file owns is the window
// the content appears in.
import 'dart:io' show exit;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/core/window/app_identity.dart';
import 'package:mics_app/providers/providers.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/widgets/widgets.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Which tray surface the window is showing instead of the app.
///
/// Three states rather than a flag, because the window is borrowed by two
/// different surfaces and "open" (D-040) stopped being able to say which one
/// the moment a click could ask for the menu instead of the panel (D-072).
enum TraySurface {
  /// The app itself, in its own size and place.
  closed,

  /// The icon's menu: two state lines, three switches, three actions.
  menu,

  /// The panel: the same state, plus firewall posture and the guard's rules.
  panel,
}

/// Which tray surface the window is showing instead of the app.
class TrayPanelState {
  const TrayPanelState({this.surface = TraySurface.closed});

  final TraySurface surface;

  /// Whether *a* tray surface is up. Kept as a getter rather than a field
  /// because the blur handler and the window wiring ask that question — "is the
  /// app showing something of the tray's" — and not "which one".
  bool get open => surface != TraySurface.closed;

  bool get menu => surface == TraySurface.menu;
}

/// What closing a tray surface does to the app window it borrowed.
enum TrayCloseAction {
  /// The app was on screen: it comes back on screen.
  showApp,

  /// The app was minimized: it goes back to minimized.
  minimizeApp,

  /// The app was parked hidden in the tray: it stays hidden.
  hideApp,
}

/// Opens, closes and anchors the panel, and owns what "quit" means.
///
/// Every window call is best-effort: a platform where `window_manager` is not
/// answering (a test, a stripped build) must leave the panel's *content* usable
/// rather than throw out of a tray click.
class TrayPanelController extends Notifier<TrayPanelState> {
  /// The panel's shape, in logical pixels: wide enough for a two-word action and
  /// its switch, short enough to sit above the tray without covering the desktop.
  static const Size panelSize = Size(392, 486);
  static const Size panelMinimumSize = Size(360, 420);

  /// The menu's shape, in logical pixels: two state lines, three switches and
  /// three actions, which is one narrow column rather than the panel's block.
  ///
  /// Unlike [panelSize], this number has not been read off a built screen yet —
  /// it is derived from six rows and their gaps. It therefore carries slack, and
  /// `TrayMenu` scrolls if it is short, so a wrong estimate looks plain rather
  /// than clipped (D-072).
  static const Size menuSize = Size(340, 430);
  static const Size menuMinimumSize = Size(300, 360);

  /// What the app window was before the panel borrowed it (D-040): the panel is
  /// the same window, so the app's size and place have to come back untouched.
  static const Size appMinimumSize = Size(1100, 700);
  Size? _appSize;
  Offset? _appPosition;

  /// What the app window was doing before a surface borrowed it: on
  /// screen, minimized, or parked hidden in the tray. Closing the
  /// surface puts it back that way — the bug this fixes is a menu
  /// opened over a visible app whose close then hid the app entirely,
  /// so reaching for the tray made MI CS disappear.
  bool _appWasVisible = false;
  bool _appWasMinimized = false;

  /// Whether the surface has held the focus since it went up.
  ///
  /// Windows does not give focus to a window a tray click raises, so the first
  /// blur arrives while the surface has never been focused — before the click
  /// that opened it has even settled. A blur only means "the user went
  /// elsewhere" once focus has actually been here (D-072).
  bool _surfaceHadFocus = false;

  /// Records that focus is on the surface now.
  void markSurfaceFocused() => _surfaceHadFocus = true;

  /// Whether a blur arriving at this moment is the user's doing.
  bool get surfaceHadFocus => _surfaceHadFocus;

  /// How long a platform lookup may take before a surface is placed without it.
  ///
  /// Both lookups behind [_anchor] go over a plugin channel, and a channel that
  /// never answers parks its caller for good — which in a click on the tray icon
  /// means a menu that never opens. Answering calls take microseconds, so this
  /// budget is only ever reached when there is no answer coming, and then the
  /// documented fallback is the right result (D-072).
  static const Duration _lookupBudget = Duration(milliseconds: 150);

  @override
  TrayPanelState build() => const TrayPanelState();

  /// Shows the panel above the notification area.
  ///
  /// A no-op only while the panel is *already* the surface: called with the menu
  /// up — which is what the menu's "Open tray panel" row does — it replaces the
  /// menu rather than returning, because there is one window and the panel is a
  /// bigger answer to the same click (D-072).
  Future<void> open() async {
    if (state.surface == TraySurface.panel) return;
    if (!state.open) await _rememberAppWindow();
    _surfaceHadFocus = false;
    state = const TrayPanelState(surface: TraySurface.panel);
    await _applySurface(panelSize, panelMinimumSize);
  }

  /// Shows the icon's menu above the notification area.
  ///
  /// Same window, same order as [open]: the surface is named first, so the
  /// resize is never what makes the app's own UI appear at menu size.
  Future<void> openMenu() async {
    if (state.surface == TraySurface.menu) return;
    if (!state.open) await _rememberAppWindow();
    _surfaceHadFocus = false;
    state = const TrayPanelState(surface: TraySurface.menu);
    await _applySurface(menuSize, menuMinimumSize);
  }

  /// What the app window was before a tray surface borrowed it, so it can be put
  /// back exactly: the surfaces are the same window, not a second one.
  Future<void> _rememberAppWindow() async {
    _appWasMinimized = await _safe(() => windowManager.isMinimized()) ?? false;
    _appWasVisible = !_appWasMinimized &&
        (await _safe(() => windowManager.isVisible()) ?? false);
    // A minimized window reports its minimized rect, which is not a shape to put
    // the app back into: bring it back first, so what is remembered is the size
    // the app actually returns to rather than a 160x28 stub.
    if (_appWasMinimized) {
      await _safe(() => windowManager.restore());
    }
    _appSize = await _safe(() => windowManager.getSize());
    _appPosition = await _safe(() => windowManager.getPosition());
  }

  /// Shapes the borrowed window into [size] and puts it over the tray icon.
  ///
  /// The surface's content is already in the tree when this runs, which is the
  /// order that matters: the resize must never be what makes the app's own UI
  /// appear at the surface's size.
  Future<void> _applySurface(Size size, Size minimum) async {
    await _safe(() => windowManager.setMinimumSize(minimum));
    await _safe(() => windowManager.setResizable(false));
    await _safe(() => windowManager.setAlwaysOnTop(true));
    await _safe(() => windowManager.setSkipTaskbar(true));
    await _safe(() => windowManager.setSize(size));
    await _safe(() => windowManager.show());
    await _safe(() => windowManager.focus());
    // `show` restores a minimized window to the shape it was minimized in, which
    // throws the surface size away and leaves the app's own window over the tray
    // (the live bug: a 1440x860 window where the menu should be). Asking again
    // after the restore is what makes the surface the size it says it is; a
    // hidden window never saw the wrong shape, so this second call costs it
    // nothing.
    await _safe(() => windowManager.setSize(size));
    final anchor = await _anchor(size);
    await _safe(() => windowManager.setPosition(anchor));
  }

  /// Puts a tray surface away, and the window back to the app's shape,
  /// place and state: an app that was on screen comes back on screen
  /// (without stealing the focus the click that closed the surface just
  /// gave somewhere else), a minimized app goes back to minimized, and
  /// only an app parked in the tray stays hidden.
  Future<void> close() async {
    if (!state.open) return;
    _surfaceHadFocus = false;
    state = const TrayPanelState();
    await _restoreAppWindow();
    switch (closeActionFor(
      wasVisible: _appWasVisible,
      wasMinimized: _appWasMinimized,
    )) {
      case TrayCloseAction.showApp:
        await _safe(() => windowManager.show(inactive: true));
      case TrayCloseAction.minimizeApp:
        await _safe(() => windowManager.minimize());
      case TrayCloseAction.hideApp:
        await _safe(() => windowManager.hide());
    }
    _appWasVisible = false;
    _appWasMinimized = false;
  }

  /// What closing a surface does to the app window, from what the app
  /// was doing before the surface borrowed it. Pure, so the
  /// disappearance bug is pinned by a test with no window to borrow.
  static TrayCloseAction closeActionFor({
    required bool wasVisible,
    required bool wasMinimized,
  }) {
    if (wasMinimized) return TrayCloseAction.minimizeApp;
    if (wasVisible) return TrayCloseAction.showApp;
    return TrayCloseAction.hideApp;
  }

  /// The tray's "Open MI CS" — the menu's row and the panel's button — which is
  /// the same window, back in the app's shape.
  Future<void> showApp() async {
    _appWasVisible = false;
    _appWasMinimized = false;
    state = const TrayPanelState();
    await _restoreAppWindow();
    await _safe(() => windowManager.show());
    await _safe(() => windowManager.focus());
  }

  /// Starts or stops the process guard, then re-reads the engine so whatever
  /// asked shows what actually happened rather than what was asked for.
  ///
  /// The panel's switch and the menu's row both come here (D-064): the engine
  /// call, the refresh and the swallowed failure are one behaviour in one place,
  /// and neither surface can disagree with the other.
  Future<void> setGuardRunning(bool running) async {
    try {
      await ref
          .read(engineIpcProvider)
          .request(running ? 'guard.start' : 'guard.stop');
    } catch (_) {
      // The refresh below reports the truth either way.
    }
    await ref.read(guardProvider.notifier).refresh();
  }

  /// Flips the guard, which is what the menu's first row means: the row carries
  /// a key and not a value (`TrayMenuActions.run`), so the state to write is the
  /// one the user saw with the opposite sign — read from the same provider the
  /// row drew, so what is flipped is what was on screen.
  Future<void> toggleGuard() =>
      setGuardRunning(!ref.read(guardProvider).running);

  /// Flips "do not disturb" — the menu's second checkbox, the panel's second
  /// switch, and one field of `settings.json` (D-053).
  Future<void> toggleDnd() async {
    final settings = ref.read(settingsProvider).value;
    await ref
        .read(settingsProvider.notifier)
        .setDnd(!(settings?.dndMode ?? false));
  }

  /// Flips "keep running": whether closing the window hides MI CS to the tray
  /// or quits it (the opt-in half of D-039).
  Future<void> toggleCloseToTray() async {
    final settings = ref.read(settingsProvider).value;
    await ref
        .read(settingsProvider.notifier)
        .setCloseToTray(!(settings?.closeToTray ?? false));
  }

  /// Ends this app on purpose — the engine it started included (D-039). Both
  /// the panel and the menu's `Quit` come here, so "quit" means one thing
  /// wherever it is clicked.
  ///
  /// One exit, in one order, and nothing can short-circuit it (D-053): the
  /// engine this app started is asked to stop, and the window is destroyed even
  /// if that stop timed out or threw — a quit that stops half way is an app
  /// still running with nothing on screen.
  Future<void> quit() async {
    await _safe(() => ref.read(engineIpcProvider).stopOwnEngine());
    await _safe(() => windowManager.destroy());
  }

  /// Ends a launch that handed itself over (D-041): it owns no engine and nobody
  /// has seen a window, so it leaves without shutting either down.
  ///
  /// Three ways of leaving were measured on this path (2026-11-13, once per
  /// right-click scan) and only one ends cleanly. Destroying the window —
  /// `quit()`, what this used to call — dies with **0xC000041D**
  /// (`STATUS_FATAL_USER_CALLBACK_EXCEPTION`); so does Flutter's own
  /// `ServicesBinding.exitApplication(AppExitType.required)`, whose
  /// documentation calls it "always preferred over calling `exit`". Both go
  /// through the embedder's shutdown of a window that was never shown while the
  /// engine is still inside startup. Ending the process outright does not: exit
  /// code 0, no Application Error, no Windows Error Reporting entry. A launch
  /// that owns no engine and no visible window has nothing to shut down, which
  /// is why the blunt exit is the right one here and only here — the user's own
  /// quit still goes through `quit()`, in one order (D-053).
  ///
  /// Asking the engine to stop stays first for the reason D-053 gives: it is a
  /// no-op for a process that started no engine, and it is what a copy that did
  /// start one needs.
  Future<void> endHandedOver() async {
    await _safe(() => ref.read(engineIpcProvider).stopOwnEngine());
    exit(0);
  }

  Future<void> _restoreAppWindow() async {

    await _safe(() => windowManager.setSkipTaskbar(false));
    await _safe(() => windowManager.setAlwaysOnTop(false));
    await _safe(() => windowManager.setResizable(true));
    await _safe(() => windowManager.setMinimumSize(appMinimumSize));
    final size = _appSize;
    final position = _appPosition;
    _appSize = null;
    _appPosition = null;
    if (size != null) await _safe(() => windowManager.setSize(size));
    if (position != null) {
      await _safe(() => windowManager.setPosition(position));
    }
  }

  /// Where a surface of [size] sits: above the tray icon itself when the
  /// platform can say where that icon is, and above the work area's bottom-right
  /// corner when it cannot — which is where Windows puts its own tray flyouts, so
  /// the fallback is the place a user already looks. Clamped to the work area
  /// either way, so a taskbar on the left or the top cannot push it off the
  /// screen.
  Future<Offset> _anchor(Size size) async {
    Rect? workArea;
    try {
      // `screen_retriever` reports logical pixels, the same units
      // `window_manager` positions in — and the same ones `tray_manager`'s
      // `getBounds` divides its device pixels down to. That division uses the
      // *window's* device pixel ratio, so the two agree only while the window
      // sits on the primary display: on a mixed-DPI layout, or with the
      // notification area on a second taskbar, the icon's rect is off by the
      // ratio and what keeps the surface on screen is the clamp below.
      final display = await screenRetriever.getPrimaryDisplay().timeout(
        _lookupBudget,
      );
      final origin = display.visiblePosition ?? Offset.zero;
      final area = display.visibleSize ?? display.size;
      workArea = Rect.fromLTWH(origin.dx, origin.dy, area.width, area.height);
    } catch (_) {
      // No display metrics: the tray icon's own rect is still enough to be
      // right on the common single-monitor layout.
    }
    Rect? icon;
    try {
      icon = await trayManager.getBounds().timeout(_lookupBudget);
    } catch (_) {
      icon = null;
    }
    return anchorWithin(size, icon: icon, workArea: workArea);
  }

  /// The placement itself, with whatever the platform answered already in hand:
  /// [icon] is the tray icon's rect and [workArea] the display's visible area,
  /// either one null when the platform could not say.
  ///
  /// Kept out of [_anchor] because it is the part that has to hold up without a
  /// platform behind it. A work area smaller than the surface has no room to be
  /// clamped into, and `clamp` *throws* when its ceiling is below its floor —
  /// which would turn a click on the tray icon into no surface at all, the one
  /// outcome D-072 is written to avoid. That case has no window to measure, so
  /// it is a plain function with the numbers as arguments, and a test can hand
  /// it a screen too small to hold a menu.
  static Offset anchorWithin(Size size, {Rect? icon, Rect? workArea}) {
    final left = workArea?.left ?? 0;
    final top = workArea?.top ?? 0;
    final right = left + (workArea?.width ?? 0);
    final bottom = top + (workArea?.height ?? 0);

    // Above the icon with 8 px of air, or off the work area's bottom-right
    // corner when the icon's own rect is unknown.
    final anchorRight = icon != null ? icon.center.dx + size.width / 2 : right;
    final anchorBottom = icon != null ? icon.top : bottom;
    var x = anchorRight - size.width;
    var y = anchorBottom - size.height - 8;

    // Pulled back inside the work area — and only while the work area can hold
    // the surface at all: where it cannot, its own corner is as visible as that
    // screen allows, and no arithmetic here can throw.
    x = math.max(x, left);
    y = math.max(y, top);
    if (right - size.width > left) x = math.min(x, right - size.width);
    if (bottom - size.height > top) y = math.min(y, bottom - size.height);
    return Offset(x, y);
  }

  /// Runs a window call and swallows its failure. Returns null when it failed,
  /// which is also what "the platform cannot answer this" looks like.
  Future<T?> _safe<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (_) {
      return null;
    }
  }
}

final trayPanelProvider = NotifierProvider<TrayPanelController, TrayPanelState>(
  TrayPanelController.new,
);

/// Paints a tray surface over the routed app while one is up.
///
/// A swap rather than a second window: the surface is the same window as the
/// app, and the router's own state outlives the swap, so the page the user was
/// on is still there when the surface closes.
///
/// [menu] is handed in rather than built here (D-072). Building it here would
/// make this file import `tray_menu.dart`, which already imports this one for
/// the controller — a cycle between the surface and its content.
class TrayPanelHost extends ConsumerWidget {
  const TrayPanelHost({super.key, required this.child, required this.menu});

  final Widget child;

  /// The icon's menu: what a click on the tray icon opens.
  final Widget menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final surface = ref.watch(trayPanelProvider).surface;
    if (surface == TraySurface.closed) return child;
    // The surfaces sit beside the router rather than inside it (D-040), which
    // puts them outside the Navigator — and outside the Overlay it carries.
    // Anything that floats (Tooltip today, menus next) asserts without one, so
    // each surface brings its own.
    return Overlay(
      initialEntries: [
        OverlayEntry(
          builder: (_) => switch (surface) {
            TraySurface.menu => menu,
            TraySurface.panel => const TrayPanel(),
            TraySurface.closed => const SizedBox.shrink(),
          },
        ),
      ],
    );
  }
}

/// The tray panel: live state and the few actions worth reaching from the
/// notification area, styled — which is the whole reason it is Flutter.
class TrayPanel extends ConsumerStatefulWidget {
  const TrayPanel({super.key});

  @override
  ConsumerState<TrayPanel> createState() => _TrayPanelState();
}

class _TrayPanelState extends ConsumerState<TrayPanel> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Live numbers, read once as the panel appears: the providers keep them
    // fresh from here (the engine pushes guard events; the app syncs settings).
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    await Future.wait([
      ref.read(guardProvider.notifier).refresh(),
      ref.read(firewallProvider.notifier).refresh(),
      ref.read(connectionsProvider.notifier).refresh(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider).value;
    final guard = ref.watch(guardProvider);
    final firewall = ref.watch(firewallProvider);
    final connections = ref.watch(connectionsProvider);
    final engine = ref.watch(engineStateProvider).value ?? EngineState.stopped;
    final count = connections.value?.length;

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          ref.read(trayPanelProvider.notifier).close();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        color: Colors.transparent,
        child: Container(
          // The panel is a window of its own above the notification area, not a
          // card on a page, so it keeps its own two-token gradient ground; every
          // line around it is a token.
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [AppColors.surface, AppColors.background],
            ),
            border: Border.all(color: AppColors.border),
            borderRadius: AppRadius.borderXl,
          ),
          padding: AppSpace.card,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(
                engine: engine,
                onClose: () => ref.read(trayPanelProvider.notifier).close(),
              ),
              AppSpace.gapLg,
              Row(
                children: [
                  Expanded(
                    child: _Stat(
                      label: context.tr('shell.tray.guard'),
                      value: guard.running
                          ? context.tr('shell.tray.on')
                          : context.tr('shell.tray.off'),
                      accent: guard.running ? AppColors.green : AppColors.muted,
                      icon: Icons.monitor_heart_outlined,
                    ),
                  ),
                  AppSpace.gapHMd,
                  Expanded(
                    child: _Stat(
                      label: context.tr('shell.tray.firewall'),
                      value: firewall.defaultDeny
                          ? context.tr('shell.tray.strict')
                          : context.tr('shell.tray.off'),
                      accent: firewall.defaultDeny
                          ? AppColors.cyan
                          : AppColors.muted,
                      icon: Icons.local_fire_department_outlined,
                    ),
                  ),
                  AppSpace.gapHMd,
                  Expanded(
                    child: _Stat(
                      label: context.tr('shell.tray.connections'),
                      value: count == null ? '—' : '$count',
                      accent: AppColors.text,
                      icon: Icons.lan_outlined,
                    ),
                  ),
                ],
              ),
              AppSpace.gapLg,
              const Divider(height: 1),
              AppSpace.gapXs,
              _Toggle(
                icon: Icons.shield_outlined,
                title: context.tr('shell.tray.guardToggle'),
                subtitle: context.tr('shell.tray.guardHint'),
                value: guard.running,
                busy: _busy,
                onChanged: (v) => _setGuard(v),
              ),
              _Toggle(
                icon: Icons.do_not_disturb_on_outlined,
                title: context.tr('shell.tray.dnd'),
                subtitle: context.tr('shell.tray.dndHint'),
                value: settings?.dndMode ?? false,
                enabled: settings != null,
                onChanged: (v) => ref.read(settingsProvider.notifier).setDnd(v),
              ),
              _Toggle(
                icon: Icons.minimize_outlined,
                title: context.tr('shell.tray.background'),
                subtitle: context.tr('shell.tray.backgroundHint'),
                value: settings?.closeToTray ?? false,
                enabled: settings != null,
                onChanged: (v) =>
                    ref.read(settingsProvider.notifier).setCloseToTray(v),
              ),
              const Spacer(),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () =>
                          ref.read(trayPanelProvider.notifier).showApp(),
                      icon: const Icon(Icons.open_in_full, size: AppIconSize.xs),
                      label: Text(context.tr('shell.tray.open')),
                    ),
                  ),
                  AppSpace.gapHMd,
                  Tooltip(
                    message: context.tr('shell.tray.quitHint'),
                    child: OutlinedButton(
                      onPressed: () =>
                          ref.read(trayPanelProvider.notifier).quit(),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.red,
                        side: BorderSide(color: AppColors.red),
                      ),
                      child: Text(context.tr('shell.tray.quit')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Starts or stops the process guard from the switch, holding the switch busy
  /// until the engine has answered and been re-read — the work itself is
  /// [TrayPanelController.setGuardRunning], which the menu's checkbox shares.
  Future<void> _setGuard(bool running) async {
    if (_busy) return;
    setState(() => _busy = true);
    await ref.read(trayPanelProvider.notifier).setGuardRunning(running);
    if (mounted) setState(() => _busy = false);
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.engine, required this.onClose});

  final EngineState engine;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    // The engine state speaks in a badge tone: the wash ground and the hue are
    // the shared pair, measured like every other badge in the app.
    final (tone, label) = switch (engine) {
      EngineState.running => (
        AppBadgeTone.success,
        context.tr('shell.tray.engineUp'),
      ),
      EngineState.reconnecting => (
        AppBadgeTone.warning,
        context.tr('shell.tray.engineWait'),
      ),
      EngineState.engineMissing => (
        AppBadgeTone.error,
        context.tr('shell.tray.engineMissing'),
      ),
      EngineState.stopped => (
        AppBadgeTone.neutral,
        context.tr('shell.tray.engineDown'),
      ),
    };
    return Row(
      children: [
        Container(
          width: AppIconSize.lg,
          height: AppIconSize.lg,
          decoration: BoxDecoration(
            color: AppColors.accentWash,
            borderRadius: AppRadius.borderMd,
            border: Border.all(color: AppColors.border),
          ),
          child:
              Icon(Icons.security, size: AppIconSize.sm, color: AppColors.cyan),
        ),
        AppSpace.gapHLg,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              AppText.title(appDisplayName),
              AppText.caption(
                context.tr('app.tagline'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        _Pill(tone: tone, label: label),
        IconButton(
          onPressed: onClose,
          tooltip: context.tr('shell.tray.close'),
          icon: const Icon(Icons.close, size: AppIconSize.xs),
          color: AppColors.muted,
          splashRadius: 16,
        ),
      ],
    );
  }
}

/// The engine's state as a dot and a word — the one thing a user opens the
/// panel to check, so it is in the header rather than in a row of its own.
///
/// The ground and the ink are the shared badge tones (`AppBadge.groundFor` /
/// `AppBadge.inkFor`), so the pill cannot name a colour the contrast audit has
/// not measured; the capsule shape and the live dot are the tray's own.
class _Pill extends StatelessWidget {
  const _Pill({required this.tone, required this.label});

  final AppBadgeTone tone;
  final String label;

  @override
  Widget build(BuildContext context) {
    final ink = AppBadge.inkFor(tone);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(
        color: AppBadge.groundFor(tone),
        borderRadius: AppRadius.borderPill,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: AppSpace.sm,
            height: AppSpace.sm,
            decoration: BoxDecoration(color: ink, shape: BoxShape.circle),
          ),
          const SizedBox(width: AppSpace.sm),
          Text(
            label,
            style: context.textTheme.labelMedium!.copyWith(color: ink),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.label,
    required this.value,
    required this.accent,
    required this.icon,
  });

  final String label;
  final String value;
  final Color accent;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: AppIconSize.xs, color: AppColors.muted),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: AppText.caption(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          AppSpace.gapSm,
          AppText.subtitle(
            value,
            color: accent,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.busy = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final bool enabled;
  final bool busy;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
      child: Row(
        children: [
          Icon(
            icon,
            size: AppIconSize.xs,
            color:
                enabled ? AppColors.muted : Theme.of(context).disabledColor,
          ),
          AppSpace.gapHMd,
          Expanded(
            child: AppSwitchRow(
              label: title,
              caption: subtitle,
              value: value,
              onChanged: onChanged,
              enabled: enabled && !busy,
            ),
          ),
        ],
      ),
    );
  }
}
