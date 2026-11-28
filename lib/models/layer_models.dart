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
/// word, plus real readings only where the engine really published them.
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

/// One measured reading a layer publishes beside its state word.
///
/// [value] is a figure already formatted for a plate (`2`, `24h`, `20+`);
/// [valueKey] is the pack key for a word value (`managed`, `ran`) — a fact the
/// engine publishes as a boolean, which a count cannot carry. The two never
/// travel together: a count is a count and a word is a word.
class LayerMetric {
  const LayerMetric(this.labelKey, {this.value, this.valueKey})
      : assert(
          value != null || valueKey != null,
          'a metric needs the figure it measured or the word for its state',
        ),
        assert(
          value == null || valueKey == null,
          'a metric is either a figure or a word, not both',
        );

  /// The pack key that names what the metric reads (`layer.rules`).
  final String labelKey;

  /// The measured figure, already formatted. A `0` here is real: the call
  /// succeeded and counted none, and printing it claims a measurement that
  /// actually happened.
  final String? value;

  /// The pack key for the word value, resolved by the widget that draws it.
  final String? valueKey;
}

/// One layer's state, read from the one status call that layer is named for.
class LayerPosture {
  const LayerPosture(this.id, this.state, {this.metrics = const <LayerMetric>[]});

  /// `L1` … `L5`.
  final String id;

  /// Which of the five words this layer earns.
  final LayerState state;

  /// The readings this layer published, in the order the card prints them.
  ///
  /// Every entry is a fact the engine returned — a count, an interval, a
  /// boolean's word. `metrics` is empty for a layer the engine did not answer
  /// for and for one that published nothing to read, and the state word covers
  /// both; a card with no figures shows no number rather than one nobody
  /// measured.
  final List<LayerMetric> metrics;

  /// The word's own tone, as the plate draws it: full for active, a step under
  /// for watching, half for partial, a sliver for idle, and `null` for unknown.
  ///
  /// It is a band, not a measurement — the engine never published a percentage,
  /// and nothing prints one off it any more. It decides the *colour* a layer's
  /// state is drawn in and nothing else.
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
    return LayerPosture(
      'L1',
      state,
      metrics: <LayerMetric>[
        // Zero stays unprinted here: `fw.rules.list` is read the way the guard's
        // rules are, and an empty answer could be a failed read wearing a list.
        // The gate's state word carries the "none" case (see L3).
        if (ruleCount != null && ruleCount > 0)
          LayerMetric('layer.rules', value: '$ruleCount'),
        if (hostsManaged != null)
          LayerMetric(
            'layer.hosts',
            valueKey:
                hostsManaged ? 'layer.hostsManaged' : 'layer.hostsUnmanaged',
          ),
      ],
    );
  }

  /// L2 Attack Radar — `ids.status`.
  ///
  /// The radar's reading is what it has blocked. With an empty list it is
  /// watching — and `0` is printed, because the call succeeded and counted
  /// none: a measured zero is a reading, not a hole. Only a payload without the
  /// list (a failed read, a build that predates the call) is unknown.
  factory LayerPosture.attackRadar(Object? ids) {
    final int? blocked = _length(_field(ids, 'blocked_domains'));
    if (blocked == null) return const LayerPosture('L2', LayerState.unknown);
    return LayerPosture(
      'L2',
      blocked > 0 ? LayerState.active : LayerState.watching,
      metrics: <LayerMetric>[LayerMetric('layer.blocked', value: '$blocked')],
    );
  }

  /// L3 Response — `guard.status`.
  ///
  /// Running with kernel events (ETW) is the shape the response loop is meant
  /// to hold; running without them is the slower path, still a live layer. A
  /// stopped guard publishes no readings — its word says idle and there is
  /// nothing on the card to number.
  factory LayerPosture.response(Object? guard) {
    final bool? running = _flag(guard, 'running');
    if (running == null) return const LayerPosture('L3', LayerState.unknown);
    if (!running) return const LayerPosture('L3', LayerState.idle);
    final LayerState state = _flag(guard, 'etw_active') == true
        ? LayerState.active
        : LayerState.partial;
    final int? ruleCount = _length(_field(guard, 'rules'));
    final bool? etw = _flag(guard, 'etw_active');
    return LayerPosture(
      'L3',
      state,
      metrics: <LayerMetric>[
        // Zero stays unprinted: `load_rules().unwrap_or_default()` turns a
        // failed read into an empty list, and a `0` here could be that failure
        // wearing a count. The state word carries the none case.
        if (ruleCount != null && ruleCount > 0)
          LayerMetric('layer.rules', value: '$ruleCount'),
        if (etw != null)
          LayerMetric('layer.etw', valueKey: etw ? 'layer.etwOn' : 'layer.etwOff'),
      ],
    );
  }

  /// L4 File Engines — `scan.schedule`.
  ///
  /// A build that predates the call answers `-32601`, which arrives here as a
  /// failed read and reads unknown rather than "off" — not knowing is not the
  /// same as knowing it is stopped. The last-run reading is the engine's own
  /// field's presence — ran, or never ran — and no wall-clock age, which the
  /// card cannot format honestly in both languages.
  factory LayerPosture.fileEngines(Object? schedule) {
    final bool? enabled = _flag(schedule, 'enabled');
    if (enabled == null) return const LayerPosture('L4', LayerState.unknown);
    if (!enabled) return const LayerPosture('L4', LayerState.idle);
    final Object? hours = _field(schedule, 'interval_hours');
    final bool ran = _field(schedule, 'last_started') != null;
    return LayerPosture(
      'L4',
      ran ? LayerState.active : LayerState.partial,
      metrics: <LayerMetric>[
        if (hours is int && hours > 0)
          LayerMetric('layer.interval', value: '${hours}h'),
        LayerMetric(
          'layer.lastRun',
          valueKey: ran ? 'layer.ran' : 'layer.neverRan',
        ),
      ],
    );
  }

  /// L5 Mind — `incident.list`.
  ///
  /// The correlator answering at all is the layer working; the reading is how
  /// many incidents it is holding. An empty list the engine returned is a
  /// measured zero and prints `0`; a full page reads `20+` because twenty is
  /// all the engine was asked for, and `20` would claim the list ends there.
  factory LayerPosture.mind(Object? incidents, {required int limit}) {
    if (incidents is! List) return const LayerPosture('L5', LayerState.unknown);
    final int count = incidents.length;
    if (count == 0) {
      return const LayerPosture(
        'L5',
        LayerState.watching,
        metrics: <LayerMetric>[LayerMetric('layer.incidents', value: '0')],
      );
    }
    return LayerPosture(
      'L5',
      LayerState.active,
      metrics: <LayerMetric>[
        LayerMetric(
          'layer.incidents',
          value: count >= limit ? '$count+' : '$count',
        ),
      ],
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
