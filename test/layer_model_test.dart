import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/models/layer_models.dart';

/// Each layer answers with one of five words, read from the one status call the
/// layer is named for. These tests are the truth table: the payloads below are
/// the shapes the engine publishes, and the word each one earns is the claim
/// the hero makes to the user.
///
/// The rule they all share: a layer is never given a figure the engine did not
/// publish, and a layer the engine did not answer for is *unknown* rather than
/// off. Not knowing is not the same as knowing it is stopped.
void main() {
  group('L1 network gate', () {
    test('default deny is the gate\'s own strong state, with the rules as figure',
        () {
      final LayerPosture gate = LayerPosture.networkGate(
        firewall: <String, dynamic>{'default_deny_outbound': true},
        rules: <Object?>[1, 2],
      );
      expect(gate.id, 'L1');
      expect(gate.state, LayerState.active);
      expect(gate.figure, '2');
    });

    test('rules that block by name, without default deny, are a partial gate', () {
      final LayerPosture gate = LayerPosture.networkGate(
        firewall: <String, dynamic>{'default_deny_outbound': false},
        rules: <Object?>[1, 2],
      );
      expect(gate.state, LayerState.partial);
      expect(gate.figure, '2');
    });

    test('a managed hosts file is partial even with no rules listed', () {
      final LayerPosture gate = LayerPosture.networkGate(
        hosts: <String, dynamic>{'hosts_managed': true},
      );
      expect(gate.state, LayerState.partial);
      // Nothing was counted, so nothing is printed.
      expect(gate.figure, isNull);
    });

    test('a gate that answered only about its default is idle, not unknown', () {
      final LayerPosture gate = LayerPosture.networkGate(
        firewall: <String, dynamic>{'default_deny_outbound': false},
        rules: <Object?>[],
      );
      expect(gate.state, LayerState.idle);
      // Zero rules reads the way a failed read does, so the word carries it.
      expect(gate.figure, isNull);
    });

    test('no answer from any of the three calls is unknown', () {
      expect(
        LayerPosture.networkGate().state,
        LayerState.unknown,
      );
    });
  });

  group('L2 attack radar', () {
    test('what the radar blocked is its figure', () {
      final LayerPosture radar = LayerPosture.attackRadar(
        <String, dynamic>{
          'blocked_domains': <String>['ads.example', 'tracker.example'],
        },
      );
      expect(radar.state, LayerState.active);
      expect(radar.figure, '2');
    });

    test('an empty block list is watching, not idle', () {
      final LayerPosture radar = LayerPosture.attackRadar(
        <String, dynamic>{'blocked_domains': <String>[]},
      );
      expect(radar.state, LayerState.watching);
      expect(radar.figure, isNull);
    });

    test('an answer without the field, or no answer, is unknown', () {
      expect(
        LayerPosture.attackRadar(<String, dynamic>{}).state,
        LayerState.unknown,
      );
      expect(LayerPosture.attackRadar(null).state, LayerState.unknown);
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
      expect(response.figure, '3');
    });

    test('running without kernel events is the slower path, not a stop', () {
      final LayerPosture response = LayerPosture.response(<String, dynamic>{
        'running': true,
        'etw_active': false,
      });
      expect(response.state, LayerState.partial);
      expect(response.figure, isNull);
    });

    test('a stopped guard is idle; an unanswered call is unknown', () {
      expect(
        LayerPosture.response(<String, dynamic>{'running': false}).state,
        LayerState.idle,
      );
      expect(LayerPosture.response(null).state, LayerState.unknown);
    });
  });

  group('L4 file engines', () {
    test('a schedule that has run reports its interval', () {
      final LayerPosture engines = LayerPosture.fileEngines(<String, dynamic>{
        'enabled': true,
        'interval_hours': 24,
        'last_started': 1793290000,
      });
      expect(engines.state, LayerState.active);
      expect(engines.figure, '24h');
    });

    test('scheduled but never run is partial, not active', () {
      final LayerPosture engines = LayerPosture.fileEngines(<String, dynamic>{
        'enabled': true,
        'interval_hours': 24,
      });
      expect(engines.state, LayerState.partial);
      expect(engines.figure, '24h');
    });

    test('a disabled schedule is idle, and an unanswered call is unknown', () {
      expect(
        LayerPosture.fileEngines(
          <String, dynamic>{'enabled': false, 'interval_hours': 24},
        ).state,
        LayerState.idle,
      );
      // A build that predates `scan.schedule` fails the read; the layer says
      // unknown rather than off.
      expect(LayerPosture.fileEngines(null).state, LayerState.unknown);
    });
  });

  group('L5 mind', () {
    test('the incidents the correlator holds are its figure', () {
      final LayerPosture mind =
          LayerPosture.mind(<Object?>[1, 2], limit: 20);
      expect(mind.state, LayerState.active);
      expect(mind.figure, '2');
    });

    test('a full page reads 20+, because 20 is all the engine was asked for', () {
      final LayerPosture mind = LayerPosture.mind(
        List<Object?>.filled(20, 0),
        limit: 20,
      );
      expect(mind.figure, '20+');
    });

    test('nothing to correlate is watching; no answer is unknown', () {
      expect(LayerPosture.mind(<Object?>[], limit: 20).state, LayerState.watching);
      expect(LayerPosture.mind(<String, dynamic>{}, limit: 20).state,
          LayerState.unknown);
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

    test('the bar bands run full to sliver, and unknown has no bar', () {
      double? band(LayerState state) => LayerPosture('L1', state).health;
      expect(band(LayerState.active), 1);
      expect(band(LayerState.watching)! > band(LayerState.partial)!, isTrue);
      expect(band(LayerState.partial)! > band(LayerState.idle)!, isTrue);
      // Unknown is drawn as no bar at all, rather than an empty one — an empty
      // bar would read as a measured zero.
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
    });
  });
}
