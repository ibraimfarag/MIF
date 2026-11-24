/// The five layers the app watches, in the order it draws them.
///
/// The ids are the ones the packs (`layer.l1` …), the hero's strata and the
/// rail's routes already use, so a layer is named the same way everywhere.
const List<String> layerIds = <String>['L1', 'L2', 'L3', 'L4', 'L5'];

/// What a layer can say about itself when all it has is the engine's own answer.
///
/// Five words, not a share. The engine publishes each layer's state as a
/// boolean here and a list there, and a percentage built out of those booleans
/// is a number it never measured — the old hero read `1.0` for L4 because the
/// scanner is "built-in", `0.35` for an empty incident list, and `-1` for L1
/// until the caller patched it from the report. A layer therefore carries a
/// word, plus a figure only where the engine really published a count.
enum LayerState {
  /// Doing its job, as far as the engine can see.
  active('layer.active'),

  /// On, but not in the shape the layer is meant to hold — the gate blocks
  /// without denying by default, the response loop runs without kernel events,
  /// the engines are scheduled but have never run.
  partial('layer.partial'),

  /// On, with nothing to show for it: no blocks on the list, nothing to
  /// correlate. Not a fault, and not a stop.
  watching('layer.watching'),

  /// Off: the subsystem the layer is named for is not running or not enabled.
  idle('layer.idle'),

  /// The engine did not answer for this layer at all — the call failed, or a
  /// build that predates the call answered `-32601`.
  unknown('common.unknown');

  const LayerState(this.statusKey);

  /// The pack key a plate prints for this state.
  final String statusKey;
}

/// One layer's state, read from the one status call that layer is named for.
class LayerPosture {
  const LayerPosture(this.id, this.state, {this.figure});

  /// `L1` … `L5`.
  final String id;

  /// Which of the five words this layer earns.
  final LayerState state;

  /// The engine's own count or mode for this layer (`12`, `5`, `24h`, `20+`),
  /// already formatted for a plate. `null` when it published no figure —
  /// including a count of zero, which the engine reports the way it reports a
  /// failed read (`load_rules().unwrap_or_default()` and friends), so printing
  /// `0` would claim a measurement nobody made. The word covers that case.
  final String? figure;

  /// Where the plate's bar fills to, and so which colour it takes. Derived from
  /// [state] alone, and read as a band rather than a measurement: the engine
  /// never published a percentage, so this is the word's own height — full for
  /// active, three quarters for watching, half for partial, a sliver for idle,
  /// and `null` for unknown, which is drawn as no bar at all rather than an
  /// empty one.
  double? get health => switch (state) {
        LayerState.active => 1,
        LayerState.watching => 0.75,
        LayerState.partial => 0.5,
        LayerState.idle => 0.1,
        LayerState.unknown => null,
      };

  /// L1 Network Gate — `fw.default_deny.status`, `fw.rules.list`, `ids.status`.
  ///
  /// The gate is *closed* when the firewall denies outbound by default: that is
  /// the layer's own strong state. A managed hosts section or rules that block
  /// something are a partial gate — traffic is blocked by name, not by default.
  factory LayerPosture.networkGate({
    Object? firewall,
    Object? rules,
    Object? hosts,
  }) {
    final bool? defaultDeny = _flag(firewall, 'default_deny_outbound');
    final int? ruleCount = _length(rules);
    final bool? hostsManaged = _flag(hosts, 'hosts_managed');
    if (defaultDeny == null && ruleCount == null && hostsManaged == null) {
      return const LayerPosture('L1', LayerState.unknown);
    }
    final LayerState state = defaultDeny == true
        ? LayerState.active
        : hostsManaged == true || (ruleCount ?? 0) > 0
        ? LayerState.partial
        : LayerState.idle;
    return LayerPosture('L1', state, figure: _count(ruleCount));
  }

  /// L2 Attack Radar — `ids.status`.
  ///
  /// The radar's figure is what it has blocked. With an empty list it is
  /// watching: there is no count to print, and nothing is wrong.
  factory LayerPosture.attackRadar(Object? ids) {
    final int? blocked = _length(_field(ids, 'blocked_domains'));
    if (blocked == null) return const LayerPosture('L2', LayerState.unknown);
    return LayerPosture(
      'L2',
      blocked > 0 ? LayerState.active : LayerState.watching,
      figure: _count(blocked),
    );
  }

  /// L3 Response — `guard.status`.
  ///
  /// Running with kernel events (ETW) is the shape the response loop is meant
  /// to hold; running without them is the slower path, still a live layer.
  factory LayerPosture.response(Object? guard) {
    final bool? running = _flag(guard, 'running');
    if (running == null) return const LayerPosture('L3', LayerState.unknown);
    if (!running) return const LayerPosture('L3', LayerState.idle);
    final LayerState state = _flag(guard, 'etw_active') == true
        ? LayerState.active
        : LayerState.partial;
    return LayerPosture(
      'L3',
      state,
      figure: _count(_length(_field(guard, 'rules'))),
    );
  }

  /// L4 File Engines — `scan.schedule`.
  ///
  /// A build that predates the call answers `-32601`, which arrives here as a
  /// failed read and reads unknown rather than "off" — not knowing is not the
  /// same as knowing it is stopped.
  factory LayerPosture.fileEngines(Object? schedule) {
    final bool? enabled = _flag(schedule, 'enabled');
    if (enabled == null) return const LayerPosture('L4', LayerState.unknown);
    if (!enabled) return const LayerPosture('L4', LayerState.idle);
    final Object? hours = _field(schedule, 'interval_hours');
    final bool ran = _field(schedule, 'last_started') != null;
    return LayerPosture(
      'L4',
      ran ? LayerState.active : LayerState.partial,
      figure: hours is int && hours > 0 ? '${hours}h' : null,
    );
  }

  /// L5 Mind — `incident.list`.
  ///
  /// The correlator answering at all is the layer working; the figure is how
  /// many incidents it is holding. A full page reads `20+` because twenty is
  /// all the engine was asked for, and `20` would claim the list ends there.
  factory LayerPosture.mind(Object? incidents, {required int limit}) {
    if (incidents is! List) return const LayerPosture('L5', LayerState.unknown);
    final int count = incidents.length;
    if (count == 0) return const LayerPosture('L5', LayerState.watching);
    return LayerPosture(
      'L5',
      LayerState.active,
      figure: count >= limit ? '$count+' : '$count',
    );
  }
}

/// The five layers before the engine has answered for any of them.
const List<LayerPosture> unseenLayers = <LayerPosture>[
  LayerPosture('L1', LayerState.unknown),
  LayerPosture('L2', LayerState.unknown),
  LayerPosture('L3', LayerState.unknown),
  LayerPosture('L4', LayerState.unknown),
  LayerPosture('L5', LayerState.unknown),
];

Object? _field(Object? payload, String key) =>
    payload is Map ? payload[key] : null;

/// A published boolean, or `null` when the payload never carried one — a
/// missing key and a `false` are different facts.
bool? _flag(Object? payload, String key) {
  final Object? value = _field(payload, key);
  return value is bool ? value : null;
}

int? _length(Object? value) => value is List ? value.length : null;

String? _count(int? value) =>
    value == null || value == 0 ? null : value.toString();
