// The alert queue behind the desktop corner: one card visible, the
// rest waiting, repeats aggregated. Regression for 2026-12-19, when a
// scan summary, a guard card and a threat card stacked three tall in
// the corner, the window was capped to the work area, and the cards
// painted over each other.
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/notify/alert_cards.dart';
import 'package:mics_app/models/alert_card.dart';

AlertCard _card(
  String kind,
  String title, {
  String severity = 'high',
  String? bugId,
}) =>
    AlertCard(
      kind: kind,
      severity: severity,
      title: title,
      body: 'body',
      bugId: bugId,
    );

void main() {
  group('AlertCardQueue', () {
    test('only one card is ever visible, however many arrive', () {
      final queue = AlertCardQueue();
      queue.add(_card('scan', 'Alert: MICS found a harmful file'));
      queue.add(_card('guard', 'Alert: Suspicious activity'));
      queue.add(_card('canary', 'Alert: decoy touched'));
      expect(queue.visible, hasLength(alertCardLimit));
      expect(queue.visible.single.kind, 'scan');
      expect(queue.waiting, 2);
    });

    test('the scan summary replaces the single-file card, not stacks', () {
      final queue = AlertCardQueue();
      queue.add(_card('scan', 'Alert: MICS found a harmful file'));
      queue.add(_card('guard', 'Alert: Suspicious activity'));
      queue.add(_card('scan', 'Alert: MICS found 447 harmful files'));
      expect(queue.visible.single.title,
          'Alert: MICS found 447 harmful files');
      expect(queue.waiting, 1);
    });

    test('identical repeats aggregate into a count on one card', () {
      final queue = AlertCardQueue();
      for (var i = 0; i < 4; i++) {
        queue.add(_card('guard', 'Alert: Suspicious activity'));
      }
      expect(queue.visible.single.repeatCount, 4);
      expect(queue.waiting, 0);
    });

    test('dismiss promotes the next queued card', () {
      final queue = AlertCardQueue();
      queue.add(_card('scan', 'scan'));
      queue.add(_card('guard', 'guard'));
      final visible = queue.visible.single;
      expect(queue.dismiss(visible), isTrue);
      expect(queue.visible.single.kind, 'guard');
      expect(queue.dismiss(queue.visible.single), isTrue);
      expect(queue.visible, isEmpty);
    });

    test('dismiss is by identity, not by resemblance', () {
      final queue = AlertCardQueue();
      queue.add(_card('scan', 'scan'));
      expect(queue.dismiss(_card('scan', 'scan')), isFalse);
      expect(queue.visible, hasLength(1));
    });

    test('a critical card queues first but never preempts the visible', () {
      final queue = AlertCardQueue();
      queue.add(_card('protection', 'blocked', severity: 'medium'));
      queue.add(_card('guard', 'suspicious'));
      queue.add(_card('canary', 'decoy', severity: 'critical'));
      expect(queue.visible.single.kind, 'protection');
      queue.dismiss(queue.visible.single);
      expect(queue.visible.single.kind, 'canary');
    });

    test('the same crash report twice is one card; a new one queues', () {
      final queue = AlertCardQueue();
      expect(queue.add(_card('crash', 'crash', bugId: 'MICS-1')), isTrue);
      expect(queue.add(_card('crash', 'crash', bugId: 'MICS-1')), isFalse);
      expect(queue.add(_card('crash', 'crash', bugId: 'MICS-2')), isTrue);
      expect(queue.visible.single.bugId, 'MICS-1');
      expect(queue.waiting, 1);
    });

    test('an empty card is a producer bug, not something to paint', () {
      final queue = AlertCardQueue();
      expect(queue.add(_card('scan', '')), isTrue); // body still speaks
      final silent = AlertCardQueue();
      expect(
        silent.add(const AlertCard(
            kind: 'scan', severity: 'high', title: '', body: '')),
        isFalse,
      );
      expect(silent.visible, isEmpty);
    });
  });
}
