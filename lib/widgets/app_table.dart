import 'package:flutter/material.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';

import 'app_badge.dart';
import 'app_text.dart';

/// The kind of content a cell holds. The [AppTableCell] factories below each
/// pick one; nothing else sets it.
enum AppCellKind { text, number, badge, icon, actions, custom }

/// One cell of an [AppTable] row, built by a named constructor so a row reads
/// like the data it shows (`AppTableCell.number('12')`).
class AppTableCell {
  const AppTableCell.text(String this.text)
      : kind = AppCellKind.text,
        badgeTone = AppBadgeTone.neutral,
        icon = null,
        color = null,
        children = const <Widget>[],
        child = null;

  const AppTableCell.number(String this.text)
      : kind = AppCellKind.number,
        badgeTone = AppBadgeTone.neutral,
        icon = null,
        color = null,
        children = const <Widget>[],
        child = null;

  const AppTableCell.badge(String this.text,
      {this.badgeTone = AppBadgeTone.neutral})
      : kind = AppCellKind.badge,
        icon = null,
        color = null,
        children = const <Widget>[],
        child = null;

  const AppTableCell.icon(this.icon, {this.color})
      : kind = AppCellKind.icon,
        text = null,
        badgeTone = AppBadgeTone.neutral,
        children = const <Widget>[],
        child = null;

  const AppTableCell.actions(this.children)
      : kind = AppCellKind.actions,
        text = null,
        badgeTone = AppBadgeTone.neutral,
        icon = null,
        color = null,
        child = null;

  const AppTableCell.custom(Widget this.child)
      : kind = AppCellKind.custom,
        text = null,
        badgeTone = AppBadgeTone.neutral,
        icon = null,
        color = null,
        children = const <Widget>[];

  final AppCellKind kind;
  final String? text;
  final AppBadgeTone badgeTone;
  final IconData? icon;
  final Color? color;
  final List<Widget> children;
  final Widget? child;

  Widget build(BuildContext context) => switch (kind) {
        AppCellKind.text => AppText.body(text!),
        AppCellKind.number =>
          AppNumber(text!, slot: AppTextSlot.body),
        AppCellKind.badge => AppBadge(label: text!, tone: badgeTone),
        AppCellKind.icon =>
          Icon(icon, size: AppIconSize.sm, color: color ?? AppColors.muted),
        AppCellKind.actions => Wrap(
            spacing: AppSpace.md,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: children,
          ),
        AppCellKind.custom => child!,
      };
}

/// A column definition: its header label and how wide it is. [fixedWidth] pins
/// a column (an actions column); otherwise [flex] shares the remaining width.
/// [align] defaults to the logical start, so a column of numbers sets
/// `AlignmentDirectional.centerEnd`.
class AppColumn {
  const AppColumn(
    this.label, {
    this.flex = 1,
    this.align = AlignmentDirectional.centerStart,
    this.fixedWidth,
  });

  final String label;
  final int flex;
  final AlignmentGeometry align;
  final double? fixedWidth;
}

/// A real table: a `labelMedium` header row over data rows, with zebra striping
/// every other row on `surfaceSunken`, a hover ground on `surfaceRaised`, and
/// [selectedIndex] painting `accentWash`.
///
/// It is a `Column` of rows, not a `ListView`: the tables in this console are
/// pages of records, and the surrounding [AppPage] owns the scroll. An empty
/// table shows [emptyLabel] rather than a bare header.
class AppTable extends StatelessWidget {
  const AppTable({
    super.key,
    required this.columns,
    required this.rows,
    this.selectedIndex,
    this.onTapRow,
    this.emptyLabel,
    this.emptyLabelKey,
    this.edge,
  });

  final List<AppColumn> columns;
  final List<List<AppTableCell>> rows;
  final int? selectedIndex;
  final void Function(int index)? onTapRow;
  final String? emptyLabel;
  final String? emptyLabelKey;

  /// The table's own 1 px outline. Null keeps the palette's [AppColors.border],
  /// the boundary a table standing on the page needs. A caller that already
  /// sits on a bordered or tinted ground passes [BorderSide.none], because a
  /// second edge there is chrome, not a boundary.
  ///
  /// The header's own rule follows this: a table with no outline gets no rule
  /// either, since its header already stands on the raised ground. Only the
  /// outline and that rule are drawn with [AppColors.border] — the rows are told
  /// apart by zebra grounds, not by lines.
  final BorderSide? edge;

  @override
  Widget build(BuildContext context) {
    assert(rows.every((row) => row.length == columns.length),
        'every row needs one cell per column');
    // A caller that said "no outline" said it is not the boundary here, so the
    // header is separated by its ground alone. A caller that gave an edge, or gave
    // none, is standing on the page and keeps the rule under its header.
    final bool rule = edge == null || edge!.style != BorderStyle.none;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadius.borderLg,
        border: Border.fromBorderSide(
            edge ?? BorderSide(color: AppColors.border)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _TableHeader(
            columns: columns,
            rule: rule ? BorderSide(color: AppColors.border) : null,
          ),
          if (rows.isEmpty)
            Padding(
              padding: AppSpace.card,
              child: AppText.caption(
                  appLabel(context, key: emptyLabelKey, text: emptyLabel)),
            ),
          for (int i = 0; i < rows.length; i++)
            _TableRow(
              columns: columns,
              cells: rows[i],
              zebra: i.isOdd,
              selected: selectedIndex == i,
              onTap: onTapRow == null ? null : () => onTapRow!(i),
            ),
        ],
      ),
    );
  }
}

