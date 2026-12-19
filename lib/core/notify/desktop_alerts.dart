// The desktop alert surface (D-073): the cards the engine's gate raised,
// shown in their own topmost window at the screen corner instead of
// stacked inside the app window.
//
// The window is a second process of this same executable
// (`--alert-window`, `alert_window_app.dart`), not a second Flutter
// engine in this process and not a new dependency: one process, one
// window is still the rule for the app itself (D-040), and the alert
// surface is a guest that holds no engine connection, no settings and
// no tray icon. This process stays the only place that knows anything:
// it sends the whole stack as one JSON line whenever it changes, and
// the guest sends back one line per action. When this process ends the
// pipe closes and the guest ends with it, so an alert window can never
// outlive the app that raised it.
//
// Policy is untouched: the gate in `notify/alert.rs` still decides
// whether a card exists (D-013/D-024), the Windows toast still belongs
// to the engine, and a card still never auto-hides. What changed is
// only where the in-app destination is painted — outside the window,
// where a threat notice belongs, so it is seen with the app minimized
// or parked in the tray. If the guest cannot start, the corner overlay
// in the shell paints the same cards instead: a failed spawn must not
// become a swallowed alert.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/notify/alert_card_tile.dart';
import 'package:mics_app/models/alert_card.dart';

/// The argument that turns this executable into the alert window.
const String alertWindowArg = '--alert-window';

/// Whether the desktop alert window is up and answering. The shell's
/// corner overlay paints only while this is false.
class DesktopAlertsLive extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool live) => state = live;
}

final desktopAlertsLiveProvider =
    NotifierProvider<DesktopAlertsLive, bool>(DesktopAlertsLive.new);

/// One state line, as the guest reads it. Pure, so the wire shape is
/// testable without a second process.
Map<String, dynamic> encodeAlertState({
  required List<AlertCard> cards,
  required int Function(AlertCard card) idFor,
  required bool dark,
  required bool rtl,
  required AlertCardLabels labels,
}) =>
    <String, dynamic>{
      'type': 'state',
      'dark': dark,
      'rtl': rtl,
      'labels': <String, dynamic>{
        'open': labels.open,
        'dismiss': labels.dismiss,
        'dismissTooltip': labels.dismissTooltip,
        'crashNotSent': labels.crashNotSent,
      },
      'cards': <Map<String, dynamic>>[
        for (final card in cards)
          <String, dynamic>{
            'id': idFor(card),
            'kind': card.kind,
            'severity': card.severity,
            'title': card.title,
            'body': card.body,
            if (card.detail != null) 'detail': card.detail,
            if (card.bugId != null) 'bug_id': card.bugId,
            if (card.reportKind != null) 'report_kind': card.reportKind,
            if (card.repeatCount > 1) 'repeat_count': card.repeatCount,
          },
      ],
    };

/// One action line from the guest: `open` or `dismiss`, and which card.
/// Null for anything that is not an action — a guest that says something
/// unrecognised is ignored, never obeyed.
({String type, int id})? decodeAlertAction(String line) {
  try {
    final decoded = jsonDecode(line);
    if (decoded is! Map<String, dynamic>) return null;
    final type = decoded['type'];
    final id = decoded['id'];
    if ((type == 'open' || type == 'dismiss') && id is int) {
      return (type: type as String, id: id);
    }
  } catch (_) {
    // Not JSON, not an action.
  }
  return null;
}

/// Owns the guest process and the stack it is showing.
class DesktopAlerts {
  DesktopAlerts({
    required this.onOpen,
    required this.onDismiss,
    required this.onLiveChanged,
  });

  /// The card's Open was pressed: bring the app forward on its screen.
  final void Function(AlertCard card) onOpen;

  /// The card's Dismiss was pressed.
  final void Function(AlertCard card) onDismiss;

  /// The guest came up, or went away and the overlay takes over.
  final void Function(bool live) onLiveChanged;

