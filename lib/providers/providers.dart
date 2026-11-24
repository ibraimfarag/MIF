import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/models/audit_models.dart';
import 'package:mics_app/models/layer_models.dart';

/// Full audit state: not-run / loading / ready / error.
class AuditState {
  final AuditReport? report;
  final bool loading;
  final String? error;

  const AuditState({this.report, this.loading = false, this.error});
}

class AuditNotifier extends Notifier<AuditState> {
  @override
  AuditState build() {
    ref.watch(engineIpcProvider);
    return const AuditState();
  }

  EngineIpc get _ipc => ref.read(engineIpcProvider);

  /// Runs the audit.
  ///
  /// [sections] asks for a subset of the engine's checks (unknown names are
  /// refused by the engine, never ignored). [merge] re-reads those sections *on
  /// top of the last full audit*: the engine keeps the base, so the report stays
  /// complete and its score comparable. That is what a fix uses — one section in
  /// milliseconds instead of the whole sweep.
  Future<void> runAudit({List<String>? sections, bool merge = false}) =>
      _run(sections: sections, merge: merge, fallbackToFull: merge);

  /// Re-checks the audit section a hardening action changes, so the finding and
  /// the score stop claiming the machine is in its previous state. An action the
  /// engine has no section for falls back to the full audit.
  Future<void> refreshAfterFix(String actionId) {
    final section = auditSectionForHardeningAction[actionId];
    return runAudit(
        sections: section == null ? null : [section], merge: section != null);
  }

  Future<void> _run({
    List<String>? sections,
    bool merge = false,
    bool fallbackToFull = false,
  }) async {
    if (state.loading) return;
    state = AuditState(loading: true, report: state.report);
    final params = <String, dynamic>{
      'sections': ?sections,
      if (merge) 'merge': true,
    };
    try {
      final result = await _ipc.request(
          'audit.run', params.isEmpty ? null : params);
      state = AuditState(report: AuditReport.fromJson(result));
    } catch (e) {
      if (fallbackToFull) {
        // The engine refuses a merge with no full audit behind it (a partial
        // report is not a base). The caller asked for a re-check, so take the
        // full sweep rather than surfacing an error nobody can act on.
        state = AuditState(report: state.report);
        await _run();
        return;
      }
      state = AuditState(report: state.report, error: e.toString());
    }
  }
}

final auditProvider =
    NotifierProvider<AuditNotifier, AuditState>(AuditNotifier.new);

/// One read of every layer's own status call, as the hero's plates show them.
///
/// Each layer is asked its *own* question — the firewall's default policy, the
/// blocklist, the guard loop, the scan schedule, the incident list — and a call
/// that fails leaves that one layer unknown instead of blanking the block: a
/// layer the engine will not answer for is a fact about that layer. Nothing
/// here is derived from the audit report, so the five words keep meaning the
/// same thing whether or not an audit has been run.
class LayerPostureState {
  const LayerPostureState({this.layers = unseenLayers, this.fetched = false});

  /// Always five, L1 first.
  final List<LayerPosture> layers;

  /// Whether the engine has answered at least one read yet.
  final bool fetched;

  /// Whether any layer is still waiting on an answer.
  bool get anyUnknown =>
      layers.any((LayerPosture l) => l.state == LayerState.unknown);
}

/// How many incidents one read asks for. A full page reads `20+`, because
/// twenty is all the engine was asked for.
const int incidentPage = 20;

class LayerPostureNotifier extends Notifier<LayerPostureState> {
  @override
  LayerPostureState build() {
    ref.watch(engineIpcProvider);
    return const LayerPostureState();
  }

  EngineIpc get _ipc => ref.read(engineIpcProvider);

  /// Asks the five questions. A failure is per call: the layer whose own status
  /// call failed reads unknown, and the other four still report. So one dead
  /// method can not take the whole block down with it.
  Future<void> refresh() async {
    final List<Object?> answers = await Future.wait<Object?>(
      <Future<Object?>>[
        _ask('fw.default_deny.status'),
        _ask('fw.rules.list'),
        _ask('ids.status'),
        _ask('guard.status'),
        _ask('scan.schedule'),
        _ask('incident.list', <String, dynamic>{'limit': incidentPage}),
      ],
    );
    state = LayerPostureState(
      fetched: true,
      layers: <LayerPosture>[
        LayerPosture.networkGate(
          firewall: answers[0],
          rules: answers[1],
          hosts: answers[2],
        ),
        LayerPosture.attackRadar(answers[2]),
        LayerPosture.response(answers[3]),
        LayerPosture.fileEngines(answers[4]),
        LayerPosture.mind(answers[5], limit: incidentPage),
      ],
    );
  }

  /// The engine's answer, or `null` when it did not give one.
  ///
  /// The client answers every failure with an `EngineException` — a JSON-RPC
  /// error, a dropped pipe, a timeout — and every success with a result, so
  /// `null` here means exactly "no answer". That includes a build that predates
  /// the method, which answers `-32601`; that is why the caller's word for it is
  /// unknown and not idle.
  Future<Object?> _ask(String method, [Map<String, dynamic>? params]) async {
    try {
      return await _ipc.request(method, params);
    } catch (_) {
      return null;
    }
  }
}

final layerPostureProvider =
    NotifierProvider<LayerPostureNotifier, LayerPostureState>(
        LayerPostureNotifier.new);

/// Engine connection state surfaced in the top bar.
final engineStateProvider = StreamProvider<EngineState>((ref) {
  final ipc = ref.watch(engineIpcProvider);
  // Kick off the first connection attempt eagerly.
  ipc.ensureRunning();
  return ipc.statusStream;
});
