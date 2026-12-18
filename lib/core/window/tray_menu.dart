// The tray icon's menu: what it says and what each row does (row 15, D-064,
// D-072).
//
// It used to be a native menu — `MenuItem`s handed to `tray_manager` and drawn
// by Windows with `AppendMenuW`. That route is retired (D-072). The native menu
// can carry labels, separators and check marks and nothing else — no icons, no
// colours, no typography (measured 2026-11-08 in `tray_manager`'s own C++) — and
// the menu is the first thing this app shows anyone, so "styled" won over
// "native". The rows are the same rows in the same order:
//
//   guard state, connection count, the three switches, then open the app, open
//   the panel, quit.
//
// What lives here is the menu's *content*: the reading it draws
// ([TrayMenuState]), how that reading is taken ([readTrayMenuState]), the widget
// that draws it ([TrayMenu]), and what each row does ([TrayMenuActions]). The
// *window* it is drawn in belongs to `tray_panel.dart`, which owns the tray's
// surfaces — and the widget lives here rather than there on purpose: it needs
// the keys and the actions declared in this file, so building it in
// `tray_panel.dart` would make the two files import each other (D-072).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/core/window/app_identity.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/widgets/widgets.dart';

/// The key of the menu's process-guard switch.
const String kTrayGuard = 'guard';

/// The key of the menu's "do not disturb" switch.
const String kTrayDnd = 'dnd';

/// The key of the menu's "keep running in the background" switch.
const String kTrayBackground = 'background';

/// The key of the row that brings the window back.
const String kTrayShow = 'show';

/// The key of the row that opens the styled panel (`shell.tray.panel`).
const String kTrayPanel = 'panel';

/// The key of the row that ends the app and the engine it started.
const String kTrayQuit = 'quit';

/// Everything the menu says, read once as it opens.
///
/// Plain data, so what the menu would say is testable without a desktop: the
/// labels come from [tables] through [label], and every number in it came from
/// the engine rather than from a hope.
///
/// [TrayMenu] draws the pack and [connections] from here — the pack so that a
/// language switched mid-menu cannot mix two packs in one surface, and the count
/// because it is the engine's answer, read at the click rather than at the last
/// poll. The three switches it reads live from the providers instead: they are
/// this app's own state, and a switch that does not move when it is flipped is
/// worse than a count that is 300 ms old (D-072).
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

  /// Whether the process guard was running, as the engine last answered.
  final bool guardOn;

  /// How many connections the engine counted, or null when it has not said.
  final int? connections;

  final bool dnd;
  final bool closeToTray;

  /// The pack's label for [key] — or the key itself while the tables are cold,
  /// which is `lookup`'s own fallback and what `main.dart` already draws.
  String label(String key) => lookup(tables, lang, key);
}

/// The reading the menu is drawing right now, or null while no menu is up.
///
/// A provider rather than a field on the controller, because the controller owns
/// the *window* and this is the menu's own content — which is what keeps
/// `tray_panel.dart` from having to know this file (D-072). It is written before
/// the surface is named, so the menu's first frame is already complete; nothing
/// clears it, and nothing needs to: a menu that is not up reads nothing.
class TrayMenuReading extends Notifier<TrayMenuState?> {
  @override
  TrayMenuState? build() => null;

  /// Puts [reading] up as what the menu is drawing.
  void put(TrayMenuState reading) => state = reading;
}

