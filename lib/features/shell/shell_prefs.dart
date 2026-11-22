// Where the shell keeps the two choices the sidebar remembers between starts:
// whether it is collapsed to the icon rail, and which groups are folded.
//
// The grouping itself ("which modules live in which group") is not stored: it is
// [navGroups] in `nav_destinations.dart`, the same list the wall renders, so the
// only per-install state is which of those groups the operator folded shut.
//
// Language and theme persist through the engine's `settings.json`; these two are
// window chrome, not policy, so they live in `shared_preferences` beside the
// settings cache rather than in the engine's document.

import 'package:shared_preferences/shared_preferences.dart';

/// The shell's own persisted state.
class ShellPrefs {
  const ShellPrefs({
    this.sidebarCollapsed = false,
    this.collapsedGroups = const <String>{},
  });

  /// True when the sidebar is folded to the icons-only rail.
  final bool sidebarCollapsed;

  /// The ids of the folded groups (see [NavGroup.id]).
  final Set<String> collapsedGroups;

  static const _sidebarKey = 'shell.sidebarCollapsed';
  static const _groupsKey = 'shell.collapsedGroups';

  /// Reads the stored state, falling back to an expanded, all-open sidebar.
  static Future<ShellPrefs> load() async {
    final prefs = await SharedPreferences.getInstance();
    return ShellPrefs(
      sidebarCollapsed: prefs.getBool(_sidebarKey) ?? false,
      collapsedGroups:
          (prefs.getStringList(_groupsKey) ?? const <String>[]).toSet(),
    );
  }

  static Future<void> saveSidebarCollapsed(bool collapsed) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_sidebarKey, collapsed);
  }

  static Future<void> saveCollapsedGroups(Set<String> groups) async {
    final prefs = await SharedPreferences.getInstance();
    final sorted = groups.toList()..sort();
    await prefs.setStringList(_groupsKey, sorted);
  }
}
