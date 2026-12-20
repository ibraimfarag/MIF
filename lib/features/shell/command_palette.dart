// The command palette: Ctrl+K opens it, typing filters, Enter runs.
//
// It is an overlay child of the shell's `Stack` (like the alert cards), not a
// route, so the QA sweep sees it and can tap it, and so closing it never moves
// the router. The shell builds the entries — the palette itself knows nothing
// about the router, the engine or the settings; it filters, groups, selects and
// hands the chosen entry back.

import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/services.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/app_state.dart';
import 'package:mics_app/widgets/app_text.dart';
import 'package:mics_app/widgets/app_toolbar.dart';

import 'fuzzy.dart';

/// One row the palette can offer: a module to open or an action to run.
@immutable
class PaletteEntry {
  const PaletteEntry({
    required this.id,
    required this.groupKey,
    required this.labelKey,
    required this.icon,
    required this.onRun,
    this.english,
    this.route,
  });

  /// Stable id, used to remember what was run recently.
  final String id;

  /// Translation key of the group this entry is listed under.
  final String groupKey;

  /// Translation key of the entry's own label.
  final String labelKey;

  final IconData icon;
  final VoidCallback onRun;

  /// The label in English, matched alongside the localized one so an operator on
  /// the Arabic pack can still type `settings`.
  final String? english;

  /// The route, for module entries; shown as a trailing hint.
  final String? route;
}

/// The overlay panel.
class CommandPalette extends StatefulWidget {
  const CommandPalette({
    super.key,
    required this.entries,
    required this.recentIds,
    required this.onRun,
    required this.onClose,
  });

  /// Everything on offer, in display order (pages first, then actions).
  final List<PaletteEntry> entries;

  /// Ids of the entries run most recently this session, most recent first.
  final List<String> recentIds;

  final ValueChanged<PaletteEntry> onRun;
  final VoidCallback onClose;

  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<CommandPalette> {
  final TextEditingController _controller = TextEditingController();
  late final FocusNode _node = FocusNode(
    debugLabel: 'command-palette',
    onKeyEvent: _onKey,
  );

  /// Index into the flattened, filtered entry list - never onto a header.
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    _node.requestFocus();
  }

