// The icon's native menu (D-064), tested as data rather than as a desktop: the
// menu is built from a `TrayMenuState`, so what it would say can be held to the
// engine without a system tray to draw into.
//
// Two claims are worth this file. The menu is drawn *when it opens*, so its two
// state lines have to be the engine's last answer rather than the boot-time one;
// and every item it carries has to land on the same controller method the panel
// uses, or the tray and the panel would be two behaviours wearing one name.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/window/tray_menu.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:tray_manager/tray_manager.dart';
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

  testWidgets('the menu is drawn from the settings of the moment, not of boot', (
    tester,
  ) async {
    late WidgetRef ref;
    await _menu(tester, (r) => ref = r);
    // What the menu says is what the app knows at that moment: the guard line
    // and its checkbox come from the engine's last answer, the other two from
    // the settings document — none of them from a default chosen at boot.
    final state = await readTrayMenuState(ref);
    final menu = buildTrayMenu(state);
    final lines = menu.items!;
    expect(lines[0].disabled, isTrue, reason: 'the guard line is a button');
    expect(lines[0].key, isNull, reason: 'a state line answers clicks');
    expect(lines[1].disabled, isTrue, reason: 'the count is a button');
    expect(lines[1].key, isNull, reason: 'the count answers clicks');
    expect(_checked(menu, kTrayGuard), state.guardOn);
    expect(_checked(menu, kTrayDnd), state.dnd);
    expect(_checked(menu, kTrayBackground), state.closeToTray);
    // The guard's checkbox is the same reading as the line above it, so the two
    // cannot disagree about the machine in one menu.
    expect(
      lines[0].label,
      '${state.label('shell.tray.guard')}: '
      '${state.label(state.guardOn ? 'shell.tray.on' : 'shell.tray.off')}',
    );
    // The count is the engine's, or the panel's own dash for "it has not said"
    // (`tray_panel.dart`) — never a `0` that means "nothing is connected".
    expect(
      lines[1].label,
      '${state.label('shell.tray.connections')}: ${state.connections ?? '—'}',
    );
  });

  testWidgets('the menu is in the language Settings is set to, on the next click', (
    tester,
  ) async {
    late WidgetRef ref;
    final mounted = await _menu(tester, (r) => ref = r);
    // Watch the tray channel itself, after the harness installed its catch-all
    // handler, so a menu that never left Dart is told apart from one that did.
    final sent = <String, Object?>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('tray_manager'), (
          call,
        ) async {
          sent[call.method] = call.arguments;
          return null;
        });
    final before = buildTrayMenu(await readTrayMenuState(ref)).items!.first.label;
    final lang = mounted.container.read(settingsProvider).value!.lang;
    await mounted.container
        .read(settingsProvider.notifier)
        .setLang(AppLang.all.firstWhere((l) => l != lang));
    await settle(tester);
    final after = buildTrayMenu(await readTrayMenuState(ref)).items!.first.label;
    expect(after, isNot(before), reason: 'the menu kept the old language');
    // No redraw is asked of the platform: the label is read when the menu opens,
    // so the new language reaches the tray without a second `setContextMenu` at
    // the moment Settings changed (D-053, D-064).
    unawaited(showTrayMenu(ref));
    await settle(tester);
    expect(sent.containsKey('setContextMenu'), isTrue);
    expect(
      sent.containsKey('popUpContextMenu'),
      isTrue,
      reason: 'a menu was set but never popped up',
    );
    expect(
      jsonEncode(sent['setContextMenu']),
      contains(after),
      reason: 'the platform was sent a menu in the language that used to be set',
    );
  });

  testWidgets('every item lands where the panel control lands', (tester) async {
    late WidgetRef ref;
    final mounted = await _menu(tester, (r) => ref = r);
    final actions = TrayMenuActions(
      mounted.container.read(trayPanelProvider.notifier),
    );
    // A click on an item arrives from the platform as a callback with nothing
    // waiting on it, so nothing here waits on one either: `run` is started and
    // the frames are pumped, which is also what keeps a platform that never
    // answers from hanging the menu (D-064).
    final guardOn = (await readTrayMenuState(ref)).guardOn;
    unawaited(actions.run(kTrayGuard));
    await settle(tester);
    expect(
      mounted.engine.called(guardOn ? 'guard.stop' : 'guard.start'),
      isTrue,
      reason: 'the checkbox did not flip the state it was drawn showing',
    );
    unawaited(actions.run(kTrayDnd));
    await settle(tester);
    expect(
      mounted.engine.lastParams('settings.set')?.containsKey('dnd'),
      isTrue,
      reason: 'the do-not-disturb checkbox wrote something else',
    );
    unawaited(actions.run(kTrayBackground));
    await settle(tester);
    expect(
      mounted.engine.lastParams('settings.set')?.containsKey('close_to_tray'),
      isTrue,
      reason: 'the keep-running checkbox wrote something else',
    );
    unawaited(actions.run(kTrayPanel));
    await settle(tester);
    expect(
      mounted.container.read(trayPanelProvider).open,
      isTrue,
      reason: 'the panel item did not open the panel',
    );
    unawaited(actions.run(kTrayShow));
    await settle(tester);
    expect(
      mounted.container.read(trayPanelProvider).open,
      isFalse,
      reason: 'showing the app left the panel over it',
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

/// Whether the checkbox carrying [key] is checked.
///
/// The menu is data, so this is a lookup rather than a tap: there is no
/// `checked` getter to reach for on an item that carries no key.
bool _checked(Menu menu, String key) =>
    menu.items!.firstWhere((i) => i.key == key).checked ?? false;
