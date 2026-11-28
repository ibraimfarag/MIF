import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/models/layer_models.dart';

/// Each layer answers with one of five words, read from the one status call the
/// layer is named for. These tests are the truth table: the payloads below are
/// the shapes the engine publishes, and the word each one earns is the claim
/// the hero makes to the user.
///
/// The rules they all share: a layer is never given a figure the engine did not
/// publish, and a layer the engine did not answer for is *unknown* rather than
/// off. Not knowing is not the same as knowing it is stopped. An empty list the
/// engine actually returned is the one zero that prints — the call succeeded
/// and counted none (L2, L5); where a failed read can wear an empty list
/// (`unwrap_or_default`, L1's and L3's rules), zero stays unprinted and the
/// state word carries it.
void main() {
  /// The reading a layer published under [key], figure or word.
  String? metric(LayerPosture layer, String key) {
    for (final LayerMetric m in layer.metrics) {
      if (m.labelKey == key) return m.value ?? m.valueKey;
    }
    return null;
  }

  group('L1 network gate', () {
    test('default deny is the gate\'s own strong state, with the rules counted',
        () {
      final LayerPosture gate = LayerPosture.networkGate(
        firewall: <String, dynamic>{'default_deny_outbound': true},
        rules: <Object?>[1, 2],
      );
      expect(gate.id, 'L1');
      expect(gate.state, LayerState.active);
      expect(metric(gate, 'layer.rules'), '2');
      // The gate answered the deny call; it said nothing about the hosts file.
      expect(metric(gate, 'layer.hosts'), isNull);
    });

    test('rules that block by name, without default deny, are a partial gate',
        () {
      final LayerPosture gate = LayerPosture.networkGate(
        firewall: <String, dynamic>{'default_deny_outbound': false},
        rules: <Object?>[1, 2],
      );
      expect(gate.state, LayerState.partial);
      expect(metric(gate, 'layer.rules'), '2');
    });

    test('a managed hosts file is partial even with no rules listed', () {
      final LayerPosture gate = LayerPosture.networkGate(
        hosts: <String, dynamic>{'hosts_managed': true},
      );
      expect(gate.state, LayerState.partial);
      // The engine published the boolean, so the card can say so in words.
      expect(metric(gate, 'layer.hosts'), 'layer.hostsManaged');
      // Nothing was counted, so nothing is printed as a count.
      expect(metric(gate, 'layer.rules'), isNull);
    });

    test('an unmanaged hosts file is published too, as its own word', () {
      final LayerPosture gate = LayerPosture.networkGate(
        firewall: <String, dynamic>{'default_deny_outbound': false},
        hosts: <String, dynamic>{'hosts_managed': false},
      );
      expect(gate.state, LayerState.idle);
      expect(metric(gate, 'layer.hosts'), 'layer.hostsUnmanaged');
    });

    test('a gate that answered only about its default is idle, not unknown',
        () {
      final LayerPosture gate = LayerPosture.networkGate(
        firewall: <String, dynamic>{'default_deny_outbound': false},
        rules: <Object?>[],
      );
      expect(gate.state, LayerState.idle);
      // Zero rules reads the way a failed read does, so the word carries it.
      expect(metric(gate, 'layer.rules'), isNull);
    });

    test('no answer from any of the three calls is unknown', () {
      final LayerPosture gate = LayerPosture.networkGate();
      expect(gate.state, LayerState.unknown);
      expect(gate.metrics, isEmpty);
    });
  });

  group('L2 attack radar', () {
    test('what the radar blocked is its reading', () {
      final LayerPosture radar = LayerPosture.attackRadar(
        <String, dynamic>{
          'blocked_domains': <String>['ads.example', 'tracker.example'],
        },
      );
      expect(radar.state, LayerState.active);
      expect(metric(radar, 'layer.blocked'), '2');
    });

    test('an empty block list is watching, and the measured zero prints', () {
      final LayerPosture radar = LayerPosture.attackRadar(
        <String, dynamic>{'blocked_domains': <String>[]},
      );
      expect(radar.state, LayerState.watching);
      // The call succeeded and counted none: `0` is a measurement, not a hole.
      expect(metric(radar, 'layer.blocked'), '0');
    });

    test('an answer without the field, or no answer, is unknown', () {
      final LayerPosture silent = LayerPosture.attackRadar(<String, dynamic>{});
      expect(silent.state, LayerState.unknown);
      expect(silent.metrics, isEmpty);
      final LayerPosture failed = LayerPosture.attackRadar(null);
      expect(failed.state, LayerState.unknown);
      expect(failed.metrics, isEmpty);
    });
  });

  group('L3 response', () {
    test('running with kernel events is the shape the loop is meant to hold',
        () {
      final LayerPosture response = LayerPosture.response(<String, dynamic>{
        'running': true,
        'etw_active': true,
        'rules': <Object?>[1, 2, 3],
      });
      expect(response.state, LayerState.active);
      expect(metric(response, 'layer.rules'), '3');
      expect(metric(response, 'layer.etw'), 'layer.etwOn');
    });

    test('running without kernel events is the slower path, not a stop', () {
      final LayerPosture response = LayerPosture.response(<String, dynamic>{
        'running': true,
        'etw_active': false,
      });
      expect(response.state, LayerState.partial);
      // Nothing was counted, so nothing is printed as a count.
      expect(metric(response, 'layer.rules'), isNull);
      expect(metric(response, 'layer.etw'), 'layer.etwOff');
    });

    test('a stopped guard is idle and numbers nothing; an unanswered call is '
        'unknown', () {
      final LayerPosture stopped = LayerPosture.response(
        <String, dynamic>{'running': false, 'etw_active': false},
      );
      expect(stopped.state, LayerState.idle);
      expect(stopped.metrics, isEmpty,
          reason: 'the word says idle; the card adds no reading to it');
      expect(LayerPosture.response(null).state, LayerState.unknown);
    });
  });

  group('L4 file engines', () {
    test('a schedule that has run reports its interval and its run', () {
      final LayerPosture engines = LayerPosture.fileEngines(<String, dynamic>{
        'enabled': true,
        'interval_hours': 24,
        'last_started': 1793290000,
      });
      expect(engines.state, LayerState.active);
      expect(metric(engines, 'layer.interval'), '24h');
      expect(metric(engines, 'layer.lastRun'), 'layer.ran');
    });

    test('scheduled but never run is partial, and the card says so', () {
      final LayerPosture engines = LayerPosture.fileEngines(<String, dynamic>{
        'enabled': true,
        'interval_hours': 24,
      });
      expect(engines.state, LayerState.partial);
      expect(metric(engines, 'layer.interval'), '24h');
      // Presence of the engine's own field, no wall-clock age computed on top.
      expect(metric(engines, 'layer.lastRun'), 'layer.neverRan');
    });

    test('a disabled schedule is idle, and an unanswered call is unknown', () {
      final LayerPosture off = LayerPosture.fileEngines(
        <String, dynamic>{'enabled': false, 'interval_hours': 24},
      );
      expect(off.state, LayerState.idle);
      expect(off.metrics, isEmpty);
      // A build that predates `scan.schedule` fails the read; the layer says
      // unknown rather than off.
      final LayerPosture unknown = LayerPosture.fileEngines(null);
      expect(unknown.state, LayerState.unknown);
      expect(unknown.metrics, isEmpty);
    });
  });

  group('L5 mind', () {
    test('the incidents the correlator holds are its reading', () {
      final LayerPosture mind =
          LayerPosture.mind(<Object?>[1, 2], limit: 20);
      expect(mind.state, LayerState.active);
      expect(metric(mind, 'layer.incidents'), '2');
    });

    test('a full page reads 20+, because 20 is all the engine was asked for',
        () {
      final LayerPosture mind = LayerPosture.mind(
        List<Object?>.filled(20, 0),
        limit: 20,
      );
      expect(metric(mind, 'layer.incidents'), '20+');
    });

    test('nothing to correlate is watching, and the measured zero prints', () {
      final LayerPosture mind = LayerPosture.mind(<Object?>[], limit: 20);
      expect(mind.state, LayerState.watching);
      expect(metric(mind, 'layer.incidents'), '0');
    });

    test('no answer is unknown, and numbers nothing', () {
      final LayerPosture failed = LayerPosture.mind(<String, dynamic>{}, limit: 20);
      expect(failed.state, LayerState.unknown);
      expect(failed.metrics, isEmpty);
      expect(LayerPosture.mind(null, limit: 20).state, LayerState.unknown);
    });
  });

  group('the plates', () {
    test('every state has a pack key of its own', () {
      final Set<String> keys =
          LayerState.values.map((LayerState s) => s.statusKey).toSet();
      expect(keys.length, LayerState.values.length);
      expect(keys, contains('common.unknown'));
    });

    test('the state bands run full to sliver, and unknown has none', () {
      double? band(LayerState state) => LayerPosture('L1', state).health;
      expect(band(LayerState.active), 1);
      expect(band(LayerState.watching)! > band(LayerState.partial)!, isTrue);
      expect(band(LayerState.partial)! > band(LayerState.idle)!, isTrue);
      // Unknown has no tone of its own — muted is what a plate draws for it.
      expect(band(LayerState.unknown), isNull);
    });

    test('before the engine answers, all five layers are unknown', () {
      expect(
        unseenLayers.map((LayerPosture l) => l.id),
        <String>['L1', 'L2', 'L3', 'L4', 'L5'],
      );
      expect(
        unseenLayers.every((LayerPosture l) => l.state == LayerState.unknown),
        isTrue,
      );
      expect(
        unseenLayers.every((LayerPosture l) => l.metrics.isEmpty),
        isTrue,
        reason: 'an unanswered layer prints no reading at all',
      );
    });
  });
}
