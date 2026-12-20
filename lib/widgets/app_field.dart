import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/services.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_button.dart';
import 'app_text.dart';

/// The shared label-then-control field, and the four controls beside it. All of
/// them take the theme's field ground, border, radius and focus ring
/// (`inputDecorationTheme`), so a form cannot invent its own.
class AppTextField extends StatelessWidget {
  const AppTextField({
    super.key,
    this.label,
    this.labelKey,
    this.hint,
    this.hintKey,
    this.controller,
    this.suffix,
    this.error,
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.obscure = false,
    this.maxLines = 1,
    this.enabled = true,
  });

  final String? label;
  final String? labelKey;
  final String? hint;
  final String? hintKey;
  final TextEditingController? controller;
  final Widget? suffix;
  final String? error;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final FocusNode? focusNode;
  final bool obscure;

  /// 1 for a single line; more for a list (canary paths, a hosts-file block).
  final int maxLines;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final text = TextField(
      controller: controller,
      focusNode: focusNode,
      obscureText: obscure,
      maxLines: maxLines,
      enabled: enabled,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        hintText: appLabelOrNull(context, key: hintKey, text: hint),
        errorText: error,
        suffixIcon: suffix,
      ),
    );
    if (label == null && labelKey == null) return text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppText.label(appLabel(context, key: labelKey, text: label)),
        AppSpace.gapSm,
        text,
      ],
    );
  }
}

/// One option in an [AppSelect].
class AppSelectItem<T> {
  const AppSelectItem(this.value, this.label);

  final T value;
  final String label;
}

/// A single-choice dropdown.
///
/// It is a [DropdownButton] inside a box painted from the theme's
/// `inputDecorationTheme` — the same ground, radius and border a text field
/// uses — with the focused border (the focus ring) swapped in while the control
/// has focus. `DropdownButtonFormField` is avoided on purpose: its `value`
/// argument is deprecated and its `initialValue` is not re-read on rebuild, so
/// a controlled select cannot use it.
class AppSelect<T> extends StatefulWidget {
  const AppSelect({
    super.key,
    this.label,
    this.labelKey,
    this.hint,
    this.hintKey,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String? label;
  final String? labelKey;
  final String? hint;
  final String? hintKey;
  final T? value;
  final List<AppSelectItem<T>> items;
  final ValueChanged<T?> onChanged;

  @override
  State<AppSelect<T>> createState() => _AppSelectState<T>();
}

class _AppSelectState<T> extends State<AppSelect<T>> {
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() => setState(() {});

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).inputDecorationTheme;
    final enabled = theme.enabledBorder as OutlineInputBorder?;
    final focused = theme.focusedBorder as OutlineInputBorder?;
    final border = (_focus.hasFocus ? focused : enabled) ?? enabled;
    final box = Container(
      padding: AppSpace.cardTight,
      decoration: BoxDecoration(
        color: _focus.hasFocus
            ? AppColors.accentWash
            : (theme.fillColor ?? AppColors.surfaceRaised),
        borderRadius: border?.borderRadius ?? AppRadius.borderMd,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          focusNode: _focus,
          value: widget.value,
          isExpanded: true,
          dropdownColor: AppColors.surfaceRaised,
          borderRadius: AppRadius.borderLg,
          icon: const Icon(FluentIcons.chevron_down_24_regular, size: AppIconSize.sm),
          hint: widget.hint == null && widget.hintKey == null
              ? null
              : Text(appLabel(context, key: widget.hintKey, text: widget.hint)),
          items: <DropdownMenuItem<T>>[
            for (final item in widget.items)
              DropdownMenuItem<T>(value: item.value, child: Text(item.label)),
          ],
          onChanged: widget.onChanged,
        ),
      ),
    );
    if (widget.label == null && widget.labelKey == null) return box;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppText.label(
          appLabel(context, key: widget.labelKey, text: widget.label),
        ),
        AppSpace.gapSm,
        box,
      ],
    );
  }
}

