// The shell is UI too: the navigation rail, the title bar with the window
// buttons and the language toggle, the engine chip and the command box. They
// are not inside any of the thirteen screens, so the screen sweep never touches
// them.
//
// The shell is a desktop window, so the window/tray plugin channels are mocked
// (qa/ui/harness.dart): without an answer the minimise button throws
// MissingPluginException, and a test that cannot tell a broken button from a
// missing plugin is not worth writing.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/shell/app_shell.dart';

import '../qa/ui/harness.dart';
import '../qa/ui/ledger.dart';

/// Every route the rail can navigate to, so a tap lands somewhere.
const _routes = [
  '/dashboard',
  '/audit',
  '/scanner',
  '/network',
  '/ids',
  '/vulns',
  '/guard',
  '/canaries',
  '/hardening',
  '/incidents',
  '/reports',
  '/intel',
  '/settings',
];

/// The pack's wording for a `shell.*`/`card.*` key, so an assertion reads what
/// the user reads instead of a string typed twice.
String _tr(String key) =>
    ((jsonDecode(File('assets/i18n/en/app.json').readAsStringSync()) as Map)
            .cast<String, dynamic>())[key] as String;

/// Pumps past the double-tap window the title bar's `onDoubleTap` puts a
/// header button's first tap in: the callback fires only when the window
/// closes, so the harness's [settle] alone sees nothing yet.
Future<void> settlePastDoubleTap(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 350));
  await settle(tester);
}

void main() {
  test('the rail knows every route in app_router.dart', () {
    final routes = File('lib/core/router/app_router.dart').readAsStringSync();
    for (final path in _routes) {
      expect(routes.contains("'$path'"), isTrue,
          reason: '$path is not a route in app_router.dart');
    }
  });

  testWidgets('shell: every rail item, window button and command box is usable',
      (tester) async {
    final mounted = await openScreen(
        tester, const AppShell(child: Scaffold(body: Text('child'))),
        otherRoutes: _routes);
    expect(tester.takeException(), isNull,
        reason: 'the shell threw while rendering');
    // One card, so the sweep taps the surface this phase added: the card body
    // (which opens the screen that explains it) and its close button.
    mounted.engine.fileCrashReport();
    await settle(tester);

    final result = await sweep(tester, mounted);

    expect(mounted.engine.unanswerable, isEmpty,
        reason: 'the shell asked for methods the fake could not answer: '
            '${mounted.engine.unanswerable}');
    expect(result.errors, isEmpty,
        reason: 'shell taps failed\n${result.errors.join('\n')}');
    // Every rail destination must be reachable by name: a label that is a
    // number or an icon code point means the rail item lost its text.
    for (final path in ['Dashboard', 'Settings', 'Intelligence']) {
      expect(result.found.any((c) => c.contains(path)), isTrue,
          reason: 'the rail no longer shows "$path": ${result.found}');
    }

    await expectLedger('shell', result.found);
  });

  testWidgets('shell: alert cards never paint inside the app window',
      (tester) async {
    final mounted = await openScreen(
        tester, const AppShell(child: Scaffold(body: Text('child'))),
        otherRoutes: _routes);
    mounted.engine.fileCrashReport();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    // Desktop surface only (D-073): no corner stack, no card copy here.
    expect(find.byKey(const ValueKey('alert-cards')), findsNothing);
    expect(find.text('MICS-20261102-0d9743'), findsNothing);
  });

  testWidgets('shell: the bell opens the centre, and keeps the log', (tester) async {
    final mounted = await openScreen(
        tester, const AppShell(child: Scaffold(body: Text('child'))), otherRoutes: _routes);

    // Zero arrivals hides the badge; an unseen arrival raises it.
    expect(find.byKey(const ValueKey('notifications-badge')), findsNothing);
    mounted.engine.fileCrashReport();
    await settle(tester);
    expect(find.byKey(const ValueKey('notifications-badge')), findsOneWidget);

    // The bell opens the centre, and reading it clears the badge.
    await tester.tap(find.byTooltip(_tr('shell.notifications')));
    await settlePastDoubleTap(tester);
    expect(find.byKey(const ValueKey('notification-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('notifications-badge')), findsNothing);
    expect(find.textContaining('crash report'), findsOneWidget,
        reason: 'the card is still in the log');

    // Escape closes, and never moves the router.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(const ValueKey('notification-panel')), findsNothing);
    expect(mounted.onScreen, isTrue);
  });

  testWidgets('shell: clearing the log empties it',
      (tester) async {
    final mounted = await openScreen(
        tester, const AppShell(child: Scaffold(body: Text('child'))), otherRoutes: _routes);
    mounted.engine.fileCrashReport();
    await settle(tester);

    await tester.tap(find.byTooltip(_tr('shell.notifications')));
    await settlePastDoubleTap(tester);
    await tester.tap(find.text(_tr('shell.notifications.clearAll')));
    await settle(tester);

    expect(find.text(_tr('shell.notifications.emptyTitle')), findsOneWidget);
    expect(find.byKey(const ValueKey('alert-cards')), findsNothing,
        reason: 'cards never paint inside the app window');
  });
}