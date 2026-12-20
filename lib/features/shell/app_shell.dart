import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/notify/alert_card_tile.dart';
import 'package:mics_app/core/notify/notification_center.dart';
import 'package:mics_app/core/update/update_watcher.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/app_text.dart';
import 'package:window_manager/window_manager.dart';

import 'command_palette.dart';
import 'nav_destinations.dart';
import 'nav_history.dart';
import 'notification_panel.dart';
import 'shell_header.dart';
import 'shell_prefs.dart';
import 'shortcut_help.dart';
import 'shortcuts.dart';
import 'sidebar.dart';
import 'welcome_flow.dart';

/// MI CS shell — the window chrome (traffic lights, drag area), the grouped
/// module sidebar, the header controls, and the overlays they open (the command
/// palette, the shortcut sheet, the alert cards).
///
/// The shell owns no module logic: it decides what the operator can reach, the
/// router decides what is on screen, and every module paints itself into
/// [child].
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> with WindowListener {
  /// The shell's own focus. The root of the key handling sits here so the
  /// shortcuts work whenever no field or overlay has taken focus, and so
  /// closing an overlay can hand focus straight back.
  final FocusNode _rootFocus = FocusNode(debugLabel: 'shell-root');

  /// Where Alt+Left / Alt+Right walk (see `nav_history.dart`).
  final NavHistory _history = NavHistory();

  /// The ids of the folded sidebar groups, from `shared_preferences`.
  Set<String> _collapsedGroups = <String>{};

  /// True when the operator folded the sidebar to the icons-only rail.
  bool _sidebarCollapsed = false;

  bool _paletteOpen = false;

  /// True while the notification centre's panel is open. Opened by the header
  /// bell, closed by Escape, a click on its scrim, or the shell's own
  /// close-overlay shortcut.
  bool _panelOpen = false;

  /// True while the first-run welcome is up. It opens once, from the stored
  /// preference, and every exit marks it shown (see `_closeWelcome`).
  bool _welcomeOpen = false;
  bool _welcomeNeedsLanguage = false;
  String? _tourHighlight;

  /// Ids run from the palette this session, most recent first.
  final List<String> _recent = <String>[];

  /// How many recent entries the palette lists. Session-only, so a fresh start
  /// offers pages and actions rather than a stale shortlist.
  static const int _recentLimit = 6;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    // On the hardware keyboard rather than on the focus tree: the shortcuts have
    // to work whatever currently holds focus (an alert card, a module's table),
    // and a focus-tree handler only runs when the shell itself happens to own
    // focus. The handler below declines while a text field is focused, so typing
    // is untouched.
    HardwareKeyboard.instance.addHandler(_onKey);
    _restorePrefs();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    windowManager.removeListener(this);
    _rootFocus.dispose();
    super.dispose();
  }

  /// Reads the remembered window-chrome choices. Async and unawaited: the
  /// shell paints expanded and all-groups-open for the frame or two this takes,
  /// which is the same state a first start has.
  ///
  /// The welcome opens only when the store answers: a start with no preference
  /// store (a locked-down profile, a widget test) cannot remember that the
  /// welcome was shown, so it would nag on every start — the shell does not
  /// open it there at all.
  Future<void> _restorePrefs() async {
    try {
      final prefs = await ShellPrefs.load();
      if (!mounted) return;
      setState(() {
        _sidebarCollapsed = prefs.sidebarCollapsed;
        _collapsedGroups = prefs.collapsedGroups;
        _welcomeNeedsLanguage = !prefs.languageChosen;
        _welcomeOpen = !prefs.onboarded || _welcomeNeedsLanguage;
      });
    } catch (_) {
      // No preference store (a locked-down profile, a widget test): expanded and
      // all groups open is exactly what is already painted, so there is nothing
      // to fall back to.
    }
  }

  /// Writes a window-chrome preference, unawaited and never fatal: the sidebar
  /// has already moved on screen, so a failed write costs the choice at the next
  /// start, not the click.
  void _remember(Future<void> write) async {
    try {
      await write;
    } catch (_) {
      // See above.
    }
  }

  @override
  Widget build(BuildContext context) {
    final rtl = ref.watch(rtlProvider);
    ref.listen<int>(welcomeReplayProvider, (prev, next) {
      if (prev != null && next != prev && mounted) {
        setState(() {
          _welcomeNeedsLanguage = false;
          _welcomeOpen = true;
        });
      }
    });
    ref.listen(updateWatcherProvider, (prev, offer) {
      if (offer == null || !mounted) return;
      final arabic = rtl;
      final notes = offer.notes(arabic);
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(ctx.tr('update.available')
              .replaceAll('{version}', offer.latest)),
          content: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ctx.tr('update.prompt')),
            const SizedBox(height: 8),
            Text(ctx.tr('update.current')
                .replaceAll('{version}', offer.current)),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(ctx.tr('update.whatsNew')),
              const SizedBox(height: 4),
              Text(notes),
            ],
          ]),
          actions: [
            TextButton(
              onPressed: () {
                ref.read(updateWatcherProvider.notifier).later();
                Navigator.of(ctx).pop();
              },
              child: Text(ctx.tr('update.later')),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.of(ctx).pop();
                await ref.read(updateWatcherProvider.notifier).installNow();
              },
              child: Text(ctx.tr('update.installNow')),
            ),
          ],
        ),
      );
    });
    // `rtlProvider` follows the language, so watching it is also what rebuilds
    // the chrome when the operator switches language.
    final loc = GoRouterState.of(context).uri.path;
    // Recorded here rather than from a router listener: every location the
    // router lands on passes through build, including the ones a module
    // navigates to on its own. History is never rendered, and `record` ignores
    // a location it already points at, so a back/forward step - which moves the
    // cursor before navigating - is not stored a second time.
    _history.record(loc);
    // Below [AppBreak.compact] the window has no room for labels, so the
    // sidebar is the icon rail whatever the preference says.
    final compact = MediaQuery.sizeOf(context).width < AppBreak.compact;
    final collapsed = compact || _sidebarCollapsed;

    return Directionality(
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      child: Focus(
        focusNode: _rootFocus,
        autofocus: true,
        child: Scaffold(
          body: Stack(
            children: <Widget>[
              Positioned.fill(child: _chrome(context, loc, collapsed, compact)),
              // The notification centre (the session log), opened by the
              // header bell. Same overlay shape as the palette: a Stack child,
              // so closing it never moves the router.
              if (_panelOpen)
                Positioned.fill(
                  child: NotificationPanel(onClose: _closeNotifications),
                ),
              if (_paletteOpen)
                Positioned.fill(
                  child: CommandPalette(
                    entries: _paletteEntries(context),
                    recentIds: _recent,
                    onRun: _runEntry,
                    onClose: _closePalette,
                  ),
                ),
              // The first-run welcome is the topmost overlay: nothing else can
              // be open on the start it appears on, and every exit marks it
              // shown.
              if (_welcomeOpen)
                Positioned.fill(
                  child: WelcomeFlow(
                    onClose: _closeWelcome,
                    onNavigate: _go,
                    onHighlight: (route) {
                      if (mounted && _tourHighlight != route) {
                        setState(() => _tourHighlight = route);
                      }
                    },
                    needsLanguageChoice: _welcomeNeedsLanguage,
                    onLanguageChosen: () {
                      _welcomeNeedsLanguage = false;
                      _remember(ShellPrefs.saveLanguageChosen());
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chrome(BuildContext context, String loc, bool collapsed, bool compact) {
    return Container(
      color: AppColors.background,
      child: Column(
        children: <Widget>[
          _titleBar(context),
          Expanded(
            child: Row(
              children: <Widget>[
                Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    AppSidebar(
                      activeRoute: loc,
                      collapsed: collapsed,
                      collapsedGroups: _collapsedGroups,
                      onNavigate: _go,
                      onToggleGroup: _toggleGroup,
                      highlightedRoute: _tourHighlight,
                    ),
                    if (!compact)
                      PositionedDirectional(
                        end: -14,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: _SidebarEdgeTab(
                            collapsed: collapsed,
                            onTap: _toggleSidebar,
                          ),
                        ),
                      ),
                  ],
                ),
                // No rule between the rail and the page: the rail is
                // [AppColors.surface] on a [AppColors.background] page, and the
                // two grounds already say where one stops. A full-strength
                // `border` line here reads as a bright seam down the window, which
                // is what dark mode stopped doing to card edges for the same
                // reason.
                Expanded(child: widget.child),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The title bar: window controls and the brand, then the header controls.
  ///
  /// The whole bar drags the window except where a control sits on it, which is
  /// why the drag is a gesture on the bar rather than a hit-test on a background.
  Widget _titleBar(BuildContext context) {
    return GestureDetector(
      onPanStart: (_) => windowManager.startDragging(),
      onDoubleTap: _toggleMaximize,
      child: Container(
        height: _titleBarHeight,
        color: AppColors.surface,
        // Insets sized for the window's 28 px corner radius: nothing in the
        // bar — dots, logo, header icons — sits inside the corner arc.
        padding: const EdgeInsetsDirectional.only(
          start: AppSpace.xxl,
          end: AppSpace.xl,
        ),
        // Mirrored by direction: brand at the reading start, window
        // controls at the reading end — right in English, left in
        // Arabic, with the header icons beside them.
        child: Row(
          children: <Widget>[
            _BrandMark(),
            SizedBox(width: AppSpace.md),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppText.label('MICS', color: AppColors.textStrong),
                AppText.micro(context.tr('app.tagline'),
                    color: AppColors.muted),
              ],
            ),
            const Spacer(),
            ShellHeaderControls(
              onOpenPalette: _openPalette,
              onOpenNotifications: _openNotifications,
            ),
            const SizedBox(width: 8),
            // Green square: maximize / restore.
            _TrafficLight(
                color: _dotMaximize,
                glyph: _WindowGlyph.maximize,
                onTap: _toggleMaximize),
            const SizedBox(width: 2),
            // Yellow minus: minimize to the taskbar.
            _TrafficLight(
                color: _dotMinimize,
                glyph: _WindowGlyph.minus,
                onTap: () => windowManager.minimize()),
            const SizedBox(width: 2),
            // Red X outermost: rightmost in English, leftmost in Arabic.
            _TrafficLight(color: _dotClose, glyph: _WindowGlyph.close, onTap: () => windowManager.close()),
          ],
        ),
      ),
    );
  }

  // ---------------- keyboard ----------------

  /// Whether the focused widget is a text field.
  ///
  /// A field owns every key it can use: `Ctrl+K` inside the canary-path field
  /// must insert nothing and open nothing, and `?` must be typeable. The check
  /// walks up from the primary focus because `EditableText` puts the field's
  /// node on a `Focus` it builds itself, not on the widget the caller holds.
  bool get _typing {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null || !context.mounted) return false;
    return context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// The shell's key handler, registered on [HardwareKeyboard].
  ///
  /// Returns false for everything it does not act on, so an event it declines
  /// still reaches the widget that wanted it.
  bool _onKey(KeyEvent event) {
    // Repeats are not accepted: holding `Ctrl+B` should not flicker the sidebar.
    if (event is! KeyDownEvent) return false;
    if (_typing) return false;
    final hit = resolveShortcut(event);
    if (hit == null) return false;
    _runShortcut(hit);
    return true;
  }

  void _runShortcut(ShortcutHit hit) {
    if (hit.id == 'module') {
      final destinations = navDestinations;
      final index = hit.moduleIndex;
      if (index == null || index < 0 || index >= destinations.length) return;
      _go(destinations[index].route);
      return;
    }
    final action = <String, VoidCallback>{
      'palette': _openPalette,
      'sidebar': _toggleSidebar,
      'settings': () => _go('/settings'),
      'back': _goBack,
      'forward': _goForward,
      'help': () => showShortcutHelp(context),
      'closeOverlay': _closeOverlays,
    }[hit.id];
    action?.call();
  }

  // ---------------- navigation ----------------

  void _go(String route) => context.go(route);

  /// Steps back through [NavHistory] when this session has been anywhere else.
  void _goBack() {
    final target = _history.back();
    if (target != null) _go(target);
  }

  /// Steps forward again after a back step, until the newest location.
  void _goForward() {
    final target = _history.forward();
    if (target != null) _go(target);
  }

  // ---------------- overlays ----------------

  void _openPalette() {
    if (_paletteOpen) {
      // Re-focus rather than toggle: `Ctrl+K` is documented as "open", and
      // `Esc` is the documented way out.
      _rootFocus.requestFocus();
      return;
    }
    setState(() => _paletteOpen = true);
  }

  void _closePalette() {
    if (!_paletteOpen) return;
    setState(() => _paletteOpen = false);
    // The palette's own node is going away, so focus has to come back here or
    // the next `Ctrl+K` would reach nothing.
    _rootFocus.requestFocus();
  }

  /// Closes whatever overlay is open. Bound to `Esc`, and a no-op when nothing
  /// is open - the shell's overlays never consume the key of another screen's.
  void _closeOverlays() {
    if (_paletteOpen) _closePalette();
    if (_panelOpen) _closeNotifications();
    if (_welcomeOpen) _closeWelcome();
  }

  void _runEntry(PaletteEntry entry) {
    setState(() {
      _paletteOpen = false;
      _recent.remove(entry.id);
      _recent.insert(0, entry.id);
      if (_recent.length > _recentLimit) _recent.removeLast();
    });
    _rootFocus.requestFocus();
    entry.onRun();
  }

  /// The header bell opens the notification centre — the session log, beside
  /// the corner cards, not instead of them.
  ///
  /// Opening is also the read: the badge counts arrivals since the panel was
  /// last opened, so opening it resets the count. The panel itself closes on
  /// Escape or a click on its scrim; the bell does not need a second job.
  void _openNotifications() {
    if (_panelOpen) return;
    setState(() => _panelOpen = true);
    ref.read(notificationCentreProvider.notifier).markOpened();
  }

  void _closeNotifications() {
    if (!_panelOpen) return;
    setState(() => _panelOpen = false);
    // The panel's own focus node is going away, so focus has to come back
    // here — the same hand-back the palette does.
    _rootFocus.requestFocus();
  }

  /// Every exit from the welcome — the last step, the skip button, Escape, the
  /// scrim — ends here, so it is the one place that marks it shown. The write
  /// is best-effort like the other shell preferences: a failed write costs the
  /// welcome at the next start, not the click.
  void _closeWelcome() {
    if (!_welcomeOpen) return;
    setState(() {
      _welcomeOpen = false;
      _tourHighlight = null;
    });
    _rootFocus.requestFocus();
    _remember(ShellPrefs.saveOnboarded());
  }

  // ---------------- sidebar state ----------------

  void _toggleSidebar() {
    setState(() => _sidebarCollapsed = !_sidebarCollapsed);
    _remember(ShellPrefs.saveSidebarCollapsed(_sidebarCollapsed));
  }

  void _toggleGroup(String id) {
    setState(() {
      if (!_collapsedGroups.remove(id)) _collapsedGroups.add(id);
    });
    _remember(ShellPrefs.saveCollapsedGroups(_collapsedGroups));
  }

  Future<void> _toggleMaximize() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  // ---------------- palette ----------------

  /// Everything the palette offers: the modules, then the chrome actions.
  ///
  /// Entries take their label from the same key the sidebar uses, so a module
  /// cannot be called one thing in the sidebar and another in the palette.
  List<PaletteEntry> _paletteEntries(BuildContext context) {
    return <PaletteEntry>[
      for (final destination in navDestinations)
        PaletteEntry(
          id: 'go:${destination.route}',
          groupKey: 'shell.palette.group.pages',
          labelKey: destination.labelKey,
          english: _english(destination.labelKey),
          route: destination.route,
          icon: destination.icon,
          onRun: () => _go(destination.route),
        ),
      PaletteEntry(
        id: 'action:sidebar',
        groupKey: 'shell.palette.group.actions',
        labelKey: 'shell.action.sidebar',
        english: _english('shell.action.sidebar'),
        icon: FluentIcons.split_vertical_24_regular,
        onRun: _toggleSidebar,
      ),
      PaletteEntry(
        id: 'action:settings',
        groupKey: 'shell.palette.group.actions',
        labelKey: 'nav.settings',
        english: _english('nav.settings'),
        route: '/settings',
        icon: FluentIcons.settings_24_regular,
        onRun: () => _go('/settings'),
      ),
      PaletteEntry(
        id: 'action:shortcuts',
        groupKey: 'shell.palette.group.actions',
        labelKey: 'shell.action.shortcuts',
        english: _english('shell.action.shortcuts'),
        icon: FluentIcons.keyboard_24_regular,
        onRun: () => showShortcutHelp(context),
      ),
    ];
  }

  /// The English label for [key], so a search finds `settings` on the Arabic
  /// pack too. Null when the key has no English string (then only the localized
  /// label is matched).
  String? _english(String key) {
    final tables = ref.read(i18nProvider).value;
    if (tables == null) return null;
    final value = lookup(tables, AppLang.en, key);
    return value == key ? null : value;
  }
}

/// The title bar's height. Window chrome, not a spacing step. 60 keeps the
/// 38 px brand tile and the 40 px header buttons clear of the window's 28 px
/// corner arc at both ends.
const double _titleBarHeight = 60;

// The three window-control dots are macOS window chrome, not product colour:
// they are deliberately outside [AppColors], which is the palette a screen may
// draw with. Nothing else in the shell should reach for these.
const Color _dotClose = Color(0xFFFF5F57);
const Color _dotMinimize = Color(0xFFFEBC2E);
const Color _dotMaximize = Color(0xFF28C840);

// ---------------- window controls ----------------

/// Option 2 window controls: rounded coloured boxes — red, yellow,
/// green — each carrying a crisp dark-purple Windows symbol (X, minus,
/// maximize square) drawn as exact strokes, centred, at rest and on
/// hover. Actions: red close, yellow minimize to taskbar, green
/// maximize/restore.
enum _WindowGlyph { close, minus, maximize }

class _TrafficLight extends StatefulWidget {
  const _TrafficLight(
      {required this.color, required this.glyph, required this.onTap});
  final Color color;
  final _WindowGlyph glyph;
  final VoidCallback onTap;

  @override
  State<_TrafficLight> createState() => _TrafficLightState();
}

class _TrafficLightState extends State<_TrafficLight> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        // Window-chrome exception to the button standard: a 12 px
        // rounded box centred in an 18 px hit area.
        child: Container(
          width: 18,
          height: 18,
          alignment: Alignment.center,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(3.5),
              color: _hover
                  ? widget.color
                  : widget.color.withValues(alpha: 0.88),
            ),
            child: CustomPaint(
              size: const Size(12, 12),
              painter: _WindowGlyphPainter(widget.glyph),
            ),
          ),
        ),
      ),
    );
  }
}

/// The three symbols as centred 1.1 px strokes on the 12 px box — the
/// Windows caption geometry (5 px glyph), not a font icon scaled down.
class _WindowGlyphPainter extends CustomPainter {
  const _WindowGlyphPainter(this.glyph);
  final _WindowGlyph glyph;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF2A1038)
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.square
      ..style = PaintingStyle.stroke;
    final c = Offset(size.width / 2, size.height / 2);
    const half = 2.5;
    switch (glyph) {
      case _WindowGlyph.close:
        canvas.drawLine(
            c + const Offset(-half, -half), c + const Offset(half, half), paint);
        canvas.drawLine(
            c + const Offset(half, -half), c + const Offset(-half, half), paint);
        break;
      case _WindowGlyph.minus:
        canvas.drawLine(
            c + const Offset(-half, 0), c + const Offset(half, 0), paint);
        break;
      case _WindowGlyph.maximize:
        canvas.drawRect(
          Rect.fromCenter(center: c, width: half * 2, height: half * 2),
          paint,
        );
        break;
    }
  }

  @override
  bool shouldRepaint(_WindowGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph;
}

class _BrandMark extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // The real logo at its original aspect (the shield art is taller
    // than wide, ~0.79) inside its white rounded-square tile, as
    // before: the tile never crops or squashes it.
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
      ),
      child: const BrandLogo(size: Size(22, 28)),
    );
  }
}

/// The arrow tab on the sidebar's edge: pointing at the edge it collapses
/// the rail, pointing back into the page it expands it again. Direction
/// follows the reading direction, so RTL and LTR both point the way the
/// sidebar will move.
class _SidebarEdgeTab extends StatelessWidget {
  const _SidebarEdgeTab({required this.collapsed, required this.onTap});

  final bool collapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final icon = collapsed
        ? (rtl ? FluentIcons.chevron_left_24_regular : FluentIcons.chevron_right_24_regular)
        : (rtl ? FluentIcons.chevron_right_24_regular : FluentIcons.chevron_left_24_regular);
    return Material(
      color: AppColors.surfaceRaised,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderPill,
      ),
      child: InkWell(
        onTap: onTap,
        mouseCursor: SystemMouseCursors.click,
        child: Tooltip(
          message: context.tr('shell.sidebar.toggle'),
          child: SizedBox(
            width: 28,
            height: 56,
            child: Icon(icon, size: AppIconSize.md, color: AppColors.muted),
          ),
        ),
      ),
    );
  }
}
