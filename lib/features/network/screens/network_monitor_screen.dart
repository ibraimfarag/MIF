import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/format/bytes.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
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
    state = const AsyncValue.loading();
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
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
                  icon: const Icon(Icons.lan),
                ),
                ButtonSegment<int>(
                  value: 1,
                  label: Text(context.tr('network.firewall')),
                  icon: const Icon(Icons.security),
                ),
                ButtonSegment<int>(
                  value: 2,
                  label: Text(context.tr('network.interfaces')),
                  icon: const Icon(Icons.settings_ethernet),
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
  @override
  void initState() {
    super.initState();
    // A snapshot is fetched when the screen opens, so the list is never the
    // empty state of a live machine. It is a microtask because the provider is
    // read after the first frame, not while it is being built.
    Future.microtask(() => ref.read(connectionsProvider.notifier).refresh());
  }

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
      icon: Icons.block,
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
            icon: Icons.block,
            title: blocked,
            body: undoHint,
            undo: UndoAction(
              run: () => ref.read(connectionsProvider.notifier).unblock(block),
            ),
          ));
    }
  }

  /// A machine value in the mono face at the caption step: a protocol or an
  /// address. The type token supplies the size; nothing here is a number.
  Widget _mono(String text, Color color) => Text(
    text,
    style: AppTheme.mono(size: AppTypography.caption, color: color),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(connectionsProvider);
    return async.when(
      data: (conns) {
        final suspicious = conns.where((c) => c.suspicious).toList();
        final shown = <NetworkConnection>[
          ...suspicious.take(20),
          ...conns.where((c) => !c.suspicious).take(300),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AppSectionHeader(
              title: context
                  .tr('network.connections')
                  .replaceAll('{count}', '${conns.length}'),
              action: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (suspicious.isNotEmpty) ...<Widget>[
                    AppBadge.warning(
                      context
                          .tr('network.suspicious')
                          .replaceAll('{count}', '${suspicious.length}'),
                    ),
                    AppSpace.gapHLg,
                  ],
                  AppButton.secondary(
                    context.tr('common.refresh'),
                    icon: Icons.refresh,
                    onPressed: () =>
                        ref.read(connectionsProvider.notifier).refresh(),
                  ),
                ],
              ),
            ),
            AppSpace.gapMd,
            AppTable(
              columns: <AppColumn>[
                AppColumn(
                  context.tr('network.protocol'),
                  fixedWidth: AppSpace.giant,
                ),
                AppColumn(context.tr('network.local'), flex: 3),
                AppColumn(context.tr('network.remote'), flex: 3),
                AppColumn(context.tr('network.state')),
                AppColumn(context.tr('network.process'), flex: 2),
                AppColumn('', fixedWidth: AppSpace.giant),
              ],
              emptyLabelKey: 'network.noConnections',
              rows: <List<AppTableCell>>[
                for (final c in shown)
                  <AppTableCell>[
                    AppTableCell.custom(_mono(c.protocol, AppColors.cyan)),
                    AppTableCell.custom(_mono(c.localAddress, AppColors.text)),
                    AppTableCell.custom(
                      _mono(
                        c.remoteAddress,
                        c.suspicious ? AppColors.orange : AppColors.muted,
                      ),
                    ),
                    AppTableCell.custom(
                      AppText.caption(c.state, color: AppColors.muted),
                    ),
                    AppTableCell.custom(
                      AppText.caption(
                        '${c.processName} (${c.processId})',
                        color: AppColors.text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    // One click to a persistent filter - only for rows that can
                    // become one (the engine derives the spec, and answers null
                    // when it cannot). A row that cannot shows the reason
                    // instead of a button that fails.
                    AppTableCell.actions(<Widget>[
                      if (c.block != null)
                        AppIconAction(
                          icon: Icons.block,
                          color: AppColors.orange,
                          tooltip: context.tr('network.block'),
                          onPressed: () => _block(c),
                        )
                      else
                        Tooltip(
                          message: context.tr('network.noBlock'),
                          child: Icon(
                            Icons.block,
                            size: AppIconSize.sm,
                            color: AppColors.border,
                          ),
                        ),
                    ]),
                  ],
              ],
            ),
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
}

class _FirewallView extends ConsumerWidget {
  const _FirewallView();

  /// A machine value in the mono face at the caption step; see
  /// [_ConnectionsViewState._mono].
  Widget _mono(String text, Color color) => Text(
    text,
    style: AppTheme.mono(size: AppTypography.caption, color: color),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );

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
      icon: Icons.delete_outline,
    );
    if (!yes || !context.mounted) return;
    await ref.read(firewallProvider.notifier).removeRule(name);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fw = ref.watch(firewallProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (fw.error != null) ...<Widget>[
          AppInlineNotice(message: fw.error!, tone: AppNoticeTone.error),
          AppSpace.gapXl,
        ],
        AppCard(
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
        AppSpace.gapLg,
        AppCard(
          child: Row(
            children: <Widget>[
              Icon(
                Icons.public_off,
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
              SizedBox(
                width: AppSpace.giant * 2,
                child: AppTextField(
                  hintKey: 'network.countryHint',
                  onSubmitted: (cc) => ref
                      .read(firewallProvider.notifier)
                      .blockCountry(cc.trim()),
                ),
              ),
            ],
          ),
        ),
        AppSpace.gapXl,
        AppSectionHeader(
          title: context
              .tr('network.rules')
              .replaceAll('{count}', '${fw.rules.length}'),
          action: AppButton.secondary(
            context.tr('common.refresh'),
            icon: Icons.refresh,
            onPressed: () => ref.read(firewallProvider.notifier).refresh(),
          ),
        ),
        AppSpace.gapMd,
        AppTable(
          columns: <AppColumn>[
            AppColumn(
              context.tr('network.action'),
              fixedWidth: AppSpace.giant + AppSpace.huge,
            ),
            AppColumn(context.tr('network.ruleName'), flex: 3),
            AppColumn(context.tr('network.target'), flex: 3),
            AppColumn('', fixedWidth: AppSpace.giant),
          ],
          emptyLabelKey: 'network.noRules',
          rows: <List<AppTableCell>>[
            for (final r in fw.rules)
              <AppTableCell>[
                AppTableCell.badge(
                  r.action,
                  badgeTone: r.action == 'Block'
                      ? AppBadgeTone.error
                      : AppBadgeTone.success,
                ),
                AppTableCell.custom(_mono(r.name, AppColors.text)),
                AppTableCell.custom(
                  _mono(
                    '${r.direction}  ·  ${r.remoteIp.isEmpty ? context.tr('network.any') : r.remoteIp}',
                    AppColors.muted,
                  ),
                ),
                AppTableCell.actions(<Widget>[
                  AppIconAction(
                    icon: Icons.delete_outline,
                    color: AppColors.muted,
                    tooltip: context.tr('common.remove'),
                    onPressed: () => _removeRule(context, ref, r.name),
                  ),
                ]),
              ],
          ],
        ),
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

  /// A machine value in the mono face at the caption step; see
  /// [_ConnectionsViewState._mono].
  Widget _mono(String text, Color color) => Text(
    text,
    style: AppTheme.mono(size: AppTypography.caption, color: color),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );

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

  /// The link speed, or the dash: an adapter that is down reports zero, and
  /// zero is not a speed.
  Widget _linkCell(NetworkInterfaceCounters row) => _mono(
    formatLinkSpeed(row.linkSpeedBps) ?? context.tr('network.interfaceUnknown'),
    AppColors.muted,
  );

  /// The rate cell: both directions, or the dash that says "no second read yet".
  /// The arrows are glyphs, so they need no translation and read the same way
  /// round either. Live rates print in bits (× 8 — the task manager's unit, the
  /// reference a live rate is compared against); the received/sent columns keep
  /// their byte counters.
  Widget _rateCell(InterfaceThroughput? rate) {
    if (rate == null) {
      return _mono(context.tr('network.interfaceUnknown'), AppColors.muted);
    }
    final down = formatBitsPerSecond(rate.receivedBytesPerSecond * 8);
    final up = formatBitsPerSecond(rate.sentBytesPerSecond * 8);
    return _mono('↓ $down  ↑ $up', AppColors.text);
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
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
            icon: Icons.refresh,
            onPressed: () =>
                ref.read(networkInterfacesProvider.notifier).refresh(),
          ),
        ),
        AppSpace.gapSm,
        AppText.caption(
          context.tr('network.interfaceCaption'),
          color: AppColors.muted,
        ),
        AppSpace.gapLg,
        AppTable(
          columns: <AppColumn>[
            AppColumn(context.tr('network.interfaceName'), flex: 3),
            // A badge has a fixed padding and never ellipsizes, so the column
            // that holds one is the one that gets the room.
            AppColumn(context.tr('network.state'), flex: 3),
            AppColumn(context.tr('network.interfaceLink'), flex: 2),
            AppColumn(context.tr('network.interfaceReceived'), flex: 2),
            AppColumn(context.tr('network.interfaceSent'), flex: 2),
            AppColumn(context.tr('network.interfaceRate'), flex: 3),
          ],
          emptyLabelKey: 'network.noInterfaces',
          rows: <List<AppTableCell>>[
            for (final row in state.interfaces)
              <AppTableCell>[
                AppTableCell.custom(
                  _mono(
                    row.name.isEmpty
                        ? context.tr('network.interfaceUnknown')
                        : row.name,
                    AppColors.text,
                  ),
                ),
                AppTableCell.custom(_stateCell(row)),
                AppTableCell.custom(_linkCell(row)),
                AppTableCell.custom(
                  _mono(formatBytes(row.receivedBytes), AppColors.cyan),
                ),
                AppTableCell.custom(
                  _mono(formatBytes(row.sentBytes), AppColors.orange),
                ),
                AppTableCell.custom(_rateCell(state.throughput[row.name])),
              ],
          ],
        ),
      ],
    );
  }
}
