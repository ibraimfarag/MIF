import 'dart:async';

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
            title: blockedNotice,
            body: undoHint,
            detail: '${conn.processName} · ${block.port}',
            undo: UndoAction(
              run: () => ref.read(connectionsProvider.notifier).unblock(block),
            ),
          ));
    }
  }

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
        final rules = ref.watch(firewallProvider).rules.length;
        return Column(
          children: <Widget>[
            // The owner's stat cards (network-dark / network-light).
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
            AppSpace.gapLg,
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: AppButton.secondary(
                context.tr('common.refresh'),
                icon: Icons.refresh,
                onPressed: () =>
                    ref.read(connectionsProvider.notifier).refresh(),
              ),
            ),
            AppSpace.gapMd,
            if (shown.isEmpty)
              _NetEmpty(labelKey: 'network.noConnections')
            else
              for (final c in shown) ...<Widget>[
                _NetRowCard(
                  dot: c.suspicious
                      ? AppColors.orange
                      : c.state.toUpperCase() == 'ESTABLISHED'
                          ? AppColors.green
                          : AppColors.muted,
                  title: '${c.processName} (${c.processId})',
                  subtitle:
                      '${c.protocol} · ${c.localAddress} → ${c.remoteAddress}',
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
                      // One click to a persistent filter - only for rows that
                      // can become one (the engine derives the spec, and
                      // answers null when it cannot). A row that cannot shows
                      // the reason instead of a button that fails.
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
                    ],
                  ),
                ),
                AppSpace.gapMd,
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
      icon: Icons.delete_outline,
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
            icon: Icons.refresh,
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
                    icon: Icons.delete_outline,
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
    final physical = state.interfaces
        .where((row) => !row.loopback && !_looksVirtual(row))
        .toList();
    final virtual = state.interfaces
        .where((row) => row.loopback || _looksVirtual(row))
        .toList();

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
          for (final row in physical) ...<Widget>[
            rowCard(row),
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
                          ? Icons.expand_more
                          : Icons.chevron_right,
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
            AppButton.secondary(
              selected == null
                  ? context.tr('network.pickCountry')
                  : '${_name(selected, arabic)} (${selected.code})',
              icon: Icons.arrow_drop_down,
              onPressed: () => _pick(arabic),
            ),
            AppSpace.gapHMd,
            AppButton.primary(
              context.tr('network.blockCountryButton'),
              icon: Icons.block,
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
