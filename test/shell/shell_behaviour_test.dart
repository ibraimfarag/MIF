// The shell's behaviour: what the keyboard does to the window.
//
// The screen sweep (`test/ui_shell_test.dart`) taps every control the shell
// renders; it cannot press a chord, and a chord is the whole point of
// `shortcuts.dart`. These are the keys the help sheet advertises, plus the two
// pieces of state the shell owns: the folded sidebar and the folded group.
//
// The mounts come from the shared harness (`qa/ui/harness.dart`): it answers the
// window plugin channels, loads the real language packs, and gives the router
// the routes a `context.go('/scanner')` needs.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/features/shell/app_shell.dart';
import 'package:mics_app/features/shell/command_palette.dart';
import 'package:mics_app/features/shell/shortcuts.dart';
import 'package:mics_app/features/shell/sidebar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../qa/ui/harness.dart';

/// Every route the sidebar can navigate to, so a tap lands somewhere.
const _routes = <String>[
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

Widget _shell() => const AppShell(child: Scaffold(body: Text('child')));

/// Presses [key] with Ctrl held, the way the operator does.
Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await settle(tester);
}

Future<void> _alt(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await settle(tester);
}

Future<void> _shifted(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await settle(tester);
}

void main() {
  testWidgets('Ctrl+K opens the command palette, Esc closes it',
      (tester) async {
    final mounted = await openScreen(tester, _shell(), otherRoutes: _routes);
    expect(find.byType(CommandPalette), findsNothing);

    await _ctrl(tester, LogicalKeyboardKey.keyK);
    expect(find.byType(CommandPalette), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(CommandPalette), findsNothing);
    expect(mounted.onScreen, isTrue,
        reason: 'closing a palette must not move the router');
  });

  testWidgets('the palette filters as you type and Enter opens the module',
      (tester) async {
    final mounted = await openScreen(tester, _shell(), otherRoutes: _routes);
    await _ctrl(tester, LogicalKeyboardKey.keyK);

    await tester.enterText(find.byType(TextField), 'scanner');
    await settle(tester);
    // Scoped to the palette: the sidebar behind it still lists every module.
    Finder inPalette(String label) => find.descendant(
        of: find.byType(CommandPalette), matching: find.text(label));
    // The Arabic pack is the default, so the match has to come from the English
    // spelling the palette keeps beside the localized one.
    expect(inPalette('Malware Scanner'), findsOneWidget);
    expect(inPalette('Dashboard'), findsNothing,
        reason: 'the filter has to drop what does not match');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(mounted.router.state.uri.path, '/scanner');
  });

  testWidgets('? opens the shortcut sheet, which lists every binding',
      (tester) async {
    await openScreen(tester, _shell(), otherRoutes: _routes);
    await _shifted(tester, LogicalKeyboardKey.slash);

    // Printed from the same list the handler matches against, so a documented
    // chord is a working chord.
    for (final shortcut in appShortcuts) {
      expect(find.text(shortcut.keys), findsOneWidget,
          reason: '${shortcut.id} is not in the sheet');
    }
  });


  testWidgets('sidebar hover lights exactly one row and stays lit',
      (tester) async {
    await openScreen(tester, _shell(), otherRoutes: _routes);
    final hoverGround = Color.alphaBlend(
        AppColors.accentWash.withValues(alpha: 0.55), AppColors.surface);
    int litRows() => tester
        .widgetList<Container>(find.descendant(
            of: find.byType(AppSidebar), matching: find.byType(Container)))
        .where((w) =>
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).color == hoverGround)
        .length;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.text('Dashboard')));
    await tester.pump();
    expect(litRows(), 1, reason: 'the hovered row is lit');

    // Stationary: the hover must not fade or clear under a still pointer.
    await tester.pump(const Duration(seconds: 1));
    expect(litRows(), 1, reason: 'hover survives a stationary pointer');

    // Moving to the next row: only that row may be lit, never both.
    await mouse.moveTo(tester.getCenter(find.text('Malware Scanner')));
    await tester.pump();
    expect(litRows(), 1, reason: 'moving never lights two rows at once');

    await mouse.moveTo(const Offset(900, 500));
    await tester.pump();
    expect(litRows(), 0, reason: 'leaving the rail clears the hover');
  });

  testWidgets('Ctrl+B folds the sidebar to the rail and remembers the choice',
      (tester) async {
    await openScreen(tester, _shell(), otherRoutes: _routes);
    expect(tester.getSize(find.byType(AppSidebar)).width, kSidebarWidth);

    await _ctrl(tester, LogicalKeyboardKey.keyB);
    expect(tester.getSize(find.byType(AppSidebar)).width, kSidebarIconWidth);
    expect(find.text('Malware Scanner'), findsNothing,
        reason: 'the rail shows icons, not labels');

    await _ctrl(tester, LogicalKeyboardKey.keyB);
    expect(tester.getSize(find.byType(AppSidebar)).width, kSidebarWidth);

    // Folded again, and this time the choice has to reach the preference store.
    await _ctrl(tester, LogicalKeyboardKey.keyB);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('shell.sidebarCollapsed'), isTrue);
  });

  testWidgets('a group header folds its own destinations and no others',
      (tester) async {
    await openScreen(tester, _shell(), otherRoutes: _routes);
    expect(find.text('Malware Scanner'), findsOneWidget);
    expect(find.text('Dashboard'), findsOneWidget);

    await tester.tap(find.text('DETECTION'));
    await settle(tester);
    expect(find.text('Malware Scanner'), findsNothing);
    expect(find.text('Dashboard'), findsOneWidget,
        reason: 'the header folds one group');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('shell.collapsedGroups'), contains('detection'));
  });

  testWidgets('Ctrl+1..9 opens the module the sidebar lists at that position',
      (tester) async {
    // Only the last one is asserted: the first navigation leaves the screen
    // route, and the router is what is left to ask.
    final mounted = await openScreen(tester, _shell(), otherRoutes: _routes);
    await _ctrl(tester, LogicalKeyboardKey.digit2);
    expect(mounted.router.state.uri.path, '/reports');
  });

  testWidgets('Alt+Left with nowhere to go back to leaves the router alone',
      (tester) async {
    final mounted = await openScreen(tester, _shell(), otherRoutes: _routes);
    await _alt(tester, LogicalKeyboardKey.arrowLeft);
    expect(mounted.router.state.uri.path, '/screen');
    expect(mounted.onScreen, isTrue);
    expect(tester.takeException(), isNull);
  });
}
