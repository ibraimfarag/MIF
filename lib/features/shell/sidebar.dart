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
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/app_text.dart';

import 'nav_destinations.dart';

/// The width of the expanded sidebar. Like the rail it replaces, this is a
/// layout size, not a spacing step, so it is named here rather than forced onto
/// the token grid.
const double kSidebarWidth = 260;

/// The width of the collapsed, icons-only rail.
const double kSidebarIconWidth = 64;

/// The module rail.
class AppSidebar extends StatefulWidget {
  const AppSidebar({
    super.key,
    required this.activeRoute,
    required this.collapsed,
    required this.collapsedGroups,
    required this.onNavigate,
    required this.onToggleGroup,
    this.highlightedRoute,
  });

  /// The route the router is showing, so its module can be marked active.
  final String activeRoute;

  /// True when the sidebar is the icons-only rail.
  final bool collapsed;

  /// Ids of the folded groups (see [NavGroup.id]).
  final Set<String> collapsedGroups;

  final ValueChanged<String> onNavigate;
  final ValueChanged<String> onToggleGroup;

  /// Route spotlighted by the guided tour, if any.
  final String? highlightedRoute;

  @override
  State<AppSidebar> createState() => _AppSidebarState();
}

class _AppSidebarState extends State<AppSidebar> {
  /// The one hovered module, owned here rather than per row: two rows can
  /// never both read as hovered, and a row's exit cannot clear the row the
  /// pointer just entered.
  String? _hoveredRoute;

  void _setHovered(String route, bool hovering) {
    if (hovering) {
      if (_hoveredRoute != route) setState(() => _hoveredRoute = route);
    } else if (_hoveredRoute == route) {
      setState(() => _hoveredRoute = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final collapsed = widget.collapsed;
    final collapsedGroups = widget.collapsedGroups;
    final width = collapsed ? kSidebarIconWidth : kSidebarWidth;
    return Container(
      width: width,
      color: AppColors.surface,
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
        children: <Widget>[
          for (final (index, group) in navGroups.indexed) ...<Widget>[
            if (index > 0 && collapsed) const SizedBox(height: AppSpace.md),
            if (!collapsed) _GroupHeader(
              labelKey: group.labelKey,
              collapsed: collapsedGroups.contains(group.id),
              onTap: () => widget.onToggleGroup(group.id),
            ),
            if (collapsed || !collapsedGroups.contains(group.id))
              for (final destination in group.destinations)
                _SidebarItem(
                  key: ValueKey<String>(destination.route),
                  destination: destination,
                  active: destination.route == widget.activeRoute,
                  hovered: destination.route == _hoveredRoute,
                  highlighted: destination.route == widget.highlightedRoute,
                  collapsed: collapsed,
                  onHoverChanged: (hovering) =>
                      _setHovered(destination.route, hovering),
                  onTap: () => widget.onNavigate(destination.route),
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
                  color: AppColors.muted,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            AnimatedRotation(
              turns: collapsed ? -0.25 : 0,
              duration: AppMotion.of(context, AppMotion.quick),
              child: Icon(FluentIcons.chevron_down_24_regular,
                  size: AppIconSize.xs, color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

/// One module row: the accent bar, the icon and (unless collapsed) the label.
class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    super.key,
    required this.destination,
    required this.active,
    required this.hovered,
    required this.highlighted,
    required this.collapsed,
    required this.onHoverChanged,
    required this.onTap,
  });

  final NavDestination destination;
  final bool active;
  final bool hovered;
  final bool highlighted;
  final bool collapsed;
  final ValueChanged<bool> onHoverChanged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = context.tr(destination.labelKey);
    // The selected module is a filled pill (sidebar-dark / sidebar-light),
    // the primary teal with its on-primary ink.
    // Hover is half-strength accent wash, not surfaceRaised: in light mode
    // surfaceRaised is near-white on the white rail, so the hover read as
    // vanishing once the pointer stopped. The wash stays visible in both
    // modes and still sits below the active row's full wash.
    final ground = highlighted || active
        ? AppColors.accentWash
        : (hovered
            ? Color.alphaBlend(
                AppColors.accentWash.withValues(alpha: 0.55),
                AppColors.surface)
            : Colors.transparent);
    final ink = highlighted || active
        ? AppColors.cyan
        : (hovered ? AppColors.text : AppColors.muted);

    final row = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => onHoverChanged(true),
        // Re-assert on move so a rebuild under a stationary pointer can
        // never leave the row unhovered while the pointer is still on it.
        onHover: (_) => onHoverChanged(true),
        onExit: (_) => onHoverChanged(false),
        // Instant, not animated: the 120 ms colour fade left the previous
        // row still lit beside the newly hovered one while moving.
        child: Container(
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
            mainAxisAlignment: collapsed
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: <Widget>[
              Icon(destination.icon, size: AppIconSize.sm, color: ink),
              if (!collapsed) ...<Widget>[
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
    final keyed = KeyedSubtree(
      key: ValueKey<String>('sidebar-${destination.route}'),
      child: row,
    );
    return collapsed ? Tooltip(message: label, child: keyed) : keyed;
  }
}

