// The icon's native menu (D-040, D-053, D-064).
//
// Windows draws this menu with `AppendMenuW`: labels, separators and check marks
// and nothing else — no icons, no colours, no typography (measured 2026-11-08 in
// `tray_manager`'s own C++). Those three things are all it can say anything
// with, so the menu says them about *now*: two state lines, three check marks
// that mirror Settings → Protection, and the four things a user reaches for the
// notification area to ask for.
//
// It is therefore built on every click rather than drawn once at boot. A menu
// built at boot says what was true at boot — a guard that has since stopped
// still reads `On` — and looking at the tray icon is how a user finds out what
// is true at this moment (D-064). Rebuilding is cheap; being wrong is not.
//
// The panel in `tray_panel.dart` is still the styled surface, and it is now
// reached from this menu rather than from a left click (D-064). Both ways in
// call the same controller methods, so a checkbox here and a switch there
// cannot drift apart.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:tray_manager/tray_manager.dart';

/// The key of the menu's process-guard checkbox.
const String kTrayGuard = 'guard';

/// The key of the menu's "do not disturb" checkbox.
const String kTrayDnd = 'dnd';

/// The key of the menu's "keep running in the background" checkbox.
const String kTrayBackground = 'background';

/// The key of the item that brings the window back.
const String kTrayShow = 'show';

/// The key of the item that opens the styled panel (`shell.tray.panel`).
const String kTrayPanel = 'panel';

/// The key of the item that ends the app and the engine it started.
const String kTrayQuit = 'quit';

/// Everything the menu draws, read once as it opens.
///
/// Plain data, so what the menu would say is testable without a desktop: the
/// labels come from [tables] through [label], and every number in it came from
/// the engine rather than from a hope.
class TrayMenuState {
  const TrayMenuState({
    required this.lang,
    required this.tables,
    required this.guardOn,
    required this.connections,
    required this.dnd,
    required this.closeToTray,
  });

  /// The language Settings is set to, and the pack that language reads.
  final AppLang lang;
  final Map<String, Map<String, String>> tables;

  /// Whether the process guard is running, as the engine last answered.
  final bool guardOn;

  /// How many connections the engine counted, or null when it has not said.
  final int? connections;

  final bool dnd;
  final bool closeToTray;

  /// The pack's label for [key] — or the key itself while the tables are cold,
  /// which is `lookup`'s own fallback and what `main.dart` already draws.
  String label(String key) => lookup(tables, lang, key);
}

/// The menu itself: state first (read-only, greyed), then the three switches,
/// then what is asked for, then the way out.
///
/// The order is the order of the questions a user has when they reach the icon:
/// what is going on, change something, show me the app, stop it. Every key here
/// is answered by [TrayMenuActions]; the two state lines carry none, because
/// they are answered by nothing and `MF_GRAYED` already says so.
Menu buildTrayMenu(TrayMenuState state) {
  String label(String key) => state.label(key);
  return Menu(
    items: [
      MenuItem(
        label: '${label('shell.tray.guard')}: '
            '${label(state.guardOn ? 'shell.tray.on' : 'shell.tray.off')}',
        disabled: true,
      ),
      MenuItem(
        // `—` for "the engine has not answered", the same character the panel's
        // own connections tile shows for the same nothing (`tray_panel.dart`).
        label: '${label('shell.tray.connections')}: '
            '${state.connections ?? '—'}',
        disabled: true,
      ),
      MenuItem.separator(),
      MenuItem.checkbox(
        key: kTrayGuard,
        label: label('shell.tray.guardToggle'),
        checked: state.guardOn,
      ),
      MenuItem.checkbox(
        key: kTrayDnd,
        label: label('shell.tray.dnd'),
        checked: state.dnd,
      ),
      MenuItem.checkbox(
        key: kTrayBackground,
        label: label('shell.tray.background'),
        checked: state.closeToTray,
      ),
      MenuItem.separator(),
      MenuItem(key: kTrayShow, label: label('shell.tray.open')),
      MenuItem(key: kTrayPanel, label: label('shell.tray.panel')),
      MenuItem.separator(),
      MenuItem(key: kTrayQuit, label: label('shell.tray.quit')),
    ],
  );
}

/// How long the menu waits for the engine's two numbers before it draws with
/// what it already knows.
const Duration _refreshBudget = Duration(milliseconds: 300);

/// Reads what the menu draws, after asking the engine for the two numbers that
/// can have moved since anyone last looked.
///
/// Both reads fall back rather than blanking: the guard's `refresh` keeps the
/// last answer when the engine does not reply, and the connections list is
/// emptied while its own refresh runs — so its previous count is held on to
/// across the wait, or a slow engine would show a number it already knew as
/// nothing at all.
Future<TrayMenuState> readTrayMenuState(WidgetRef ref) async {
  final knownConnections = ref.read(connectionsProvider).value?.length;
  await _refreshQuietly(ref);
  final settings = ref.read(settingsProvider).value;
  return TrayMenuState(
    lang: settings?.lang ?? AppLang.ar,
    tables: ref.read(i18nProvider).value ?? const <String, Map<String, String>>{},
    guardOn: ref.read(guardProvider).running,
    connections: ref.read(connectionsProvider).value?.length ?? knownConnections,
    dnd: settings?.dndMode ?? false,
    closeToTray: settings?.closeToTray ?? false,
  );
}

/// Asks the engine for the guard and the connections, and gives up at
/// [_refreshBudget]: a menu that never appears because the engine is busy is
/// worse than a menu that is 300 ms out of date.
Future<void> _refreshQuietly(WidgetRef ref) async {
  try {
    await Future.wait([
      ref.read(guardProvider.notifier).refresh(),
      ref.read(connectionsProvider.notifier).refresh(),
    ]).timeout(_refreshBudget);
  } catch (_) {
    // Whatever is already known stands. The two refreshes keep running and land
    // in the providers, so the *next* time the menu opens they are the answer.
  }
}

/// Opens the menu, from a left click and a right click alike (D-064).
///
/// `popUpContextMenu()` is called with no arguments on purpose: its one
/// argument, `bringAppToFront`, is deprecated in `tray_manager 0.5.2`, and
/// passing it fails `flutter analyze --fatal-infos`.
Future<void> showTrayMenu(WidgetRef ref) async {
  try {
    await trayManager.setContextMenu(buildTrayMenu(await readTrayMenuState(ref)));
    await trayManager.popUpContextMenu();
  } catch (_) {
    // A platform where `tray_manager` is not answering — a test, a stripped
    // build — must not throw out of a desktop callback.
  }
}

/// What a click on one of the menu's items does.
///
/// It holds the panel controller and nothing else, so the menu has no second
/// copy of any behaviour: every item calls the same method the panel's own
/// control calls, on the same controller, with its own state read fresh from
/// the providers (D-064).
class TrayMenuActions {
  const TrayMenuActions(this._panel);

  final TrayPanelController _panel;

  /// Runs [key], the key of the item that was clicked.
  ///
  /// A key this menu does not own does nothing: the state lines carry none, and
  /// a menu can outlive the build that drew it only by a moment, which is not
  /// worth an exception in a desktop callback.
  Future<void> run(String? key) async {
    switch (key) {
      case kTrayGuard:
        await _panel.toggleGuard();
      case kTrayDnd:
        await _panel.toggleDnd();
      case kTrayBackground:
        await _panel.toggleCloseToTray();
      case kTrayShow:
        await _panel.showApp();
      case kTrayPanel:
        await _panel.open();
      case kTrayQuit:
        await _panel.quit();
    }
  }
}
