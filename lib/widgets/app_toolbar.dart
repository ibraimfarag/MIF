import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_text.dart';

/// A search input on the `surfaceSunken` well.
///
/// The leading magnifier and the clear button are the field's `prefixIcon` and
/// `suffixIcon`, so they follow the layout direction (right of the text in RTL)
/// instead of being placed by hand. The border and the focus ring come from the
/// theme ([AppColors.border], [AppColors.focusRing]); only the ground is
/// overridden, because a search well is meant to read as recessed.
class AppSearchField extends StatefulWidget {
  const AppSearchField({
    super.key,
    this.hint,
    this.hintKey,
    this.onChanged,
    this.focusNode,
    this.controller,
  });

  final String? hint;
  final String? hintKey;
  final ValueChanged<String>? onChanged;
  final FocusNode? focusNode;
  final TextEditingController? controller;

  @override
  State<AppSearchField> createState() => _AppSearchFieldState();
}

class _AppSearchFieldState extends State<AppSearchField> {
  late final TextEditingController _controller =
      widget.controller ?? TextEditingController();
  late final bool _ownsController = widget.controller == null;
  late bool _hasText = _controller.text.isNotEmpty;

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _clear() {
    _controller.clear();
    setState(() => _hasText = false);
    widget.onChanged?.call('');
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      focusNode: widget.focusNode,
      onChanged: (String value) {
        setState(() => _hasText = value.isNotEmpty);
        widget.onChanged?.call(value);
      },
      decoration: InputDecoration(
        hintText: appLabel(context, key: widget.hintKey, text: widget.hint),
        fillColor: AppColors.surfaceSunken,
        prefixIcon: Icon(FluentIcons.search_24_regular, size: AppIconSize.sm, color: AppColors.muted),
        suffixIcon: _hasText
            ? IconButton(
                icon: const Icon(FluentIcons.dismiss_24_regular, size: AppIconSize.sm),
                onPressed: _clear,
              )
            : null,
      ),
    );
  }
}

/// One choice in an [AppFilterChips] row.
class AppFilterOption<T> {
  const AppFilterOption(this.value, this.label);

  final T value;
  final String label;
}

/// A row of filter chips. A single-choice row replaces the selection; [multi]
/// toggles membership. The selected ground is [AppColors.accentWash]; the
/// radius, border and label style come from the chip theme.
class AppFilterChips<T> extends StatelessWidget {
  const AppFilterChips({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.multi = false,
  });

  final List<AppFilterOption<T>> options;
  final Set<T> selected;
  final ValueChanged<Set<T>> onChanged;
  final bool multi;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpace.md,
      runSpacing: AppSpace.sm,
      children: <Widget>[
        for (final option in options)
          FilterChip(
            label: Text(option.label),
            selected: selected.contains(option.value),
            showCheckmark: false,
            selectedColor: AppColors.accentWash,
            onSelected: (_) {
              final next = <T>{...selected};
              if (multi) {
                if (!next.remove(option.value)) next.add(option.value);
              } else {
                next
                  ..clear()
                  ..add(option.value);
              }
              onChanged(next);
            },
          ),
      ],
    );
  }
}

/// The control strip above a table: an optional [search], an optional
/// [filters] row and a trailing list of [actions].
///
/// Below [AppBreak.compact] it becomes two rows — search and filters on the
/// first, actions on the second — so a narrow window never pushes an action off
/// the edge.
class AppToolbar extends StatelessWidget {
  const AppToolbar({
    super.key,
    this.leading,
    this.search,
    this.filters,
    this.actions = const <Widget>[],
  });

  final Widget? leading;
  final Widget? search;
  final Widget? filters;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final hasQuery = search != null || filters != null;
    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (leading != null) ...<Widget>[leading!, AppSpace.gapMd],
          if (hasQuery)
            Row(
              children: <Widget>[
                if (search != null) Expanded(flex: 2, child: search!),
                if (search != null && filters != null) AppSpace.gapHMd,
                if (filters != null) Expanded(flex: 3, child: filters!),
              ],
            ),
          if (hasQuery && actions.isNotEmpty) AppSpace.gapMd,
          if (actions.isNotEmpty)
            Wrap(
              spacing: AppSpace.md,
              alignment: WrapAlignment.end,
              children: actions,
            ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        if (leading != null) ...<Widget>[leading!, AppSpace.gapHLg],
        if (search != null) Expanded(flex: 2, child: search!),
        if (search != null && filters != null) AppSpace.gapHMd,
        if (filters != null) Expanded(flex: 3, child: filters!),
        if (hasQuery) const Spacer(),
        ...actions,
      ],
    );
  }
}
