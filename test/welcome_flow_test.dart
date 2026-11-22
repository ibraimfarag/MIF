// The first-run welcome: shown once, and every exit marks it shown.
//
// The shell opens it from the stored preference and closes it through one
// method (`AppShell._closeWelcome`), so this file tests the two halves the
// shell owns — open on a first start, never open on a second one — plus the
// walk itself: the four steps advance, the last one's button says so, and
// skipping or Escape ends it the same way. The sweep and the captures see the
// past-onboarding steady state (`qa/ui/harness.dart` seeds `shell.onboarded`),
// so nothing here changes what they measure.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/shell/app_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../qa/ui/harness.dart';

/// The routes the rail can navigate to while the welcome is up.
const _routes = ['/dashboard', '/settings'];

/// The pack's wording for a `shell.welcome.*` key, so an assertion reads what
/// the user reads instead of a string typed twice.
String _tr(String key) =>
    ((jsonDecode(File('assets/i18n/en/app.json').readAsStringSync()) as Map)
            .cast<String, dynamic>())[key]
        as String;

/// Whether the shell recorded that the welcome was shown.
Future<bool> _onboarded() async =>
    (await SharedPreferences.getInstance()).getBool('shell.onboarded') ?? false;

void main() {
  testWidgets('welcome: a first start opens it over the shell, and skipping '
      'marks it shown', (tester) async {
    await openScreen(
      tester,
      const AppShell(child: Scaffold(body: Text('child'))),
      otherRoutes: _routes,
      prefs: <String, Object>{},
    );
    await settle(tester);

    expect(
      find.text('child'),
      findsOneWidget,
      reason: 'the welcome is an overlay over the shell, not a route',
    );
    expect(
      find.byKey(const ValueKey('welcome-flow')),
      findsOneWidget,
      reason: 'a first start with no stored flag opens the welcome',
    );
    expect(find.text(_tr('shell.welcome.title')), findsOneWidget);
    expect(
      find.textContaining(_tr('shell.welcome.step').split('{')[0]),
      findsOneWidget,
      reason: 'the counter says where in the walk this is',
    );

    await tester.tap(find.text(_tr('shell.welcome.skip')));
    await settle(tester);
    expect(find.byKey(const ValueKey('welcome-flow')), findsNothing);
    expect(
      await _onboarded(),
      isTrue,
      reason: 'a skip is an answer: the welcome never opens twice',
    );
  });

  testWidgets('welcome: the walk advances four steps and the last one starts '
      'the app', (tester) async {
    await openScreen(
      tester,
      const AppShell(child: Scaffold(body: Text('child'))),
      otherRoutes: _routes,
      prefs: <String, Object>{},
    );
    await settle(tester);

    final next = _tr('shell.welcome.next');
    for (var step = 1; step < 4; step++) {
      await tester.tap(find.text(next));
      await settle(tester);
    }
    // Three steps in, the primary button names the end of the walk.
    expect(find.text(next), findsNothing);
    expect(find.text(_tr('shell.welcome.start')), findsOneWidget);

    await tester.tap(find.text(_tr('shell.welcome.start')));
    await settle(tester);
    expect(find.byKey(const ValueKey('welcome-flow')), findsNothing);
    expect(await _onboarded(), isTrue);
  });

  testWidgets('welcome: a second start does not show it, and Escape on the '
      'first one still marks it shown', (tester) async {
    await openScreen(
      tester,
      const AppShell(child: Scaffold(body: Text('child'))),
      otherRoutes: _routes,
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('welcome-flow')),
      findsNothing,
      reason: 'the stored flag says the welcome was already shown',
    );

    // Now a first start again, closed by Escape — the same "shown" marking.
    await openScreen(
      tester,
      const AppShell(child: Scaffold(body: Text('child'))),
      otherRoutes: _routes,
      prefs: <String, Object>{},
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('welcome-flow')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byKey(const ValueKey('welcome-flow')), findsNothing);
    expect(
      await _onboarded(),
      isTrue,
      reason: 'closing it is seeing it: the marking happens on every exit',
    );
  });
}
