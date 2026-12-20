// The notification centre's panel: what the bell opens.
//
// The panel is glue between the session log (`notification_center.dart`) and
// the user: it lists entries, runs the undo a notice carries, and dismisses
// one entry or the whole log. The screen-level wiring (the bell, the badge,
// the corner-vs-log split) is pinned in `test/ui_shell_test.dart`; the undo
// closures' engine calls are pinned in `test/confirm_undo_test.dart`. This
// file mounts the panel alone and checks that glue against a seeded log.

import 'dart:convert';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/notify/notification_center.dart';
import 'package:mics_app/features/shell/notification_panel.dart';
import 'package:mics_app/models/alert_card.dart';

import '../../qa/ui/harness.dart';

/// The routes a card row can navigate to (`/scanner` is a card's route).
const _routes = ['/scanner', '/settings'];

/// The pack's wording for a `shell.*`/`card.*` key, so an assertion reads what
/// the user reads instead of a string typed twice.
String _tr(String key) =>
    ((jsonDecode(File('assets/i18n/en/app.json').readAsStringSync()) as Map)
            .cast<String, dynamic>())[key] as String;

/// The card as the corner receives it: the log records what the stream
/// delivered, so the test seeds the provider the same way the notifier does.
AlertCard _card({String title = 'Scanner card'}) => AlertCard(
      kind: 'scan',
      severity: 'high',
      title: title,
      body: 'a finding worth opening the scanner for',
    );

NoticeEntry _notice({
  String title = 'Blocked chrome.exe on port 443',
  UndoAction? undo,
}) =>
    NoticeEntry(
      at: DateTime(2026, 11, 22, 9, 31),
      icon: FluentIcons.prohibited_24_regular,
      title: title,
      body: 'You can undo this block from the notification centre.',
      undo: undo,
    );

void main() {
  testWidgets('panel: the log lists cards and notices, and a card tap '
      'navigates and closes', (tester) async {
    var closes = 0;
    final mounted = await openScreen(
      tester,
      NotificationPanel(onClose: () => closes++),
      otherRoutes: _routes,
    );
    final centre = mounted.container.read(notificationCentreProvider.notifier);
    centre.recordCard(_card());
    centre.recordNotice(_notice());
    await settle(tester);

    expect(find.text('Scanner card'), findsOneWidget);
    expect(find.text('Blocked chrome.exe on port 443'), findsOneWidget);
    expect(find.text(_tr('shell.notifications.emptyTitle')), findsNothing,
        reason: 'the empty state belongs to an empty log only');

    // The card row opens the screen that explains it, and the panel goes with
    // it — the router must not land under an overlay.
    await tester.tap(find.text('Scanner card'));
    await settle(tester);
    expect(closes, 1);
    expect(mounted.router.state.uri.path, '/scanner');
  });

  testWidgets('panel: a successful undo runs the inverse and removes the '
      'notice', (tester) async {
    var undone = 0;
    final mounted = await openScreen(
      tester,
      NotificationPanel(onClose: () {}),
    );
    mounted.container
        .read(notificationCentreProvider.notifier)
        .recordNotice(_notice(
          undo: UndoAction(run: () async {
            undone++;
            return null;
          }),
        ));
    await settle(tester);

    await tester.tap(find.text(_tr('shell.notifications.undo')));
    await settle(tester);

    expect(undone, 1);
    expect(find.text('Blocked chrome.exe on port 443'), findsNothing,
        reason: 'a completed undo leaves nothing to undo again');
    expect(find.text(_tr('shell.notifications.emptyTitle')), findsOneWidget);
  });

  testWidgets('panel: a refused undo keeps the notice and says so',
      (tester) async {
    final mounted = await openScreen(
      tester,
      NotificationPanel(onClose: () {}),
    );
    mounted.container
        .read(notificationCentreProvider.notifier)
        .recordNotice(_notice(
          undo: UndoAction(run: () async => 'the engine refused'),
        ));
    await settle(tester);

    await tester.tap(find.text(_tr('shell.notifications.undo')));
    await settle(tester);

    expect(find.textContaining('the engine refused'), findsOneWidget,
        reason: 'a refusal is reported, not swallowed');
    expect(find.text('Blocked chrome.exe on port 443'), findsOneWidget,
        reason: 'the notice stays so the undo can be retried');
  });

  testWidgets('panel: per-entry dismiss removes one row, not the log',
      (tester) async {
    final mounted = await openScreen(
      tester,
      NotificationPanel(onClose: () {}),
    );
    final centre = mounted.container.read(notificationCentreProvider.notifier);
    centre.recordCard(_card());
    centre.recordNotice(_notice());
    await settle(tester);

    await tester.tap(find.byTooltip(_tr('card.dismiss')).first);
    await settle(tester);

    // The log is newest first, so the first dismiss belongs to the notice.
    expect(find.text('Blocked chrome.exe on port 443'), findsNothing);
    expect(find.text('Scanner card'), findsOneWidget,
        reason: 'one row left, not the whole log');
  });

  testWidgets('panel: clear-all empties the log', (tester) async {
    final mounted = await openScreen(
      tester,
      NotificationPanel(onClose: () {}),
    );
    final centre = mounted.container.read(notificationCentreProvider.notifier);
    centre.recordCard(_card());
    centre.recordNotice(_notice());
    await settle(tester);

    await tester.tap(find.text(_tr('shell.notifications.clearAll')));
    await settle(tester);

    expect(find.text(_tr('shell.notifications.emptyTitle')), findsOneWidget);
    expect(find.text(_tr('shell.notifications.clearAll')), findsOneWidget,
        reason: 'the control is disabled, not hidden, when there is nothing '
            'to clear');
  });

  testWidgets('panel: Escape closes it, and the empty log shows the empty '
      'state', (tester) async {
    var closes = 0;
    await openScreen(
      tester,
      NotificationPanel(onClose: () => closes++),
    );
    await settle(tester);

    expect(find.text(_tr('shell.notifications.emptyTitle')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(closes, 1);
  });
}
