import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/format/bytes.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/i18n/countries.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/notify/notification_center.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/network_models.dart';
import 'package:mics_app/providers/providers.dart';
import 'package:mics_app/widgets/widgets.dart';

// ---------- providers ----------

final connectionsProvider =
    NotifierProvider<ConnectionsNotifier, AsyncValue<List<NetworkConnection>>>(
      ConnectionsNotifier.new,
    );

class ConnectionsNotifier
    extends Notifier<AsyncValue<List<NetworkConnection>>> {
  @override
  AsyncValue<List<NetworkConnection>> build() =>
      const AsyncValue.data(<NetworkConnection>[]);

  Future<void> refresh() async {
    // Keep the table on screen while re-reading: the 5-second tick would
    // otherwise flash the loading state and drop the operator's place.
    if (!state.hasValue) state = const AsyncValue.loading();
    try {
      final res = await ref.read(engineIpcProvider).request('net.connections');
      final list = (res as List)
          .map((c) => NetworkConnection.fromJson(c as Map<String, dynamic>))
          .toList();
      state = AsyncValue.data(list);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  /// Sends the spec the engine built for one row (D-043). Returns null when the
  /// machine accepted it, or the engine's own sentence when it refused it -
  /// "needs an administrator" included, because that is a real answer and not a
  /// failure of the click.
  Future<String?> block(NetworkBlock block) async {
    try {
      await ref.read(engineIpcProvider).request('fw.wfp.block', block.toJson());
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  /// The inverse of [block]: sends the same spec to `fw.wfp.unblock`, so the
  /// undo notice the block raised can take the filter back out. Same contract
  /// as [block] — null when it happened, the engine's sentence when refused —
  /// and it re-reads the table the block moved.
  Future<String?> unblock(NetworkBlock block) async {
    try {
      await ref
          .read(engineIpcProvider)
          .request('fw.wfp.unblock', block.toJson());
      await refresh();
      return null;
    } catch (e) {
      return e.toString();
    }
  }
}

final firewallProvider = NotifierProvider<FirewallNotifier, FirewallState>(
  FirewallNotifier.new,
);

class FirewallState {
  final bool defaultDeny;
  final List<FirewallRule> rules;
  final bool loading;
  final String? error;
  const FirewallState({
    this.defaultDeny = false,
    this.rules = const [],
    this.loading = false,
    this.error,
  });
}

class FirewallNotifier extends Notifier<FirewallState> {
  @override
  FirewallState build() => const FirewallState();

  Future<void> refresh() async {
    state = FirewallState(
      defaultDeny: state.defaultDeny,
      rules: state.rules,
      loading: true,
    );
    try {
      final ipc = ref.read(engineIpcProvider);
      final denyRes = await ipc.request('fw.default_deny.status');
      final rulesRes = await ipc.request('fw.rules.list');
      state = FirewallState(
        defaultDeny:
            (denyRes as Map)['default_deny_outbound'] as bool? ?? false,
        rules: (rulesRes as List)
            .map((r) => FirewallRule.fromJson(r as Map<String, dynamic>))
            .toList(),
      );
    } catch (e) {
      state = FirewallState(error: e.toString());
    }
  }

  Future<void> toggleDefaultDeny(bool enable) async {
    try {
      await ref
          .read(engineIpcProvider)
          .request(
            enable ? 'fw.default_deny.enable' : 'fw.default_deny.disable',
          );
      await refresh();
    } catch (e) {
      state = FirewallState(
        defaultDeny: state.defaultDeny,
        rules: state.rules,
        error: e.toString(),
      );
    }
  }

  Future<void> blockCountry(String cc) async {
    try {
      await ref.read(engineIpcProvider).request('fw.country.block', {
        'country': cc,
      });
      await refresh();
    } catch (e) {
      state = FirewallState(
        defaultDeny: state.defaultDeny,
        rules: state.rules,
        error: e.toString(),
      );
    }
  }

  Future<void> removeRule(String name) async {
    try {
      await ref.read(engineIpcProvider).request('fw.rules.remove', {
        'name': name,
      });
      await refresh();
    } catch (e) {
      state = FirewallState(
        defaultDeny: state.defaultDeny,
        rules: state.rules,
        error: e.toString(),
      );
    }
  }
}

// ---------- screen ----------

class NetworkMonitorScreen extends ConsumerStatefulWidget {
  const NetworkMonitorScreen({super.key});

  @override
  ConsumerState<NetworkMonitorScreen> createState() =>
      _NetworkMonitorScreenState();
}

class _NetworkMonitorScreenState extends ConsumerState<NetworkMonitorScreen> {
  Timer? _timer;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(connectionsProvider.notifier).refresh();
      ref.read(firewallProvider.notifier).refresh();
    });
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_tab == 0) ref.read(connectionsProvider.notifier).refresh();
      // The interface table rides the same tick, and it has to: a rate is the
      // difference between two reads, so the ticker is what makes one exist.
      if (_tab == 2) ref.read(networkInterfacesProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppPage(
      titleKey: 'nav.network',
      child: Column(
        children: <Widget>[
          // The live socket table and the firewall are two views of one
          // surface, so they are a segmented switch rather than two pages.
          Align(
            alignment: AlignmentDirectional.center,
            child: SegmentedButton<int>(
              segments: <ButtonSegment<int>>[
                ButtonSegment<int>(
                  value: 0,
                  label: Text(context.tr('nav.network')),
                  icon: const Icon(FluentIcons.globe_24_regular),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(context.tr('network.firewall')),
                  icon: const Icon(FluentIcons.shield_24_regular),
                ),
                ButtonSegment<int>(
                  value: 2,
                  label: Text(context.tr('network.interfaces')),
                  icon: const Icon(FluentIcons.plug_connected_24_regular),
                ),
              ],
              selected: <int>{_tab},
              onSelectionChanged: (s) => setState(() => _tab = s.first),
            ),
          ),
          AppSpace.gapXl,
          if (_tab == 0)
            const _ConnectionsView()
          else if (_tab == 1)
            const _FirewallView()
          else
            const _InterfacesView(),
        ],
      ),
    );
  }
}

class _ConnectionsView extends ConsumerStatefulWidget {
  const _ConnectionsView();

  @override
  ConsumerState<_ConnectionsView> createState() => _ConnectionsViewState();
}

class _ConnectionsViewState extends ConsumerState<_ConnectionsView> {
  String _query = '';
  String _process = '';
  String _state = '';
  String _protocol = '';
  bool _suspiciousOnly = false;
  int _page = 0;

  /// Groups the operator folded by hand. Suspicious groups start expanded —
  /// they are the reason the screen exists — everything else starts folded,
  /// so the first paint is one row per app, not hundreds of sockets.
  final Set<String> _collapsed = <String>{};
  final Set<String> _expanded = <String>{};

  static const int _pageSize = 10;

  @override
  void initState() {
    super.initState();
    // A snapshot is fetched when the screen opens, so the list is never the
    // empty state of a live machine. It is a microtask because the provider is
    // read after the first frame, not while it is being built.
    Future.microtask(() => ref.read(connectionsProvider.notifier).refresh());
  }

  void _resetPage() => _page = 0;

  /// Confirms, then sends the engine's own block spec for this row, then says
  /// what happened. The confirmation is not decoration: the filter persists after
  /// MI CS closes, so one click must be one deliberate act with its scope on
  /// screen. A block that landed also raises an undo notice in the
  /// notification centre — the inverse call is the same spec to
  /// `fw.wfp.unblock`.
  Future<void> _block(NetworkConnection conn) async {
    final block = conn.block;
    if (block == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final blocked = context
        .tr('network.blocked')
        .replaceAll('{app}', conn.processName)
        .replaceAll('{port}', '${block.port}');
    final undoHint = context.tr('network.undoHint');
    final blockedNotice = context.tr('network.blockedNotice');
    final yes = await AppDialog.showConfirm(
      context,
      titleKey: 'network.blockTitle',
      message: context
          .tr('network.blockBody')
          .replaceAll('{app}', conn.processName)
          .replaceAll('{port}', '${block.port}'),
      confirmLabel: context.tr('network.block'),
      cancelLabel: context.tr('common.cancel'),
      danger: true,
      icon: FluentIcons.prohibited_24_regular,
    );
    if (!yes) return;
    final err = await ref.read(connectionsProvider.notifier).block(block);
    if (!mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          err == null
              ? blocked
              : context.tr('network.blockFailed').replaceAll('{reason}', err),
        ),
      ),
    );
    if (err == null) {
      await ref.read(connectionsProvider.notifier).refresh();
      ref.read(notificationCentreProvider.notifier).recordNotice(NoticeEntry(
            at: DateTime.now(),
            icon: FluentIcons.prohibited_24_regular,
            title: blockedNotice,
            body: undoHint,
            detail: '${conn.processName} · ${block.port}',
            undo: UndoAction(
              run: () => ref.read(connectionsProvider.notifier).unblock(block),
            ),
          ));
    }
  }

  bool _matches(NetworkConnection c) {
    if (_suspiciousOnly && !c.suspicious) return false;
    if (_process.isNotEmpty && c.processName != _process) return false;
    if (_state.isNotEmpty && c.state.toUpperCase() != _state) return false;
    if (_protocol.isNotEmpty && c.protocol.toUpperCase() != _protocol) {
      return false;
    }
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final haystack = '${c.processName} ${c.processPath} ${c.processId} '
            '${c.protocol} ${c.state} ${c.localAddress} ${c.remoteAddress} '
            '${c.country}'
        .toLowerCase();
    return haystack.contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(connectionsProvider);
    return async.when(
      data: (conns) {
        final suspicious = conns.where((c) => c.suspicious).toList();
        final established = conns
            .where((c) => c.state.toUpperCase() == 'ESTABLISHED')
            .length;
        final listening =
            conns.where((c) => c.state.toUpperCase() == 'LISTENING').length;
        final processes = conns.map((c) => c.processName).toSet();
        final rules = ref.watch(firewallProvider).rules.length;

        // Filter, then group by app. Identical sockets (same protocol, local,
        // remote, state, pid — the table repeats them) collapse into one row
        // with a ×N count instead of N identical cards.
        final filtered = conns.where(_matches).toList();
        final groups = <String, List<NetworkConnection>>{};
        for (final c in filtered) {
          groups.putIfAbsent(c.processName, () => <NetworkConnection>[]).add(c);
        }
        final groupNames = groups.keys.toList()
          ..sort((a, b) {
            final sa = groups[a]!.where((c) => c.suspicious).length;
            final sb = groups[b]!.where((c) => c.suspicious).length;
            if (sa != sb) return sb.compareTo(sa);
            return a.toLowerCase().compareTo(b.toLowerCase());
          });
        final pageCount =
            groupNames.isEmpty ? 1 : (groupNames.length / _pageSize).ceil();
        final page = _page.clamp(0, pageCount - 1);
        final pageGroups =
            groupNames.skip(page * _pageSize).take(_pageSize).toList();

        final states = conns.map((c) => c.state.toUpperCase()).toSet().toList()
          ..sort();
        final protocols =
            conns.map((c) => c.protocol.toUpperCase()).toSet().toList()
              ..sort();
        final processNames = processes.toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

        return Column(
          children: <Widget>[
            Row(
              children: <Widget>[
                _NetStatCard(
                  value: '${conns.length}',
                  labelKey: 'network.statConnections',
                ),
                AppSpace.gapHMd,
                _NetStatCard(
                  value: '${suspicious.length}',
                  labelKey: 'network.statSuspicious',
                  colour: suspicious.isEmpty ? null : AppColors.orange,
                ),
                AppSpace.gapHMd,
                _NetStatCard(
                  value: '$rules',
                  labelKey: 'network.statRules',
                ),
              ],
            ),
            AppSpace.gapMd,
            // The summary line: what the table holds before any filter, in
            // the operator's language, so a filtered view never passes for
            // the whole machine.
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AppText.caption(
                context
                    .tr('network.summary')
                    .replaceAll('{apps}', '${processes.length}')
                    .replaceAll('{established}', '$established')
                    .replaceAll('{listening}', '$listening')
                    .replaceAll('{shown}', '${filtered.length}')
                    .replaceAll('{total}', '${conns.length}'),
                color: AppColors.muted,
              ),
            ),
            AppSpace.gapLg,
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(
                  flex: 3,
                  child: AppSearchField(
                    hintKey: 'network.searchHint',
                    onChanged: (v) => setState(() {
                      _query = v;
                      _resetPage();
                    }),
                  ),
                ),
                AppSpace.gapHMd,
                AppButton.secondary(
                  context.tr('common.refresh'),
                  icon: FluentIcons.arrow_sync_24_regular,
                  onPressed: () =>
                      ref.read(connectionsProvider.notifier).refresh(),
                ),
              ],
            ),
            AppSpace.gapMd,
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(
                  child: AppSelect<String>(
                    labelKey: 'network.process',
                    value: _process,
                    items: <AppSelectItem<String>>[
                      AppSelectItem('', context.tr('network.allProcesses')),
                      for (final name in processNames)
                        AppSelectItem(name, name),
                    ],
                    onChanged: (v) => setState(() {
                      _process = v ?? '';
                      _resetPage();
                    }),
                  ),
                ),
                AppSpace.gapHMd,
                Expanded(
                  child: AppSelect<String>(
                    labelKey: 'network.state',
                    value: _state,
                    items: <AppSelectItem<String>>[
                      AppSelectItem('', context.tr('network.allStates')),
                      for (final s in states) AppSelectItem(s, s),
                    ],
                    onChanged: (v) => setState(() {
                      _state = v ?? '';
                      _resetPage();
                    }),
                  ),
                ),
                AppSpace.gapHMd,
                Expanded(
                  child: AppSelect<String>(
                    labelKey: 'network.protocol',
                    value: _protocol,
                    items: <AppSelectItem<String>>[
                      AppSelectItem('', context.tr('network.allProtocols')),
                      for (final p in protocols) AppSelectItem(p, p),
                    ],
                    onChanged: (v) => setState(() {
                      _protocol = v ?? '';
                      _resetPage();
                    }),
                  ),
                ),
                AppSpace.gapHMd,
                // Suspicious-only is a toggle, not a fourth dropdown.
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.xs),
                  child: AppFilterChips<bool>(
                    options: <AppFilterOption<bool>>[
                      AppFilterOption(
                          true, context.tr('network.suspiciousOnly')),
                    ],
                    selected: _suspiciousOnly ? const <bool>{true} : const {},
                    multi: true,
                    onChanged: (s) => setState(() {
                      _suspiciousOnly = s.contains(true);
                      _resetPage();
                    }),
                  ),
                ),
              ],
            ),
            AppSpace.gapLg,
            if (pageGroups.isEmpty)
              _NetEmpty(
                  labelKey: conns.isEmpty
                      ? 'network.noConnections'
                      : 'network.noMatches')
            else
              for (final name in pageGroups) ...<Widget>[
                _appGroup(name, groups[name]!),
                AppSpace.gapMd,
              ],
            if (pageCount > 1) ...<Widget>[
              AppSpace.gapSm,
              _Pager(
                page: page,
                pageCount: pageCount,
                onPage: (p) => setState(() => _page = p),
              ),
            ],
          ],
        );
      },
      loading: () => const AppLoadingState(),
      error: (e, _) => AppErrorState(
        titleKey: 'network.loadFailed',
        reason: '$e',
        retry: () => ref.read(connectionsProvider.notifier).refresh(),
        retryLabelKey: 'common.refresh',
      ),
    );
  }

  /// One app: a header row (name, pids, counts, suspicious badge, chevron)
  /// and, when expanded, its deduplicated sockets.
  Widget _appGroup(String name, List<NetworkConnection> rows) {
    final suspiciousCount = rows.where((c) => c.suspicious).length;
    final pids = rows.map((c) => c.processId).toSet().toList()..sort();
    final open = _expanded.contains(name) ||
        (suspiciousCount > 0 && !_collapsed.contains(name));
    // Dedupe identical sockets, keeping a repeat count per surviving row.
    final deduped = <String, (NetworkConnection, int)>{};
    for (final c in rows) {
      final key =
          '${c.protocol}|${c.localAddress}|${c.remoteAddress}|${c.state}|${c.processId}';
      final seen = deduped[key];
      deduped[key] = seen == null ? (c, 1) : (seen.$1, seen.$2 + 1);
    }
    final sockets = deduped.values.toList()
      ..sort((a, b) {
        if (a.$1.suspicious != b.$1.suspicious) {
          return a.$1.suspicious ? -1 : 1;
        }
        return a.$1.remoteAddress.compareTo(b.$1.remoteAddress);
      });

    return Column(
      children: <Widget>[
        Material(
          color: _tileGround,
          clipBehavior: Clip.antiAlias,
          shape: const RoundedRectangleBorder(
            borderRadius: AppRadius.borderXxl,
          ),
          child: InkWell(
            onTap: () => setState(() {
              if (open) {
                _expanded.remove(name);
                _collapsed.add(name);
              } else {
                _collapsed.remove(name);
                _expanded.add(name);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.xl,
                vertical: AppSpace.lg,
              ),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: suspiciousCount > 0
                          ? AppColors.orange
                          : AppColors.green,
                      shape: BoxShape.circle,
                    ),
                  ),
                  AppSpace.gapHLg,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          name,
                          style: context.textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          context
                              .tr('network.groupMeta')
                              .replaceAll('{count}', '${rows.length}')
                              .replaceAll(
                                  '{pids}', pids.map((p) => '$p').join(', ')),
                          style: AppTheme.mono(
                            size: AppTypography.caption,
                            color: AppColors.muted,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  if (suspiciousCount > 0) ...<Widget>[
                    AppBadge(
                      label: context
                          .tr('network.suspicious')
                          .replaceAll('{count}', '$suspiciousCount'),
                      tone: AppBadgeTone.warning,
                    ),
                    AppSpace.gapHMd,
                  ],
                  Icon(
                    open ? FluentIcons.chevron_down_24_regular : FluentIcons.chevron_right_24_regular,
                    size: AppIconSize.sm,
                    color: AppColors.muted,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (open)
          for (final (c, repeats) in sockets) ...<Widget>[
            AppSpace.gapSm,
            Padding(
              padding: const EdgeInsetsDirectional.only(start: AppSpace.xxl),
              child: _NetRowCard(
                dot: c.suspicious
                    ? AppColors.orange
                    : c.state.toUpperCase() == 'ESTABLISHED'
                        ? AppColors.green
                        : AppColors.muted,
                title:
                    '${c.protocol} · ${c.localAddress} → ${c.remoteAddress}'
                    '${repeats > 1 ? '  ×$repeats' : ''}',
                subtitle: c.country.isEmpty
                    ? '${c.processName} (${c.processId})'
                    : '${c.processName} (${c.processId}) · ${c.country}',
                subtitleColour:
                    c.suspicious ? AppColors.orange : AppColors.muted,
                end: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      c.state.toUpperCase(),
                      style: context.textTheme.titleSmall!
                          .copyWith(color: AppColors.muted),
                    ),
                    AppSpace.gapHMd,
                    if (c.block != null)
                      AppIconAction(
                        icon: FluentIcons.prohibited_24_regular,
                        color: AppColors.orange,
                        tooltip: context.tr('network.block'),
                        onPressed: () => _block(c),
                      )
                    else
                      Tooltip(
                        message: context.tr('network.noBlock'),
                        child: Icon(
                          FluentIcons.prohibited_24_regular,
                          size: AppIconSize.sm,
                          color: AppColors.border,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
      ],
    );
  }
}

/// Previous / page x of y / next, in the standard button size.
class _Pager extends StatelessWidget {
  const _Pager({
    required this.page,
    required this.pageCount,
    required this.onPage,
  });

  final int page;
  final int pageCount;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        AppButton.secondary(
          context.tr('common.previous'),
          icon: FluentIcons.chevron_left_24_regular,
          onPressed: page > 0 ? () => onPage(page - 1) : null,
        ),
        AppSpace.gapHMd,
        AppText.caption(
          context
              .tr('common.pageOf')
              .replaceAll('{page}', '${page + 1}')
              .replaceAll('{pages}', '$pageCount'),
          color: AppColors.muted,
        ),
        AppSpace.gapHMd,
        AppButton.secondary(
          context.tr('common.next'),
          icon: FluentIcons.chevron_right_24_regular,
          onPressed: page < pageCount - 1 ? () => onPage(page + 1) : null,
        ),
      ],
    );
  }
}

class _FirewallView extends ConsumerWidget {
  const _FirewallView();

  /// Removing a rule is irreversible from here — the traffic it blocked can
  /// flow again the moment Windows drops it — so it confirms and names the
  /// rule it is about to remove.
  Future<void> _removeRule(BuildContext context, WidgetRef ref, String name) async {
    final yes = await AppDialog.showConfirm(
      context,
      titleKey: 'network.ruleRemoveTitle',
      message: context.tr('network.ruleRemoveBody').replaceAll('{name}', name),
      confirmLabel: context.tr('common.remove'),
      cancelLabel: context.tr('common.cancel'),
      danger: true,
      icon: FluentIcons.delete_24_regular,
    );
    if (!yes || !context.mounted) return;
    await ref.read(firewallProvider.notifier).removeRule(name);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fw = ref.watch(firewallProvider);
    return Column(
      children: <Widget>[
        if (fw.error != null) ...<Widget>[
          AppInlineNotice(message: fw.error!, tone: AppNoticeTone.error),
          AppSpace.gapXl,
        ],
        Material(
          color: _tileGround,
          clipBehavior: Clip.antiAlias,
          shape: const RoundedRectangleBorder(
            borderRadius: AppRadius.borderXxl,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: AppSwitchRow(
              labelKey: 'network.defaultDeny',
              captionKey: fw.defaultDeny
                  ? 'network.defaultDenyOn'
                  : 'network.defaultDenyOff',
              value: fw.defaultDeny,
              enabled: !fw.loading,
              onChanged: (v) =>
                  ref.read(firewallProvider.notifier).toggleDefaultDeny(v),
            ),
          ),
        ),
        AppSpace.gapLg,
        const _CountryBlockCard(),
        AppSpace.gapXl,
        AppSectionHeader(
          title: context
              .tr('network.rules')
              .replaceAll('{count}', '${fw.rules.length}'),
          action: AppButton.secondary(
            context.tr('common.refresh'),
            icon: FluentIcons.arrow_sync_24_regular,
            onPressed: () => ref.read(firewallProvider.notifier).refresh(),
          ),
        ),
        AppSpace.gapMd,
        if (fw.rules.isEmpty)
          _NetEmpty(labelKey: 'network.noRules')
        else
          for (final r in fw.rules) ...<Widget>[
            _NetRowCard(
              dot: r.action == 'Block' ? AppColors.red : AppColors.green,
              title: r.name,
              subtitle:
                  '${r.direction}  ·  ${r.remoteIp.isEmpty ? context.tr('network.any') : r.remoteIp}',
              end: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AppBadge(
                    label: r.action,
                    tone: r.action == 'Block'
                        ? AppBadgeTone.error
                        : AppBadgeTone.success,
                  ),
                  AppSpace.gapHMd,
                  AppIconAction(
                    icon: FluentIcons.delete_24_regular,
                    color: AppColors.muted,
                    tooltip: context.tr('common.remove'),
                    onPressed: () => _removeRule(context, ref, r.name),
                  ),
                ],
              ),
            ),
            AppSpace.gapMd,
          ],
      ],
    );
  }
}

/// The adapter table: what Windows reports per interface, and the rate the last
/// two reads of that table imply.
///
/// The counters are the engine's own facts and are always there. The rate is
/// derived here, from two reads and the clock between them (D-066), so a first
/// read has no rate at all - the cell says so rather than showing zero.
class _InterfacesView extends ConsumerStatefulWidget {
  const _InterfacesView();

  @override
  ConsumerState<_InterfacesView> createState() => _InterfacesViewState();
}

class _InterfacesViewState extends ConsumerState<_InterfacesView> {
  bool _virtualOpen = false;
  int _page = 0;
  static const int _pageSize = 10;

  /// Parts of a name or a description that make an adapter a virtual one.
  ///
  /// The table the engine reads carries a name and a description, not the media
  /// type, so this is a reading of the name and nothing more: it labels a row on
  /// screen, and no rule is ever built from it. The day the engine publishes the
  /// media type, that becomes the answer and this list goes.
  static const List<String> _virtualMarkers = <String>[
    'vethernet',
    'hyper-v',
    'virtual',
    'vmware',
    'virtualbox',
    'npcap',
    'tap-',
    'tun',
    'wireguard',
    'openvpn',
    'tailscale',
    'zerotier',
    'wan miniport',
    'bluetooth',
    'teredo',
    'isatap',
  ];

  @override
  void initState() {
    super.initState();
    // The first read is what lets a second one produce a rate, so it is asked
    // for as the view opens; the screen's ticker asks again from there.
    Future.microtask(
      () => ref.read(networkInterfacesProvider.notifier).refresh(),
    );
  }

  bool _looksVirtual(NetworkInterfaceCounters row) {
    // The engine marks the loopback adapter itself, and it belongs to no virtual
    // machine; the markers below would only blur two different facts.
    if (row.loopback) return false;
    final haystack = '${row.name} ${row.description}'.toLowerCase();
    return _virtualMarkers.any(haystack.contains);
  }

  /// One badge, because a column is narrow: what the adapter is beats how it is
  /// doing, and both would be a second line under a name that is already long.
  Widget _stateCell(NetworkInterfaceCounters row) {
    if (row.loopback) {
      return AppBadge.info(context.tr('network.interfaceLoopback'));
    }
    if (_looksVirtual(row)) {
      return AppBadge.neutral(context.tr('network.interfaceVirtual'));
    }
    return row.operational
        ? AppBadge.success(context.tr('network.interfaceUp'))
        : AppBadge.neutral(context.tr('network.interfaceDown'));
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(networkInterfacesProvider);
    if (state.interfaces.isEmpty) {
      if (state.loading) return const AppLoadingState();
      if (state.error != null) {
        return AppErrorState(
          titleKey: 'network.interfaceLoadFailed',
          reason: state.error!,
          retry: () => ref.read(networkInterfacesProvider.notifier).refresh(),
          retryLabelKey: 'common.refresh',
        );
      }
    }
    // The adapter table repeats rows (same name + description, once per
    // binding); collapse them, keeping the row with the largest counters.
    final byAdapter = <String, NetworkInterfaceCounters>{};
    for (final row in state.interfaces) {
      final key = '${row.name}|${row.description}';
      final seen = byAdapter[key];
      if (seen == null ||
          row.receivedBytes + row.sentBytes >
              seen.receivedBytes + seen.sentBytes) {
        byAdapter[key] = row;
      }
    }
    final adapters = byAdapter.values.toList();
    final physical = adapters
        .where((row) => !row.loopback && !_looksVirtual(row))
        .toList();
    final virtual = adapters
        .where((row) => row.loopback || _looksVirtual(row))
        .toList();
    final up = adapters.where((row) => row.operational).length;
    final pageCount =
        physical.isEmpty ? 1 : (physical.length / _pageSize).ceil();
    final page = _page.clamp(0, pageCount - 1);
    final pagePhysical =
        physical.skip(page * _pageSize).take(_pageSize).toList();

    Widget rowCard(NetworkInterfaceCounters row) {
      final rate = state.throughput[row.name];
      final rateText = rate == null
          ? context.tr('network.interfaceUnknown')
          : '↓ ${formatBitsPerSecond(rate.receivedBytesPerSecond * 8)}'
              '  ↑ ${formatBitsPerSecond(rate.sentBytesPerSecond * 8)}';
      return _NetRowCard(
        dot: row.operational ? AppColors.green : AppColors.muted,
        title: row.name.isEmpty
            ? context.tr('network.interfaceUnknown')
            : row.name,
        subtitle: '${formatLinkSpeed(row.linkSpeedBps) ?? context.tr('network.interfaceUnknown')}'
            '  ·  $rateText'
            '  ·  ↓ ${formatBytes(row.receivedBytes)}'
            '  ↑ ${formatBytes(row.sentBytes)}',
        end: _stateCell(row),
      );
    }

    return Column(
      children: <Widget>[
        // A failed read keeps the table that is already on screen, so the
        // sentence sits above it rather than replacing it.
        if (state.error != null) ...<Widget>[
          AppInlineNotice(message: state.error!, tone: AppNoticeTone.error),
          AppSpace.gapLg,
        ],
        AppSectionHeader(
          title: context.tr('network.interfaces'),
          action: AppButton.secondary(
            context.tr('common.refresh'),
            icon: FluentIcons.arrow_sync_24_regular,
            onPressed: () =>
                ref.read(networkInterfacesProvider.notifier).refresh(),
          ),
        ),
        AppSpace.gapSm,
        AppText.caption(
          context.tr('network.interfaceCaption'),
          color: AppColors.muted,
        ),
        AppSpace.gapXs,
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: AppText.caption(
            context
                .tr('network.interfaceSummary')
                .replaceAll('{total}', '${adapters.length}')
                .replaceAll('{physical}', '${physical.length}')
                .replaceAll('{virtual}', '${virtual.length}')
                .replaceAll('{up}', '$up'),
            color: AppColors.muted,
          ),
        ),
        AppSpace.gapLg,
        if (state.interfaces.isEmpty)
          _NetEmpty(labelKey: 'network.noInterfaces')
        else ...<Widget>[
          // Physical adapters first (interfaces-dark / interfaces-light);
          // the virtual pile stays collapsed until asked for.
          Text(
            context.tr('network.physical'),
            style: context.textTheme.titleMedium!
                .copyWith(color: AppColors.cyan),
          ),
          AppSpace.gapMd,
          for (final row in pagePhysical) ...<Widget>[
            rowCard(row),
            AppSpace.gapMd,
          ],
          if (pageCount > 1) ...<Widget>[
            _Pager(
              page: page,
              pageCount: pageCount,
              onPage: (p) => setState(() => _page = p),
            ),
            AppSpace.gapMd,
          ],
          if (virtual.isNotEmpty) ...<Widget>[
            AppSpace.gapSm,
            InkWell(
              onTap: () => setState(() => _virtualOpen = !_virtualOpen),
              borderRadius: AppRadius.borderMd,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
                child: Row(
                  children: <Widget>[
                    Text(
                      context
                          .tr('network.virtualCount')
                          .replaceAll('{count}', '${virtual.length}'),
                      style: context.textTheme.titleMedium!
                          .copyWith(color: AppColors.muted),
                    ),
                    AppSpace.gapHMd,
                    Icon(
                      _virtualOpen
                          ? FluentIcons.chevron_down_24_regular
                          : FluentIcons.chevron_right_24_regular,
                      size: AppIconSize.sm,
                      color: AppColors.muted,
                    ),
                  ],
                ),
              ),
            ),
            if (_virtualOpen)
              for (final row in virtual) ...<Widget>[
                rowCard(row),
                AppSpace.gapMd,
              ],
          ],
        ],
      ],
    );
  }
}

