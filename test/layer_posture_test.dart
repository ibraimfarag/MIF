import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/models/layer_models.dart';
import 'package:mics_app/providers/providers.dart';

import '../qa/ui/fake_engine.dart';

/// The hero asks five questions, one per layer: the gate's default deny and
/// rules, the radar's block list, the response loop, the scan schedule, and the
/// incidents. This checks what it does with the answers — including the case
/// that matters most, one call failing while the rest answer.
void main() {
  /// The reading a layer published under [key], figure or word — the one
  /// helper every expectation below reads through, so a payload change shows
  /// up as the metric that moved and not as a miscounted index.
  String? metric(LayerPosture layer, String key) {
    for (final LayerMetric m in layer.metrics) {
      if (m.labelKey == key) return m.value ?? m.valueKey;
    }
    return null;
  }

  ProviderContainer containerWith(FakeEngine engine) {
    final ProviderContainer container = ProviderContainer(
      overrides: [engineIpcProvider.overrideWithValue(engine)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('before the first read the five layers are unknown and unsaid', () {
    final ProviderContainer container = containerWith(FakeEngine());
    final LayerPostureState before = container.read(layerPostureProvider);
    expect(before.fetched, isFalse);
    expect(before.layers.length, 5);
    expect(before.anyUnknown, isTrue);
  });

  test('each layer reads the status call it is named for', () async {
    final FakeEngine engine = FakeEngine();
    final ProviderContainer container = containerWith(engine);

    await container.read(layerPostureProvider.notifier).refresh();
    final LayerPostureState posture = container.read(layerPostureProvider);

    expect(posture.fetched, isTrue);
    expect(posture.anyUnknown, isFalse);
    expect(posture.layers.map((LayerPosture l) => l.id),
        <String>['L1', 'L2', 'L3', 'L4', 'L5']);

    // Fixtures: default deny on with two rules and a managed hosts file, two
    // blocked domains, guard running with kernel events and three rules, a
    // schedule that has run every 24h, two open incidents.
    expect(metric(posture.layers[0], 'layer.rules'), '2');
    expect(metric(posture.layers[0], 'layer.hosts'), 'layer.hostsManaged');
    expect(metric(posture.layers[1], 'layer.blocked'), '2');
    expect(metric(posture.layers[2], 'layer.rules'), '3');
    expect(metric(posture.layers[2], 'layer.etw'), 'layer.etwOn');
    expect(metric(posture.layers[3], 'layer.interval'), '24h');
    expect(metric(posture.layers[3], 'layer.lastRun'), 'layer.ran');
    expect(metric(posture.layers[4], 'layer.incidents'), '2');
    expect(
      posture.layers.map((LayerPosture l) => l.state),
      everyElement(LayerState.active),
    );

    // Every figure above came from the engine, not from the UI: the calls the
    // hero made are the ones the layers are named for.
    expect(
      engine.calls.map((Call c) => c.method).toSet(),
      <String>{
        'fw.default_deny.status',
        'fw.rules.list',
        'ids.status',
        'guard.status',
        'scan.schedule',
        'incident.list',
      },
    );
    // A hole in the harness shows up here rather than as a silently unknown
    // layer.
    expect(engine.unanswerable, isEmpty);
  });

  test('one dead call leaves the other four reporting', () async {
    final ProviderContainer container = containerWith(
      _Refuser(<String>{'guard.status', 'incident.list'}),
    );

    await container.read(layerPostureProvider.notifier).refresh();
    final LayerPostureState posture = container.read(layerPostureProvider);

    // The read ran, so the block is no longer waiting on a first answer.
    expect(posture.fetched, isTrue);
    expect(posture.layers[2].state, LayerState.unknown);
    expect(posture.layers[4].state, LayerState.unknown);
    // A layer whose own call failed is unknown, not idle — the other four are
    // unaffected, and the unknown two publish no reading at all.
    expect(posture.anyUnknown, isTrue);
    expect(posture.layers[2].metrics, isEmpty);
    expect(posture.layers[4].metrics, isEmpty);
    expect(metric(posture.layers[0], 'layer.rules'), '2');
    expect(metric(posture.layers[1], 'layer.blocked'), '2');
    expect(metric(posture.layers[3], 'layer.interval'), '24h');
  });

  test('an engine that answers nothing gives five unknowns, not five idles',
      () async {
    final ProviderContainer container = containerWith(_Refuser(<String>{
      'fw.default_deny.status',
      'fw.rules.list',
      'ids.status',
      'guard.status',
      'scan.schedule',
      'incident.list',
    }));

    await container.read(layerPostureProvider.notifier).refresh();
    final LayerPostureState posture = container.read(layerPostureProvider);

    expect(posture.fetched, isTrue);
    expect(posture.anyUnknown, isTrue);
    expect(
      posture.layers.map((LayerPosture l) => l.state),
      everyElement(LayerState.unknown),
    );
  });
}

/// A fake that refuses the listed calls the way the engine does when it does
/// not have them — with a JSON-RPC error, which the notifier reads as no answer.
class _Refuser extends FakeEngine {
  _Refuser(this._refused);

  final Set<String> _refused;

  @override
  Future<dynamic> request(String method,
      [Map<String, dynamic>? params,
      Duration timeout = const Duration(seconds: 120)]) {
    if (_refused.contains(method)) {
      throw EngineException('$method failed (-32601)');
    }
    return super.request(method, params, timeout);
  }
}
