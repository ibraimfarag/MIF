import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/services.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_button.dart';
import 'app_text.dart';

/// The floating-surface shape: `surfaceRaised`, [AppRadius.xl], a 1 px border,
/// no elevation and no shadow.
///
/// [showConfirm] and [showPrompt] are the two dialogs a page should call; this
/// widget is public so a page with an unusual dialog (a details sheet) can keep
/// the same shape without copying the arguments.
class AppDialog extends StatelessWidget {
  const AppDialog({
    super.key,
    this.title,
    this.titleKey,
    this.icon,
    this.iconColor,
    this.constraints,
    this.actions = const <Widget>[],
    required this.child,
  }) : assert(title != null || titleKey != null,
            'a dialog needs a title or a titleKey');

  final String? title;
  final String? titleKey;
  final IconData? icon;
  final Color? iconColor;
  final BoxConstraints? constraints;
  final List<Widget> actions;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final heading = Row(
      children: <Widget>[
        if (icon != null) ...<Widget>[
          Icon(icon, size: AppIconSize.md, color: iconColor ?? AppColors.muted),
          AppSpace.gapMd,
        ],
        Expanded(
          child: AppText.title(
              appLabel(context, key: titleKey, text: title)),
        ),
      ],
    );
    return AlertDialog(
      backgroundColor: AppColors.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(AppSpace.xxl),
      constraints: constraints,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.borderXl,
        side: BorderSide.none,
      ),
      titlePadding: const EdgeInsets.fromLTRB(
          AppSpace.xxl, AppSpace.xxl, AppSpace.xxl, AppSpace.md),
      contentPadding: const EdgeInsets.fromLTRB(
          AppSpace.xxl, 0, AppSpace.xxl, AppSpace.xxl),
      actionsPadding: const EdgeInsets.fromLTRB(
          AppSpace.xxl, 0, AppSpace.xxl, AppSpace.xxl),
      title: heading,
      content: child,
      actions: actions,
    );
  }

  /// Asks a yes/no question and resolves to false when the operator dismisses
  /// the dialog (Escape or a barrier tap) rather than answering.
  ///
  /// [danger] paints the confirm action `red` — that is the only button in the
  /// product that uses the danger fill, and it is chosen here rather than by the
  /// caller so every destructive confirm looks the same.
  static Future<bool> showConfirm(
    BuildContext context, {
    String? title,
    String? titleKey,
    String? message,
    String? messageKey,
    required String confirmLabel,
    required String cancelLabel,
    bool danger = false,
    IconData? icon,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => _ConfirmDialog(
        title: title,
        titleKey: titleKey,
        message: message,
        messageKey: messageKey,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        danger: danger,
        icon: icon,
      ),
    );
    return result ?? false;
  }

  /// Asks for one line of text and resolves to the entered string, or null when
  /// the operator cancels.
  static Future<String?> showPrompt(
    BuildContext context, {
    String? title,
    String? titleKey,
    String? message,
    String? messageKey,
    String? hint,
    String? hintKey,
    String initialValue = '',
    required String confirmLabel,
    required String cancelLabel,
    bool obscure = false,
  }) {
    return showDialog<String>(
      context: context,
      builder: (BuildContext context) => _PromptDialog(
        title: title,
        titleKey: titleKey,
        message: message,
        messageKey: messageKey,
        hint: hint,
        hintKey: hintKey,
        initialValue: initialValue,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        obscure: obscure,
      ),
    );
  }
}

/// Enter activates the confirm action and Escape cancels, before the text field
/// or the barrier sees the key. A form's field handles its own Enter (submit),
/// so the wrapper only claims the keys nothing else took.
class _Keyed extends StatelessWidget {
  const _Keyed({
    required this.onEnter,
    required this.onEscape,
    required this.child,
  });

  final VoidCallback onEnter;
  final VoidCallback onEscape;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape) {
          onEscape();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) {
          onEnter();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }
}

class _ConfirmDialog extends StatelessWidget {
  const _ConfirmDialog({
    this.title,
    this.titleKey,
    this.message,
    this.messageKey,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.danger,
    this.icon,
  });

  final String? title;
  final String? titleKey;
  final String? message;
  final String? messageKey;
  final String confirmLabel;
  final String cancelLabel;
  final bool danger;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return _Keyed(
      onEnter: () => Navigator.of(context).pop(true),
      onEscape: () => Navigator.of(context).pop(false),
      child: AppDialog(
        title: title,
        titleKey: titleKey,
        icon: icon ?? (danger ? FluentIcons.warning_24_regular : FluentIcons.question_circle_24_regular),
        iconColor: danger ? AppColors.red : AppColors.muted,
        actions: <Widget>[
          AppButton.ghost(cancelLabel,
              onPressed: () => Navigator.of(context).pop(false)),
          danger
              ? AppButton.danger(confirmLabel,
                  onPressed: () => Navigator.of(context).pop(true))
              : AppButton.primary(confirmLabel,
                  onPressed: () => Navigator.of(context).pop(true)),
        ],
        child: message == null && messageKey == null
            ? const SizedBox.shrink()
            : AppText.body(appLabel(context, key: messageKey, text: message)),
      ),
    );
  }
}

class _PromptDialog extends StatefulWidget {
  const _PromptDialog({
    this.title,
    this.titleKey,
    this.message,
    this.messageKey,
    this.hint,
    this.hintKey,
    required this.initialValue,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.obscure,
  });

  final String? title;
  final String? titleKey;
  final String? message;
  final String? messageKey;
  final String? hint;
  final String? hintKey;
  final String initialValue;
  final String confirmLabel;
  final String cancelLabel;
  final bool obscure;

  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) {
    final hasMessage = widget.message != null || widget.messageKey != null;
    return _Keyed(
      onEnter: _submit,
      onEscape: () => Navigator.of(context).pop(),
      child: AppDialog(
        title: widget.title,
        titleKey: widget.titleKey,
        actions: <Widget>[
          AppButton.ghost(widget.cancelLabel,
              onPressed: () => Navigator.of(context).pop()),
          AppButton.primary(widget.confirmLabel, onPressed: _submit),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (hasMessage) ...<Widget>[
              AppText.body(
                  appLabel(context, key: widget.messageKey, text: widget.message)),
              AppSpace.gapXl,
            ],
            TextField(
              controller: _controller,
              autofocus: true,
              obscureText: widget.obscure,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                hintText: appLabelOrNull(context,
                    key: widget.hintKey, text: widget.hint),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
