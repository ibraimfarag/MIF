import 'package:flutter/material.dart';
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
              Text('MI CS — Mourad Ibrahim Cyber Security',
                  style: TextStyle(color: AppColors.text, fontSize: 12.5)),
              AppSpace.gapXs,
              AppText.caption(context.tr('app.tagline')),
              AppSpace.gapXs,
              Text('GPL-3.0-or-later · no telemetry · offline-first',
                  style: TextStyle(color: AppColors.muted, fontSize: 10.5)),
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
        icon = Icons.verified_user_outlined;
        color = AppColors.green;
        copy = context.tr('settings.integrityOk');
        break;
      case PackageIntegrity.untrustedCertificate:
        icon = Icons.gpp_maybe_outlined;
        color = AppColors.muted;
        copy = context.tr('settings.integrityUntrusted');
        break;
      case PackageIntegrity.unverified:
      case PackageIntegrity.unknown:
        icon = Icons.gpp_bad_outlined;
        color = AppColors.orange;
        copy = context.tr('settings.integrityUnverified');
        break;
    }

    final line = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(copy, style: TextStyle(color: color, fontSize: 10.5)),
        ),
      ],
    );
    if (!integrity.warns) return line;
    // The notice wears the error banner's pair - orange on the red 8 % fill -
    // which is the contrast the audit already measures.
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.red.withValues(alpha: 0.4)),
      ),
      child: line,
    );
  }
}
