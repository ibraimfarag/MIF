import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_button.dart';
import 'app_text.dart';

/// The shape every screen shows when it has nothing to show: an icon, a title,
/// a line of explanation and (usually) an action that fixes the emptiness.
///
/// It is centred in whatever it is given, so a screen wraps it in an `Expanded`
/// or an `AppCard` and does not position it by hand.
class AppEmptyState extends StatelessWidget {
  const AppEmptyState({
    super.key,
    this.icon,
    this.title,
    this.titleKey,
    this.body,
    this.bodyKey,
    this.action,
  }) : assert(title != null || titleKey != null,
            'an empty state needs a title or a titleKey');

  final IconData? icon;
  final String? title;
  final String? titleKey;
  final String? body;
  final String? bodyKey;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final hasBody = body != null || bodyKey != null;
    return Center(
      child: Padding(
        padding: AppSpace.page,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: AppIconSize.xl, color: AppColors.muted),
              AppSpace.gapXl,
            ],
            AppText.title(appLabel(context, key: titleKey, text: title),
                textAlign: TextAlign.center),
            if (hasBody) ...<Widget>[
              AppSpace.gapSm,
              AppText.caption(appLabel(context, key: bodyKey, text: body),
                  textAlign: TextAlign.center),
            ],
            if (action != null) ...<Widget>[
              AppSpace.gapXl,
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// A centred spinner with an optional caption. The spinner is the theme's
/// (`progressIndicatorTheme` → [AppColors.cyan]).
class AppLoadingState extends StatelessWidget {
  const AppLoadingState({super.key, this.label, this.labelKey});

  final String? label;
  final String? labelKey;

  @override
  Widget build(BuildContext context) {
    final hasLabel = label != null || labelKey != null;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(
            width: AppIconSize.md,
            height: AppIconSize.md,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          if (hasLabel) ...<Widget>[
            AppSpace.gapXl,
            AppText.caption(appLabel(context, key: labelKey, text: label)),
          ],
        ],
      ),
    );
  }
}

/// The failure panel: what went wrong, and the action that retries it.
///
/// The ground is [AppColors.errorWash] and the heading `red`; the body copy and
/// the fix line stay [AppColors.text] so the panel only ever uses the pairs the
/// contrast audit measures on the error wash.
///
/// [retry] is nullable because the honest failure that has no retry (a build
/// with no engine, a permission that will never be granted) should show neither
/// a spinner nor a button that cannot help.
class AppErrorState extends StatelessWidget {
  const AppErrorState({
    super.key,
    this.title,
    this.titleKey,
    this.reason,
    this.reasonKey,
    this.fix,
    this.fixKey,
    this.retry,
    this.retryLabel,
    this.retryLabelKey,
  }) : assert(title != null || titleKey != null,
            'an error state needs a title or a titleKey'),
       assert(retry == null || retryLabel != null || retryLabelKey != null,
            'a retry needs a label or a labelKey');

  final String? title;
  final String? titleKey;
  final String? reason;
  final String? reasonKey;

  /// The one line that says what the operator can do about it.
  final String? fix;
  final String? fixKey;
  final VoidCallback? retry;
  final String? retryLabel;
  final String? retryLabelKey;

  @override
  Widget build(BuildContext context) {
    final hasReason = reason != null || reasonKey != null;
    final hasFix = fix != null || fixKey != null;
    return Container(
      padding: AppSpace.card,
      decoration: BoxDecoration(
        color: AppColors.errorWash,
        borderRadius: AppRadius.borderLg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(FluentIcons.error_circle_24_regular,
                  size: AppIconSize.sm, color: AppColors.red),
              AppSpace.gapSm,
              Expanded(
                child: AppText.title(
                    appLabel(context, key: titleKey, text: title),
                    color: AppColors.red),
              ),
            ],
          ),
          if (hasReason) ...<Widget>[
            AppSpace.gapMd,
            AppText.body(appLabel(context, key: reasonKey, text: reason)),
          ],
          if (hasFix) ...<Widget>[
            AppSpace.gapSm,
            AppText.body(appLabel(context, key: fixKey, text: fix),
                color: AppColors.textStrong),
          ],
          if (retry != null) ...<Widget>[
            AppSpace.gapXl,
            AppButton.secondary(
                appLabel(context, key: retryLabelKey, text: retryLabel),
                onPressed: retry),
          ],
        ],
      ),
    );
  }
}

/// A placeholder block for content that is still loading. It is a
/// [AppColors.surfaceSunken] rectangle — no shimmer text and no spinner, so a
/// page in flight keeps its final layout.
class AppSkeleton extends StatelessWidget {
  const AppSkeleton({
    super.key,
    this.width,
    this.height = AppSpace.xxl,
    this.radius = AppRadius.borderSm,
  });

  final double? width;
  final double height;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(color: AppColors.surfaceSunken, borderRadius: radius),
    );
  }
}

/// The tone of an [AppInlineNotice]: which wash the note sits on and which hue
/// its icon takes.
enum AppNoticeTone { info, success, warning, error }

/// A one-line note inside a page — the info banner, the success toast, the
/// warning under a form. It is not a dialog and not a snack bar: it lives in
/// the flow, on the same wash the matching badge uses, so the operator reads
/// the colour the same way everywhere.
class AppInlineNotice extends StatelessWidget {
  const AppInlineNotice({
    super.key,
    this.message,
    this.messageKey,
    this.tone = AppNoticeTone.info,
    this.icon,
    this.action,
  }) : assert(message != null || messageKey != null,
            'a notice needs a message or a messageKey');

  final String? message;
  final String? messageKey;
  final AppNoticeTone tone;
  final IconData? icon;
  final Widget? action;

  Color get _wash => switch (tone) {
        AppNoticeTone.info => AppColors.accentWash,
        AppNoticeTone.success => AppColors.successWash,
        AppNoticeTone.warning => AppColors.warningWash,
        AppNoticeTone.error => AppColors.errorWash,
      };

  Color get _hue => switch (tone) {
        AppNoticeTone.info => AppColors.cyan,
        AppNoticeTone.success => AppColors.green,
        AppNoticeTone.warning => AppColors.orange,
        AppNoticeTone.error => AppColors.red,
      };

  IconData get _defaultIcon => switch (tone) {
        AppNoticeTone.info => FluentIcons.info_24_regular,
        AppNoticeTone.success => FluentIcons.checkmark_circle_24_regular,
        AppNoticeTone.warning => FluentIcons.warning_24_regular,
        AppNoticeTone.error => FluentIcons.error_circle_24_regular,
      };

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: AppSpace.cardTight,
      decoration: BoxDecoration(
        color: _wash,
        borderRadius: AppRadius.borderLg,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon ?? _defaultIcon, size: AppIconSize.sm, color: _hue),
          AppSpace.gapMd,
          Expanded(
            child: AppText.body(
                appLabel(context, key: messageKey, text: message),
                color: AppColors.text),
          ),
          if (action != null) ...<Widget>[
            AppSpace.gapMd,
            action!,
          ],
        ],
      ),
    );
  }
}
