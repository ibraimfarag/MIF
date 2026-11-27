/// Byte sizes, byte rates and link speeds, spelled the way this console spells
/// a number.
///
/// The engine publishes raw counters — bytes since boot, and a link's nominal
/// speed in bits per second — because that is what the kernel hands it, and a
/// rate is refused rather than guessed (D-066). A person reading a table needs
/// "1.4 GB" and "12.6 MB/s", so the division happens here, once, with tests,
/// instead of in each card that draws a counter.
///
/// The two divisions are deliberately different and both are Windows' own:
///
///  * **Counters** are 1024-based, because the bytes the engine adds up are
///    binary multiples of a byte and those are the numbers the OS's own task
///    manager divides by 1024 — while printing the SI letter. "KiB" would be
///    truer arithmetic and less recognisable copy; the letters stay SI and this
///    comment is the record of the choice.
///  * **Link speed** is decimal, because a "1 Gbps" adapter is 1e9 bits per
///    second, not 2^30. Dividing it by 1024 would understate every adapter by
///    7 % and quietly disagree with the vendor's box.
library;

/// The counter units, smallest first. The last one bounds the arithmetic: a
/// 64-bit counter divided into 1024-steps runs out of honest units past a
/// petabyte, and nothing that fits in `MIB_IF_ROW2` comes close.
const _counterUnits = <String>['B', 'KB', 'MB', 'GB', 'TB', 'PB'];

/// The link-speed units, smallest first, in decimal steps.
const _linkUnits = <String>['bps', 'Kbps', 'Mbps', 'Gbps', 'Tbps'];

/// A cumulative counter or a byte quantity: `1536` → `1.5 KB`.
///
/// Whole bytes below a kilobyte, one decimal above it — a counter of 900 bytes
/// is not "0.9 KB", and the moment a transfer starts the reader sees the unit
/// change rather than a number crawl.
String formatBytes(int bytes) => _scaled(bytes, _counterUnits, '');

/// A measured rate: `13200000` → `12.6 MB/s`.
///
/// The suffix is not decoration. A rate only reaches a caller that asked for
/// one, and what makes it real is the interval it was divided by — the model
/// keeps that interval and refuses to invent a rate without it.
String formatBytesPerSecond(int bytesPerSecond) =>
    _scaled(bytesPerSecond, _counterUnits, '/s');

/// A link's nominal speed, or `null` when the OS reported none (the engine
/// sends 0, which is "unknown", never "no speed" — a link with no speed is not
/// a fact the stack can state).
String? formatLinkSpeed(int bitsPerSecond) {
  assert(bitsPerSecond >= 0, 'a link speed is never negative');
  if (bitsPerSecond <= 0) return null;
  if (bitsPerSecond < 1000) return '$bitsPerSecond bps';

  var unit = 0;
  var divisor = 1;
  while (unit + 1 < _linkUnits.length && bitsPerSecond >= divisor * 1000) {
    divisor *= 1000;
    unit++;
  }
  final tenths = _tenths(bitsPerSecond, divisor);
  return '${_spell(tenths)} ${_linkUnits[unit]}';
}

/// Divides [value] down to the largest unit that keeps a whole part, and spells
/// it with one decimal.
String _scaled(int value, List<String> units, String suffix) {
  assert(value >= 0, 'counters and rates are never negative');
  if (value < 1024) return '$value ${units.first}$suffix';

  var unit = units.length - 1;
  while (unit > 0) {
    final divisor = 1 << (10 * unit);
    if (value >= divisor) {
      var tenths = _tenths(value, divisor);
      // A value just under the next unit can round up to it (1048570 prints as
      // "1024.0 KB"). Stepping up keeps the printed number below the unit's own
      // base, which is the one thing a reader would read as a bug.
      while (tenths >= 10240 && unit + 1 < units.length) {
        tenths = (tenths / 1024).round();
        unit++;
      }
      return '${_spell(tenths)} ${units[unit]}$suffix';
    }
    unit--;
  }
  return '$value ${units.first}$suffix';
}

/// [value]/[divisor] in tenths, rounded half away from zero — the same rounding
/// `toStringAsFixed(1)` would do, but on integers, so no printed digit depends
/// on how a double happens to land.
int _tenths(int value, int divisor) {
  final tenths = (value * 10) ~/ divisor;
  final remainder = (value * 10) % divisor;
  return remainder * 2 >= divisor ? tenths + 1 : tenths;
}

String _spell(int tenths) => '${tenths ~/ 10}.${tenths % 10}';
