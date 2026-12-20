import 'dart:io';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/providers/providers.dart';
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
  bool _copied = false;

  /// Where the engine writes reports (the path `reports.paths` names).
  String get _reportsFolder {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    final sep = Platform.isWindows ? '\\' : '/';
    return '$home${sep}Documents${sep}MICS-Reports';
  }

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

  /// Opens the reports folder in Explorer, creating it first so the button
  /// works before the first export. Under `flutter test` the sweep taps
  /// every control; spawning Explorer there would open windows on the
  /// owner's desktop mid-pipeline, so the test run stops at the folder.
  Future<void> _openFolder() async {
    try {
      final folder = Directory(_reportsFolder);
      await folder.create(recursive: true);
      if (Platform.environment.containsKey('FLUTTER_TEST')) return;
      await Process.start(
          Platform.isWindows
              ? 'explorer.exe'
              : Platform.isMacOS
                  ? 'open'
                  : 'xdg-open',
          <String>[folder.path]);
    } catch (e) {
      if (!mounted) return;
      setState(() => _failure = e.toString());
    }
  }

  /// Copies the score and the top findings as plain text — the same report
  /// the dashboard shows, never invented numbers. Disabled with no audit.
  Future<void> _copySummary() async {
    final report = ref.read(auditProvider).report;
    if (report == null) return;
    final top = report.findings
        .where((f) => f.status == 'Vulnerable' || f.status == 'Warning')
        .take(5);
    final lines = <String>[
      context
          .tr('reports.summaryScore')
          .replaceAll('{score}', '${report.score}'),
      if (top.isNotEmpty) context.tr('reports.summaryTop'),
      for (final f in top) '- [${f.severity}] ${f.section} :: ${f.item}',
    ];
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final path = _lastPath;
    final failure = _failure;
    final hasAudit = ref.watch(auditProvider).report != null;
    return AppPage(
      titleKey: 'nav.reports',
      subtitleKey: 'reports.intro',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // The owner's three report cards (reports-dark / reports-light):
          // export, open the folder, copy the summary — each a real action.
          IntrinsicHeight(
            child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _ReportCard(
                titleKey: 'reports.markdownTitle',
                bodyKey: 'reports.markdownBody',
                buttonKey: 'reports.export',
                busy: _exporting,
                onPressed: _exporting ? null : _export,
              ),
              AppSpace.gapHMd,
              _ReportCard(
                titleKey: 'reports.openFolder',
                bodyKey: 'reports.openFolderBody',
                buttonKey: 'reports.open',
                onPressed: _openFolder,
              ),
              AppSpace.gapHMd,
              _ReportCard(
                titleKey: 'reports.copySummary',
                bodyKey: hasAudit
                    ? 'reports.copySummaryBody'
                    : 'reports.copyNoAudit',
                buttonKey: 'reports.copy',
                onPressed: hasAudit ? _copySummary : null,
              ),
            ],
            ),
          ),
          if (_copied) ...<Widget>[
            AppSpace.gapLg,
            AppInlineNotice(
              messageKey: 'reports.copied',
              icon: FluentIcons.checkmark_circle_24_filled,
              tone: AppNoticeTone.success,
            ),
          ],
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
                    size: AppTypography.caption, color: AppColors.green)),
          ],
          AppSpace.gapXl,
          Material(
            color:
                AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
            clipBehavior: Clip.antiAlias,
            shape: const RoundedRectangleBorder(
              borderRadius: AppRadius.borderXxl,
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.xxl),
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
          ),
        ],
      ),
    );
  }
}

/// One report action on the tile ground: title, one muted line, the teal
/// button. The three cards share a height so the buttons line up.
class _ReportCard extends StatelessWidget {
  const _ReportCard({
    required this.titleKey,
    required this.bodyKey,
    required this.buttonKey,
    required this.onPressed,
    this.busy = false,
  });

  final String titleKey;
  final String bodyKey;
  final String buttonKey;
  final VoidCallback? onPressed;
  final bool busy;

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
              Text(context.tr(titleKey),
                  style: context.textTheme.titleLarge),
              AppSpace.gapMd,
              Text(
                context.tr(bodyKey),
                style: context.textTheme.bodyMedium!
                    .copyWith(color: AppColors.muted),
              ),
              AppSpace.gapXl,
              const Spacer(),
              AppButton(
                labelKey: buttonKey,
                busy: busy,
                onPressed: onPressed,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
