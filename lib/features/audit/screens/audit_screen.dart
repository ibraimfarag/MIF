import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'package:mics_app/models/audit_models.dart';
import 'package:mics_app/providers/providers.dart';

class AuditScreen extends ConsumerWidget {
  const AuditScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(auditProvider);
    final report = state.report;

    if (state.loading && report == null) {
      return const AppLoadingState(labelKey: 'audit.loading');
    }

    if (state.error != null && report == null) {
      return AppErrorState(
        titleKey: 'audit.error',
        reason: state.error,
        retryLabelKey: 'common.refresh',
        retry: () => ref.read(auditProvider.notifier).runAudit(),
      );
    }

    if (report == null) {
      // Designed empty state with a one-click action.
      return AppEmptyState(
        icon: FluentIcons.clipboard_task_24_regular,
        titleKey: 'audit.empty.title',
        action: AppButton.primary(
          context.tr('audit.empty.action'),
          icon: FluentIcons.play_24_regular,
          onPressed: () => ref.read(auditProvider.notifier).runAudit(),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => ref.read(auditProvider.notifier).runAudit(),
      child: AppPage(
        titleKey: 'audit.title',
        subtitleKey: 'audit.subtitle',
        actions: <Widget>[
          Text(
            '(${report.findings.length} ${context.tr('audit.findings')})',
            style: AppTheme.mono(
              size: AppTypography.label,
              color: AppColors.muted,
            ),
          ),
          AppButton.secondary(
            context.tr('common.refresh'),
            icon: FluentIcons.arrow_sync_24_regular,
            busy: state.loading,
            onPressed: () => ref.read(auditProvider.notifier).runAudit(),
          ),
        ],
        child: Column(
          children: <Widget>[
            // The owner's summary cards (audit-dark / audit-light), then
            // the findings grouped under their sections.
            Row(
              children: <Widget>[
                _AuditStatCard(
                  value: '${report.countByStatus('Secure')}',
                  labelKey: 'audit.statSecure',
                  colour: AppColors.green,
                ),
                AppSpace.gapHMd,
                _AuditStatCard(
                  value:
                      '${report.findings.length - report.countByStatus('Secure')}',
                  labelKey: 'audit.statToFix',
                  colour: report.findings
                          .any((f) => f.status != 'Secure')
                      ? AppColors.orange
                      : null,
                ),
                AppSpace.gapHMd,
                _AuditStatCard(
                  value: '${report.findings.length}',
                  labelKey: 'audit.statFindings',
                ),
              ],
            ),
            AppSpace.gapXl,
            for (final section in _sectionsOf(report)) ...<Widget>[
              Text(
                section,
                style: context.textTheme.titleMedium!
                    .copyWith(color: AppColors.cyan),
              ),
              AppSpace.gapMd,
              for (final f in report.findings.where(
                (f) => f.section == section,
              )) ...<Widget>[
                _FindingCard(
                  finding: f,
                  staleSince: _staleSince(context, report, f.sectionId),
                ),
                AppSpace.gapMd,
              ],
              AppSpace.gapMd,
            ],
            AppSpace.gapMd,
            _SectionHeader(
              titleKey: 'audit.startup',
              staleSince: _staleSince(context, report, 'startup'),
            ),
            AppSpace.gapMd,
            _StartupList(entries: report.startupEntries),
            AppSpace.gapXxl,
            _SectionHeader(
              titleKey: 'audit.tasks',
              staleSince: _staleSince(context, report, 'scheduled_tasks'),
            ),
            AppSpace.gapMd,
            _TaskList(tasks: report.scheduledTasks),
          ],
        ),
      ),
    );
  }
}

/// A section title with its own freshness line underneath, so a merged report
/// cannot present an unread section as new.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.titleKey, this.staleSince});
  final String titleKey;

  /// The "last read at ..." line, for a section a merged report did not
  /// re-read. `null` means the section is current (or the engine did not say).
  final String? staleSince;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppSectionHeader(titleKey: titleKey),
        if (staleSince != null) ...<Widget>[
          AppSpace.gapXs,
          _StaleLine(label: staleSince!),
        ],
      ],
    );
  }
}

/// "Not re-checked now — read at 14:03": a merged audit is complete, but every
/// section it did not re-read is only as fresh as the last full audit, and the
/// screen must say which those are instead of presenting them as new (و4).
String? _staleSince(
  BuildContext context,
  AuditReport report,
  String sectionId,
) {
  if (report.wasReRead(sectionId)) return null;
  final at = report.collectedAt(sectionId);
  if (at == null) return null;
  return context
      .tr('audit.sectionAge')
      .replaceAll('{time}', TimeOfDay.fromDateTime(at).format(context));
}

class _StaleLine extends StatelessWidget {
  const _StaleLine({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(FluentIcons.history_24_regular, size: AppIconSize.xs, color: AppColors.muted),
        AppSpace.gapHMd,
        Flexible(
          child: Text(
            label,
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
          ),
        ),
      ],
    );
  }
}

String? _hardeningActionFor(AuditFinding f) {
  final item = '${f.section} ${f.item}'.toLowerCase();
  if (item.contains('pua')) return 'pua_protection';
  if (item.contains('smbv1')) return 'smbv1_off';
  if (item.contains('rdp')) return 'rdp_off';
  if (item.contains('uac')) return 'uac_on';
  return null;
}