  Process? _process;
  bool _starting = false;

  /// Syncs run one at a time, in call order. Unserialised, two syncs
  /// racing a guest start could write their state lines out of order —
  /// the stale stack landing last and repainting cards already
  /// dismissed — or both find no process and spawn a guest each, two
  /// alert windows painting over each other in the same corner.
  Future<void> _syncChain = Future<void>.value();
  bool _live = false;
  String? _lastSent;

  /// Card identity to the id the guest knows it by. Identity, for the
  /// same reason dismissal is by identity: two identical alerts are two
  /// cards, and closing one must not close the other.
  final Expando<int> _ids = Expando<int>('alertCardId');
  int _nextId = 1;
  final Map<int, AlertCard> _byId = <int, AlertCard>{};

  int _idFor(AlertCard card) => _ids[card] ??= _nextId++;

  /// Sends the stack as it stands now, starting the guest if there is a
  /// card to show and no guest to show it. Called on every change to the
  /// cards, the language or the theme; an unchanged state is not resent.
  Future<void> sync({
    required List<AlertCard> cards,
    required bool dark,
    required bool rtl,
    required AlertCardLabels labels,
  }) {
    final run = _syncChain.then((_) => _syncNow(
          cards: cards,
          dark: dark,
          rtl: rtl,
          labels: labels,
        ));
    // A failed sync must not poison the chain for the next card.
    _syncChain = run.catchError((_) {});
    return run;
  }

  Future<void> _syncNow({
    required List<AlertCard> cards,
    required bool dark,
    required bool rtl,
    required AlertCardLabels labels,
  }) async {
    _byId
      ..clear()
      ..addEntries(cards.map((card) => MapEntry(_idFor(card), card)));
    if (cards.isEmpty && _process == null) return;
    final line = jsonEncode(encodeAlertState(
      cards: cards,
      idFor: _idFor,
      dark: dark,
      rtl: rtl,
      labels: labels,
    ));
    if (line == _lastSent && _process != null) return;
    if (_process == null) {
      if (!await _start()) return;
    }
    try {
      _process!.stdin.writeln(line);
      await _process!.stdin.flush();
      _lastSent = line;
    } catch (_) {
      // The pipe is gone: the guest died between the check and the
      // write. The overlay takes the cards until the next change
      // respawns the guest.
      _gone();
    }
  }

  Future<bool> _start() async {
    if (_starting) return _process != null;
    _starting = true;
    try {
      final process = await Process.start(
        Platform.resolvedExecutable,
        const <String>[alertWindowArg],
      );
      _process = process;
      _lastSent = null;
      process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onAction, onError: (_) {});
      // The guest's stderr is drained, never shown: a full pipe would
      // park it, and its diagnostics are not the user's problem.
      process.stderr.drain<void>().ignore();
      unawaited(process.exitCode.then((_) {
        if (identical(_process, process)) _gone();
      }));
      _setLive(true);
      return true;
    } catch (e) {
      debugPrint('desktop alerts: could not start the alert window: $e');
      _setLive(false);
      return false;
    } finally {
      _starting = false;
    }
  }

  void _onAction(String line) {
    final action = decodeAlertAction(line);
    if (action == null) return;
    final card = _byId[action.id];
    if (card == null) return;
    if (action.type == 'open') {
      onOpen(card);
    } else {
      onDismiss(card);
    }
  }

  void _gone() {
    _process = null;
    _lastSent = null;
    _setLive(false);
  }

  void _setLive(bool live) {
    if (_live == live) return;
    _live = live;
    onLiveChanged(live);
  }

  /// Ends the guest with the app. Closing stdin is the polite half —
  /// the guest exits when the pipe closes — and the kill is for a guest
  /// that did not listen.
  void dispose() {
    final process = _process;
    _process = null;
    if (process == null) return;
    unawaited(process.stdin.close().catchError((_) {}));
    process.kill();
  }
}