final trayMenuProvider = NotifierProvider<TrayMenuReading, TrayMenuState?>(
  TrayMenuReading.new,
);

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
    await Future.wait<void>(<Future<void>>[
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
/// It reads first — which is what makes the engine answer now rather than at
/// the last poll — then hands the reading to the surface and asks the window to
/// draw it. Nothing in this path can throw at a caller on a platform that has no
/// tray: [readTrayMenuState] falls back to what is known, and every window call
/// on the controller is best-effort.
Future<void> openTrayMenu(WidgetRef ref) async {
  // A second click on the icon puts the menu away. The surface cannot rely on a
  // blur for this: Windows does not hand focus to a window raised from a tray
  // click, so the shell never takes focus back the way a flyout would notice.
  if (ref.read(trayPanelProvider).menu) {
    await ref.read(trayPanelProvider.notifier).close();
    return;
  }
  final reading = await readTrayMenuState(ref);
  ref.read(trayMenuProvider.notifier).put(reading);
  await ref.read(trayPanelProvider.notifier).openMenu();
}

/// The menu's surface: what a click on the tray icon draws (D-072).
///
/// It draws the reading [openTrayMenu] took and never reads the engine itself,
/// so the menu cannot change under the pointer while it is open, and one click
/// produces one consistent picture instead of a first frame that fills in.
class TrayMenu extends ConsumerWidget {
  const TrayMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reading = ref.watch(trayMenuProvider);
    final run = TrayMenuActions(ref.read(trayPanelProvider.notifier)).run;
    final guardOn = ref.watch(guardProvider).running;
    final settings = ref.watch(settingsProvider).value;
    // A surface with nothing to say is still a surface: this cannot happen —
    // the reading is stored before the window is asked to draw it — but the way
    // out has to be there even if it ever does, or the window would be stuck
    // over the desktop with no way to close it.
    final t = reading?.label ?? ((String key) => key);
    final connections = reading?.connections;

    return Material(
      color: Colors.transparent,
      child: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
            ref.read(trayPanelProvider.notifier).close();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Container(
          // The same two-token gradient ground the panel wears, because it is
          // the same window over the same notification area (D-072).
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
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: AppText.subtitle(appDisplayName)),
                    _CloseButton(
                      onTap: () => ref.read(trayPanelProvider.notifier).close(),
                    ),
                  ],
                ),
                AppSpace.gapMd,
                _StateLine(
                  label: t('shell.tray.guard'),
                  value: t(guardOn ? 'shell.tray.on' : 'shell.tray.off'),
                  accent: guardOn ? AppColors.green : AppColors.muted,
                ),
                AppSpace.gapXs,
                _StateLine(
                  // `—` for "the engine has not answered", the same character the
                  // panel's own connections tile shows for the same nothing.
                  label: t('shell.tray.connections'),
                  value: '${connections ?? '—'}',
                  accent: AppColors.cyan,
                ),
                AppSpace.gapMd,
                const _Rule(),
                AppSpace.gapMd,
                AppSwitchRow(
                  label: t('shell.tray.guardToggle'),
                  value: guardOn,
                  onChanged: (_) => run(kTrayGuard),
                ),
                AppSpace.gapSm,
                AppSwitchRow(
                  label: t('shell.tray.dnd'),
                  value: settings?.dndMode ?? false,
                  onChanged: (_) => run(kTrayDnd),
                ),
                AppSpace.gapSm,
                AppSwitchRow(
                  label: t('shell.tray.background'),
                  value: settings?.closeToTray ?? false,
                  onChanged: (_) => run(kTrayBackground),
                ),
                AppSpace.gapMd,
                const _Rule(),
                AppSpace.gapMd,
                _MenuRow(
                  icon: Icons.open_in_new_rounded,
                  label: t('shell.tray.open'),
                  onTap: () => run(kTrayShow),
                ),
                _MenuRow(
                  icon: Icons.space_dashboard_outlined,
                  label: t('shell.tray.panel'),
                  onTap: () => run(kTrayPanel),
                ),
                AppSpace.gapSm,
                const _Rule(),
                AppSpace.gapSm,
                _MenuRow(
                  icon: Icons.power_settings_new_rounded,
                  label: t('shell.tray.quit'),
                  tone: AppColors.red,
                  onTap: () => run(kTrayQuit),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One of the menu's two read-only lines: what the state is, in the tone that
/// state earns — green while the guard runs, the muted ink when it does not.
class _StateLine extends StatelessWidget {
  const _StateLine({
    required this.label,
    required this.value,
    required this.accent,
  });

  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: AppSpace.sm,
          height: AppSpace.sm,
          decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            '$label: $value',
            style: context.textTheme.bodySmall!.copyWith(color: AppColors.text),
          ),
        ),
      ],
    );
  }
}

/// A row that asks for something: it lights on hover, and nothing else about it
/// moves, so the menu says what a click will do without saying it twice.
class _MenuRow extends StatefulWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.tone,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// The row's ink, where the action is not an ordinary one: quit wears the
  /// error red, because it is the only row here that cannot be undone.
  final Color? tone;

  @override
  State<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends State<_MenuRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ink = widget.tone ?? AppColors.text;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.sm,
            vertical: AppSpace.sm,
          ),
          decoration: BoxDecoration(
            color: _hovered ? AppColors.surfaceRaised : Colors.transparent,
            borderRadius: AppRadius.borderMd,
          ),
          child: Row(
            children: [
              Icon(widget.icon, size: AppIconSize.sm, color: ink),
              AppSpace.gapHMd,
              Expanded(
                child: Text(
                  widget.label,
                  style: context.textTheme.bodyMedium!.copyWith(color: ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The menu's way out of itself, which is not a row: it sits in the top corner
/// where a window's close button is looked for.
class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: MaterialLocalizations.of(context).closeButtonTooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.borderMd,
        hoverColor: AppColors.surfaceRaised,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xs),
          child: Icon(
            Icons.close_rounded,
            size: AppIconSize.sm,
            color: AppColors.muted,
          ),
        ),
      ),
    );
  }
}

/// A hairline between two questions.
class _Rule extends StatelessWidget {
  const _Rule();

  @override
  Widget build(BuildContext context) =>
      Container(height: 1, color: AppColors.border);
}

/// What a click on one of the menu's rows does.
///
/// It holds the panel controller and nothing else, so the menu has no second
/// copy of any behaviour: every row calls the same method the panel's own
/// control calls, on the same controller, with its own state read fresh from
/// the providers (D-064).
class TrayMenuActions {
  const TrayMenuActions(this._panel);

  final TrayPanelController _panel;

  /// Runs [key], the key of the row that was clicked.
  ///
  /// A key this menu does not own does nothing: the two state lines carry none,
  /// and a menu can outlive the build that drew it only by a moment, which is
  /// not worth an exception in a desktop callback.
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
