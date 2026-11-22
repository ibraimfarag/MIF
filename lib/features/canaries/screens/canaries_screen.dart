import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

class CanaryFile {
  final String path;
  final bool deployed;
  CanaryFile({required this.path, required this.deployed});
}

final canariesProvider = NotifierProvider<CanariesNotifier, List<CanaryFile>>(
  CanariesNotifier.new,
);

class CanariesNotifier extends Notifier<List<CanaryFile>> {
  @override
  List<CanaryFile> build() => const [];

  Future<void> refresh() async {
    try {
      final res = await ref.read(engineIpcProvider).request('canary.list');
      state = (res as List)
          .map((e) => CanaryFile(path: e[0] as String, deployed: e[1] as bool))
          .toList();
    } catch (_) {}
    await ref.read(canariesStatusProvider.notifier).refresh();
  }

  Future<void> deploy() async {
    await ref.read(engineIpcProvider).request('canary.deploy');
    await refresh();
  }

  Future<void> addPath(String path) async {
    final paths = state.map((c) => c.path).toList()..add(path);
    await ref.read(engineIpcProvider).request('canary.configure', {
      'paths': paths,
    });
    await refresh();
  }

  Future<void> removePath(String path) async {
    final paths = state.map((c) => c.path).where((p) => p != path).toList();
    await ref.read(engineIpcProvider).request('canary.configure', {
      'paths': paths,
    });
    await refresh();
  }
}

/// What the decoys actually cover on this machine. It is a measurement, not a
/// promise: a volume that keeps no last-access time cannot show a decoy read at
/// all, and [readAvailable] is `null` until the engine has measured it.
class CanariesStatus {
  final int configured;
  final int deployed;
  final int readSettleSeconds;
  final bool? readAvailable;
  final String readProbedOn;

  const CanariesStatus({
    required this.configured,
    required this.deployed,
    required this.readSettleSeconds,
    required this.readAvailable,
    required this.readProbedOn,
  });

  factory CanariesStatus.fromJson(Map<String, dynamic> j) {
    final detection = (j['read_detection'] as Map?)?.cast<String, dynamic>();
    return CanariesStatus(
      configured: (j['configured'] as num?)?.toInt() ?? 0,
      deployed: (j['deployed'] as num?)?.toInt() ?? 0,
      readSettleSeconds: (j['read_settle_seconds'] as num?)?.toInt() ?? 0,
      readAvailable: detection?['available'] as bool?,
      readProbedOn: (detection?['probed_on'] as String?) ?? '',
    );
  }
}

final canariesStatusProvider =
    NotifierProvider<CanariesStatusNotifier, CanariesStatus?>(
      CanariesStatusNotifier.new,
    );

class CanariesStatusNotifier extends Notifier<CanariesStatus?> {
  @override
  CanariesStatus? build() => null;

  Future<void> refresh() async {
    try {
      final res = await ref.read(engineIpcProvider).request('canary.status');
      state = CanariesStatus.fromJson((res as Map).cast<String, dynamic>());
    } catch (_) {}
  }
}

/// The honest coverage line: whether a read-only open of a decoy would be seen
/// here, and the one window in which a read is settled instead of reported.
///
/// The three verdicts stay apart on purpose — measured-and-yes, measured-and-no
/// and not-measured-yet are three different states, and the icon and the hue
/// carry the verdict while the caption carries the sentence.
class _ReadCoverage extends StatelessWidget {
  final CanariesStatus? status;
  const _ReadCoverage({required this.status});

  @override
  Widget build(BuildContext context) {
    final s = status;
    if (s == null) {
      return AppText.caption(context.tr('canaries.readDetection.unknown'));
    }
    final IconData icon;
    final Color color;
    final String key;
    if (s.readAvailable == true) {
      icon = Icons.verified_user_outlined;
      color = AppColors.green;
      key = 'canaries.readDetection.on';
    } else if (s.readAvailable == false) {
      icon = Icons.warning_amber_outlined;
      color = AppColors.yellow;
      key = 'canaries.readDetection.off';
    } else {
      icon = Icons.help_outline;
      color = AppColors.muted;
      key = 'canaries.readDetection.unknown';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(icon, color: color, size: AppIconSize.xs),
            AppSpace.gapHMd,
            Expanded(
              child: AppText.caption(context.tr(key), color: AppColors.text),
            ),
          ],
        ),
        AppSpace.gapXs,
        AppText.caption(
          context
              .tr('canaries.readDetection.settle')
              .replaceAll('{seconds}', '${s.readSettleSeconds}'),
        ),
        if (s.readProbedOn.isNotEmpty) ...<Widget>[
          AppSpace.gapXs,
          Text(
            s.readProbedOn,
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
          ),
        ],
      ],
    );
  }
}

/// One configured decoy: its verdict, its path in mono, and the control that
/// takes it back out.
class _CanaryRow extends StatelessWidget {
  final CanaryFile file;
  final VoidCallback onRemove;
  const _CanaryRow({required this.file, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final deployed = file.deployed;
    return AppCard(
      tight: true,
      child: Row(
        children: <Widget>[
          Icon(
            deployed ? Icons.check_circle : Icons.help_outline,
            size: AppIconSize.xs,
            color: deployed ? AppColors.green : AppColors.muted,
          ),
          AppSpace.gapHMd,
          Expanded(
            child: Text(
              file.path,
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

class CanariesScreen extends ConsumerStatefulWidget {
  const CanariesScreen({super.key});

  @override
  ConsumerState<CanariesScreen> createState() => _CanariesScreenState();
}

class _CanariesScreenState extends ConsumerState<CanariesScreen> {
  final _pathController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(canariesProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  void _add() {
    final p = _pathController.text.trim();
    if (p.isEmpty) return;
    ref.read(canariesProvider.notifier).addPath(p);
    _pathController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final files = ref.watch(canariesProvider);
    return AppPage(
      titleKey: 'nav.canaries',
      subtitleKey: 'canaries.intro',
      actions: <Widget>[
        AppButton.primary(
          context.tr('canaries.deploy'),
          icon: Icons.download_outlined,
          onPressed: () => ref.read(canariesProvider.notifier).deploy(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppCard(
            child: _ReadCoverage(status: ref.watch(canariesStatusProvider)),
          ),
          AppSpace.gapXxl,
          AppSectionHeader(titleKey: 'canaries.list.title'),
          AppSpace.gapMd,
          Row(
            children: <Widget>[
              Expanded(
                child: AppTextField(
                  controller: _pathController,
                  labelKey: 'canaries.addPath',
                  // A path example, not copy: it is the one way a user reads a
                  // Windows path, so it stays in mono and untranslated.
                  hint: r'C:\Users\...\Documents\secret.txt.canary',
                  onSubmitted: (_) => _add(),
                ),
              ),
              AppSpace.gapHMd,
              AppIconAction(
                icon: Icons.add,
                color: AppColors.cyan,
                tooltip: context.tr('common.add'),
                onPressed: _add,
              ),
            ],
          ),
          AppSpace.gapLg,
          if (files.isEmpty)
            AppCard(
              child: AppEmptyState(
                icon: Icons.egg_outlined,
                titleKey: 'canaries.empty.title',
                bodyKey: 'canaries.empty.body',
              ),
            )
          else
            for (var i = 0; i < files.length; i++) ...<Widget>[
              if (i > 0) AppSpace.gapSm,
              _CanaryRow(
                file: files[i],
                onRemove: () => ref
                    .read(canariesProvider.notifier)
                    .removePath(files[i].path),
              ),
            ],
        ],
      ),
    );
  }
}