/// The tile ground every card on this screen shares.
Color get _tileGround =>
    AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken;

class _NetStatCard extends StatelessWidget {
  const _NetStatCard({required this.value, required this.labelKey, this.colour});

  final String value;
  final String labelKey;
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: _tileGround,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: AppRadius.borderXxl,
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                value,
                style: context.textTheme.displayMedium!.copyWith(
                  color: colour,
                  fontWeight: FontWeight.w800,
                ),
              ),
              AppSpace.gapSm,
              Text(
                context.tr(labelKey),
                style: context.textTheme.bodyMedium!
                    .copyWith(color: AppColors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row card: status dot, bold title, muted machine line, end slot.
class _NetRowCard extends StatelessWidget {
  const _NetRowCard({
    required this.dot,
    required this.title,
    required this.subtitle,
    this.subtitleColour,
    this.end,
  });

  final Color dot;
  final String title;
  final String subtitle;
  final Color? subtitleColour;
  final Widget? end;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _tileGround,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xl,
          vertical: AppSpace.lg,
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            AppSpace.gapHLg,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: context.textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    subtitle,
                    style: AppTheme.mono(
                      size: AppTypography.caption,
                      color: subtitleColour ?? AppColors.muted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (end != null) ...<Widget>[AppSpace.gapHMd, end!],
          ],
        ),
      ),
    );
  }
}

