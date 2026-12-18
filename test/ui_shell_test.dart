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
import 'package:mics_app/core/i18n/app_i18n.dart';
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
    // The card's actions are named by what they do: Open filled, Dismiss
    // outlined, and the body itself still opens the explaining screen.
    expect(result.tapped.any((c) => c.startsWith('FilledButton(Open app')),
            isTrue,
        reason: 'the card cannot be opened by its button: ${result.tapped}');
    expect(result.tapped.any((c) => c.startsWith('OutlinedButton(Dismiss')),
            isTrue,
        reason: 'the card cannot be closed: ${result.tapped}');
    expect(result.tapped.any((c) => c.startsWith('InkWell(')), isTrue,
        reason: 'the card cannot be opened: ${result.tapped}');

    await expectLedger('shell', result.found);
  });

  testWidgets('shell: an alert card sits in the bottom corner, and swaps side '
      'with the writing direction', (tester) async {
    final mounted = await openScreen(
        tester, const AppShell(child: Scaffold(body: Text('child'))),
        otherRoutes: _routes);
    const cards = ValueKey('alert-cards');
    expect(find.byKey(cards), findsNothing,
        reason: 'an alert card is on screen with nothing to say');

    mounted.engine.fileCrashReport();
    await settle(tester);
    // Past the slide-in, so the corner measured below is where the card
    // rests, not where it entered from.
    await tester.pump(const Duration(milliseconds: 400));

    // The bug id, not a paraphrase of it: it is what a user reads out to
    // whoever supports the build (and it is the same string in both languages).
    expect(find.text('MICS-20261102-0d9743'), findsOneWidget);
    final ltr = tester.getRect(find.byKey(cards));
    final view = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(ltr.width, 340);
    expect(ltr.right, closeTo(view - 18, 0.5),
        reason: 'LTR keeps the card in the right-hand corner: $ltr');
    expect(ltr.bottom, closeTo(2400 - 18, 0.5));

    // Arabic writes right-to-left, so the same corner is the left one. The
    // shell reads the direction, never the language name.
    await mounted.container.read(settingsProvider.notifier).setLang(AppLang.ar);
    await settle(tester);
    final rtl = tester.getRect(find.byKey(cards));
    expect(rtl.left, closeTo(18, 0.5),
        reason: 'RTL puts the card in the left-hand corner: $rtl');

    // Closing it removes it, and closing it twice is not an error.
    expect(rtl.width, 340);
    await tester.tap(find.descendant(
        of: find.byKey(cards), matching: find.byType(OutlinedButton)));
    await settle(tester);
    expect(find.byKey(cards), findsNothing);
    expect(find.text('MICS-20261102-0d9743'), findsNothing);
  });

  testWidgets('shell: the bell opens the centre, and a corner dismiss keeps '
      'the log', (tester) async {
    final mounted = await openScreen(
        tester, const AppShell(child: Scaffold(body: Text('child'))), otherRoutes: _routes);

    // Zero arrivals hides the badge; an unseen arrival raises it.
    expect(find.byKey(const ValueKey('notifications-badge')), findsNothing);
    mounted.engine.fileCrashReport();
    await settle(tester);
    expect(find.byKey(const ValueKey('notifications-badge')), findsOneWidget);

    // The corner dismiss is not the log's: closing the card keeps it in the
    // session log.
    await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('alert-cards')),
        matching: find.byType(OutlinedButton)));
    await settle(tester);
    expect(find.byKey(const ValueKey('alert-cards')), findsNothing);

    // The bell opens the centre, and reading it clears the badge.
    await tester.tap(find.byTooltip(_tr('shell.notifications')));
    await settlePastDoubleTap(tester);
    expect(find.byKey(const ValueKey('notification-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('notifications-badge')), findsNothing);
    expect(find.textContaining('crash report'), findsOneWidget,
        reason: 'the card the corner dropped is still in the log');

    // Escape closes, and never moves the router.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(const ValueKey('notification-panel')), findsNothing);
    expect(mounted.onScreen, isTrue);
  });

  testWidgets('shell: clearing the log empties it and leaves the corner cards',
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
    expect(find.byKey(const ValueKey('alert-cards')), findsOneWidget,
        reason: 'clear-all is the log\'s, not the corner\'s');
  });
}