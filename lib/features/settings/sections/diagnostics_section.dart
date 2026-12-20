import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'dart:io';

import 'package:mics_app/core/feedback/report_bug.dart';
import 'package:mics_app/core/ipc/crash_reports.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/crash_models.dart';
import 'package:mics_app/widgets/widgets.dart';

import '../settings_sections.dart';
import '../widgets/settings_layout.dart';

/// Diagnostics: the bug-id surface (ز2-ج).
///
/// A crash, a run that never said goodbye and a hang all leave a report the
/// engine writes locally; the id is what support asks for, and the report is the
/// only thing here that is never sent anywhere.
class DiagnosticsSection extends ConsumerWidget {
  const DiagnosticsSection({super.key, required this.highlight});

  final String? highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsCard(
      icon: SettingsSection.diagnostics.icon,
      titleKey: SettingsSection.diagnostics.titleKey,
      captionKey: SettingsSection.diagnostics.hintKey,
      children: <Widget>[
        settingsField(
          id: 'reportBug',
          highlight: highlight,
          child: const ReportBugCard(),
        ),
        settingsField(
          id: 'crashReports',
          highlight: highlight,
          child: const DiagnosticsCard(),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------- moved in place

/// Settings → Diagnostics (ز2-ج): the reports the engine wrote for a panic, an
/// unclean exit or a hang.
///
/// It lists them (`crash.list`), opens one (`crash.get`), copies the text a user
/// can paste — the bug id on the first line — and deletes it (`crash.delete`).
/// The reports directory belongs to the engine: this widget never opens a file,
/// and nothing here sends anything anywhere.
class DiagnosticsCard extends ConsumerStatefulWidget {
  const DiagnosticsCard({super.key});

  @override
  ConsumerState<DiagnosticsCard> createState() => DiagnosticsCardState();
}

class DiagnosticsCardState extends ConsumerState<DiagnosticsCard> {
  /// The row that is open, and what `crash.get` answered for it.
  String? _openId;
  CrashReport? _open;

  Future<void> _toggle(CrashSummary row) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = context.tr('diagnostics.openFailed');
    if (_openId == row.bugId) {
      setState(() {
        _openId = null;
        _open = null;
      });
      return;
    }
    setState(() {
      _openId = row.bugId;
      _open = null;
    });
    try {
      final report = await ref
          .read(crashReportsProvider.notifier)
          .open(row.bugId);
      if (!mounted || _openId != row.bugId) return;
      setState(() => _open = report);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _openId = null;
        _open = null;
      });
      showSettingsSnack(messenger, '$failed: $e', error: true);
    }
  }

  Future<void> _copy(CrashReport report) async {
    final messenger = ScaffoldMessenger.of(context);
    final copied = context.tr('diagnostics.copied');
    final failed = context.tr('diagnostics.copyFailed');
    try {
      await Clipboard.setData(ClipboardData(text: report.pasteText));
      showSettingsSnack(messenger, copied);
    } catch (e) {
      showSettingsSnack(messenger, '$failed: $e', error: true);
    }
  }

  Future<void> _delete(String bugId) async {
    final messenger = ScaffoldMessenger.of(context);
    final done = context.tr('diagnostics.deleted');
    // Deleting a report is the one diagnostics action that cannot be taken
    // back, and the bug id is what support asks for: it confirms and names
    // the report it is about to destroy.
    final yes = await AppDialog.showConfirm(
      context,
      titleKey: 'diagnostics.deleteTitle',
      message: context.tr('diagnostics.deleteBody').replaceAll('{id}', bugId),
      confirmLabel: context.tr('diagnostics.delete'),
      cancelLabel: context.tr('common.cancel'),
      danger: true,
      icon: FluentIcons.delete_24_regular,
    );
    if (!yes || !mounted) return;
    try {
      await ref.read(crashReportsProvider.notifier).delete(bugId);
      if (!mounted) return;
      if (_openId == bugId) {
        setState(() {
          _openId = null;
          _open = null;
        });
      }
      showSettingsSnack(messenger, done);
    } catch (e) {
      showSettingsSnack(messenger, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ref
        .watch(crashReportsProvider)
        .when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpace.xs),
            child: SizedBox(
              width: AppIconSize.xs,
              height: AppIconSize.xs,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          error: (e, _) => AppText.caption(
            '${context.tr('diagnostics.loadFailed')}: $e',
            color: AppColors.orange,
          ),
          data: (reports) => reports.isEmpty
              ? AppText.caption(
                  context.tr('diagnostics.empty'),
                  color: AppColors.muted,
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[for (final row in reports) _row(row)],
                ),
        );
  }

  Widget _row(CrashSummary row) {
    final open = _openId == row.bugId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ListTile(
          contentPadding: EdgeInsets.zero,
          onTap: () => _toggle(row),
          leading: Icon(
            _icon(row.kind),
            size: AppIconSize.xs,
            color: _kindColor(row.kind),
          ),
          title: Text(
            row.bugId,
            style: AppTheme.mono(
              size: AppTypography.caption,
              color: AppColors.text,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.caption(
                row.message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                color: AppColors.muted,
              ),
              const SizedBox(height: AppSpace.xxs),
              Text(
                _meta(row),
                style: AppTheme.mono(
                  size: AppTypography.micro,
                  color: AppColors.muted,
                ),
              ),
            ],
          ),
          trailing: Icon(
            open ? FluentIcons.chevron_up_24_regular : FluentIcons.chevron_down_24_regular,
            size: AppIconSize.xs,
            color: AppColors.muted,
          ),
        ),
        if (open) _open == null ? _opening() : _detail(_open!),
        const AppDivider(),
      ],
    );
  }

