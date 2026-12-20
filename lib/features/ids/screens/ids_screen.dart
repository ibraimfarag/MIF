import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

class IdsState {
  final List<String> blockedDomains;
  final bool hostsManaged;
  final bool loading;
  final String? error;

  /// Manual (hosts-applied) versus intel (known to the scanner, not
  /// written into hosts) — two different counts, labelled as such.
  final int manualCount;
  final int dnsAppliedCount;
  final int intelDomainCount;
  final int intelDnsAppliedCount;
  const IdsState({
    this.blockedDomains = const [],
    this.hostsManaged = false,
    this.loading = false,
    this.error,
    this.manualCount = 0,
    this.dnsAppliedCount = 0,
    this.intelDomainCount = 0,
    this.intelDnsAppliedCount = 0,
  });
}

final idsProvider = NotifierProvider<IdsNotifier, IdsState>(IdsNotifier.new);

class IdsNotifier extends Notifier<IdsState> {
  @override
  IdsState build() => const IdsState();

  Future<void> refresh() async {
    try {
      final res = await ref.read(engineIpcProvider).request('ids.status');
      state = IdsState(
        blockedDomains: (res['blocked_domains'] as List? ?? [])
            .map((d) => d.toString())
            .toList(),
        hostsManaged: res['hosts_managed'] as bool? ?? false,
        manualCount: (res['manual_count'] as num?)?.toInt() ?? 0,
        dnsAppliedCount: (res['dns_applied_count'] as num?)?.toInt() ?? 0,
        intelDomainCount: (res['intel_domain_count'] as num?)?.toInt() ?? 0,
        intelDnsAppliedCount:
            (res['intel_dns_applied_count'] as num?)?.toInt() ?? 0,
      );
    } catch (e) {
      state = IdsState(error: e.toString());
    }
  }

  Future<void> addDomain(String domain) async {
    state = IdsState(
      blockedDomains: state.blockedDomains,
      hostsManaged: state.hostsManaged,
      loading: true,
      manualCount: state.manualCount,
      dnsAppliedCount: state.dnsAppliedCount,
      intelDomainCount: state.intelDomainCount,
      intelDnsAppliedCount: state.intelDnsAppliedCount,
    );
    try {
      await ref.read(engineIpcProvider).request('ids.block.add', {
        'domains': [domain],
      });
      await refresh();
    } catch (e) {
      state = IdsState(
        blockedDomains: state.blockedDomains,
        error: e.toString(),
      );
    }
  }

  Future<void> removeDomain(String domain) async {
    try {
      await ref.read(engineIpcProvider).request('ids.block.remove', {
        'domain': domain,
      });
      await refresh();
    } catch (e) {
      state = IdsState(
        blockedDomains: state.blockedDomains,
        error: e.toString(),
      );
    }
  }
}

class IdsScreen extends ConsumerStatefulWidget {
  const IdsScreen({super.key});

  @override
  ConsumerState<IdsScreen> createState() => _IdsScreenState();
}

class _IdsScreenState extends ConsumerState<IdsScreen> {
  final _domainController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(idsProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _domainController.dispose();
    super.dispose();
  }

  void _block() {
    final d = _domainController.text.trim();
    if (d.isEmpty) return;
    ref.read(idsProvider.notifier).addDomain(d);
    _domainController.clear();
  }

