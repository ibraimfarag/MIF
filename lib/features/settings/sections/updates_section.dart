import 'package:mics_app/core/theme/app_theme.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import '../settings_sections.dart';
import '../widgets/settings_layout.dart';
import '../widgets/settings_text_field.dart';

/// Updates: where the app looks for a new version, on which channel, and the
/// one button that asks.
///
/// Nothing is fetched on its own: an empty manifest URL means the channel's own
/// feed, and the check is what goes and reads it.
class UpdatesSection extends ConsumerWidget {
  const UpdatesSection({
    super.key,
    required this.s,
    required this.highlight,
    required this.ipc,
  });

  final AppSettings s;
  final String? highlight;
  final EngineIpc ipc;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(settingsProvider.notifier);
    return SettingsCard(
      icon: SettingsSection.updates.icon,
      titleKey: SettingsSection.updates.titleKey,
      children: <Widget>[
        settingsField(
          id: 'manifestUrl',
          highlight: highlight,
          child: SettingsTextField(
            id: 'manifestUrl',
            labelKey: 'settings.manifestUrl',
            hintKey: 'settings.manifestUrlDefault',
            initial: s.updateManifestUrl,
            save: (url) => notifier.setUpdates(url, s.updateChannel),
            verifyKey: 'update_manifest_url',
          ),
        ),
        // Empty stopped meaning «off»: the engine reads the channel's own feed
        // unless the user typed a URL — and nothing is fetched on its own.
        AppText.caption(context.tr('settings.manifestHint')),
        settingsField(
          id: 'channel',
          highlight: highlight,
          child: AppSelect<String>(
            labelKey: 'settings.channel',
            value: s.updateChannel,
            items: <AppSelectItem<String>>[
              const AppSelectItem<String>('stable', 'stable'),
              const AppSelectItem<String>('beta', 'beta'),
            ],
            onChanged: (channel) {
              if (channel != null) {
                notifier.setUpdates(s.updateManifestUrl, channel);
              }
            },
          ),
        ),
        settingsField(
          id: 'updateCheck',
          highlight: highlight,
          child: UpdatePanel(
            manifestUrl: s.updateManifestUrl,
            channel: s.updateChannel,
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------- moved in place

/// Update flow: check → show version + notes → download → apply.
class UpdatePanel extends ConsumerStatefulWidget {
  const UpdatePanel({
    super.key,
    required this.manifestUrl,
    required this.channel,
  });
  final String manifestUrl;
  final String channel;

  @override
  ConsumerState<UpdatePanel> createState() => UpdatePanelState();
}

class UpdatePanelState extends ConsumerState<UpdatePanel> {
  bool _checking = false;
  bool _installing = false;
  Map<String, dynamic>? _info;
  String? _error;

  /// The engine refuses an update signed by a certificate this copy does
  /// not pin with a stable token; the person reading the screen gets the
  /// friendly, localised sentence, not thumbprints.
  String _friendly(Object e) {
    final text = '$e';
    if (text.contains('[update-signer-untrusted]')) {
      return context.tr('update.signerUntrusted');
    }
    return text;
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final res = await ref.read(engineIpcProvider).request('update.check');
      setState(() => _info = (res as Map).cast<String, dynamic>());
    } catch (e) {
      setState(() => _error = _friendly(e));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _install() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _installing = true;
      _error = null;
    });
    try {
      // A release ZIP can take minutes on a slow line; the default 120 s
      // deadline would abandon the wait while the engine keeps downloading.
      await ref
          .read(engineIpcProvider)
          .request('update.download', null, const Duration(minutes: 10));
      await ref.read(engineIpcProvider).request('update.apply');
      if (!mounted) return;
      showSettingsSnack(messenger, context.tr('update.installed'));
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _friendly(e));
      showSettingsSnack(
        messenger,
        '${context.tr('update.failed')}: ${_friendly(e)}',
        error: true,
      );
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _info?['status'] as String?;
    final current = _info?['current']?.toString() ?? '';
    final latest = _info?['latest']?.toString() ?? '';
    final notes = _info?['notes_en']?.toString() ?? '';
    // Which feed answered, not which feed was configured: with an empty URL the
    // engine reads its channel's own feed (D-046), and the answer says which one —
    // an update check nobody can check is just a claim.
    final feed = _info?['manifest_url']?.toString() ?? widget.manifestUrl;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            AppButton.secondary(
              context.tr('settings.checkNow'),
              icon: FluentIcons.cloud_arrow_down_24_regular,
              busy: _checking,
              onPressed: _check,
            ),
            const SizedBox(width: AppSpace.md),
            Text(
              widget.channel,
              style: AppTheme.mono(
                size: AppTypography.micro,
                color: AppColors.muted,
              ),
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          AppSpace.gapMd,
          AppText.caption(_error!, color: AppColors.orange),
        ],
        if (status == 'disabled') ...<Widget>[
          AppSpace.gapMd,
          // The engine's own reason: the only way to reach this state is the
          // MICS_UPDATE_MANIFEST_URL=off hook, and inventing a second wording for
          // it here would be one more sentence to keep true.
          AppText.caption(
            _info?['detail']?.toString() ?? '',
            color: AppColors.muted,
          ),
        ],
        if (status != null &&
            status != 'disabled' &&
            feed.isNotEmpty) ...<Widget>[
          AppSpace.gapSm,
          Text(
            '${context.tr('settings.manifestUrl')}: $feed',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.mono(
              size: AppTypography.micro,
              color: AppColors.muted,
            ),
          ),
        ],
        if (status == 'up_to_date') ...<Widget>[
          AppSpace.gapMd,
          Row(
            children: <Widget>[
              Icon(
                FluentIcons.checkmark_circle_24_filled,
                size: AppIconSize.xs,
                color: AppColors.green,
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: AppText.caption(
                  '${context.tr('update.upToDate')} · '
                  '${context.tr('update.current').replaceAll('{version}', current)}',
                  color: AppColors.text,
                ),
              ),
            ],
          ),
        ],
        if (status == 'available') ...<Widget>[
          AppSpace.gapMd,
          AppText.label(
            context.tr('update.available').replaceAll('{version}', latest),
            color: AppColors.cyan,
          ),
          AppSpace.gapXs,
          Text(
            context.tr('update.current').replaceAll('{version}', current),
            style: AppTheme.mono(
              size: AppTypography.caption,
              color: AppColors.muted,
            ),
          ),
          if (notes.isNotEmpty) ...<Widget>[
            AppSpace.gapSm,
            AppText.caption(context.tr('update.notes'), color: AppColors.text),
            AppText.caption(
              notes,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          AppSpace.gapMd,
          AppButton.primary(
            context.tr('update.download'),
            icon: FluentIcons.arrow_download_24_regular,
            busy: _installing,
            onPressed: _install,
          ),
        ],
      ],
    );
  }
}
