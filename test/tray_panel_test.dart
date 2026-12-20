// The tray panel (D-040), held to the same fake engine the screens are: it is
// the surface a user reaches without a window open, so what it claims about the
// machine has to come from the engine, and what it changes has to go there.
//
// `qa/ui/harness.dart` mounts it outside the router on purpose: the panel has no
// route of its own — it paints over whatever route is up — and its controls are
// still swept and ledgered (`surfaces.trayPanel`) so one cannot be dropped
// unnoticed.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/window/tray_panel.dart';

import '../qa/ui/fake_engine.dart';
import '../qa/ui/harness.dart';

void main() {
  testWidgets('the panel reads the engine for the state it shows', (
    tester,
  ) async {
    final mounted = await openScreen(tester, const TrayPanel());
    expect(tester.takeException(), isNull, reason: 'the panel threw on render');
    await settle(tester);

    // Its three numbers come from the engine, not from the app's own guesses.
    expect(
      mounted.engine.called('guard.status'),
      isTrue,
      reason: 'the panel did not ask the engine about the guard',
    );
    expect(
      mounted.engine.called('fw.default_deny.status'),
      isTrue,
      reason: 'the panel did not ask the engine about the firewall',
    );
    expect(
      mounted.engine.called('incident.list'),
      isTrue,
      reason: 'the panel did not ask the engine about incidents',
    );

    // And Quick Control is on screen: its sections, its actions, and
    // the protection switches the owner approved.
    expect(find.text('QUICK ACTIONS'), findsOneWidget);
    expect(find.text('Quick scan'), findsOneWidget);
    expect(find.text('Full audit'), findsOneWidget);
    expect(find.text('PROTECTION'), findsOneWidget);
    expect(find.text('Process guard'), findsOneWidget);
    expect(find.text('Firewall'), findsOneWidget);
    expect(find.text('Open app'), findsOneWidget);
    expect(find.text('Quit'), findsOneWidget);
  });

  testWidgets('the guard switch asks the engine, and re-reads the answer', (
    tester,
  ) async {
    final mounted = await openScreen(tester, const TrayPanel());
    await settle(tester);
    final reads = mounted.engine.count('guard.status');

    await tester.tap(find.byType(Switch).first);
    await settle(tester);

    expect(
      mounted.engine.called('guard.start') ||
          mounted.engine.called('guard.stop'),
      isTrue,
      reason:
          'the guard switch did not ask the engine: '
          '${mounted.engine.calledMethods}',
    );
    // The switch follows the engine, so the state is read back rather than
    // assumed from the tap.
    expect(
      mounted.engine.count('guard.status'),
      greaterThan(reads),
      reason: 'the switch did not re-read the guard state',
    );
  });

  testWidgets('the panel has no private copy of the settings it toggles', (
    tester,
  ) async {
    final mounted = await openScreen(tester, const TrayPanel());
    await settle(tester);

    // Do not disturb is the third switch; keep-running is the fourth
    // (guard and firewall lead). Both write the same settings
    // Settings → Protection writes.
    await tester.tap(find.byType(Switch).at(2));
    await settle(tester);
    expect(
      mounted.engine.lastParams('settings.set')?.containsKey('dnd'),
      isTrue,
      reason: 'do-not-disturb wrote something that was not the dnd setting',
    );

    await tester.tap(find.byType(Switch).at(3));
    await settle(tester);
    expect(
      mounted.engine.lastParams('settings.set')?.containsKey('close_to_tray'),
      isTrue,
      reason: 'keep-running wrote something that was not the tray setting',
    );
  });

  testWidgets('the panel closes on Escape and does not throw on Quit', (
    tester,
  ) async {
    await openScreen(tester, const TrayPanel());
    await settle(tester);

    // Escape is the way out of a flyout that has no title bar to click.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Quit'));
    await settle(tester);
    // Quit asks the engine it started to stop and then closes the window; with
    // no window_manager to answer (this test) it must still end quietly.
    expect(
      tester.takeException(),
      isNull,
      reason: 'Quit threw instead of ending quietly',
    );
  });

  testWidgets('Quit is a full exit: the engine is stopped, then the window goes', (
    tester,
  ) async {
    final engine = FakeEngine();
    await openScreen(tester, const TrayPanel(), engine: engine);
    await settle(tester);

    // Watch the window channel itself, after the harness installed its
    // catch-all handler, so `destroy` is told apart from every other call.
    final windowCalls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (call) async {
        windowCalls.add(call.method);
        return null;
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'), null));

    await tester.tap(find.text('Quit'));
    await settle(tester);

    // The label promises the whole app, so the exit has to reach both halves:
    // the engine this app started, and the process that is the window.
    expect(engine.engineStopped, isTrue,
        reason: 'Quit must stop the engine this app started');
    expect(windowCalls, contains('destroy'),
        reason: 'Quit must end the window process');
  });

  // Where a surface lands, with the platform's answers handed over directly.
  // A widget test cannot get them: `screen_retriever` parks on
  // `getPrimaryDisplay` under the fake channel rather than answering, which is
  // how the placement's worst case — a screen with no room for the surface —
  // came to be reachable at all (D-072).
  group('a surface is placed', () {
    test('above the icon, pulled back inside the work area', () {
      final offset = TrayPanelController.anchorWithin(
        TrayPanelController.panelSize,
        icon: const Rect.fromLTWH(1880, 1040, 24, 24),
        workArea: const Rect.fromLTWH(0, 0, 1920, 1080),
      );

      // Against the icon's centre, and short of the screen edge it would
      // otherwise hang over.
      expect(offset, const Offset(1920 - 392, 1040 - 624 - 8));
    });

    test('on screen even when the work area is smaller than it is', () {
      // A 300×200 work area cannot hold a 340×430 menu: this is the case that
      // used to throw out of `clamp` and leave the click with nothing.
      final offset = TrayPanelController.anchorWithin(
        TrayPanelController.panelSize,
        icon: const Rect.fromLTWH(120, 150, 20, 20),
        workArea: const Rect.fromLTWH(0, 0, 300, 200),
      );

      expect(offset, Offset.zero);
    });

    test('closing over a visible app brings the app back, not hides it', () {
      // The disappearance bug: the menu borrows the app's window, and
      // its close used to hide that window whatever the app had been
      // doing — so reaching for the tray made MI CS vanish.
      expect(
        TrayPanelController.closeActionFor(
            wasVisible: true, wasMinimized: false),
        TrayCloseAction.showApp,
      );
      expect(
        TrayPanelController.closeActionFor(
            wasVisible: false, wasMinimized: true),
        TrayCloseAction.minimizeApp,
      );
      expect(
        TrayPanelController.closeActionFor(
            wasVisible: false, wasMinimized: false),
        TrayCloseAction.hideApp,
      );
    });

    test('where the screen starts when the platform says nothing', () {
      // Neither lookup answered: no metrics to clamp against and no icon to
      // point at, so the top-left of the screen beats an offset off it.
      final offset = TrayPanelController.anchorWithin(
        TrayPanelController.panelSize,
      );

      expect(offset, Offset.zero);
    });
  });

  // D-080: the panel guest is pre-warmed hidden and reused, so a tray
  // click is a show, not a cold start. In guest mode prewarm/open must
  // never spawn a process — and must answer immediately.
  test('prewarm and open spawn nothing in guest mode, instantly', () async {
    TrayPanelController.guestAction = (action, [route]) {};
    addTearDown(() => TrayPanelController.guestAction = null);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(trayPanelProvider.notifier);
    final watch = Stopwatch()..start();
    await controller.prewarm();
    await controller.open();
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(50),
        reason: 'a warm tray open must not do process or engine work');
    expect(TrayPanelController.openBudgetMs, lessThanOrEqualTo(150),
        reason: 'the click-to-shown budget stays in instant territory');
  });
}
