import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/package_integrity.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import '../settings_sections.dart';
import '../widgets/settings_layout.dart';

/// About: what this is, under which licence, and whether the files on disk are
/// still the ones that were signed.
///
/// The product name and the licence line stay in Latin script on purpose: a name
/// is not translated, and a licence identifier is read against the GPL text.
class AboutSection extends ConsumerWidget {
  const AboutSection({super.key, required this.highlight});

  final String? highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsCard(
      icon: SettingsSection.about.icon,
      titleKey: SettingsSection.about.titleKey,
      children: <Widget>[
        settingsField(
          id: 'about',
          highlight: highlight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.body('MICS — Machine Intel Cyber Security'),
              AppSpace.gapXs,
              AppText.caption(context.tr('app.tagline')),
              AppSpace.gapXs,
              AppText.caption(
                'GPL-3.0-or-later · no telemetry · offline-first',
              ),
              AppSpace.gapXs,
              AppText.caption('Built by the KullWorks team'),
              AppSpace.gapXs,
              AppText.caption('© 2026 KullWorks. All rights reserved.'),
            ],
          ),
        ),
        settingsField(
          id: 'integrity',
          highlight: highlight,
          child: const IntegrityLine(),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------- moved in place

/// Is this copy the one that was published? (ج2, D-025)
///
/// One line, always in the same place: green when the engine proved it, quiet
/// when the only unknown is whether *this machine* trusts the release
/// certificate (a self-signed build is not a fault), and the notice when the
/// engine's own signed manifest disagrees with the files beside it. The alert
/// card raised at startup says which file moved; this says what to do.
class IntegrityLine extends ConsumerWidget {
  const IntegrityLine({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final integrity =
        ref.watch(packageIntegrityProvider).value ?? PackageIntegrity.unknown;
    if (!integrity.known) return const SizedBox.shrink();

    late final IconData icon;
    late final Color color;
    late final String copy;
    switch (integrity) {
      case PackageIntegrity.ok:
        icon = FluentIcons.shield_checkmark_24_regular;
        color = AppColors.green;
        copy = context.tr('settings.integrityOk');
        break;
      case PackageIntegrity.untrustedCertificate:
        icon = FluentIcons.shield_error_24_regular;
        color = AppColors.muted;
        copy = context.tr('settings.integrityUntrusted');
        break;
      case PackageIntegrity.unverified:
      case PackageIntegrity.unknown:
        icon = FluentIcons.shield_dismiss_24_regular;
        color = AppColors.orange;
        copy = context.tr('settings.integrityUnverified');
        break;
    }

    if (!integrity.warns) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: AppIconSize.xs, color: color),
          const SizedBox(width: AppSpace.sm),
          Expanded(child: AppText.caption(copy, color: color)),
        ],
      );
    }
    // The alert wears the warning pair — `warningWash` under the body ink, the
    // hue in the icon — so every colour of it is a pair the audit measures
    // instead of a blend composed here.
    return AppInlineNotice(
      tone: AppNoticeTone.warning,
      message: copy,
      icon: icon,
    );
  }
}
