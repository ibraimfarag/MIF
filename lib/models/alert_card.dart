// One in-app alert card, as the engine's gate pushes it (D-024,
// `engine/src/notify/alert.rs`).
//
// The engine decides *whether* there is a card and writes its title and body,
// so the copy follows `settings.lang` in one place and a new event type cannot
// invent its own wording. This class only reads what arrived and answers the
// two questions the UI still has: what colour and icon it wears, and where a tap
// should go.

import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/theme/app_theme.dart';

class AlertCard {
  const AlertCard({
    required this.kind,
    required this.severity,
    required this.title,
    required this.body,
    this.detail,
    this.bugId,
    this.reportKind,
    this.repeatCount = 1,
  });

  /// The producer class: `guard`, `canary`, `scan`, `quarantine`, `protection`,
  /// `crash` or `integrity`.
  final String kind;

  /// `critical`, `high`, `medium` or `low` — the engine's own severity.
  final String severity;
  final String title;
  final String body;

  /// The technical line under the plain sentence: a file name, a path, a
  /// rule name. Rendered on its own, left-to-right, so it never scrambles
  /// the Arabic around it and never has to be understood to understand
  /// the alert.
  final String? detail;

  /// Only a crash card has one: the report the engine filed (ز2-ج).
  final String? bugId;

  /// Only a crash card: the engine's report kind (`panic`, `unclean-exit`,
  /// `hang`), which picks the icon.
  final String? reportKind;

  /// How many identical cards this one stands for. The queue collapses a
  /// flood of the same alert into the newest card and counts the rest
  /// here, so the corner shows one card with a `×N` instead of a stack.
  final int repeatCount;

  factory AlertCard.fromJson(Map<String, dynamic> json) => AlertCard(
        kind: json['kind'] as String? ?? '',
        severity: json['severity'] as String? ?? '',
        title: json['title'] as String? ?? '',
        body: json['body'] as String? ?? '',
        detail: json['detail'] as String?,
        bugId: json['bug_id'] as String?,
        reportKind: json['report_kind'] as String?,
        repeatCount: json['repeat_count'] as int? ?? 1,
      );

  AlertCard copyWith({int? repeatCount}) => AlertCard(
        kind: kind,
        severity: severity,
        title: title,
        body: body,
        detail: detail,
        bugId: bugId,
        reportKind: reportKind,
        repeatCount: repeatCount ?? this.repeatCount,
      );

  /// The colour comes from the palette and never from a literal: the contrast
  /// audit measures the tokens on both surfaces, and a card is 10-12 px text
  /// (`test/dark_contrast_audit_test.dart`, `test/light_contrast_audit_test.dart`).
  Color get severityColor => switch (severity) {
        'critical' => AppColors.red,
        'high' => AppColors.orange,
        'medium' => AppColors.yellow,
        _ => AppColors.cyan,
      };

  IconData get icon => switch (kind) {
        'crash' => switch (reportKind) {
            'hang' => FluentIcons.hourglass_24_regular,
            'panic' => FluentIcons.error_circle_24_regular,
            'unclean-exit' => FluentIcons.power_24_regular,
            _ => FluentIcons.bug_24_regular,
          },
        'canary' => FluentIcons.animal_cat_24_regular,
        'scan' => FluentIcons.bug_24_regular,
        'quarantine' => FluentIcons.lock_closed_24_regular,
        'protection' => FluentIcons.shield_24_regular,
        'integrity' => FluentIcons.shield_dismiss_24_regular,
        // The filtering layer losing an object (D-044): the layer itself is what
        // was removed, so the card wears the firewall's own shield, not a bug.
        'firewall' => FluentIcons.shield_24_regular,
        'update' => FluentIcons.arrow_download_24_regular,
        _ => FluentIcons.alert_24_regular,
      };

  /// Where a tap goes: the one screen that explains this class of alert. A
  /// crash card opens Settings, where Diagnostics lists the report.
  String get route => switch (kind) {
        'canary' => '/canaries',
        'scan' => '/scanner',
        'quarantine' => '/scanner',
        'protection' => '/hardening',
        'crash' => '/settings',
        // The manifest verdict is explained in Settings → About (ج2, D-025).
        'integrity' => '/settings',
        // The connection list is where a block is written and where the engine's
        // filtering status is read, so that is where a removed layer is acted on.
        'firewall' => '/network',
        'update' => '/settings',
        _ => '/guard',
      };
}