Widget _cellApplier(AppColumn column, Widget cell) {
  final aligned = Align(alignment: column.align, child: cell);
  if (column.fixedWidth != null) {
    return SizedBox(width: column.fixedWidth, child: aligned);
  }
  return Expanded(flex: column.flex, child: aligned);
}

class _TableHeader extends StatelessWidget {
  const _TableHeader({required this.columns, required this.rule});

  final List<AppColumn> columns;

  /// The line under the header, or null when the table draws no outline for it to
  /// belong to.
  final BorderSide? rule;

  @override
  Widget build(BuildContext context) {
    final style = context.textTheme.labelMedium!;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        border: Border(bottom: rule ?? BorderSide.none),
      ),
      padding: AppSpace.cardTight,
      child: Row(
        children: <Widget>[
          for (final column in columns)
            _cellApplier(column, Text(column.label, style: style)),
        ],
      ),
    );
  }
}

class _TableRow extends StatefulWidget {
  const _TableRow({
    required this.columns,
    required this.cells,
    required this.zebra,
    required this.selected,
    required this.onTap,
  });

  final List<AppColumn> columns;
  final List<AppTableCell> cells;
  final bool zebra;
  final bool selected;
  final VoidCallback? onTap;

  @override
  State<_TableRow> createState() => _TableRowState();
}

class _TableRowState extends State<_TableRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final Color ground = widget.selected
        ? AppColors.accentWash
        : (_hovered && widget.onTap != null
            ? AppColors.surfaceRaised
            : (widget.zebra ? AppColors.surfaceSunken : AppColors.surface));
    final row = Padding(
      padding: AppSpace.cardTight,
      child: Row(
        children: <Widget>[
          for (int i = 0; i < widget.cells.length; i++)
            _cellApplier(widget.columns[i], widget.cells[i].build(context)),
        ],
      ),
    );
    return Material(
      color: ground,
      child: widget.onTap == null
          ? row
          : InkWell(
              onTap: widget.onTap,
              onHover: (bool hovering) => setState(() => _hovered = hovering),
              hoverColor: Colors.transparent,
              mouseCursor: SystemMouseCursors.click,
              child: row,
            ),
    );
  }
}

/// A dense single-line row for a list (a "what now" item, an incident): a
/// leading glyph, a title and caption, and a trailing widget. [selected] paints
/// `accentWash`; a tappable row gets ink and a `surfaceRaised` hover ground.
class AppListRow extends StatefulWidget {
  const AppListRow({
    super.key,
    this.icon,
    this.leading,
    this.title,
    this.titleKey,
    this.subtitle,
    this.subtitleKey,
    this.trailing,
    this.selected = false,
    this.onTap,
  }) : assert(title != null || titleKey != null,
            'a list row needs a title or a titleKey');

  final IconData? icon;
  final Widget? leading;
  final String? title;
  final String? titleKey;
  final String? subtitle;
  final String? subtitleKey;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;

  @override
  State<AppListRow> createState() => _AppListRowState();
}

class _AppListRowState extends State<AppListRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ground = widget.selected
        ? AppColors.accentWash
        : (_hovered && widget.onTap != null
            ? AppColors.surfaceRaised
            : AppColors.surface);
    final hasSubtitle = widget.subtitle != null || widget.subtitleKey != null;
    final content = Padding(
      padding: AppSpace.cardTight,
      child: Row(
        children: <Widget>[
          if (widget.leading != null)
            widget.leading!
          else if (widget.icon != null)
            Icon(widget.icon,
                size: AppIconSize.sm,
                color: widget.selected ? AppColors.cyan : AppColors.muted),
          if (widget.leading != null || widget.icon != null) AppSpace.gapMd,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppText.subtitle(
                    appLabel(context, key: widget.titleKey, text: widget.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                if (hasSubtitle) ...<Widget>[
                  AppSpace.gapXs,
                  AppText.caption(
                      appLabel(context,
                          key: widget.subtitleKey, text: widget.subtitle),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ],
              ],
            ),
          ),
          if (widget.trailing != null) ...<Widget>[
            AppSpace.gapMd,
            widget.trailing!,
          ],
        ],
      ),
    );
    return Material(
      color: ground,
      child: widget.onTap == null
          ? content
          : InkWell(
              onTap: widget.onTap,
              onHover: (bool hovering) => setState(() => _hovered = hovering),
              hoverColor: Colors.transparent,
              mouseCursor: SystemMouseCursors.click,
              child: content,
            ),
    );
  }
}
