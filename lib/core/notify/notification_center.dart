// The notification centre's session log: what the header bell opens.
//
// The corner cards (`alert_cards.dart`) are a nudge — three at most, gone when
// closed. This is the record *of the session*: every card the engine pushed
// stays here until the user clears it, along with the UI-side notices the
// screens raise after a reversible action, each carrying the call that undoes
// it. Nothing here touches disk — the session ends, the log ends with it.
//
// The engine's own JSON is untouched: cards arrive on `alertStream` exactly as
// before, and this file only wraps them with a UI-side arrival time. Two
// notifiers listen to the same broadcast stream (the corner and this log), so
// dismissing a corner card never removes the entry from the log.

import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart' show IconData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/models/alert_card.dart';

/// How many entries the log keeps. Session-scoped, so the cap only bounds a
/// very chatty hour; the newest entries win.
const notificationHistoryLimit = 50;

/// The inverse of a reversible action, carried by the notice that offers it.
///
/// [run] sends the inverse call to the engine and answers null when it
/// happened, or the engine's own sentence when it refused — the same contract
/// the screens' own apply/block methods keep.
class UndoAction {
  const UndoAction({required this.run});

  final Future<String?> Function() run;
}

/// One row in the notification centre.
///
/// A [DateTime] taken when the UI received the thing — not an engine field:
/// the cards' JSON carries no clock, and the log orders by arrival.
sealed class CentreEntry {
  const CentreEntry({required this.at});

  final DateTime at;
}

/// An engine alert card as the log records it. Every card received this
/// session lands here, including one the corner dropped for being a repeat:
/// the corner de-duplicates what it shows, the log keeps what happened.
class CardEntry extends CentreEntry {
  const CardEntry({required this.card, required super.at});

  final AlertCard card;
}

/// A UI-side notice a screen raises when a reversible action completed,
/// optionally offering the inverse call.
class NoticeEntry extends CentreEntry {
  const NoticeEntry({
    required this.title,
    required this.body,
    required super.at,
    this.detail,
    this.icon = FluentIcons.arrow_undo_24_regular,
    this.undo,
  });

  final String title;
  final String body;

  /// The technical line under the plain title (a setting or program
  /// name), rendered left-to-right on its own.
  final String? detail;
  final IconData icon;
  final UndoAction? undo;
}

class CentreState {
  const CentreState({this.entries = const [], this.unread = 0});

  /// Newest first.
  final List<CentreEntry> entries;

  /// Arrivals since the panel was last opened — the number on the bell's
  /// badge. It is a count of arrivals, not of entries: dismissing one entry
  /// does not lower it, and opening the panel resets it.
  final int unread;
}

final notificationCentreProvider =
    NotifierProvider<NotificationCentre, CentreState>(NotificationCentre.new);

class NotificationCentre extends Notifier<CentreState> {
  StreamSubscription<Map<String, dynamic>>? _sub;

  @override
  CentreState build() {
    _sub = ref.watch(engineIpcProvider).alertStream.listen((params) {
      final card = AlertCard.fromJson(params);
      // Same rule the corner keeps: a card with nothing to say is a producer
      // bug, not something to file.
      if (card.title.isEmpty && card.body.isEmpty) return;
      recordCard(card);
    });
    ref.onDispose(() => _sub?.cancel());
    return const CentreState();
  }

  /// Files an engine card into the log.
  void recordCard(AlertCard card) =>
      _add(CardEntry(card: card, at: DateTime.now()));

  /// Files a UI-side notice (an undo offer) into the log.
  void recordNotice(NoticeEntry notice) => _add(notice);

  void _add(CentreEntry entry) {
    state = CentreState(
      entries: [entry, ...state.entries].take(notificationHistoryLimit).toList(),
      unread: state.unread + 1,
    );
  }

  /// The panel opened: everything so far has been seen.
  void markOpened() {
    state = CentreState(entries: state.entries);
  }

  /// Removes one entry, by identity: two identical notices are two rows, and
  /// dismissing one must not dismiss the other.
  void dismiss(CentreEntry entry) {
    state = CentreState(
      entries: [
        for (final held in state.entries)
          if (!identical(held, entry)) held,
      ],
      unread: state.unread,
    );
  }

  /// Clears the whole log, and with it the unread count — there is nothing
  /// left unread. The corner's cards are a different provider and stay.
  void clearAll() {
    state = const CentreState();
  }
}
