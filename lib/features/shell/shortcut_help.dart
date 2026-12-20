// The `?` help sheet.
//
// It prints [appShortcuts] — the same list the key handler matches against — so
// a binding cannot exist without being documented, and the sheet cannot
// document one that does not fire.

import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/app_button.dart';
import 'package:mics_app/widgets/app_dialog.dart';
import 'package:mics_app/widgets/app_text.dart';

import 'shortcuts.dart';

/// Opens the shortcut sheet. Resolves when the operator closes it.
Future<void> showShortcutHelp(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => AppDialog(
      titleKey: 'shell.help.title',
      icon: FluentIcons.keyboard_24_regular,
      constraints: const BoxConstraints(maxWidth: _helpWidth),
      actions: <Widget>[
        AppButton(
          labelKey: 'shell.help.close',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final shortcut in appShortcuts)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: _helpKeysWidth,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpace.md, vertical: AppSpace.xs),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceSunken,
                        borderRadius: AppRadius.borderSm,
                      ),
                      child: AppText.micro(shortcut.keys,
                          color: AppColors.text, textAlign: TextAlign.center),
                    ),
                  ),
                  SizedBox(width: AppSpace.lg),
                  Expanded(
                    child: AppText.body(context.tr(shortcut.labelKey)),
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

/// The sheet is one column, so its width is the key column plus the label.
const double _helpWidth = 460;

/// Wide enough for `Ctrl+1…9` without wrapping.
const double _helpKeysWidth = 112;

