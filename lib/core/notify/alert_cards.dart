// Alert cards shown ONLY on the desktop surface outside the app window
// (D-024, D-073). The shell never paints them.
//
// The engine's gate decides whether there is a card and writes its copy; this
// holds the queue behind the corner and lets the user close cards. It stays
// short on purpose: a card is a nudge, not a record — the Guard screen, the
// incident list and the crash reports on disk are the record.
//
// Exactly ONE card is visible at a time. A stack of three tall cards made
// the desktop window taller than the work area on scaled displays, so the
// window was capped, resized under its own entrance animation, and cards
// painted over each other (2026-12-19: a scan summary, a guard card and a
// threat card overlapping in the corner). The rest wait in the queue and
// the next one appears when the visible card is dismissed or opened.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/models/alert_card.dart';

/// How many cards are on screen at once: one. See the file header.
const alertCardLimit = 1;

/// How many cards may wait behind the visible one. A flood keeps the
/// newest of each kind (see [AlertCardQueue.add]), so this only bounds
/// how many *different* kinds can pile up while nobody is looking.
const alertQueueLimit = 5;

final alertCardsProvider =
    NotifierProvider<AlertCardsNotifier, List<AlertCard>>(
        AlertCardsNotifier.new);

/// The queue behind the corner, as a pure value so the grouping and
/// promotion rules hold up in a test without a provider or an engine.
///
/// Grouping: one slot per kind. A scan that alerts per file and then
/// summarises ("found a harmful file" … "found 447 harmful files") is
/// one piece of news, so the summary replaces the single-file card in
/// its slot instead of stacking beside it; identical repeats collapse
/// into the newest and raise its [AlertCard.repeatCount]. Crash cards
/// are the exception: each bug id is its own report, so they group by
/// bug id, and a repeat of the same report is dropped outright.
class AlertCardQueue {
  final List<AlertCard> _cards = <AlertCard>[];

  /// The one card on screen, or empty. This is what the desktop window
  /// and the fallback overlay paint — never more than [alertCardLimit].
  List<AlertCard> get visible => _cards.take(alertCardLimit).toList();

  /// Cards waiting behind the visible one.
  int get waiting => _cards.length - visible.length;

  static String _groupOf(AlertCard card) =>
      card.bugId != null ? 'bug:${card.bugId}' : 'kind:${card.kind}';

  static int _rank(String severity) => switch (severity) {
        'critical' => 0,
        'high' => 1,
        'medium' => 2,
        _ => 3,
      };

  /// Adds [card], collapsing it into its group's slot when one exists.
  /// Returns false when the card was a repeat that changed nothing.
  bool add(AlertCard card) {
    if (card.title.isEmpty && card.body.isEmpty) return false;
    final group = _groupOf(card);
    final at = _cards.indexWhere((open) => _groupOf(open) == group);
    if (at >= 0) {
      final open = _cards[at];
      // The engine files one report per distinct failure, so a failure
      // that happens again raises the same bug id. It is already
      // queued: a second identical card would only push others out.
      if (card.bugId != null) return false;
      // Identical repeat: count it. A different title in the same kind
      // (the summary superseding the single file) is newer news, not a
      // repeat, so the count starts over with it.
      _cards[at] = card.title == open.title
          ? card.copyWith(repeatCount: open.repeatCount + 1)
          : card;
      return true;
    }
    // New kind: queue by severity behind the visible card. The visible
    // card is never preempted — swapping the card under the user's eye
    // (and resizing the window mid-read) is the bug this queue exists
    // to prevent; a critical card is simply next.
    var insertAt = _cards.length;
    for (var i = alertCardLimit; i < _cards.length; i++) {
      if (_rank(card.severity) < _rank(_cards[i].severity)) {
        insertAt = i;
        break;
      }
    }
    _cards.insert(insertAt, card);
    if (_cards.length > alertCardLimit + alertQueueLimit) {
      _cards.removeLast();
    }
    return true;
  }

  /// Removes [card] by identity — two identical alerts are two cards,
  /// and closing one must not close the other — promoting the next
  /// queued card into the corner. Returns whether anything changed.
  bool dismiss(AlertCard card) {
    final before = _cards.length;
    _cards.removeWhere((open) => identical(open, card));
    return _cards.length != before;
  }
}

class AlertCardsNotifier extends Notifier<List<AlertCard>> {
  final AlertCardQueue _queue = AlertCardQueue();
  StreamSubscription<Map<String, dynamic>>? _sub;

  @override
  List<AlertCard> build() {
    _sub = ref.watch(engineIpcProvider).alertStream.listen((params) {
      if (_queue.add(AlertCard.fromJson(params))) {
        state = _queue.visible;
      }
    });
    ref.onDispose(() => _sub?.cancel());
    return const [];
  }

  /// A card raised locally (the update watcher), through the same queue
  /// and grouping as an engine card.
  void addLocal(AlertCard card) {
    if (_queue.add(card)) state = _queue.visible;
  }

  /// The card the user closed or opened; the next queued card, if any,
  /// takes its place in the corner.
  void dismiss(AlertCard card) {
    if (_queue.dismiss(card)) state = _queue.visible;
  }
}