  Widget _opening() => const Padding(
    padding: EdgeInsetsDirectional.only(
      start: AppSpace.xxs,
      top: AppSpace.xxs,
      bottom: AppSpace.md,
    ),
    child: SizedBox(
      width: AppIconSize.xs,
      height: AppIconSize.xs,
      child: CircularProgressIndicator(strokeWidth: 2),
    ),
  );

  /// The whole report as the user will paste it - the first line is the bug id
  /// - with the two actions the section promises.
  Widget _detail(CrashReport report) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.xxs, bottom: AppSpace.md),
      child: SizedBox(
        width: double.infinity,
        child: AppCard(
          variant: AppCardVariant.sunken,
          padding: AppSpace.cardTight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SelectableText(
                report.pasteText,
                style: AppTheme.mono(
                  size: AppTypography.caption,
                  color: AppColors.text,
                ),
              ),
              AppSpace.gapXs,
              Row(
                children: <Widget>[
                  AppIconAction(
                    tooltip: context.tr('diagnostics.copy'),
                    onPressed: () => _copy(report),
                    icon: FluentIcons.document_copy_24_regular,
                    color: AppColors.cyan,
                  ),
                  AppIconAction(
                    tooltip: context.tr('diagnostics.delete'),
                    onPressed: () => _delete(report.bugId),
                    icon: FluentIcons.delete_24_regular,
                    color: AppColors.red,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The one line of facts under the message: the engine's own kind, how often
  /// the same failure was seen, and when it was last seen (UTC, as the engine
  /// writes it).
  String _meta(CrashSummary row) {
    final seen = row.occurrences > 1
        ? '${context.tr('diagnostics.seen').replaceAll('{count}', '${row.occurrences}')} · '
        : '';
    return '${row.kind} · $seen${row.lastSeen}';
  }

  IconData _icon(String kind) => switch (kind) {
    'panic' => FluentIcons.error_circle_24_regular,
    'unclean-exit' => FluentIcons.power_24_regular,
    'hang' => FluentIcons.hourglass_24_regular,
    _ => FluentIcons.bug_24_regular,
  };

  Color _kindColor(String kind) => switch (kind) {
    'panic' => AppColors.red,
    'unclean-exit' => AppColors.orange,
    'hang' => AppColors.yellow,
    _ => AppColors.muted,
  };
}


/// Report a bug / rate MICS: opens the user's default mail app addressed to
/// KullWorks reception. Nothing is sent by MICS itself.
class ReportBugCard extends ConsumerStatefulWidget {
  const ReportBugCard({super.key});

  @override
  ConsumerState<ReportBugCard> createState() => _ReportBugCardState();
}

class _ReportBugCardState extends ConsumerState<ReportBugCard> {
  final _description = TextEditingController();
  final _steps = TextEditingController();
  String _category = 'Bug';
  int _rating = 0;
  bool _includeDiagnostics = true;
  bool _busy = false;

  @override
  void dispose() {
    _description.dispose();
    _steps.dispose();
    super.dispose();
  }

  Future<BugReportDraft> _draft() async {
    final language = context.currentLang.code;
    String? version;
    bool? connected;
    try {
      final res = await ref.read(engineIpcProvider).request('status');
      if (res is Map) {
        version = res['version']?.toString();
        connected = true;
      }
    } catch (_) {
      connected = false;
    }
    return BugReportDraft(
      category: _category,
      description: _description.text,
      steps: _steps.text,
      rating: _rating,
      language: language,
      includeDiagnostics: _includeDiagnostics,
      appVersion: version,
      engineConnected: connected,
    );
  }

  Future<void> _openMail() async {
    final messenger = ScaffoldMessenger.of(context);
    final openedText = context.tr('feedback.opened');
    final failedText = context.tr('feedback.openFailed');
    setState(() => _busy = true);
    final draft = await _draft();
    final uri = draft.mailtoUri(osVersion: Platform.operatingSystemVersion);
    final opened = await openMailComposer(uri);
    if (!mounted) return;
    setState(() => _busy = false);
    showSettingsSnack(messenger, opened ? openedText : failedText,
        error: !opened);
  }

  Future<void> _copy() async {
    final messenger = ScaffoldMessenger.of(context);
    final copiedText = context.tr('feedback.copied');
    final draft = await _draft();
    await Clipboard.setData(ClipboardData(
      text:
          'To: $reportBugRecipient\nSubject: ${draft.subject}\n\n${draft.body(osVersion: Platform.operatingSystemVersion)}',
    ));
    if (!mounted) return;
    showSettingsSnack(messenger, copiedText);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppText.subtitle(context.tr('feedback.title')),
        AppSpace.gapXs,
        AppText.caption(context.tr('feedback.hint'), color: AppColors.muted),
        AppSpace.gapMd,
        AppSelect<String>(
          labelKey: 'feedback.category',
          value: _category,
          items: <AppSelectItem<String>>[
            AppSelectItem('Bug', context.tr('feedback.categoryBug')),
            AppSelectItem('Feedback', context.tr('feedback.categoryFeedback')),
            AppSelectItem('Question', context.tr('feedback.categoryQuestion')),
          ],
          onChanged: (value) =>
              setState(() => _category = value ?? 'Bug'),
        ),
        AppSpace.gapMd,
        AppText.label(context.tr('feedback.rating')),
        AppSpace.gapSm,
        Row(
          children: <Widget>[
            for (var star = 1; star <= 5; star++)
              IconButton(
                key: ValueKey<String>('feedback-star-$star'),
                tooltip: '$star/5',
                onPressed: () => setState(
                    () => _rating = _rating == star ? 0 : star),
                icon: Icon(
                  star <= _rating ? FluentIcons.star_24_filled : FluentIcons.star_24_regular,
                  color: star <= _rating
                      ? AppColors.cyan
                      : AppColors.muted,
                ),
              ),
            AppText.caption(
              _rating == 0
                  ? context.tr('feedback.ratingNone')
                  : '$_rating/5',
              color: AppColors.muted,
            ),
          ],
        ),
        AppSpace.gapMd,
        AppTextField(
          labelKey: 'feedback.description',
          hintKey: 'feedback.descriptionHint',
          controller: _description,
          maxLines: 4,
        ),
        AppSpace.gapMd,
        AppTextField(
          labelKey: 'feedback.steps',
          hintKey: 'feedback.stepsHint',
          controller: _steps,
          maxLines: 3,
        ),
        AppSpace.gapMd,
        AppSwitchRow(
          labelKey: 'feedback.diagnostics',
          captionKey: 'feedback.diagnosticsHint',
          value: _includeDiagnostics,
          onChanged: (value) =>
              setState(() => _includeDiagnostics = value),
        ),
        AppSpace.gapMd,
        Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.md,
          children: <Widget>[
            AppButton.primary(
              context.tr('feedback.openMail'),
              icon: FluentIcons.mail_24_regular,
              busy: _busy,
              onPressed: _busy ? null : _openMail,
            ),
            AppButton.secondary(
              context.tr('feedback.copy'),
              icon: FluentIcons.copy_24_regular,
              onPressed: _copy,
            ),
          ],
        ),
      ],
    );
  }
}