  @override
  void dispose() {
    _controller.dispose();
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.escape:
        if (event is KeyDownEvent) widget.onClose();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        _move(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _move(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        if (event is KeyDownEvent) _runSelected();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  List<PaletteEntry> get _flat => [
        for (final group in _groups()) ...group.entries,
      ];

  void _move(int delta) {
    final flat = _flat;
    if (flat.isEmpty) return;
    setState(() {
      _selected = (_selected + delta).clamp(0, flat.length - 1);
    });
  }

  void _runSelected() {
    final flat = _flat;
    if (flat.isEmpty) return;
    widget.onRun(flat[_selected.clamp(0, flat.length - 1)]);
  }

  /// The groups to render, in order: recent (only with an empty query), then
  /// each group that has a match.
  List<_PaletteGroup> _groups() {
    final query = _controller.text.trim();
    final order = <String>[];
    for (final entry in widget.entries) {
      if (!order.contains(entry.groupKey)) order.add(entry.groupKey);
    }

    if (query.isEmpty) {
      final recent = <PaletteEntry>[];
      for (final id in widget.recentIds) {
        for (final entry in widget.entries) {
          if (entry.id == id) recent.add(entry);
        }
      }
      return <_PaletteGroup>[
        if (recent.isNotEmpty)
          _PaletteGroup('shell.palette.group.recent', recent),
        for (final key in order)
          _PaletteGroup(
              key,
              <PaletteEntry>[
                for (final entry in widget.entries)
                  if (entry.groupKey == key) entry,
              ]),
      ];
    }

    final scored = <(PaletteEntry, int)>[];
    for (final entry in widget.entries) {
      final score = bestFuzzyScore(query, _haystacks(entry));
      if (score != null) scored.add((entry, score));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return <_PaletteGroup>[
      for (final key in order)
        _PaletteGroup(
            key,
            <PaletteEntry>[
              for (final (entry, _) in scored)
                if (entry.groupKey == key) entry,
            ]),
    ];
  }

  List<String> _haystacks(PaletteEntry entry) => <String>[
        context.tr(entry.labelKey),
        if (entry.english != null) entry.english!,
        if (entry.route != null) entry.route!,
      ];

  @override
  Widget build(BuildContext context) {
    final groups = _groups();
    final count = groups.fold<int>(0, (sum, group) => sum + group.entries.length);
    // Clamped here rather than written back: the filter can shrink under a
    // selection that was valid a keystroke ago, and build must not set state.
    final selected = count == 0 ? -1 : _selected.clamp(0, count - 1);

    var index = -1;
    final rows = <Widget>[];
    for (final group in groups) {
      if (group.entries.isEmpty) continue;
      rows.add(Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
            AppSpace.md, AppSpace.md, AppSpace.md, AppSpace.xs),
        child: AppText.micro(context.tr(group.key), color: AppColors.muted),
      ));
      for (final entry in group.entries) {
        index += 1;
        rows.add(_PaletteRow(
          entry: entry,
          selected: index == selected,
          onTap: () => widget.onRun(entry),
        ));
      }
    }

    return Semantics(
      // `scopesRoute` makes a screen reader announce the palette as its own
      // layer, and Flutter asserts it comes with `explicitChildNodes`: the
      // palette's own widgets have to be the semantics children of the scope
      // rather than a merged blob.
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: context.tr('shell.palette.title'),
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              child: ColoredBox(
                // A scrim, so the page behind stays legible but clearly is not
                // the thing taking input. There is no scrim token in the design
                // system; a fully opaque barrier would hide the page.
                color: AppColors.background.withValues(alpha: 0.6),
              ),
            ),
          ),
          Align(
            alignment: AlignmentDirectional.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpace.giant),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                    maxWidth: _paletteWidth, maxHeight: _paletteHeight),
                child: Material(
                  color: AppColors.surfaceRaised,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: AppRadius.borderXl,
                    side: BorderSide.none,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.all(AppSpace.lg),
                        child: AppSearchField(
                          hintKey: 'shell.palette.hint',
                          controller: _controller,
                          focusNode: _node,
                          onChanged: (_) => setState(() => _selected = 0),
                        ),
                      ),
                      Flexible(
                        child: rows.isEmpty
                            ? Padding(
                                padding:
                                    const EdgeInsets.all(AppSpace.xxl),
                                child: AppEmptyState(
                                  icon: FluentIcons.search_info_24_regular,
                                  titleKey: 'shell.palette.empty',
                                ),
                              )
                            : ListView(
                                shrinkWrap: true,
                                padding: const EdgeInsets.only(
                                    bottom: AppSpace.md),
                                children: rows,
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Panel metrics: a floating surface wide enough for a long module name and
/// short enough to leave the header visible.
const double _paletteWidth = 560;
const double _paletteHeight = 460;

class _PaletteGroup {
  const _PaletteGroup(this.key, this.entries);
  final String key;
  final List<PaletteEntry> entries;
}

class _PaletteRow extends StatelessWidget {
  const _PaletteRow({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final PaletteEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.cyan;
    final ink = selected ? AppColors.textStrong : AppColors.muted;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.symmetric(
            horizontal: AppSpace.md, vertical: AppSpace.xxs),
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.md, vertical: AppSpace.md),
        decoration: BoxDecoration(
          color: selected ? AppColors.accentWash : Colors.transparent,
          borderRadius: AppRadius.borderMd,
        ),
        child: Row(
          children: <Widget>[
            Icon(entry.icon, size: AppIconSize.sm,
                color: selected ? accent : AppColors.muted),
            SizedBox(width: AppSpace.md),
            Expanded(
              child: AppText.body(
                context.tr(entry.labelKey),
                color: ink,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (entry.route != null) ...<Widget>[
              SizedBox(width: AppSpace.md),
              AppText.micro(entry.route!, color: AppColors.muted),
            ],
          ],
        ),
      ),
    );
  }
}

