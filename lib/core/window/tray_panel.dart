// The tray's Quick Control panel (row 15, D-040, D-074).
//
// Windows draws its own tray menu with `AppendMenuW`: labels, separators
// and check marks, and nothing else — so the surface a click on the icon
// opens is Flutter's. Since D-074 it is one surface, the Quick Control
// panel the owner approved: header with the score, six quick actions,
// the protection switches, Open and Quit. The two-surface split (a menu
// and a panel, D-064/D-072) is retired; a single click opens Quick
// Control, a double click opens the app.
//
// The panel is the *same window*, resized and moved above the
// notification area, rather than a second one: one process, one Flutter
// engine, one Riverpod container, so it reads the very providers the
// screens do and is live without any syncing. What this file owns is
// that window and the panel drawn in it.
import 'dart:async';
import 'dart:io' show Platform, exit;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/notify/alert_card_tile.dart';
import 'package:mics_app/core/router/app_router.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/core/window/app_identity.dart';
import 'package:mics_app/providers/providers.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';
import 'package:mics_app/features/incidents/screens/incidents_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/features/scanner/screens/scanner_screen.dart';
import 'package:mics_app/widgets/widgets.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Which tray surface the window is showing instead of the app.
///
/// Two states since D-074: one click, one surface. The menu the icon
/// used to open beside the panel (D-064/D-072) is retired into Quick
/// Control, so "open" can say it again.
enum TraySurface {
  /// The app itself, in its own size and place.
  closed,

  /// Quick Control: header, quick actions, protection switches.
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
  static const Size panelSize = Size(392, 624);
  static const Size panelMinimumSize = Size(360, 560);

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

  /// Shows Quick Control above the notification area.
  ///
  /// The surface is named first, so the resize is never what makes the
  /// app's own UI appear at panel size.
  Future<void> open() async {
    if (state.surface == TraySurface.panel) return;
    if (!state.open) await _rememberAppWindow();
    _surfaceHadFocus = false;
    state = const TrayPanelState(surface: TraySurface.panel);
    await _applySurface(panelSize, panelMinimumSize);
  }

  /// A click on the icon: Quick Control up, or away if it already is.
  Future<void> toggle() => state.open ? close() : open();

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

  /// The tray's "Open app" — Quick Control's button — which is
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
  /// The panel's guard switch comes here (D-064): the engine
  /// call, the refresh and the swallowed failure are one behaviour in one place,
  /// so the panel and the Guard screen cannot disagree.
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

  /// Ends this app on purpose — the engine it started included (D-039). The panel's `Quit` comes here, so "quit" means one thing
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

/// Paints Quick Control over the routed app while it is up.
///
/// A swap rather than a second window: the surface is the same window as
/// the app, and the router's own state outlives the swap, so the page
/// the user was on is still there when the panel closes.
class TrayPanelHost extends ConsumerWidget {
  const TrayPanelHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final surface = ref.watch(trayPanelProvider).surface;
    if (surface == TraySurface.closed) return child;
    // The panel sits beside the router rather than inside it (D-040),
    // which puts it outside the Navigator — and outside the Overlay it
    // carries. Anything that floats (Tooltip today) asserts without one,
    // so the panel brings its own.
    return Overlay(
      initialEntries: [
        OverlayEntry(builder: (_) => const TrayPanel()),
      ],
    );
  }
}

/// The tray's Quick Control panel (D-074): what a click on the icon
/// opens, organised the way the owner approved it — who the app is and
/// how the machine stands, six quick actions, the protection switches,
/// and Open / Quit side by side at the foot.
///
/// Every control is real or absent: the switches are the guard, the
/// firewall's default-deny, do-not-disturb and keep-running, each wired
/// to the same engine call or setting its screen uses. There is no
/// "start with Windows" switch because no such setting exists — the
/// autostart entry belongs to the helper service install, and dressing
/// that up as a toggle would be a fake control.
class TrayPanel extends ConsumerStatefulWidget {
  const TrayPanel({super.key});

  @override
  ConsumerState<TrayPanel> createState() => _TrayPanelState();
}

class _TrayPanelState extends ConsumerState<TrayPanel> {
  bool _guardBusy = false;
  bool _firewallBusy = false;

  @override
  void initState() {
    super.initState();
    // Live numbers, read once as the panel appears: the providers keep
    // them fresh from here.
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    await Future.wait([
      ref.read(guardProvider.notifier).refresh(),
      ref.read(firewallProvider.notifier).refresh(),
      ref.read(incidentsProvider.notifier).refresh(),
      if (ref.read(auditProvider).report == null)
        ref.read(auditProvider.notifier).runAudit(),
    ]);
  }

