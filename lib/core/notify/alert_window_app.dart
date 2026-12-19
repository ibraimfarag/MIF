// The desktop alert window itself (D-073): this executable started with
// `--alert-window`, showing the stack the main process sends it.
//
// It is a guest surface and holds nothing of its own: no engine
// connection, no settings, no tray icon, no router. The main process
// sends the whole stack as one JSON line whenever it changes — cards,
// language direction, theme, and the buttons' own words already
// resolved — and this window sends back one line per action. When the
// pipe closes the main process is gone, and this window goes with it.
//
// The window is topmost, skips the taskbar, never takes focus when it
// appears (`show(inactive: true)`), and sits in the screen corner the
// cards have always used — the end side, right in LTR and left in RTL —
// so a threat notice is seen with the app minimized or in the tray,
// which is the whole point of painting it outside the app window.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mics_app/core/notify/alert_card_tile.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/core/window/app_identity.dart';
import 'package:mics_app/models/alert_card.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

/// The window's width: the card's 340, its panel padding, and air for
/// the panel's own edge.
const double alertWindowWidth = 372;

/// Air between the window and the work area's corner.
const double alertWindowMargin = 18;

/// Where the alert window sits: against the work area's bottom corner,
/// on the end side for the writing direction. Pure, with the platform's
/// answers handed over, so the placement holds up in a test.
Offset alertWindowOffset({
  required Size size,
  required Rect workArea,
  required bool rtl,
}) {
  final x = rtl
      ? workArea.left + alertWindowMargin
      : workArea.right - size.width - alertWindowMargin;
  final y = workArea.bottom - size.height - alertWindowMargin;
  return Offset(x, y);
}

/// One card as the guest holds it: the card, and the id the main
/// process knows it by.
class _GuestCard {
  const _GuestCard(this.id, this.card);

  final int id;
  final AlertCard card;
}

class AlertWindowApp extends StatefulWidget {
  const AlertWindowApp({super.key});

  @override
  State<AlertWindowApp> createState() => _AlertWindowAppState();
}

class _AlertWindowAppState extends State<AlertWindowApp> with WindowListener {
  List<_GuestCard> _cards = const <_GuestCard>[];
  bool _dark = true;
  bool _rtl = true;
  AlertCardLabels _labels = const AlertCardLabels(
    open: 'Open app',
    dismiss: 'Dismiss',
    dismissTooltip: 'Dismiss notification',
    crashNotSent: '',
  );

  final GlobalKey _stackKey = GlobalKey();
  Rect? _workArea;
  Size? _placedSize;
  bool _shown = false;
  Timer? _entrance;

