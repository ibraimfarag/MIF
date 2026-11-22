import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/shell/nav_history.dart';

/// The back/forward stack behind Alt+Left / Alt+Right.
///
/// The behaviour worth pinning is the one the shell depends on: back/forward
/// move the cursor *before* navigating, so re-recording the same location is a
/// no-op - without that, one back step would push the location it just left back
/// onto the stack and the two keys would ping-pong.
void main() {
  test('starts empty: nothing to go back to', () {
    final history = NavHistory();
    expect(history.current, isNull);
    expect(history.canGoBack, isFalse);
    expect(history.canGoForward, isFalse);
    expect(history.back(), isNull);
    expect(history.forward(), isNull);
  });

  test('the first location is recorded, and is not a back step', () {
    final history = NavHistory()..record('/dashboard');
    expect(history.current, '/dashboard');
    expect(history.canGoBack, isFalse);
  });

  test('back returns the previous location, forward returns to the newest', () {
    final history = NavHistory()
      ..record('/dashboard')
      ..record('/scanner')
      ..record('/settings');

    expect(history.back(), '/scanner');
    expect(history.back(), '/dashboard');
    expect(history.back(), isNull, reason: 'at the start of the stack');
    expect(history.forward(), '/scanner');
    expect(history.forward(), '/settings');
    expect(history.forward(), isNull, reason: 'at the end of the stack');
  });

  test('recording the location the cursor already points at is a no-op', () {
    final history = NavHistory()
      ..record('/dashboard')
      ..record('/scanner')
      ..record('/settings');

    // Exactly what the shell does around a back step: move the cursor, then let
    // the router land there, which records the same location again.
    expect(history.back(), '/scanner');
    history.record('/scanner');
    expect(history.canGoForward, isTrue,
        reason: 'the forward stack must survive the re-record');
    expect(history.forward(), '/settings');
  });

  test('a new location after a back step drops the forward stack', () {
    final history = NavHistory()
      ..record('/dashboard')
      ..record('/scanner')
      ..record('/settings');
    history.back();
    history.record('/guard');
    expect(history.canGoForward, isFalse);
    expect(history.current, '/guard');
  });

  test('the stack is bounded', () {
    final history = NavHistory();
    for (var i = 0; i < NavHistory.limit + 25; i++) {
      history.record('/route/$i');
    }
    // The oldest entries fall off; the newest are still reachable.
    expect(history.current, '/route/${NavHistory.limit + 24}');
    var steps = 0;
    while (history.back() != null) {
      steps++;
    }
    expect(steps, NavHistory.limit - 1);
  });
}