  /// The ground a tile or a switch row sits on: one step from the
  /// panel's own, in whichever mode the theme is in — cream on cream in
  /// light mode, navy on navy in dark.
  Color get _tileGround =>
      AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken;

  Future<void> _openRoute(String route) async {
    await ref.read(trayPanelProvider.notifier).showApp();
    appRouter.go(route);
  }

  Future<void> _quickScan() async {
    final settings = ref.read(settingsProvider).value;
    final target = (settings?.scanTarget.isNotEmpty ?? false)
        ? settings!.scanTarget
        : Platform.environment['USERPROFILE'] ?? '';
    if (target.isNotEmpty) {
      unawaited(ref
          .read(scannerProvider.notifier)
          .scan(target, settings?.scanQuarantineDefault ?? true));
    }
    await _openRoute('/scanner');
  }

  Future<void> _fullAudit() async {
    unawaited(ref.read(auditProvider.notifier).runAudit());
    await _openRoute('/audit');
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider).value;
    final guard = ref.watch(guardProvider);
    final firewall = ref.watch(firewallProvider);
    final engine = ref.watch(engineStateProvider).value ?? EngineState.stopped;
    final score = ref.watch(auditProvider).report?.score;
    final incidents = ref.watch(incidentsProvider).length;

    final protected = engine == EngineState.running && guard.running;
    final status = switch (engine) {
      EngineState.running => protected
          ? context.tr('shell.quick.protected')
          : context.tr('shell.quick.attention'),
      EngineState.reconnecting => context.tr('shell.tray.engineWait'),
      EngineState.engineMissing => context.tr('shell.tray.engineMissing'),
      EngineState.stopped => context.tr('shell.tray.engineDown'),
    };
    final statusDot = switch (engine) {
      EngineState.running =>
        protected ? AppColors.green : AppColors.orange,
      EngineState.reconnecting => AppColors.orange,
      EngineState.engineMissing => AppColors.red,
      EngineState.stopped => AppColors.muted,
    };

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
        color: AppColors.surfaceRaised,
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.surfaceRaised,
            borderRadius: AppRadius.borderXxl,
          ),
          padding: const EdgeInsets.all(AppSpace.xxl),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: AppRadius.borderLg,
                    ),
                    child: const BrandLogo(size: Size(26, 33)),
                  ),
                  AppSpace.gapHLg,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          appDisplayName,
                          style: context.textTheme.headlineMedium,
                        ),
                        Text(
                          score == null
                              ? status
                              : '$status · ${context.tr('shell.quick.score')} $score',
                          style: context.textTheme.bodyMedium!
                              .copyWith(color: AppColors.muted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: statusDot,
                      shape: BoxShape.circle,
                    ),
                  ),
                  IconButton(
                    onPressed: () =>
                        ref.read(trayPanelProvider.notifier).close(),
                    tooltip: context.tr('shell.tray.close'),
                    icon: const Icon(Icons.close, size: AppIconSize.xs),
                    color: AppColors.muted,
                    splashRadius: 16,
                  ),
                ],
              ),
              if (engine != EngineState.running) ...<Widget>[
                AppSpace.gapLg,
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('quick-engine-restart'),
                    onPressed: () =>
                        ref.read(engineIpcProvider).restartNow(),
                    icon: const Icon(Icons.restart_alt, size: AppIconSize.sm),
                    label: Text(context.tr('shell.engine.restart')),
                    style: FilledButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppRadius.borderLg,
                      ),
                      minimumSize: const Size(0, 44),
                    ),
                  ),
                ),
              ],
              AppSpace.gapXxl,
              _SectionLabel(context.tr('shell.quick.actions')),
              AppSpace.gapMd,
              Row(
                children: [
                  _ActionTile(
                    label: context.tr('shell.quick.quickScan'),
                    ground: _tileGround,
                    onTap: _quickScan,
                  ),
                  AppSpace.gapHMd,
                  _ActionTile(
                    label: context.tr('shell.quick.fullAudit'),
                    ground: _tileGround,
                    onTap: _fullAudit,
                  ),
                  AppSpace.gapHMd,
                  _ActionTile(
                    label: incidents == 0
                        ? context.tr('shell.quick.incidents')
                        : '${context.tr('shell.quick.incidents')} ${incidents > 99 ? '99+' : incidents}',
                    ground: _tileGround,
                    onTap: () => _openRoute('/incidents'),
                  ),
                ],
              ),
              AppSpace.gapMd,
              Row(
                children: [
                  _ActionTile(
                    label: context.tr('shell.quick.quarantine'),
                    ground: _tileGround,
                    onTap: () => _openRoute('/scanner'),
                  ),
                  AppSpace.gapHMd,
                  _ActionTile(
                    label: context.tr('shell.quick.network'),
                    ground: _tileGround,
                    onTap: () => _openRoute('/network'),
                  ),
                  AppSpace.gapHMd,
                  _ActionTile(
                    label: context.tr('shell.quick.reports'),
                    ground: _tileGround,
                    onTap: () => _openRoute('/reports'),
                  ),
                ],
              ),
              AppSpace.gapXxl,
              _SectionLabel(context.tr('shell.quick.protection')),
              AppSpace.gapMd,
              _SwitchRow(
                label: context.tr('shell.tray.guardToggle'),
                ground: _tileGround,
                value: guard.running,
                enabled: !_guardBusy,
                onChanged: (v) => _setGuard(v),
              ),
              AppSpace.gapMd,
              _SwitchRow(
                label: context.tr('shell.tray.firewall'),
                ground: _tileGround,
                value: firewall.defaultDeny,
                enabled: !_firewallBusy,
                onChanged: (v) => _setFirewall(v),
              ),
              AppSpace.gapMd,
              _SwitchRow(
                label: context.tr('shell.tray.dnd'),
                ground: _tileGround,
                value: settings?.dndMode ?? false,
                enabled: settings != null,
                onChanged: (v) => ref.read(settingsProvider.notifier).setDnd(v),
              ),
              AppSpace.gapMd,
              _SwitchRow(
                label: context.tr('shell.tray.background'),
                ground: _tileGround,
                value: settings?.closeToTray ?? false,
                enabled: settings != null,
                onChanged: (v) =>
                    ref.read(settingsProvider.notifier).setCloseToTray(v),
              ),
              const Spacer(),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: FilledButton(
                      onPressed: () =>
                          ref.read(trayPanelProvider.notifier).showApp(),
                      style: FilledButton.styleFrom(
                        shape: const RoundedRectangleBorder(
                          borderRadius: AppRadius.borderLg,
                        ),
                        minimumSize: const Size(0, 48),
                      ),
                      child: Text(context.tr('shell.quick.openApp')),
                    ),
                  ),
                  AppSpace.gapHMd,
                  Expanded(
                    flex: 2,
                    child: Tooltip(
                      message: context.tr('shell.tray.quitHint'),
                      child: OutlinedButton(
                        onPressed: () =>
                            ref.read(trayPanelProvider.notifier).quit(),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.red,
                          side: BorderSide.none,
                          backgroundColor: AppColors.errorWash,
                          shape: const RoundedRectangleBorder(
                            borderRadius: AppRadius.borderLg,
                          ),
                          minimumSize: const Size(0, 48),
                        ),
                        child: Text(context.tr('shell.quick.quit')),
                      ),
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

  /// Starts or stops the process guard from the switch, holding it busy
  /// until the engine has answered and been re-read.
  Future<void> _setGuard(bool running) async {
    if (_guardBusy) return;
    setState(() => _guardBusy = true);
    await ref.read(trayPanelProvider.notifier).setGuardRunning(running);
    if (mounted) setState(() => _guardBusy = false);
  }

  /// The firewall switch is the default-deny policy the Network screen
  /// owns — the same call, so the panel and the screen cannot disagree.
  Future<void> _setFirewall(bool enable) async {
    if (_firewallBusy) return;
    setState(() => _firewallBusy = true);
    await ref.read(firewallProvider.notifier).toggleDefaultDeny(enable);
    if (mounted) setState(() => _firewallBusy = false);
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: context.textTheme.labelSmall!.copyWith(
        color: AppColors.muted,
        letterSpacing: 0.7,
      ),
    );
  }
}

/// One quick action: a soft tile with its name, nothing else to read.
class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.label,
    required this.ground,
    required this.onTap,
  });

  final String label;
  final Color ground;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: ground,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadius.borderXl,
        ),
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: 64,
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
            child: Text(
              label,
              style: context.textTheme.titleSmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
    );
  }
}

/// One protection switch on its own soft row.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.label,
    required this.ground,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final String label;
  final Color ground;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: ground,
        borderRadius: AppRadius.borderXl,
      ),
      padding: const EdgeInsetsDirectional.only(
        start: AppSpace.xl,
        end: AppSpace.md,
        top: AppSpace.xs,
        bottom: AppSpace.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: context.textTheme.bodyLarge,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Switch(
            value: value,
            onChanged: enabled ? onChanged : null,
          ),
        ],
      ),
    );
  }
}

