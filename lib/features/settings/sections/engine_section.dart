import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/helper_status.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import '../settings_sections.dart';
import '../widgets/settings_layout.dart';

/// Engine: the binary the app talks to, what state it is in, the one place the
/// app can install or remove it, and the file it persists everything in.
///
/// This is the section a user is sent to when the app says «engine missing», so
/// everything the engine said about a refusal is here, in its own words.
class EngineSection extends ConsumerWidget {
  const EngineSection({super.key, required this.highlight, required this.ipc});

  final String? highlight;
  final EngineIpc ipc;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsCard(
      icon: SettingsSection.engine.icon,
      titleKey: SettingsSection.engine.titleKey,
      children: <Widget>[
        settingsField(
          id: 'enginePath',
          highlight: highlight,
          child: SelectableText(
            ipc.resolveEnginePath(),
            style: AppTheme.mono(
              size: AppTypography.caption,
              color: AppColors.cyan,
            ),
          ),
        ),
        settingsField(
          id: 'engineState',
          highlight: highlight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    switch (ipc.state) {
                      EngineState.running => FluentIcons.checkmark_circle_24_filled,
                      EngineState.reconnecting => FluentIcons.arrow_sync_24_regular,
                      EngineState.engineMissing => FluentIcons.error_circle_24_regular,
                      EngineState.stopped => FluentIcons.pause_circle_24_regular,
                    },
                    size: AppIconSize.xs,
                    color: ipc.state == EngineState.running
                        ? AppColors.green
                        : AppColors.orange,
                  ),
                  AppSpace.gapSm,
                  AppText.caption(
                    '${context.tr('state.engine')}: '
                    '${context.tr(switch (ipc.state) {
                      EngineState.running => 'engine.running',
                      EngineState.reconnecting => 'engine.reconnecting',
                      EngineState.engineMissing => 'engine.missing',
                      EngineState.stopped => 'engine.stopped',
                    })}',
                  ),
                ],
              ),
              EngineFailureLine(ipc: ipc),
            ],
          ),
        ),
        settingsField(
          id: 'helper',
          highlight: highlight,
          child: HelperCard(ipc: ipc),
        ),
        settingsField(
          id: 'serviceInstall',
          highlight: highlight,
          child: Wrap(
            spacing: AppSpace.md,
            children: <Widget>[
              AppButton.primary(
                context.tr('settings.startupEnable'),
                icon: FluentIcons.power_24_regular,
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final on = context.tr('settings.startupOn');
                  try {
                    await ipc.request('service.install');
                    showSettingsSnack(messenger, on);
                  } catch (e) {
                    showSettingsSnack(messenger, '$e', error: true);
                  }
                },
              ),
              AppButton.secondary(
                context.tr('settings.startupDisable'),
                icon: FluentIcons.power_24_regular,
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final off = context.tr('settings.startupOff');
                  try {
                    await ipc.request('service.remove');
                    showSettingsSnack(messenger, off);
                  } catch (e) {
                    showSettingsSnack(messenger, '$e', error: true);
                  }
                },
              ),
            ],
          ),
        ),
        settingsField(
          id: 'settingsFile',
          highlight: highlight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.caption(context.tr('settings.settingsFile')),
              AppSpace.gapXs,
              SelectableText(
                r'C:\ProgramData\MICS\settings.json',
                style: AppTheme.mono(
                  size: AppTypography.caption,
                  color: AppColors.muted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------- moved in place

/// What the engine said when it refused to start.
///
/// The engine runs detached, so a refusal — most of all the Low-integrity folder
/// one, which a sandbox or a web root produces — goes to a stderr nobody reads
/// and the user is left staring at "engine missing" next to a retry button that
/// cannot succeed. `EngineIpc` re-runs the engine once with stderr piped to
/// recover that sentence; this shows it where the state is already displayed.
class EngineFailureLine extends StatelessWidget {
  const EngineFailureLine({super.key, required this.ipc});

  final EngineIpc ipc;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<EngineState>(
      stream: ipc.statusStream,
      initialData: ipc.state,
      builder: (context, snapshot) {
        final reason = ipc.lastFailure;
        if (snapshot.data != EngineState.engineMissing || reason == null) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(top: AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.body(
                context.tr('settings.engine.lastError'),
                color: AppColors.red,
              ),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: AppText.caption(context.tr('settings.engine.details')),
                children: <Widget>[
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: SelectableText(
                      reason,
                      style: AppTheme.mono(
                        size: AppTypography.caption,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The privileged helper (D-007): one install press, then every admin operation
/// — firewall, hosts, hardening — runs without a UAC prompt.
class HelperCard extends ConsumerStatefulWidget {
  const HelperCard({super.key, required this.ipc});

  final EngineIpc ipc;

  @override
  ConsumerState<HelperCard> createState() => HelperCardState();
}

class HelperCardState extends ConsumerState<HelperCard> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(helperStatusProvider).value ?? HelperStatus.empty;
    final color = status.usable
        ? AppColors.green
        : status.installed
        ? AppColors.orange
        : AppColors.muted;
    final state = context.tr('helper.state.${helperStateKey(status)}');
    final version = status.version == null ? '' : ' · v${status.version}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(
              status.usable ? FluentIcons.shield_checkmark_24_filled : FluentIcons.shield_24_regular,
              size: AppIconSize.xs,
              color: color,
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: AppText.body(
                '${context.tr('helper.title')}: $state$version',
                color: color,
              ),
            ),
          ],
        ),
        AppSpace.gapSm,
        AppText.caption(context.tr('helper.hint'), color: AppColors.muted),
        AppSpace.gapXs,
        AppText.caption(
          'Service: ${status.state} · Start: ${status.startType == 'auto' ? 'Automatic (boot, before login)' : status.startType} · Engine watchdog: ${status.bootEngine ? 'on' : 'off'}',
          color: AppColors.muted,
        ),
        AppSpace.gapMd,
        Wrap(
          spacing: AppSpace.md,
          children: <Widget>[
            AppButton.primary(
              context.tr(
                status.installed || status.state == 'unknown'
                    ? 'helper.repair'
                    : 'helper.install',
              ),
              icon: FluentIcons.person_lock_24_regular,
              busy: _busy,
              onPressed: () => _run(install: true),
            ),
            if (status.installed)
              AppButton.secondary(
                context.tr('helper.remove'),
                icon: FluentIcons.delete_24_regular,
                onPressed: () => _run(install: false),
              ),
          ],
        ),
      ],
    );
  }

  /// Maps the engine's service state onto a translation key.
  String helperStateKey(HelperStatus status) {
    if (status.usable) return 'ready';
    // No answer from the engine yet: never claim the helper is missing.
    if (status.state == 'unknown') return 'unknown';
    if (status.reachable) return 'unelevated';
    if (status.installed && status.running) return 'not_answering';
    if (status.installed) return 'not_running';
    return 'missing';
  }

  Future<void> _run({required bool install}) async {
    final messenger = ScaffoldMessenger.of(context);
    final notifier = ref.read(helperStatusProvider.notifier);
    final done = context.tr(
      install ? 'helper.installDone' : 'helper.removeDone',
    );
    final failed = context.tr('helper.failed');
    setState(() => _busy = true);
    try {
      if (install) {
        await notifier.install();
      } else {
        await notifier.remove();
      }
      showSettingsSnack(messenger, done);
    } catch (e) {
      showSettingsSnack(messenger, failed, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}
