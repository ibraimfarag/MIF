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
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'dart:convert';
import 'dart:io' show Platform, Process, exit;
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
const String quickControlWindowArg = '--quick-control-window';

class TrayPanelController extends Notifier<TrayPanelState> {
  /// Set only in the guest process: actions go back to the main app,
  /// which owns the app window, the engine and quitting.
  static void Function(String action, [String? route])? guestAction;
  Process? _guest;

  /// The guest is pre-warmed at startup and kept alive hidden between
  /// opens (D-080): a tray click must never pay a Flutter cold start,
  /// provider warm-up and engine attach before anything appears. It is
  /// shown and hidden over its stdin instead of being spawned and
  /// killed per click.
  bool _guestReady = false;
  bool _wantPanel = false;
  bool _quitting = false;
  Stopwatch? _openWatch;

  /// Milliseconds the last open took from click to the guest's `shown`
  /// acknowledgement, and the last cold spawn to its `ready`. Measured
  /// live 2026-12-20; kept so a regression is a number, not a feeling.
  static const int openBudgetMs = 150;
  static int? lastOpenMs;
  static int? lastColdStartMs;
  /// The panel's shape, in logical pixels: wide enough for a two-word action and
  /// its switch, short enough to sit above the tray without covering the desktop.
  static const Size panelSize = Size(392, 624);
  static const Size panelMinimumSize = Size(360, 560);

  static const Size appMinimumSize = Size(1100, 700);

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


  @override
  TrayPanelState build() => const TrayPanelState();

  /// Starts the hidden Quick Control guest ahead of the first click.
  /// Called once the surviving window is decided; a no-op in the guest
  /// itself and when a guest already exists.
  Future<void> prewarm() async {
    if (guestAction != null || _guest != null) return;
    await _spawnGuest();
  }

  Future<void> _spawnGuest() async {
    final watch = Stopwatch()..start();
    try {
      final guest = await Process.start(
          Platform.resolvedExecutable, const [quickControlWindowArg]);
      _guest = guest;
      _guestReady = false;
      guest.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        try {
          final m = jsonDecode(line) as Map<String, dynamic>;
          switch (m['action']) {
            case 'ready':
              _guestReady = true;
              lastColdStartMs = watch.elapsedMilliseconds;
              if (_wantPanel) _sendGuest('show');
              break;
            case 'shown':
              lastOpenMs = _openWatch?.elapsedMilliseconds;
              _openWatch = null;
              break;
            case 'hidden':
              _wantPanel = false;
              if (state.open) state = const TrayPanelState();
              break;
            case 'route':
              _wantPanel = false;
              state = const TrayPanelState();
              showApp();
              appRouter.go(m['route'] as String? ?? '/');
              break;
            case 'open':
              _wantPanel = false;
              showApp();
              break;
            case 'quit':
              quit();
              break;
            case 'restart':
              ref.read(engineIpcProvider).restartNow();
              break;
            case 'close':
              _wantPanel = false;
              state = const TrayPanelState();
              break;
          }
        } catch (_) {}
      }, onError: (_) {});
      guest.stderr.drain<void>().ignore();
      unawaited(guest.exitCode.then((_) {
        if (identical(_guest, guest)) {
          _guest = null;
          _guestReady = false;
          _wantPanel = false;
          if (state.open) state = const TrayPanelState();
          // A dead guest is re-warmed so the next click is instant
          // again, unless the app itself is going away (quit kills the
          // guest last, and the process exits with it).
          if (!_quitting) unawaited(prewarm());
        }
      }));
    } catch (_) {
      _guest = null;
      _guestReady = false;
      if (!_wantPanel) state = const TrayPanelState();
    }
  }

  void _sendGuest(String command) {
    final guest = _guest;
    if (guest == null) return;
    try {
      guest.stdin.writeln(command);
      unawaited(guest.stdin.flush().catchError((_) {}));
    } catch (_) {}
  }

  /// Shows Quick Control above the notification area. With the guest
  /// pre-warmed this is a stdin line and a window show; the spawn path
  /// remains only as the cold fallback (guest died, prewarm failed).
  Future<void> open() async {
    if (guestAction != null || state.surface == TraySurface.panel) return;
    _wantPanel = true;
    _openWatch = Stopwatch()..start();
    state = const TrayPanelState(surface: TraySurface.panel);
    if (_guest == null) {
      await _spawnGuest();
    } else if (_guestReady) {
      _sendGuest('show');
    }
    // Not ready yet: the `ready` handler sends `show` because
    // _wantPanel is set, so the click is queued, never dropped.
  }

  /// A click on the icon: Quick Control up, or away if it already is.
  Future<void> toggle() => state.open ? close() : open();

  Future<void> close() async {
    if (guestAction != null) { guestAction!('close'); return; }
    _wantPanel = false;
    _sendGuest('hide');
    state = const TrayPanelState();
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
    if (guestAction != null) { guestAction!('open'); return; }
    _wantPanel = false;
    _sendGuest('hide');
    state = const TrayPanelState();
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
    if (guestAction != null) { guestAction!('quit'); return; }
    _quitting = true;
    _guest?.kill(); _guest = null;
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
  Widget build(BuildContext context, WidgetRef ref) => child;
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
    if (TrayPanelController.guestAction != null) {
      TrayPanelController.guestAction!('route', route);
      return;
    }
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
          // Scrollable: font metrics differ per OS, and a 32px overflow on
          // Linux/macOS runners must not clip the panel's last rows.
          child: SingleChildScrollView(
            child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.white,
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
                    icon: const Icon(FluentIcons.dismiss_24_regular, size: AppIconSize.xs),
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
                    onPressed: () => TrayPanelController.guestAction != null
                        ? TrayPanelController.guestAction!('restart')
                        : ref.read(engineIpcProvider).restartNow(),
                    icon: const Icon(FluentIcons.arrow_counterclockwise_24_regular, size: AppIconSize.sm),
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
              AppSpace.gapXxl,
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
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
            child: Text(
              label,
              textAlign: TextAlign.center,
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