  /// Placement is coalesced: a state line arriving mid-placement marks
  /// the window dirty instead of starting a second placement, so two
  /// placements can never resize/move the window against each other
  /// and paint one stack over another.
  bool _placing = false;
  bool _placeAgain = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _listen();
    unawaited(_setupWindow());
  }

  @override
  void dispose() {
    _entrance?.cancel();
    windowManager.removeListener(this);
    super.dispose();
  }

  /// Alt+F4 on the guest is the guest leaving, not the app quitting:
  /// the main process sees the pipe close and the overlay takes over.
  @override
  void onWindowClose() => exit(0);

  Future<void> _setupWindow() async {
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        // Distinct from the app's title on purpose: the corner rounding
        // finds the main window by its exact title, and this window is
        // not it.
        title: '$appDisplayName alerts',
        size: Size(alertWindowWidth, 220),
        minimumSize: Size(alertWindowWidth, 80),
        skipTaskbar: true,
        alwaysOnTop: true,
        titleBarStyle: TitleBarStyle.hidden,
      ),
      () async {
        await windowManager.setResizable(false);
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setSkipTaskbar(true);
        await windowManager.setBackgroundColor(Colors.transparent);
        await windowManager.setAsFrameless();
        // Deliberately no show(): the window appears when the first
        // stack arrives, already sized and placed, never as an empty
        // panel looking for something to say.
      },
    );
  }

  void _listen() {
    stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onState, onDone: () => exit(0), onError: (_) => exit(0));
  }

  void _onState(String line) {
    final Map<String, dynamic> state;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic> || decoded['type'] != 'state') {
        return;
      }
      state = decoded;
    } catch (_) {
      return;
    }
    final labels = state['labels'];
    final cards = state['cards'];
    if (!mounted) return;
    setState(() {
      _dark = state['dark'] as bool? ?? true;
      _rtl = state['rtl'] as bool? ?? true;
      if (labels is Map<String, dynamic>) {
        _labels = AlertCardLabels(
          open: labels['open'] as String? ?? _labels.open,
          dismiss: labels['dismiss'] as String? ?? _labels.dismiss,
          dismissTooltip:
              labels['dismissTooltip'] as String? ?? _labels.dismissTooltip,
          crashNotSent:
              labels['crashNotSent'] as String? ?? _labels.crashNotSent,
        );
      }
      _cards = <_GuestCard>[
        if (cards is List)
          for (final entry in cards)
            if (entry is Map<String, dynamic> && entry['id'] is int)
              _GuestCard(entry['id'] as int, AlertCard.fromJson(entry)),
      ];
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _place());
  }

  void _act(String type, int id) {
    stdout.writeln(jsonEncode(<String, dynamic>{'type': type, 'id': id}));
    unawaited(stdout.flush().catchError((_) {}));
  }

  /// Sizes the window to the stack it is showing and puts it in the
  /// corner, showing it without focus when a card arrives and hiding it
  /// when the last one leaves.
  Future<void> _place() async {
    if (_placing) {
      _placeAgain = true;
      return;
    }
    _placing = true;
    try {
      await _placeNow();
    } finally {
      _placing = false;
      if (_placeAgain && mounted) {
        _placeAgain = false;
        await _place();
      }
    }
  }

  Future<void> _placeNow() async {
    if (!mounted) return;
    if (_cards.isEmpty) {
      _entrance?.cancel();
      if (_shown) {
        for (var step = 1; step <= 8; step++) {
          await _safe(() => windowManager.setOpacity(1 - step / 8));
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
      }
      _shown = false;
      _placedSize = null;
      await _safe(windowManager.hide);
      await _safe(() => windowManager.setOpacity(1));
      return;
    }
    final box = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    // Safety air: fonts/DPI can grow the card a line after measuring;
    // without it the title was clipped at the window's top edge.
    final size = Size(alertWindowWidth, box.size.height + 28);
    final workArea = await _readWorkArea();
    if (!mounted || _cards.isEmpty) return;
    final capped = Size(
      size.width,
      size.height.clamp(80, workArea.height - alertWindowMargin * 2),
    );
    final target =
        alertWindowOffset(size: capped, workArea: workArea, rtl: _rtl);
    final appearing = !_shown;
    if (_placedSize != capped) {
      _placedSize = capped;
      await _safe(() => windowManager.setSize(capped));
    }
    if (appearing) {
      _shown = true;
      // Slide in from the corner, fading as it comes: the window starts
      // a card's breath outside its place and settles into it. Focus is
      // never taken — a threat notice interrupts the eye, not the
      // keyboard.
      final from = target + Offset(_rtl ? -56 : 56, 0);
      await _safe(() => windowManager.setPosition(from));
      await _safe(() => windowManager.setOpacity(0));
      await _safe(() => windowManager.show(inactive: true));
      _entrance?.cancel();
      var step = 0;
      const steps = 16;
      _entrance = Timer.periodic(const Duration(milliseconds: 16), (timer) {
        step++;
        final t = Curves.easeOutCubic.transform(step / steps);
        unawaited(_safe(() => windowManager.setOpacity(t)));
        unawaited(_safe(
            () => windowManager.setPosition(Offset.lerp(from, target, t)!)));
        if (step >= steps) timer.cancel();
      });
    } else {
      await _safe(() => windowManager.setPosition(target));
    }
  }

  Future<Rect> _readWorkArea() async {
    final cached = _workArea;
    if (cached != null) return cached;
    try {
      final display = await screenRetriever
          .getPrimaryDisplay()
          .timeout(const Duration(milliseconds: 150));
      final origin = display.visiblePosition ?? Offset.zero;
      final area = display.visibleSize ?? display.size;
      return _workArea =
          Rect.fromLTWH(origin.dx, origin.dy, area.width, area.height);
    } catch (_) {
      // No display metrics: the common desktop is the fallback, and the
      // corner is still the corner.
      return _workArea = const Rect.fromLTWH(0, 0, 1920, 1080);
    }
  }

  Future<void> _safe(Future<void> Function() call) async {
    try {
      await call();
    } catch (_) {
      // A window call that fails leaves the card where it is; the next
      // state line places it again.
    }
  }

  @override
  Widget build(BuildContext context) {
    // The window fits the stack, and the stack's height is only known
    // once it has painted — fonts included — so every frame re-places.
    // A size that already matches costs one position call and stops.
    if (_cards.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _place());
    }
    // The palette is applied before the theme is read, exactly as the
    // app does it: the statics are the mode.
    if (_dark) {
      AppColors.applyDark();
    } else {
      AppColors.applyLight();
    }
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: _dark ? AppTheme.darkTheme : AppTheme.lightTheme,
      home: Directionality(
        textDirection: _rtl ? TextDirection.rtl : TextDirection.ltr,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.escape &&
                  _cards.isNotEmpty) {
                _act('dismiss', _cards.first.id);
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Align(
              alignment: Alignment.topCenter,
              child: OverflowBox(
                maxHeight: double.infinity,
                alignment: Alignment.topCenter,
                child: Container(
                key: _stackKey,
                width: alertWindowWidth,
                color: Colors.transparent,
                padding: const EdgeInsets.all(AppSpace.md),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // One card, whatever the main process sent: the
                    // queue there already holds the rest back, and
                    // painting a stack here is what overlapped.
                    for (final guest in _cards.take(1))
                      AlertCardTile(
                        key: ObjectKey(guest.card),
                        card: guest.card,
                        labels: _labels,
                        animateEntrance: false,
                        onOpen: () => _act('open', guest.id),
                        onDismiss: () => _act('dismiss', guest.id),
                      ),
                  ],
                ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

