import 'package:flutter/material.dart';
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
  const IdsState({
    this.blockedDomains = const [],
    this.hostsManaged = false,
    this.loading = false,
    this.error,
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
      icon: Icons.delete_outline,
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
          icon: Icons.refresh,
          busy: st.loading,
          onPressed: () => ref.read(idsProvider.notifier).refresh(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (st.error != null) ...<Widget>[
            AppInlineNotice(message: st.error!, tone: AppNoticeTone.error),
            AppSpace.gapLg,
          ],
          AppCard(
            child: Row(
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
                  icon: Icons.block,
                  onPressed: _block,
                ),
              ],
            ),
          ),
          AppSpace.gapXl,
          Row(
            children: <Widget>[
              Expanded(
                child: AppText.title(
                  context
                      .tr('ids.blockedDomains')
                      .replaceAll('{count}', '${st.blockedDomains.length}'),
                ),
              ),
              if (st.hostsManaged)
                AppBadge.success(context.tr('ids.hostsManaged')),
            ],
          ),
          AppSpace.gapMd,
          if (st.blockedDomains.isEmpty)
            AppCard(
              child: AppText.body(
                context.tr('ids.empty'),
                color: AppColors.muted,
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
    return AppCard(
      tight: true,
      child: Row(
        children: <Widget>[
          Icon(Icons.block, size: AppIconSize.xs, color: AppColors.red),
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
            icon: Icons.delete_outline,
            tooltip: context.tr('common.remove'),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}
