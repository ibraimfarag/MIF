import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_button.dart';
import 'app_text.dart';

/// The label column's width in a key/value row. It is [AppSpace.giant] x 3 so a
/// stack of rows in a column aligns its values, and it comes from the spacing
/// grid rather than being a new number.
const double appKvLabelWidth = AppSpace.giant * 3;

/// A 1 px line in [AppColors.border], the only divider this UI draws.
class AppDivider extends StatelessWidget {
  const AppDivider({super.key});

  @override
  Widget build(BuildContext context) {
    return const SizedBox(height: 1);
  }
}

/// Copies [text] to the clipboard and shows a check mark in place of the copy
/// glyph for [AppMotion.calm].
///
/// It does not raise a snack bar itself: a "copied" message is user-facing text
/// and belongs to the page's language pack, so [onCopied] is where a page hangs
/// its own confirmation.
class AppCopyButton extends StatefulWidget {
  const AppCopyButton({
    super.key,
    required this.text,
    this.onCopied,
    this.tooltip,
  });

  final String text;
  final VoidCallback? onCopied;
  final String? tooltip;

  @override
  State<AppCopyButton> createState() => _AppCopyButtonState();
}

class _AppCopyButtonState extends State<AppCopyButton> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(AppMotion.calm, () {
      if (mounted) setState(() => _copied = false);
    });
    widget.onCopied?.call();
  }

  @override
  Widget build(BuildContext context) {
    return AppIconAction(
      icon: _copied ? FluentIcons.checkmark_24_regular : FluentIcons.copy_24_regular,
      color: _copied ? AppColors.green : AppColors.muted,
      tooltip: widget.tooltip,
      onPressed: _copy,
    );
  }
}

/// A labelled value: a caption in a fixed label column, the value beside it, and
/// an optional copy button for the values an operator pastes elsewhere (a hash,
/// a host, a token).
///
/// [mono] sets the value in tabular figures; it is the spelling every hash,
/// count and CVSS in the new screens uses.
class AppKvRow extends StatelessWidget {
  const AppKvRow({
    super.key,
    required this.label,
    required this.value,
    this.mono = false,
    this.copyable = false,
    this.copyText,
    this.copyTooltip,
  });

  final String label;
  final String value;
  final bool mono;
  final bool copyable;
  final String? copyText;
  final String? copyTooltip;

  @override
  Widget build(BuildContext context) {
    final valueWidget = mono
        ? AppNumber(value, slot: AppTextSlot.body)
        : AppText.body(value);
    final trailing = copyable
        ? Row(
            children: <Widget>[
              Expanded(child: valueWidget),
              AppCopyButton(
                text: copyText ?? value,
                tooltip: copyTooltip,
              ),
            ],
          )
        : valueWidget;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: appKvLabelWidth,
          child: AppText.caption(label),
        ),
        AppSpace.gapMd,
        Expanded(child: trailing),
      ],
    );
  }
}

/// A stack of [AppKvRow]s with an optional [AppDivider] between them; the
/// detail pane of a record is one of these.
class AppKvList extends StatelessWidget {
  const AppKvList({super.key, required this.rows, this.dividers = false});

  final List<Widget> rows;
  final bool dividers;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    for (int i = 0; i < rows.length; i++) {
      if (i > 0) {
        children.add(
          dividers
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: AppSpace.lg),
                  child: AppDivider(),
                )
              : AppSpace.gapLg,
        );
      }
      children.add(rows[i]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

