import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/shell/nav_destinations.dart';

/// The navigation model. Three things read it - the sidebar, the Ctrl+1..9
/// bindings and the command palette - so the properties they each rely on are
/// pinned here rather than in three places.
void main() {
  test('every group is labelled and has destinations', () {
    expect(navGroups, isNotEmpty);
    for (final group in navGroups) {
      expect(group.id, isNotEmpty);
      expect(group.destinations, isNotEmpty, reason: '${group.id} is empty');
      // The id is what `shared_preferences` stores, so a blank or duplicated one
      // would fold the wrong group at the next start.
      expect(navGroups.where((g) => g.id == group.id), hasLength(1));
    }
  });

  test('every destination is distinct and reachable', () {
    final seen = <String>{};
    for (final destination in navDestinations) {
      expect(seen.add(destination.route), isTrue,
          reason: '${destination.route} is listed twice');
      expect(destination.route.startsWith('/'), isTrue);
      expect(destination.labelKey, isNotEmpty);
    }
  });

  test('navDestinations is the groups in order', () {
    expect(
      navDestinations.map((d) => d.route).toList(),
      <String>[for (final group in navGroups) ...group.destinations.map((d) => d.route)],
    );
  });

  test('the first nine destinations are the Ctrl+1..9 set', () {
    // The binding is positional (`ShortcutHit.moduleIndex`), so this is the one
    // place that says which module each digit opens.
    expect(navDestinations.length, greaterThanOrEqualTo(9));
    expect(navDestinations.take(9).map((d) => d.route).toList(), <String>[
      '/dashboard',
      '/reports',
      '/scanner',
      '/vulns',
      '/network',
      '/ids',
      '/canaries',
      '/guard',
      '/hardening',
    ]);
  });

  test('navDestinationFor finds a module and rejects a non-module', () {
    expect(navDestinationFor('/dashboard')?.labelKey, 'nav.dashboard');
    expect(navDestinationFor('/no-such-module'), isNull);
  });

  test('every route in the model is a route in app_router.dart', () {
    final routes = File('lib/core/router/app_router.dart').readAsStringSync();
    for (final destination in navDestinations) {
      expect(routes.contains("'${destination.route}'"), isTrue,
          reason: '${destination.route} is in the sidebar but not the router');
    }
  });

  test('every label the sidebar draws exists in both language packs', () {
    final keys = <String>[
      for (final group in navGroups) group.labelKey,
      for (final destination in navDestinations) destination.labelKey,
    ];
    for (final lang in <String>['ar', 'en']) {
      final table = <String, dynamic>{};
      for (final file
          in Directory('assets/i18n/$lang').listSync().whereType<File>()) {
        if (!file.path.endsWith('.json')) continue;
        table.addAll(
            (jsonDecode(file.readAsStringSync()) as Map).cast<String, dynamic>());
      }
      for (final key in keys) {
        expect(table.containsKey(key), isTrue,
            reason: '$key is missing from the $lang pack');
      }
    }
  });
}
