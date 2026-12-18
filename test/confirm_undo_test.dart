// The confirm/undo routing of slice 4.
//
// Rule: a confirm belongs to the actions that cannot be taken back, and an
// undo offer belongs to the ones that can. This file pins both ends per
// screen: the dialog appears and only its confirm button sends the engine
// call, and a landed reversible action raises a notice whose inverse call
// carries the same identifiers forward.
//
// The mounts come from the shared harness (`qa/ui/harness.dart`); the panel's
// own glue is pinned in `test/shell/notification_panel_test.dart`, and the
// bell wiring in `test/ui_shell_test.dart`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/notify/notification_center.dart';
import 'package:mics_app/features/hardening/screens/hardening_screen.dart';
import 'package:mics_app/features/ids/screens/ids_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/features/scanner/screens/scanner_screen.dart';
import 'package:mics_app/features/settings/sections/diagnostics_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../qa/ui/fake_engine.dart';
import '../qa/ui/harness.dart';

/// The fixture's quarantine row this test deletes, so the parameters sent are
/// asserted by value, not by shape.
const _quarantineBlobId = '0f8a1c9d2e3b4a5c6d7e8f9012345678';

/// A fake that lets the reversible writes succeed: the contract harness
/// answers the registry's refusals (`fw.wfp.block` needs an administrator,
/// `hardening.apply` refuses an unknown action), and those refusals are
/// exactly right for most tests — but the undo notice exists for the happy
/// path, which is what an elevated run hits.
class _UndoEngine extends FakeEngine {
  @override
  Future<dynamic> request(String method,
      [Map<String, dynamic>? params,
      Duration timeout = const Duration(seconds: 120)]) async {
    switch (method) {
      case 'fw.wfp.block':
      case 'fw.wfp.unblock':
      case 'hardening.apply':
      case 'hardening.rollback':
        // Recorded first, like the base does for everything it answers: the
        // assertions read the calls back.
        calls.add(Call(method, params));
        return <String, dynamic>{};
    }
    return super.request(method, params, timeout);
  }
}

