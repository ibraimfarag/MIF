import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/widgets/app_layer_marks.dart';

/// The emblems' motion arithmetic, as pure functions of the lap phase. The lap is
/// thirty aura cycles (`auraCyclesPerLap`), so every function here is held at the
/// numbers a reader would see rather than at whatever a live clock happens to do.
void main() {
  group('radarBeamTurns', () {
    test('sweeps once per aura cycle: half a cycle is half a turn', () {
      expect(radarBeamTurns(0.5 / auraCyclesPerLap), closeTo(0.5, 1e-9));
    });

    test('a whole lap brings the beam back to its start', () {
      expect(radarBeamTurns(0.0), closeTo(0.0, 1e-9));
      expect(radarBeamTurns(1.0), closeTo(0.0, 1e-9));
    });
  });

  group('breathAt', () {
    test('breathes once per lap: lit at the start, dark at the middle', () {
      expect(breathAt(0.0), closeTo(1.0, 1e-9));
      expect(breathAt(0.5), closeTo(0.0, 1e-9));
      expect(breathAt(1.0), closeTo(1.0, 1e-9));
    });

    test('is symmetric: the fall mirrors the rise', () {
      expect(breathAt(0.25), closeTo(breathAt(0.75), 1e-9));
    });
  });

  group('scanReachAt', () {
    test('runs out and back: the middle of the lap is the far end', () {
      expect(scanReachAt(0.0), closeTo(0.0, 1e-9));
      expect(scanReachAt(0.25), closeTo(0.5, 1e-9));
      expect(scanReachAt(0.5), closeTo(1.0, 1e-9));
      expect(scanReachAt(0.75), closeTo(0.5, 1e-9));
      expect(scanReachAt(1.0), closeTo(0.0, 1e-9));
    });
  });
}
