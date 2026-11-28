/// Byte sizes, byte rates and link speeds, spelled the way this console spells
/// a number.
///
/// The engine publishes raw counters — bytes since boot, and a link's nominal
/// speed in bits per second — because that is what the kernel hands it, and a
/// rate is refused rather than guessed (D-066). A person reading a table needs
/// "1.4 GB" and "12.6 MB/s", so the division happens here, once, with tests,
/// instead of in each card that draws a counter.
///
/// The three divisions are deliberately different and all three are Windows' own:
///
///  * **Counters** are 1024-based, because the bytes the engine adds up are
///    binary multiples of a byte and those are the numbers the OS's own task
///    manager divides by 1024 — while printing the SI letter. "KiB" would be
///    truer arithmetic and less recognisable copy; the letters stay SI and this
///    comment is the record of the choice.
///  * **Live throughput** is printed in *bits* ([formatBitsPerSecond]) for the
///    same reason the counters are not: the reference a reader compares a live
///    rate against is the task manager's graph, which counts bits (Kbps/Mbps).
///    A byte rate and a task-manager reading of the same link can never agree,
///    so the console speaks the graph's unit — while the *volumes* those rates
///    add up to stay in bytes ([formatBytes]); rates in bits, volumes in bytes
///    is the split this library owns.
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

/// A live throughput, printed the way the task manager prints one: in bits.
/// The engine counts bytes, so the caller hands over the byte rate times eight
/// (`formatBitsPerSecond(rate.receivedBytesPerSecond * 8)`): `172600` bytes/s
/// is `1380800` bits/s, and both this function and the graph it is compared
/// against say `1.4 Mbps`.
///
/// A measured zero is a reading (`0 bps`); only a negative is a bug. Cumulative
/// volumes stay in [formatBytes] — rates in bits, volumes in bytes.
String formatBitsPerSecond(int bitsPerSecond) {
  assert(bitsPerSecond >= 0, 'rates are never negative');
  return _spellBits(bitsPerSecond);
}

/// A link's nominal speed, or `null` when the OS reported none (the engine
/// sends 0, which is "unknown", never "no speed" — a link with no speed is not
/// a fact the stack can state).
String? formatLinkSpeed(int bitsPerSecond) {
  assert(bitsPerSecond >= 0, 'a link speed is never negative');
  if (bitsPerSecond <= 0) return null;
  return _spellBits(bitsPerSecond);
}

/// [bits] in the decimal link units, shared by the link speed and the live
/// rate so the two can never drift apart: below 1000 the raw figure, above it
/// the largest unit that keeps a whole part, one decimal.
String _spellBits(int bits) {
  if (bits < 1000) return '$bits ${_linkUnits.first}';

  var unit = 0;
  var divisor = 1;
  while (unit + 1 < _linkUnits.length && bits >= divisor * 1000) {
    divisor *= 1000;
    unit++;
  }
  var tenths = _tenths(bits, divisor);
  // A value just under the next unit can round up to it (999999 prints as
  // "1000.0 Kbps"). Stepping up keeps the printed number below the unit's own
  // base, which is the one thing a reader would read as a bug — the same guard
  // [_scaled] carries on the binary side, one power of ten instead of 1024.
  while (tenths >= 10000 && unit + 1 < _linkUnits.length) {
    tenths = (tenths / 1000).round();
    unit++;
  }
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
