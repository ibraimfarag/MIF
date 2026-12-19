import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// The colour a badge speaks with. The hue is a wash for the ground and the
/// family's bright value for the ink — a pair measured in `docs/CONTRAST.md`
/// (red on `errorWash`, orange on `warningWash`), not a value picked here.
enum AppBadgeTone { error, success, warning, info, neutral }

/// A short status pill: a wash ground, the family's hue as ink, optionally
/// preceded by a small icon.
///
/// The ground/ink pairs come from the palette so the badge cannot use a colour
/// the contrast audit has not measured:
///
///  * error → `errorWash` + `red`
///  * success → `successWash` + `green`
///  * warning → `warningWash` + `orange`
///  * info → `accentWash` + `cyan`
///  * neutral → `surfaceSunken` + `muted`
class AppBadge extends StatelessWidget {
  const AppBadge({
    super.key,
    required this.label,
    this.tone = AppBadgeTone.neutral,
    this.icon,
  }) : severity = null;

  const AppBadge.error(this.label, {super.key, this.icon})
      : tone = AppBadgeTone.error,
        severity = null;

  const AppBadge.success(this.label, {super.key, this.icon})
      : tone = AppBadgeTone.success,
        severity = null;

  const AppBadge.warning(this.label, {super.key, this.icon})
      : tone = AppBadgeTone.warning,
        severity = null;

  const AppBadge.info(this.label, {super.key, this.icon})
      : tone = AppBadgeTone.info,
        severity = null;

  const AppBadge.neutral(this.label, {super.key, this.icon})
      : tone = AppBadgeTone.neutral,
        severity = null;

  /// A badge whose colour is the audit severity: Critical/High/Medium map to
  /// red/orange/yellow, anything else to muted. `yellow` has no wash, so the
  /// Medium ground is the sunken well; that is the one place the palette allows
  /// `yellow` as text (a severity), per `docs/DESIGN.md`.
  AppBadge.severity(this.label, {super.key, required String severity, this.icon})
      : tone = _toneForSeverity(severity),
        severity = severity;

  final String label;
  final AppBadgeTone tone;
  final IconData? icon;

  /// The severity this badge names, when it was built with [AppBadge.severity];
  /// null for a tone badge.
  final String? severity;

  static AppBadgeTone _toneForSeverity(String severity) {
    // The audit names its severities `Critical`/`High`; the engine's alert
    // cards push the same bands lower case. One scale, two spellings, so the
    // lookup folds the case instead of matching twice.
    final s = severity.toLowerCase();
    return switch (s) {
      'critical' => AppBadgeTone.error,
      'high' => AppBadgeTone.warning,
      _ => AppBadgeTone.neutral,
    };
  }

  /// The ground for a tone.
  static Color groundFor(AppBadgeTone tone) => switch (tone) {
        AppBadgeTone.error => AppColors.errorWash,
        AppBadgeTone.success => AppColors.successWash,
        AppBadgeTone.warning => AppColors.warningWash,
        AppBadgeTone.info => AppColors.accentWash,
        AppBadgeTone.neutral => AppColors.surfaceSunken,
      };

  /// The ink for a tone.
  static Color inkFor(AppBadgeTone tone) => switch (tone) {
        AppBadgeTone.error => AppColors.red,
        AppBadgeTone.success => AppColors.green,
        AppBadgeTone.warning => AppColors.orange,
        AppBadgeTone.info => AppColors.cyan,
        AppBadgeTone.neutral => AppColors.muted,
      };

  /// The ink for a severity string; a badge built to show one severity knows its
  /// hue even though it shares a tone with its neighbours. Case is folded, as
  /// in [_toneForSeverity]: the audit spells the bands one way, the engine
  /// another.
  static Color severityInk(String severity) {
    final s = severity.toLowerCase();
    return switch (s) {
      'critical' => AppColors.red,
      'high' => AppColors.orange,
      'medium' => AppColors.yellow,
      _ => AppColors.muted,
    };
  }

  @override
  Widget build(BuildContext context) {
    final ink = severity != null ? severityInk(severity!) : inkFor(tone);
    final text = context.textTheme.labelMedium!.copyWith(color: ink);
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.md, vertical: AppSpace.xs),
      decoration: BoxDecoration(
        color: groundFor(tone),
        borderRadius: AppRadius.borderXs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: AppIconSize.xs, color: ink),
            SizedBox(width: AppSpace.sm),
          ],
          Text(label, style: text),
        ],
      ),
    );
  }
}

/// A dot in a severity hue plus its label, for a dense list where a full pill
/// would be too wide. The label is body copy, not the hue: only the dot carries
/// the colour.
class AppSeverityDot extends StatelessWidget {
  const AppSeverityDot({
    super.key,
    required this.label,
    required this.color,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: AppSpace.sm,
          height: AppSpace.sm,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        AppSpace.gapHMd,
        AppText(label, slot: AppTextSlot.caption),
      ],
    );
  }
}