class _FindingCard extends ConsumerWidget {
  const _FindingCard({required this.finding, this.staleSince});
  final AuditFinding finding;

  /// Set when a merged report did not re-read this finding's section, so the
  /// card cannot look fresher than the check behind it.
  final String? staleSince;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: finding.statusColor,
              shape: BoxShape.circle,
            ),
          ),
          AppSpace.gapHLg,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppSpace.md,
                  runSpacing: AppSpace.xs,
                  children: <Widget>[
                    Text(
                      finding.item,
                      style: context.textTheme.titleMedium,
                    ),
                    AppBadge(
                      label: context.tr(
                        'common.${finding.status.toLowerCase()}',
                      ),
                      tone: switch (finding.status) {
                        'Secure' => AppBadgeTone.success,
                        'Warning' => AppBadgeTone.warning,
                        'Vulnerable' => AppBadgeTone.error,
                        _ => AppBadgeTone.neutral,
                      },
                    ),
                    AppBadge.severity(
                      context.tr('common.${finding.severity.toLowerCase()}'),
                      severity: finding.severity,
                    ),
                  ],
                ),
                AppSpace.gapSm,
                AppText.body(finding.description, color: AppColors.muted),
                if (staleSince != null) ...<Widget>[
                  AppSpace.gapXs,
                  _StaleLine(label: staleSince!),
                ],
              ],
            ),
          ),
          if (finding.fixAvailable) ...<Widget>[
            AppSpace.gapHLg,
            AppButton.secondary(
              context.tr('common.fix'),
              onPressed: () async {
                final action = _hardeningActionFor(finding);
                if (action == null) {
                  context.go('/hardening');
                  return;
                }
                final messenger = ScaffoldMessenger.of(context);
                final applying = context.tr('audit.applyingFix');
                final fixedLabel = context.tr('audit.fixed');
                final failedLabel = context.tr('audit.fixFailed');
                messenger.showSnackBar(SnackBar(content: Text(applying)));
                try {
                  await ref.read(engineIpcProvider).request('hardening.apply', {
                    'action': action,
                  });
                  // Re-read just this section (the engine merges it into the
                  // full report), so the card and the score stop claiming
                  // the machine is still in its previous state.
                  await ref
                      .read(auditProvider.notifier)
                      .refreshAfterFix(action);
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        fixedLabel.replaceAll('{item}', finding.item),
                      ),
                    ),
                  );
                } catch (e) {
                  messenger.showSnackBar(
                    SnackBar(content: Text('$failedLabel: $e')),
                  );
                }
              },
            ),
          ],
        ],
        ),
      ),
    );
  }
}

/// Section names in the order the report first mentions them.
List<String> _sectionsOf(AuditReport report) {
  final seen = <String>[];
  for (final f in report.findings) {
    if (!seen.contains(f.section)) seen.add(f.section);
  }
  return seen;
}

class _AuditStatCard extends StatelessWidget {
  const _AuditStatCard({
    required this.value,
    required this.labelKey,
    this.colour,
  });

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

/// The startup entries the engine collected, one row each.
class _StartupList extends StatelessWidget {
  const _StartupList({required this.entries});
  final List<StartupEntry> entries;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        children: <Widget>[
          for (var i = 0; i < entries.length; i++) ...<Widget>[
            if (i > 0) ...<Widget>[
              AppSpace.gapMd,
              const AppDivider(),
              AppSpace.gapMd,
            ],
            _StartupRow(entry: entries[i]),
          ],
        ],
      ),
    );
  }
}

class _StartupRow extends StatelessWidget {
  const _StartupRow({required this.entry});
  final StartupEntry entry;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(
          FluentIcons.rocket_24_regular,
          size: AppIconSize.xs,
          color: AppColors.muted,
        ),
        AppSpace.gapHMd,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.body(entry.name),
              AppSpace.gapXs,
              Text(
                entry.command,
                style: AppTheme.mono(
                  size: AppTypography.micro,
                  color: AppColors.muted,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        AppSpace.gapHMd,
        Text(
          entry.location,
          style: AppTheme.mono(
            size: AppTypography.micro,
            color: AppColors.cyan,
          ),
        ),
      ],
    );
  }
}

/// The non-Microsoft scheduled tasks, one row each; an empty list says so
/// rather than showing a bare heading.
class _TaskList extends StatelessWidget {
  const _TaskList({required this.tasks});
  final List<ScheduledTaskEntry> tasks;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: tasks.isEmpty
          ? AppText.caption(context.tr('audit.none'), color: AppColors.muted)
          : Column(
              children: <Widget>[
                for (var i = 0; i < tasks.length; i++) ...<Widget>[
                  if (i > 0) ...<Widget>[
                    AppSpace.gapMd,
                    const AppDivider(),
                    AppSpace.gapMd,
                  ],
                  _TaskRow(task: tasks[i]),
                ],
              ],
            ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task});
  final ScheduledTaskEntry task;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(FluentIcons.clock_24_regular, size: AppIconSize.xs, color: AppColors.muted),
        AppSpace.gapHMd,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.body(task.name),
              AppSpace.gapXs,
              Text(
                task.path,
                style: AppTheme.mono(
                  size: AppTypography.micro,
                  color: AppColors.muted,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

