import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/format/bytes.dart';

/// The formatter is the one place a raw counter becomes a number a person
/// reads, so the boundaries are pinned here rather than left to whichever card
/// divides first. Every value below is one the engine can actually publish, and
/// the string beside it is what the table is allowed to show for it.
void main() {
  group('formatBytes', () {
    test('prints whole bytes below a kilobyte', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1), '1 B');
      expect(formatBytes(900), '900 B');
      expect(formatBytes(1023), '1023 B');
    });

    test('steps to KB at exactly 1024, not at 1000', () {
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(1536), '1.5 KB');
    });

    test('carries one decimal through every unit', () {
      expect(formatBytes(1048576), '1.0 MB');
      expect(formatBytes(13200000), '12.6 MB');
      expect(formatBytes(1073741824), '1.0 GB');
      expect(formatBytes(1099511627776), '1.0 TB');
    });

    test('rounds half away from zero', () {
      // 1024 * 1.0498 is a half-up step at 1.05: 1075 stays, 1076 moves.
      expect(formatBytes(1075), '1.0 KB');
      expect(formatBytes(1076), '1.1 KB');
    });

    test('never prints 1024.0 of a unit it should have left', () {
      // One byte under a megabyte: the naive divide-and-round says "1024.0 KB",
      // which reads as a bug. The unit steps up instead.
      expect(formatBytes(1048575), '1.0 MB');
      expect(formatBytes(1048570), '1.0 MB');
      expect(formatBytes(1073741823), '1.0 GB');
    });

    test('a negative counter is a bug, not a size', () {
      expect(() => formatBytes(-1), throwsAssertionError);
      expect(() => formatBytesPerSecond(-1), throwsAssertionError);
    });
  });

  group('formatBytesPerSecond', () {
    test('carries the interval it was measured over', () {
      expect(formatBytesPerSecond(0), '0 B/s');
      expect(formatBytesPerSecond(512), '512 B/s');
      expect(formatBytesPerSecond(13200000), '12.6 MB/s');
      expect(formatBytesPerSecond(1099511627776), '1.0 TB/s');
    });
  });

  group('formatBitsPerSecond', () {
    test('spells the unit ladder in decimal, the way the task manager does', () {
      expect(formatBitsPerSecond(0), '0 bps');
      expect(formatBitsPerSecond(999), '999 bps');
      expect(formatBitsPerSecond(1000), '1.0 Kbps');
      expect(formatBitsPerSecond(1500), '1.5 Kbps');
      expect(formatBitsPerSecond(1000000), '1.0 Mbps');
      expect(formatBitsPerSecond(1000000000), '1.0 Gbps');
      expect(formatBitsPerSecond(1000000000000), '1.0 Tbps');
    });

    test('a byte rate times eight prints the figure the task manager shows', () {
      // The side-by-side that decided the unit: Get-NetAdapterStatistics
      // reported 172.6 KB/s down on the same link the card printed for. Times
      // eight and spelled in decimal, both say the same thing.
      expect(formatBitsPerSecond(172600 * 8), '1.4 Mbps');
    });

    test('never prints 1000.0 of a unit it should have left', () {
      // One bit under a megabit: the naive divide-and-round says "1000.0 Kbps",
      // which reads as a bug. The unit steps up instead, the same guard the
      // byte counters carry one power of ten lower.
      expect(formatBitsPerSecond(999999), '1.0 Mbps');
      expect(formatBitsPerSecond(999999999), '1.0 Gbps');
    });

    test('a negative rate is a bug, not a measurement', () {
      expect(() => formatBitsPerSecond(-1), throwsAssertionError);
    });
  });

  group('formatLinkSpeed', () {
    test('absent is null, never zero', () {
      // The engine sends 0 for "the stack did not report one". A card that
      // printed "0 bps" would be asserting a measurement nobody took.
      expect(formatLinkSpeed(0), isNull);
    });

    test('divides in decimal, the way an adapter is sold', () {
      expect(formatLinkSpeed(1), '1 bps');
      expect(formatLinkSpeed(56000), '56.0 Kbps');
      expect(formatLinkSpeed(100000000), '100.0 Mbps');
      expect(formatLinkSpeed(1000000000), '1.0 Gbps');
      expect(formatLinkSpeed(2500000000), '2.5 Gbps');
      expect(formatLinkSpeed(10000000000000), '10.0 Tbps');
    });

    test('a negative link speed is a bug, not a speed', () {
      expect(() => formatLinkSpeed(-1), throwsAssertionError);
    });
  });
}
