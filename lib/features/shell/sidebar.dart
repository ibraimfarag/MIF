// The sidebar: the grouped module rail on its own ground (`AppColors.surface`), and
// that ground step is all that separates it from the page — the shell draws no rule
// between the rail and the page (see `app_shell.dart`).
//
// It renders [navGroups] and nothing else, so the grouping the operator sees is
// the grouping the model declares. Folded groups remember themselves between
// starts (see `shell_prefs.dart`); at [AppBreak.compact] the whole sidebar
// collapses to the icons-only rail regardless of that preference, because the
// window has no room to spare.

import 'package:flutter/material.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/notify/alert_card_tile.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/app_text.dart';

import 'nav_destinations.dart';

/// The width of the expanded sidebar. Like the rail it replaces, this is a
/// layout size, not a spacing step, so it is named here rather than forced onto
/// the token grid.
const double kSidebarWidth = 232;

/// The width of the collapsed, icons-only rail.
const double kSidebarIconWidth = 64;

/// The module rail.
class AppSidebar extends StatelessWidget {
  const AppSidebar({
    super.key,
    required this.activeRoute,
    required this.collapsed,
    required this.collapsedGroups,
    required this.onNavigate,
    required this.onToggleGroup,
  });

  /// The route the router is showing, so its module can be marked active.
  final String activeRoute;

  /// True when the sidebar is the icons-only rail.
  final bool collapsed;

  /// Ids of the folded groups (see [NavGroup.id]).
  final Set<String> collapsedGroups;

  final ValueChanged<String> onNavigate;
  final ValueChanged<String> onToggleGroup;

  @override
  Widget build(BuildContext context) {
    final width = collapsed ? kSidebarIconWidth : kSidebarWidth;
    return Container(
      width: width,
      color: AppColors.surface,
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
        children: <Widget>[
          if (!collapsed) ...<Widget>[
            // The real logo on its white tile (sidebar-dark / sidebar-light).
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                  AppSpace.lg, AppSpace.sm, AppSpace.md, AppSpace.lg),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 38,
                    height: 38,
                    padding: const EdgeInsets.all(AppSpace.sm),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      borderRadius: AppRadius.borderLg,
                    ),
                    child: const BrandLogo(size: Size(26, 26)),
                  ),
                  AppSpace.gapHMd,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        AppText.label('MI CS', color: AppColors.textStrong),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          for (final (index, group) in navGroups.indexed) ...<Widget>[
            if (index > 0 && collapsed)
              // With no labels to group by, the sections are told apart by a
              // hairline instead of a heading — quiet, not [AppColors.border] at
              // full strength, which reads as a bright seam in dark mode.
              Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.md, vertical: AppSpace.sm),
                child: Container(
                  height: 1,
                  color: AppColors.border.withValues(alpha: 0.22),
                ),
              ),
            if (!collapsed) _GroupHeader(
              labelKey: group.labelKey,
              collapsed: collapsedGroups.contains(group.id),
              onTap: () => onToggleGroup(group.id),
            ),
            if (collapsed || !collapsedGroups.contains(group.id))
              for (final destination in group.destinations)
                _SidebarItem(
                  destination: destination,
                  active: destination.route == activeRoute,
                  collapsed: collapsed,
                  onTap: () => onNavigate(destination.route),
                ),
          ],
        ],
      ),
    );
  }
}

/// A section heading: the micro label with a chevron that turns when the group
/// folds. The whole row is the target, so a group can be shut with one click.
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.labelKey,
    required this.collapsed,
    required this.onTap,
  });

  final String labelKey;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
            AppSpace.lg, AppSpace.lg, AppSpace.md, AppSpace.xs),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                context.tr(labelKey).toUpperCase(),
                style: context.textTheme.labelSmall!.copyWith(
                  color: AppColors.cyan,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            AnimatedRotation(
              turns: collapsed ? -0.25 : 0,
              duration: AppMotion.of(context, AppMotion.quick),
              child: Icon(Icons.expand_more,
                  size: AppIconSize.xs, color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

/// One module row: the accent bar, the icon and (unless collapsed) the label.
class _SidebarItem extends StatefulWidget {
  const _SidebarItem({
    required this.destination,
    required this.active,
    required this.collapsed,
    required this.onTap,
  });

  final NavDestination destination;
  final bool active;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  State<_SidebarItem> createState() => _SidebarItemState();
}

class _SidebarItemState extends State<_SidebarItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final label = context.tr(widget.destination.labelKey);
    // The selected module is a filled pill (sidebar-dark / sidebar-light),
    // the primary teal with its on-primary ink.
    final ground = widget.active
        ? context.scheme.primary
        : (_hover ? AppColors.surfaceRaised : Colors.transparent);
    final ink = widget.active
        ? context.scheme.onPrimary
        : (_hover ? AppColors.text : AppColors.muted);

    final row = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.quick),
          curve: AppMotion.standard,
          margin: const EdgeInsets.symmetric(
              horizontal: AppSpace.md, vertical: AppSpace.xxs),
          padding: EdgeInsets.symmetric(
              horizontal: AppSpace.lg,
              vertical: AppSpace.md),
          decoration: BoxDecoration(
            color: ground,
            borderRadius: AppRadius.borderLg,
          ),
          child: Row(
            mainAxisAlignment: widget.collapsed
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: <Widget>[
              Icon(widget.destination.icon, size: AppIconSize.sm, color: ink),
              if (!widget.collapsed) ...<Widget>[
                SizedBox(width: AppSpace.md),
                Expanded(
                  child: AppText.body(
                    label,
                    color: ink,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    // On the icons-only rail the label has nowhere to sit, so it becomes the
    // tooltip instead of disappearing.
    return widget.collapsed ? Tooltip(message: label, child: row) : row;
  }
}
