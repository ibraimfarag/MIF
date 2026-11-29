// The icon's menu (D-064, D-072), tested as data and as a surface rather than as
// a desktop: the menu is drawn from a `TrayMenuState`, so what it says can be
// held to the engine without a system tray to draw into — and since D-072 it is
// also a widget, so what it *shows* can be read off a mounted screen.
//
// Three claims are worth this file. The menu is drawn when it opens, so its two
// state lines have to be the engine's last answer rather than the boot-time one;
// every row it carries has to land on the same controller method the panel uses,
// or the tray and the panel would be two behaviours wearing one name; and
// nothing about the menu goes to the platform any more, because Windows is no
// longer the thing drawing it.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/window/tray_menu.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';
import 'package:mics_app/widgets/widgets.dart';
import '../qa/ui/harness.dart';

/// Mounts nothing but a `Consumer`, so the menu can be handed the same
/// `WidgetRef` the tray listeners in `main.dart` hand it.
Future<Mounted> _menu(WidgetTester tester, void Function(WidgetRef) keep) async {
  return openScreen(
    tester,
    Consumer(
      builder: (context, ref, _) {
        keep(ref);
        return const SizedBox.shrink();
      },
    ),
  );
}

/// Mounts the tray's surfaces over an empty app, the way `main.dart` does, so a
/// test can click the icon and then read what was drawn.
Future<Mounted> _tray(WidgetTester tester, void Function(WidgetRef) keep) async {
  return openScreen(
    tester,
    TrayPanelHost(
      menu: const TrayMenu(),
      child: Consumer(
        builder: (context, ref, _) {
          keep(ref);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
}

/// Clicks the tray icon — `openTrayMenu` — and waits for the menu to be up.
///
/// Not a bare `await`: opening asks the platform where the icon is, that lookup
/// is budgeted, and a budget is a timer, which only runs when the test moves the
/// clock. So the pump loop and the opening run side by side, and the opening is
/// still held to finishing — a click that leaves the menu shut is the failure
/// this asserts against, not just slow.
Future<void> _clickMenu(WidgetTester tester, WidgetRef ref) async {
  var opened = false;
  final opening = openTrayMenu(ref).then((_) => opened = true);
  for (var i = 0; i < 40 && !opened; i++) {
    await tester.pump(const Duration(milliseconds: 25));
  }
  expect(opened, isTrue, reason: 'the click left the menu shut');
  await opening;
}

void main() {
  testWidgets('the menu asks the engine for both of its state lines', (
    tester,
  ) async {
    late WidgetRef ref;
    final mounted = await _menu(tester, (r) => ref = r);
    final state = await readTrayMenuState(ref);
    expect(tester.takeException(), isNull, reason: 'reading the menu threw');
    // The guard's line and the connection count are the two things the app
    // cannot know by itself, so both have to have been asked for (D-064).
    expect(mounted.engine.called('guard.status'), isTrue);
    expect(mounted.engine.called('net.connections'), isTrue);
    // And they arrive as words: a cold table would print `shell.tray.guard`
    // into a menu the user cannot scroll or hover for an explanation.
    expect(state.label('shell.tray.guard'), isNot(contains('.')));
    expect(state.label('shell.tray.on'), isNot(contains('.')));
    expect(state.label('shell.tray.panel'), isNot(contains('.')));
  });

  testWidgets('the menu is drawn from the state of the moment, not of boot', (
    tester,
  ) async {
    late WidgetRef ref;
    final mounted = await _tray(tester, (r) => ref = r);
    await _clickMenu(tester, ref);
    await settle(tester);

    // The reading is stored before the surface is named, so the menu's first
    // frame is already complete rather than filling in (D-072).
    final maybe = mounted.container.read(trayMenuProvider);
    expect(
      maybe,
      isNotNull,
      reason: 'the surface was named before it had anything to say',
    );
    final reading = maybe!;
    expect(
      mounted.container.read(trayPanelProvider).surface,
      TraySurface.menu,
      reason: 'the icon did not open the menu surface',
    );

    // What is drawn is what this click read: the guard line is the engine's
    // last answer, not a default chosen at boot.
    final guardOn = mounted.container.read(guardProvider).running;
    final guardLine =
        '${reading.label('shell.tray.guard')}: '
        '${reading.label(guardOn ? 'shell.tray.on' : 'shell.tray.off')}';
    expect(find.text(guardLine), findsOneWidget);
    // The count is the engine's, or the panel's own dash for "it has not said"
    // (`tray_panel.dart`) — never a `0` that means "nothing is connected".
    expect(
      find.text(
        '${reading.label('shell.tray.connections')}: '
        '${reading.connections ?? '—'}',
      ),
      findsOneWidget,
    );
    // The two lines answer nothing: they are not rows, and there is nothing
    // behind them to press.
    expect(
      find.ancestor(of: find.text(guardLine), matching: find.byType(InkWell)),
      findsNothing,
    );

    // The three switches are the app's own state read live, so flipping one
    // moves it — and the guard's switch is the same answer as the line above
    // it, so the two cannot disagree about the machine in one surface.
    final switches = tester
        .widgetList<AppSwitchRow>(find.byType(AppSwitchRow))
        .toList();
    expect(switches, hasLength(3), reason: 'the menu lost a switch');
    final settings = mounted.container.read(settingsProvider).value!;
    expect(switches[0].label, reading.label('shell.tray.guardToggle'));
    expect(switches[0].value, guardOn);
    expect(switches[0].value, reading.guardOn);
    expect(switches[1].label, reading.label('shell.tray.dnd'));
    expect(switches[1].value, settings.dndMode);
    expect(switches[2].label, reading.label('shell.tray.background'));
    expect(switches[2].value, settings.closeToTray);
  });

  testWidgets('the menu is in the language Settings is set to, on the next click', (
    tester,
  ) async {
    late WidgetRef ref;
    final mounted = await _tray(tester, (r) => ref = r);
    // Watch the tray channel itself, after the harness installed its catch-all
    // handler, so "the platform was told nothing" means exactly that.
    final sent = <String, Object?>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('tray_manager'), (
          call,
        ) async {
          sent[call.method] = call.arguments;
          return null;
        });
    final oldLang = mounted.container.read(settingsProvider).value!.lang;
    final newLang = AppLang.all.firstWhere((l) => l != oldLang);
    await mounted.container.read(settingsProvider.notifier).setLang(newLang);
    await settle(tester);
    // Nothing is redrawn at the moment Settings changed: the pack is read when
    // the menu opens, so the *next* click is the one that changes language
    // (D-053, D-064).
    await _clickMenu(tester, ref);
    await settle(tester);
    final tables = mounted.container.read(i18nProvider).value!;
    final oldGuard = lookup(tables, oldLang, 'shell.tray.guard');
    final newGuard = lookup(tables, newLang, 'shell.tray.guard');
    expect(
      newGuard,
      isNot(oldGuard),
      reason: 'the two packs read the same, so this proves nothing about language',
    );
    expect(find.textContaining('$newGuard:'), findsOneWidget);
    expect(find.textContaining('$oldGuard:'), findsNothing);
    expect(
      tester
          .widgetList<AppSwitchRow>(find.byType(AppSwitchRow))
          .first
          .label,
      lookup(tables, newLang, 'shell.tray.guardToggle'),
    );
    // And the platform hears nothing at all: since D-072 the menu is this app's
    // own surface, so a click on the icon sends no menu for Windows to draw and
    // then wait on.
    expect(
      sent.containsKey('setContextMenu'),
      isFalse,
      reason: 'a native menu was set for the platform to draw',
    );
    expect(sent.containsKey('popUpContextMenu'), isFalse);
  });

  testWidgets('every row lands where the panel control lands', (tester) async {
    late WidgetRef ref;
    final mounted = await _menu(tester, (r) => ref = r);
    final actions = TrayMenuActions(
      mounted.container.read(trayPanelProvider.notifier),
    );
    // A click on a row arrives from the surface with nothing waiting on it, so
    // nothing here waits on one either: `run` is started and the frames are
    // pumped, which is also what keeps a row that talks to the engine from
    // hanging the menu (D-064).
    final guardOn = (await readTrayMenuState(ref)).guardOn;
    unawaited(actions.run(kTrayGuard));
    await settle(tester);
    expect(
      mounted.engine.called(guardOn ? 'guard.stop' : 'guard.start'),
      isTrue,
      reason: 'the switch did not flip the state it was drawn showing',
    );
    unawaited(actions.run(kTrayDnd));
    await settle(tester);
    expect(
      mounted.engine.lastParams('settings.set')?.containsKey('dnd'),
      isTrue,
      reason: 'the do-not-disturb switch wrote something else',
    );
    unawaited(actions.run(kTrayBackground));
    await settle(tester);
    expect(
      mounted.engine.lastParams('settings.set')?.containsKey('close_to_tray'),
      isTrue,
      reason: 'the keep-running switch wrote something else',
    );
    unawaited(actions.run(kTrayPanel));
    await settle(tester);
    expect(
      mounted.container.read(trayPanelProvider).surface,
      TraySurface.panel,
      reason: 'the panel row opened something that is not the panel',
    );
    unawaited(actions.run(kTrayShow));
    await settle(tester);
    expect(
      mounted.container.read(trayPanelProvider).open,
      isFalse,
      reason: 'showing the app left a surface over it',
    );
    // A key the menu does not own — a stale menu from a previous build, or a
    // state line, which carries no key at all — is not worth an exception in a
    // desktop callback.
    unawaited(actions.run(null));
    unawaited(actions.run('something-else'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    // And the way out is the panel's way out: the engine stops with the app.
    unawaited(actions.run(kTrayQuit));
    await settle(tester);
    expect(mounted.engine.engineStopped, isTrue);
  });
}