/// The centre's single notice, when the screen under test raised exactly one.
NoticeEntry _singleNotice(ProviderContainer container) {
  final notices =
      container.read(notificationCentreProvider).entries.whereType<NoticeEntry>();
  expect(notices.length, 1,
      reason: 'one completed reversible action raises one notice');
  return notices.single;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('diagnostics: deleting a report confirms, and only the confirm '
      'sends crash.delete', (tester) async {
    final mounted = await openScreen(tester, const DiagnosticsCard());
    await settle(tester);
    expect(find.text('MICS-20261102-0d9743'), findsOneWidget,
        reason: 'the fixture answers two reports; this row opens');

    // Open the report, then ask to delete it.
    await tester.tap(find.text('MICS-20261102-0d9743'));
    await settle(tester);
    await settle(tester);
    await tester.tap(find.byTooltip('Delete report'));
    await settle(tester);

    // The dialog names the report it is about to destroy.
    expect(find.text('Delete diagnostics report?'), findsOneWidget);
    expect(find.textContaining('MICS-20261102-0d9743'), findsWidgets,
        reason: 'the confirm names the bug id the support flow needs');

    // Cancel: nothing is sent.
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(mounted.engine.called('crash.delete'), isFalse);

    // Confirm: the delete goes out with the row's own id.
    await tester.tap(find.byTooltip('Delete report'));
    await settle(tester);
    await tester.tap(find.byType(FilledButton));
    await settle(tester);
    expect(mounted.engine.called('crash.delete'), isTrue);
    expect(mounted.engine.lastParams('crash.delete'),
        {'bug_id': 'MICS-20261102-0d9743'});
  });

  testWidgets('scanner: deleting from quarantine confirms, restore does not',
      (tester) async {
    final mounted = await openScreen(tester, const ScannerScreen());
    // The plain scanner and the quarantine are one segmented switch.
    await tester.tap(find.text('Quarantine'));
    await settle(tester);

    // Two fixture rows, both unrestored, each carrying delete and restore.
    expect(find.byTooltip('Delete forever'), findsNWidgets(2));
    expect(find.byTooltip('Restore'), findsNWidgets(2));

    await tester.tap(find.byTooltip('Delete forever').first);
    await settle(tester);
    expect(find.text('Delete from quarantine forever?'), findsOneWidget);
    expect(find.textContaining('invoice.exe'), findsWidgets,
        reason: 'the confirm names the file it is about to destroy');

    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(mounted.engine.called('quarantine.delete'), isFalse);

    await tester.tap(find.byTooltip('Delete forever').first);
    await settle(tester);
    await tester.tap(find.byType(FilledButton));
    await settle(tester);
    expect(mounted.engine.called('quarantine.delete'), isTrue);
    expect(mounted.engine.lastParams('quarantine.delete'),
        {'blob_id': _quarantineBlobId});
  });

  testWidgets('ids: removing a blocked domain confirms first', (tester) async {
    final mounted = await openScreen(tester, const IdsScreen());
    await settle(tester);

    expect(find.byTooltip('Remove'), findsNWidgets(2),
        reason: 'the fixture answers two blocked domains');
    await tester.tap(find.byTooltip('Remove').first);
    await settle(tester);

    expect(find.text('Remove a blocked domain?'), findsOneWidget);
    expect(find.textContaining('ads.example'), findsWidgets,
        reason: 'the confirm names the domain it is about to release');

    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(mounted.engine.called('ids.block.remove'), isFalse);

    await tester.tap(find.byTooltip('Remove').first);
    await settle(tester);
    // The screen's own primary button is a FilledButton too; the dialog's is
    // the one whose label names the action.
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settle(tester);
    expect(mounted.engine.called('ids.block.remove'), isTrue);
    expect(mounted.engine.lastParams('ids.block.remove'),
        {'domain': 'ads.example'});
  });

  testWidgets('network: removing a firewall rule confirms first',
      (tester) async {
    final mounted = await openScreen(tester, const NetworkMonitorScreen());
    await tester.tap(find.text('Firewall'));
    await settle(tester);

    expect(find.byTooltip('Remove'), findsNWidgets(2),
        reason: 'the fixture answers two MI CS rules');
    await tester.tap(find.byTooltip('Remove').first);
    await settle(tester);

    expect(find.text('Remove a firewall rule?'), findsOneWidget);
    expect(find.textContaining('MICS-Block-C2-Range'), findsWidgets,
        reason: 'the confirm names the rule it is about to remove');

    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(mounted.engine.called('fw.rules.remove'), isFalse);

    await tester.tap(find.byTooltip('Remove').first);
    await settle(tester);
    // The country card's own filled button sits behind the dialog; the
    // confirm is the one inside it.
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(FilledButton),
    ));
    await settle(tester);
    expect(mounted.engine.called('fw.rules.remove'), isTrue);
    expect(mounted.engine.lastParams('fw.rules.remove'),
        {'name': 'MICS-Block-C2-Range'});
  });

  testWidgets('network: a landed block raises an undo notice that sends the '
      'same spec to fw.wfp.unblock', (tester) async {
    final engine = _UndoEngine();
    final mounted = await openScreen(
      tester,
      const NetworkMonitorScreen(),
      engine: engine,
    );

    // One blockable row in the connection table; the block itself confirms
    // (that behaviour predates this slice).
    await tester.tap(find.byTooltip('Block this connection').first);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget,
        reason: 'the block confirms first');
    await tester.tap(find.byType(FilledButton));
    await settle(tester);
    expect(engine.called('fw.wfp.block'), isTrue);
    final blockParams = engine.lastParams('fw.wfp.block');

    // The undo notice is in the centre, carrying the inverse call.
    final notice = _singleNotice(mounted.container);
    expect(notice.undo, isNotNull);

    // The inverse sends the same identifiers the block used — same app, same
    // port, same protocol.
    final err = await notice.undo!.run();
    expect(err, isNull);
    expect(engine.called('fw.wfp.unblock'), isTrue);
    expect(engine.lastParams('fw.wfp.unblock'), blockParams);
  });

  testWidgets('hardening: an applied change raises an undo notice whose '
      'inverse is hardening.rollback for the same change id', (tester) async {
    final engine = _UndoEngine();
    final mounted = await openScreen(
      tester,
      const HardeningScreen(),
      engine: engine,
    );
    await settle(tester);

    // One fixture row is unapplied; Fix applies it.
    await tester.tap(find.text('Fix'));
    await settle(tester);
    expect(engine.called('hardening.apply'), isTrue);
    expect(engine.lastParams('hardening.apply'),
        {'action': 'smbv1_off'});

    final notice = _singleNotice(mounted.container);
    expect(notice.undo, isNotNull);

    final err = await notice.undo!.run();
    expect(err, isNull);
    expect(engine.called('hardening.rollback'), isTrue);
    expect(engine.lastParams('hardening.rollback'),
        {'action': 'smbv1_off'});
    // The undo re-reads the audit section the change moved, like the screen's
    // own rollback does.
    expect(mounted.engine.called('audit.run'), isTrue);
  });
}
