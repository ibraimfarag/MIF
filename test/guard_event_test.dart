import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';

void main() {
  group('GuardEvent.tryFromPayload', () {
    final event = <String, dynamic>{
      'type': 'process_suspicious',
      'severity': 'high',
      'rule_id': 'r1',
      'rule_name': 'Suspicious process',
      'pid': 42,
      'process': 'evil.exe',
      'detail': 'spawned from temp',
      'at': 1766170000,
    };

    test('unwraps the service-mode {type, data} envelope', () {
      final ev = GuardEvent.tryFromPayload(<String, dynamic>{
        'type': 'process_suspicious',
        'data': event,
      });
      expect(ev, isNotNull);
      expect(ev!.ruleName, 'Suspicious process');
      expect(ev.at, 1766170000);
      expect(ev.at, isNot(0), reason: 'not the epoch 02:00 row');
    });

    test('accepts the bare event shape', () {
      final ev = GuardEvent.tryFromPayload(event);
      expect(ev!.detail, 'spawned from temp');
    });

    test('filters non-guard pushes off the live stream', () {
      for (final payload in <Map<String, dynamic>>[
        {
          'type': 'job_finished',
          'data': {'job_id': 'j1', 'findings': 0},
        },
        {
          'type': 'activate',
          'data': {'path': null},
        },
        {'type': 'threat_detected', 'data': <String, dynamic>{}},
      ]) {
        expect(GuardEvent.tryFromPayload(payload), isNull, reason: '$payload');
      }
    });
  });
}
