import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

final reportsProvider =
    NotifierProvider<ReportsNotifier, String?>(ReportsNotifier.new);

class ReportsNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Exports the Markdown report and answers with the path it was written to.
  ///
  /// Throws when the engine refuses: a screen must not paint a failure message
  /// in the place a path belongs.
  Future<String> exportMarkdown() async {
    final res = await ref.read(engineIpcProvider).request('report.export');
    return ((res as Map)['path'] as String?) ?? 'report.md';
  }
}

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  bool _exporting = false;
  String? _lastPath;
  String? _failure;

  Future<void> _export() async {
    setState(() {
      _exporting = true;
      _failure = null;
    });
    try {
      final path = await ref.read(reportsProvider.notifier).exportMarkdown();
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _lastPath = path;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _failure = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final path = _lastPath;
    final failure = _failure;
    return AppPage(
      titleKey: 'nav.reports',
      subtitleKey: 'reports.intro',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(children: <Widget>[
                  Icon(Icons.description_outlined,
                      size: AppIconSize.sm, color: AppColors.cyan),
                  AppSpace.gapHMd,
                  AppText.title(context.tr('reports.markdownTitle')),
                ]),
                AppSpace.gapLg,
                AppButton(
                  labelKey: 'reports.exportNow',
                  icon: Icons.file_download_outlined,
                  busy: _exporting,
                  onPressed: _exporting ? null : _export,
                ),
                if (failure != null) ...<Widget>[
                  AppSpace.gapLg,
                  AppInlineNotice(
                    message: '${context.tr('reports.exportFailed')}: $failure',
                    tone: AppNoticeTone.error,
                  ),
                ],
                if (path != null) ...<Widget>[
                  AppSpace.gapLg,
                  Text(path,
                      style: AppTheme.mono(
                          size: AppTypography.caption,
                          color: AppColors.green)),
                ],
              ],
            ),
          ),
          AppSpace.gapXl,
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppText.title(context.tr('reports.where')),
                AppSpace.gapMd,
                Text(
                  context.tr('reports.paths'),
                  style: AppTheme.mono(
                      size: AppTypography.caption, color: AppColors.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
