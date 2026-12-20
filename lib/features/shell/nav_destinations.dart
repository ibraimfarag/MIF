// The navigation model: one grouped list the sidebar and the command palette
// both render.
//
// The two surfaces used to keep their own tables, which is how a route ends up
// reachable from one and invisible in the other. Here there is a single
// [navGroups], and both renderers walk it: add a destination once and it shows
// up in the rail, in the palette, and in the Ctrl+1..9 order at the same time.

import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:mics_app/core/theme/app_theme.dart';

/// One navigable module: its route, rail icon and the `nav.*` key its label is
/// read from.
@immutable
class NavDestination {
  const NavDestination({
    required this.route,
    required this.icon,
    required this.labelKey,
  });

  /// The `go_router` location, e.g. `/dashboard`.
  final String route;

  /// The icon the rail and the palette show beside the label.
  final IconData icon;

  /// Translation key, looked up through `context.tr` (and through the raw table
  /// when the palette needs the English spelling too).
  final String labelKey;
}

/// A sidebar section. [id] is what the collapsed-groups preference stores, so
/// it must stay stable even when the label or the membership changes.
@immutable
class NavGroup {
  const NavGroup({
    required this.id,
    required this.labelKey,
    required this.destinations,
  });

  final String id;
  final String labelKey;
  final List<NavDestination> destinations;
}

/// The whole navigation model, in sidebar order.
///
/// The order is load-bearing twice: the sidebar renders it, and the first nine
/// destinations are what Ctrl+1..9 select. Ten to thirteen are reachable by
/// click and from the palette.
const navGroups = <NavGroup>[
  NavGroup(
    id: 'overview',
    labelKey: 'nav.group.overview',
    destinations: [
      NavDestination(
          route: '/dashboard',
          icon: FluentIcons.shield_24_regular,
          labelKey: 'nav.dashboard'),
      NavDestination(
          route: '/reports',
          icon: FluentIcons.document_24_regular,
          labelKey: 'nav.reports'),
    ],
  ),
  NavGroup(
    id: 'detection',
    labelKey: 'nav.group.detection',
    destinations: [
      NavDestination(
          route: '/scanner',
          icon: FluentIcons.bug_24_regular,
          labelKey: 'nav.scanner'),
      NavDestination(
          route: '/vulns', icon: FluentIcons.shield_error_24_regular, labelKey: 'nav.vulns'),
      NavDestination(
          route: '/network', icon: FluentIcons.globe_24_regular, labelKey: 'nav.network'),
      NavDestination(
          route: '/ids', icon: FluentIcons.target_24_regular, labelKey: 'nav.ids'),
      NavDestination(
          route: '/canaries',
          icon: FluentIcons.animal_cat_24_regular,
          labelKey: 'nav.canaries'),
    ],
  ),
  NavGroup(
    id: 'protection',
    labelKey: 'nav.group.protection',
    destinations: [
      NavDestination(
          route: '/guard',
          icon: FluentIcons.developer_board_24_regular,
          labelKey: 'nav.guard'),
      NavDestination(
          route: '/hardening',
          icon: FluentIcons.lock_closed_24_regular,
          labelKey: 'nav.hardening'),
      NavDestination(
          route: '/intel',
          icon: FluentIcons.brain_24_regular,
          labelKey: 'nav.intel'),
    ],
  ),
  NavGroup(
    id: 'response',
    labelKey: 'nav.group.response',
    destinations: [
      NavDestination(
          route: '/incidents',
          icon: FluentIcons.pulse_24_regular,
          labelKey: 'nav.incidents'),
      NavDestination(
          route: '/audit',
          icon: FluentIcons.clipboard_task_24_regular,
          labelKey: 'nav.audit'),
    ],
  ),
  NavGroup(
    id: 'system',
    labelKey: 'nav.group.system',
    destinations: [
      NavDestination(
          route: '/performance',
          icon: FluentIcons.gauge_24_regular,
          labelKey: 'nav.performance'),
      NavDestination(
          route: '/lab',
          icon: FluentIcons.beaker_24_regular,
          labelKey: 'nav.lab'),
      NavDestination(
          route: '/settings',
          icon: FluentIcons.settings_24_regular,
          labelKey: 'nav.settings'),
    ],
  ),
];

/// Every destination, in sidebar order; the first nine are Ctrl+1..9.
List<NavDestination> get navDestinations =>
    <NavDestination>[for (final group in navGroups) ...group.destinations];

/// The destination for a route, or null when the route is not a module.
NavDestination? navDestinationFor(String route) {
  for (final destination in navDestinations) {
    if (destination.route == route) return destination;
  }
  return null;
}

/// A module's accent, the colour its icon and its active bar take.
///
/// Resolved by call rather than stored on [NavDestination] because [AppColors]
/// is re-assigned when the theme flips; a colour captured in a top-level list
/// would keep the mode the app started in.
Color navAccent(String route) => switch (route) {
      '/dashboard' => AppColors.cyan,
      '/audit' => AppColors.green,
      '/scanner' => AppColors.red,
      '/network' => AppColors.orange,
      '/ids' => AppColors.orange,
      '/vulns' => AppColors.red,
      '/guard' => AppColors.green,
      '/canaries' => AppColors.orange,
      '/hardening' => AppColors.cyan,
      '/incidents' => AppColors.red,
      '/reports' => AppColors.cyan,
      '/intel' => AppColors.cyan,
      '/lab' => AppColors.cyan,
      '/performance' => AppColors.cyan,
      _ => AppColors.muted,
    };