class _NetEmpty extends StatelessWidget {
  const _NetEmpty({required this.labelKey});
  final String labelKey;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _tileGround,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xxxl),
        child: Text(
          context.tr(labelKey),
          style:
              context.textTheme.bodyMedium!.copyWith(color: AppColors.muted),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

/// Block a country: a searchable picker over the full ISO list. Names show
/// only in the app's selected language; the code stays visible because the
/// engine's blocklist file is named by it.
class _CountryBlockCard extends ConsumerStatefulWidget {
  const _CountryBlockCard();

  @override
  ConsumerState<_CountryBlockCard> createState() => _CountryBlockCardState();
}

class _CountryBlockCardState extends ConsumerState<_CountryBlockCard> {
  CountryName? _selected;

  String _name(CountryName c, bool arabic) => arabic ? c.ar : c.en;

  Future<void> _pick(bool arabic) async {
    final picked = await showDialog<CountryName>(
      context: context,
      builder: (context) => _CountryPickerDialog(arabic: arabic),
    );
    if (picked != null && mounted) setState(() => _selected = picked);
  }

  @override
  Widget build(BuildContext context) {
    final arabic = ref.watch(localeProvider) == AppLang.ar;
    final selected = _selected;
    return Material(
      color: _tileGround,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: AppRadius.borderXxl,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Row(
          children: <Widget>[
            Icon(
              FluentIcons.globe_prohibited_24_regular,
              size: AppIconSize.sm,
              color: AppColors.cyan,
            ),
            AppSpace.gapHMd,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  AppText.subtitle(context.tr('network.blockCountry')),
                  AppSpace.gapXs,
                  AppText.caption(context.tr('network.blockCountryHint')),
                ],
              ),
            ),
            AppSpace.gapHMd,
            AppButton.secondary(
              selected == null
                  ? context.tr('network.pickCountry')
                  : '${_name(selected, arabic)} (${selected.code})',
              icon: FluentIcons.caret_down_24_regular,
              onPressed: () => _pick(arabic),
            ),
            AppSpace.gapHMd,
            AppButton.primary(
              context.tr('network.blockCountryButton'),
              icon: FluentIcons.prohibited_24_regular,
              onPressed: selected == null
                  ? null
                  : () => ref
                        .read(firewallProvider.notifier)
                        .blockCountry(selected.code),
            ),
          ],
        ),
      ),
    );
  }
}