/// The shared switch row: the label (and an optional caption that says what the
/// switch costs) on the start side, the themed `Switch` on the end side.
class AppSwitchRow extends StatelessWidget {
  const AppSwitchRow({
    super.key,
    this.label,
    this.labelKey,
    this.caption,
    this.captionKey,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  }) : assert(
         label != null || labelKey != null,
         'a switch row needs a label or a labelKey',
       );

  final String? label;
  final String? labelKey;
  final String? caption;
  final String? captionKey;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final hasCaption = caption != null || captionKey != null;
    final name = appLabel(context, key: labelKey, text: label);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              AppText.subtitle(name),
              if (hasCaption) ...<Widget>[
                AppSpace.gapXs,
                AppText.caption(
                  appLabel(context, key: captionKey, text: caption),
                ),
              ],
            ],
          ),
        ),
        AppSpace.gapMd,
        // The toggle carries the row's own words: a reader tabs to the switch
        // itself, not to the sentence beside it, and a toggle with no name is one
        // it cannot describe. The UI ledger reads the same label.
        Semantics(
          label: name,
          child: Switch(value: value, onChanged: enabled ? onChanged : null),
        ),
      ],
    );
  }
}

/// A numeric field with optional minus/plus steppers.
///
/// The keyboard is `digitsOnly`, so the field cannot hold a value the audit
/// settings would reject; [step] adds the two steppers, which clamp into
/// `[min, max]` and write back through [onChanged].
class AppNumberField extends StatelessWidget {
  const AppNumberField({
    super.key,
    this.label,
    this.labelKey,
    required this.controller,
    required this.onChanged,
    this.step,
    this.min,
    this.max,
  });

  final String? label;
  final String? labelKey;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final int? step;
  final int? min;
  final int? max;

  void _bump(int delta) {
    var next = (int.tryParse(controller.text) ?? 0) + delta;
    if (min != null && next < min!) next = min!;
    if (max != null && next > max!) next = max!;
    controller.text = next.toString();
    onChanged(controller.text);
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.digitsOnly,
      ],
      onChanged: onChanged,
      decoration: InputDecoration(
        suffixIcon: step == null
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AppIconAction(
                    icon: FluentIcons.subtract_24_regular,
                    tooltip: '-',
                    onPressed: () => _bump(-step!),
                  ),
                  AppIconAction(
                    icon: FluentIcons.add_24_regular,
                    tooltip: '+',
                    onPressed: () => _bump(step!),
                  ),
                ],
              ),
      ),
    );
    if (label == null && labelKey == null) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppText.label(appLabel(context, key: labelKey, text: label)),
        AppSpace.gapSm,
        field,
      ],
    );
  }
}

/// A labelled slider with its current value read out in tabular figures, so the
/// number does not jitter while the handle is dragged.
class AppSliderRow extends StatelessWidget {
  const AppSliderRow({
    super.key,
    this.label,
    this.labelKey,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 100,
    this.divisions,
    this.showValue = true,
    this.enabled = true,
  }) : assert(
         label != null || labelKey != null,
         'a slider row needs a label or a labelKey',
       );

  final String? label;
  final String? labelKey;
  final double value;
  final ValueChanged<double> onChanged;
  final double min;
  final double max;
  final int? divisions;
  final bool showValue;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final name = appLabel(context, key: labelKey, text: label);
    return Row(
      children: <Widget>[
        AppText.body(name),
        AppSpace.gapMd,
        Expanded(
          // A slider names itself after its row, for the same reason the switch
          // does: a reader lands on the handle, not on the word beside it.
          child: Semantics(
            label: name,
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              activeColor: AppColors.cyan,
              onChanged: enabled ? onChanged : null,
            ),
          ),
        ),
        if (showValue) ...<Widget>[
          AppSpace.gapMd,
          SizedBox(
            width: AppSpace.giant,
            child: AppNumber(
              value.round().toString(),
              slot: AppTextSlot.caption,
              color: AppColors.muted,
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ],
    );
  }
}