  /// Taking a domain back out of the managed hosts section is irreversible
  /// from here: every app on the machine can reach it again the moment the
  /// engine rewrites the file. It confirms and names the domain.
  Future<void> _remove(String domain) async {
    final yes = await AppDialog.showConfirm(
      context,
      titleKey: 'ids.removeTitle',
      message: context.tr('ids.removeBody').replaceAll('{domain}', domain),
      confirmLabel: context.tr('common.remove'),
      cancelLabel: context.tr('common.cancel'),
      danger: true,
      icon: FluentIcons.delete_24_regular,
    );
    if (!yes || !mounted) return;
    await ref.read(idsProvider.notifier).removeDomain(domain);
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(idsProvider);
    return AppPage(
      titleKey: 'nav.ids',
      subtitleKey: 'ids.intro',
      actions: <Widget>[
        AppButton.secondary(
          context.tr('common.refresh'),
          icon: FluentIcons.arrow_sync_24_regular,
          busy: st.loading,
          onPressed: () => ref.read(idsProvider.notifier).refresh(),
        ),
      ],
      child: Column(
        children: <Widget>[
          if (st.error != null) ...<Widget>[
            AppInlineNotice(message: st.error!, tone: AppNoticeTone.error),
            AppSpace.gapLg,
          ],
          // The owner's summary cards (ids-dark / ids-light): how many
          // domains are blocked, what manages them, whether protection is
          // actually on — all read from the engine's own status.
          Row(
            children: <Widget>[
              _IdsStatCard(
                value: '${st.manualCount}',
                labelKey: 'ids.statManualApplied',
              ),
              AppSpace.gapHMd,
              _IdsStatCard(
                value: '${st.intelDomainCount}',
                labelKey: 'ids.statIntelKnown',
              ),
              AppSpace.gapHMd,
              _IdsStatCard(
                value: '${st.intelDnsAppliedCount}',
                labelKey: 'ids.statIntelApplied',
              ),
              AppSpace.gapHMd,
              _IdsStatCard(
                value: context.tr(st.hostsManaged ? 'ids.on' : 'ids.off'),
                labelKey: 'ids.statProtection',
                colour: st.hostsManaged ? AppColors.green : AppColors.orange,
              ),
            ],
          ),
          AppSpace.gapMd,
          AppText.caption(
            context.tr('ids.intelNote'),
            color: AppColors.muted,
          ),
          AppSpace.gapXl,
          // Aligned to the field's bottom edge: the label sits above the
          // field, and the standard-height Block button lines up with the
          // field itself, not with the label.
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: AppTextField(
                  controller: _domainController,
                  labelKey: 'ids.domainLabel',
                  hintKey: 'ids.domainHint',
                  onSubmitted: (_) => _block(),
                ),
              ),
              AppSpace.gapHMd,
              AppButton.primary(
                context.tr('ids.block'),
                icon: FluentIcons.prohibited_24_regular,
                onPressed: _block,
              ),
            ],
          ),
          AppSpace.gapXl,
          AppText.title(
            context
                .tr('ids.blockedDomains')
                .replaceAll('{count}', '${st.blockedDomains.length}'),
          ),
          AppSpace.gapMd,
          if (st.blockedDomains.isEmpty)
            Material(
              color: AppTheme.isDark
                  ? AppColors.surface
                  : AppColors.surfaceSunken,
              clipBehavior: Clip.antiAlias,
              shape: const RoundedRectangleBorder(
                borderRadius: AppRadius.borderXxl,
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.xxxl),
                child: Text(
                  context.tr('ids.emptyShort'),
                  style: context.textTheme.bodyMedium!
                      .copyWith(color: AppColors.muted),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            for (var i = 0; i < st.blockedDomains.length; i++) ...<Widget>[
              if (i > 0) AppSpace.gapSm,
              _DomainRow(
                domain: st.blockedDomains[i],
                onRemove: () => _remove(st.blockedDomains[i]),
              ),
            ],
        ],
      ),
    );
  }
}

/// One blocked domain: a block glyph, the host in mono, and the control that
/// takes it back out of the managed hosts section.
class _DomainRow extends StatelessWidget {
  const _DomainRow({required this.domain, required this.onRemove});
  final String domain;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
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
          Icon(FluentIcons.prohibited_24_regular, size: AppIconSize.xs, color: AppColors.red),
          AppSpace.gapHMd,
          Expanded(
            child: Text(
              domain,
              style: AppTheme.mono(
                size: AppTypography.caption,
                color: AppColors.text,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          AppSpace.gapHMd,
          AppIconAction(
            icon: FluentIcons.delete_24_regular,
            tooltip: context.tr('common.remove'),
            onPressed: onRemove,
          ),
        ],
        ),
      ),
    );
  }
}

/// One summary card on the tile ground: the reading, then its label.
class _IdsStatCard extends StatelessWidget {
  const _IdsStatCard({required this.value, required this.labelKey, this.colour});

  final String value;
  final String labelKey;
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
