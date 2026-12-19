// First run: bilingual language choice, then a localized tour that navigates
// to and highlights each section. A completed onboarding never reopens it.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/shell/app_shell.dart';
import 'package:mics_app/features/shell/welcome_flow.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../qa/ui/harness.dart';

String _tr(String key) =>
    ((jsonDecode(File('assets/i18n/en/app.json').readAsStringSync()) as Map)
            .cast<String, dynamic>())[key]
        as String;

void main() {
  testWidgets('first run chooses language, then tours highlighted sections',
      (tester) async {
    final routes = <String>[];
    final highlights = <String?>[];
    var closed = false;
    var languageChosen = false;
    await openScreen(
      tester,
      Scaffold(
        body: WelcomeFlow(
          onClose: () => closed = true,
          onNavigate: routes.add,
          onHighlight: highlights.add,
          needsLanguageChoice: true,
          onLanguageChosen: () => languageChosen = true,
        ),
      ),
      prefs: <String, Object>{},
    );
    await settle(tester);

    expect(find.text('العربية'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    await tester.tap(find.text('English'));
    await settle(tester);

    expect(languageChosen, isTrue);
    expect(find.text(_tr('shell.welcome.title')), findsOneWidget);
    expect(routes, contains('/dashboard'));
    expect(highlights, contains('/dashboard'));

    final next = _tr('shell.welcome.next');
    for (var step = 1; step < 6; step++) {
      await tester.tap(find.text(next));
      await settle(tester);
    }
    expect(routes,
        containsAll(<String>['/scanner', '/guard', '/network', '/performance', '/settings']));
    expect(find.text(_tr('shell.welcome.start')), findsOneWidget);
    await tester.tap(find.text(_tr('shell.welcome.start')));
    await settle(tester);
    expect(closed, isTrue);
  });

  testWidgets('a second start does not show the welcome', (tester) async {
    await openScreen(
      tester,
      const AppShell(child: Scaffold(body: Text('child'))),
      otherRoutes: const ['/dashboard', '/settings'],
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('welcome-flow')), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getBool('shell.onboarded'),
      isTrue,
    );
  });
}