class _CountryPickerDialog extends StatefulWidget {
  const _CountryPickerDialog({required this.arabic});
  final bool arabic;

  @override
  State<_CountryPickerDialog> createState() => _CountryPickerDialogState();
}

class _CountryPickerDialogState extends State<_CountryPickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final arabic = widget.arabic;
    String nameOf(CountryName c) => arabic ? c.ar : c.en;
    final query = _query.trim().toLowerCase();
    final shown =
        kCountries
            .where(
              (c) =>
                  query.isEmpty ||
                  nameOf(c).toLowerCase().contains(query) ||
                  c.code.toLowerCase() == query,
            )
            .toList()
          ..sort((a, b) => nameOf(a).compareTo(nameOf(b)));
    return AlertDialog(
      title: Text(context.tr('network.pickCountry')),
      content: SizedBox(
        width: 420,
        height: 480,
        child: Column(
          children: <Widget>[
            AppTextField(
              hintKey: 'network.searchCountry',
              onChanged: (v) => setState(() => _query = v),
            ),
            AppSpace.gapMd,
            Expanded(
              child: ListView.builder(
                itemCount: shown.length,
                itemBuilder: (context, i) {
                  final c = shown[i];
                  return ListTile(
                    dense: true,
                    title: Text(nameOf(c)),
                    trailing: Text(
                      c.code,
                      style: AppTheme.mono(
                        size: AppTypography.caption,
                        color: AppColors.muted,
                      ),
                    ),
                    onTap: () => Navigator.of(context).pop(c),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        AppButton.ghost(
          context.tr('common.cancel'),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
