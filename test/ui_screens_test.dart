// Every screen, mounted the way the app mounts it, with a fake engine that
// answers from the contract registry - and then every control under it tapped.
//
// Two claims are being tested, and they fail differently:
//   1. the screen renders and every control it shows can be tapped without an
//      exception, against a fake the contract harness agrees with;
//   2. nothing was silently dropped: the set of controls is compared with
//      `qa/ui/ledger.json`, so a new button (or a deleted one) is a reviewed
//      diff instead of an unnoticed change.
//
// A failure here is usually one of three things: the screen wants a field the
// fixture does not have (add it to `qa/ui/fixtures.json`), the screen calls a
// method the registry has no shape for (that is a contract gap), or the control
// genuinely throws (that is the bug this file exists to find).
//
// Regenerating the ledger after an intended change:
//   $env:UI_LEDGER_WRITE = "1"; flutter test --no-pub test/ui_screens_test.dart
// and commit the diff. Without the variable the file is read-only and a
// mismatch fails the build.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:mics_app/features/audit/screens/audit_screen.dart';
import 'package:mics_app/features/canaries/screens/canaries_screen.dart';
import 'package:mics_app/features/dashboard/screens/dashboard_screen.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';
import 'package:mics_app/features/hardening/screens/hardening_screen.dart';
import 'package:mics_app/features/ids/screens/ids_screen.dart';
import 'package:mics_app/features/incidents/screens/incidents_screen.dart';
import 'package:mics_app/features/intel/screens/intel_screen.dart';
import 'package:mics_app/features/lab/screens/lab_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/features/performance/screens/performance_screen.dart';
import 'package:mics_app/features/reports/screens/reports_screen.dart';
import 'package:mics_app/features/scanner/screens/scanner_screen.dart';
import 'package:mics_app/features/settings/screens/settings_screen.dart';
import 'package:mics_app/features/settings/settings_sections.dart';
import 'package:mics_app/features/vulns/screens/vuln_scanner_screen.dart';
import 'package:mics_app/widgets/widgets.dart';

import '../qa/ui/fake_engine.dart';
import '../qa/ui/harness.dart';
import '../qa/ui/ledger.dart';

/// The fifteen routes in `lib/core/router/app_router.dart`, in their order.
final Map<String, Widget Function()> screens = {
  'dashboard': () => const DashboardScreen(),
  'audit': () => const AuditScreen(),
  'scanner': () => const ScannerScreen(),
  'network': () => const NetworkMonitorScreen(),
  'ids': () => const IdsScreen(),
  'vulns': () => const VulnScannerScreen(),
  'guard': () => const GuardScreen(),
  'canaries': () => const CanariesScreen(),
  'hardening': () => const HardeningScreen(),
  'incidents': () => const IncidentsScreen(),
  'reports': () => const ReportsScreen(),
  'intel': () => const IntelScreen(),
  'performance': () => const PerformanceScreen(),
  'lab': () => const LabScreen(),
  'settings': () => const SettingsScreen(),
};

/// Surfaces that are not routes. The tray panel (D-040) is one: it paints over
/// whatever route is up rather than having a page of its own, but its controls
/// are exactly as droppable as a screen's — so it is swept and ledgered like
/// one, under its own key.
final Map<String, Widget Function()> surfaces = {
  'trayPanel': () => const TrayPanel(),
};

void main() {
  test('the screen list is the router list', () {
    final routes = File('lib/core/router/app_router.dart').readAsStringSync();
    for (final name in screens.keys) {
      expect(
        routes.contains("'/$name'"),
        isTrue,
        reason: '$name is not a route in app_router.dart',
      );
    }
    expect(screens.length, 15);
  });

  for (final entry in screens.entries) {
    testWidgets('${entry.key}: renders and every control is tappable', (
      tester,
    ) async {
      // A screen that navigates away (`context.go('/hardening')`) lands on a
      // stub route; the sweep comes back so the next control is on this screen.
      final mounted = await openScreen(
        tester,
        entry.value(),
        otherRoutes: const ['/hardening'],
      );
      expect(
        tester.takeException(),
        isNull,
        reason: '${entry.key} threw while rendering',
      );

      final sweeps = <Sweep>[await sweep(tester, mounted)];
      final engines = [mounted.engine];

      // Settings is a shell around ten sections and only the open one builds, so
      // every section is mounted in turn - and swept before the next mount, since
      // a mount replaces the tree and a sweep only sees the tree it is given. A
      // ledger that stopped at General would file a deleted control as reviewed.
      if (entry.key == 'settings') {
        for (final section in SettingsSection.values.skip(1)) {
          final extra = await openScreen(
            tester,
            SettingsScreen(section: section.id),
            otherRoutes: const ['/hardening'],
          );
          engines.add(extra.engine);
          sweeps.add(await sweep(tester, extra));
        }
      }

      // One entry per control, not per mount: the rail that ten sweeps see ten
      // times over is the same rail. Repeats *inside* one sweep are numbered by
      // the harness, so this only folds the repeats the extra mounts add.
      final found = {for (final swept in sweeps) ...swept.found}.toList();
      final errors = [for (final swept in sweeps) ...swept.errors];

      for (final engine in engines) {
        expect(
          engine.unanswerable,
          isEmpty,
          reason:
              '${entry.key} asked for methods neither the fixtures nor the '
              'registry could answer: ${engine.unanswerable}',
        );
      }
      expect(
        errors,
        isEmpty,
        reason: '${entry.key}: taps failed\n${errors.join('\n')}',
      );
      expect(
        found,
        isNotEmpty,
        reason: '${entry.key} exposed no interactive control at all',
      );

      await expectLedger('screens.${entry.key}', found);
    });
  }

  for (final entry in surfaces.entries) {
    testWidgets('${entry.key}: renders and every control is tappable', (
      tester,
    ) async {
      final mounted = await openScreen(tester, entry.value());
      expect(
        tester.takeException(),
        isNull,
        reason: '${entry.key} threw while rendering',
      );

      final result = await sweep(tester, mounted);

      expect(
        mounted.engine.unanswerable,
        isEmpty,
        reason:
            '${entry.key} asked for methods neither the fixtures nor the '
            'registry could answer: ${mounted.engine.unanswerable}',
      );
      expect(
        result.errors,
        isEmpty,
        reason: '${entry.key}: taps failed\n${result.errors.join('\n')}',
      );
      expect(
        result.found,
        isNotEmpty,
        reason: '${entry.key} exposed no interactive control at all',
      );

      await expectLedger('surfaces.${entry.key}', result.found);
    });
  }

  // Two behaviours that only exist once the engine pushes something: the
  // screens subscribe to `eventStream`/`progressStream`, and a fixture cannot
  // cover a stream by existing.
  testWidgets('scanner: a finished scan replaces the progress with findings', (
    tester,
  ) async {
    final mounted = await openScreen(tester, const ScannerScreen());
    final engine = mounted.engine;
    // The screen starts from the persisted job list; the button starts a new
    // scan, which the engine then finishes while the screen is watching.
    await tester.tap(find.text('Start scan').first);
    await settle(tester);
    expect(
      engine.called('scan.start'),
      isTrue,
      reason: 'the Start scan button did not ask the engine for a scan',
    );

    engine.finishRunningScan(findings: 2);
    await settle(tester);
    expect(
      engine.called('job.get'),
      isTrue,
      reason: 'a job_finished event did not pull the completed job',
    );
    expect(
      find.textContaining('Suspicious_Packer'),
      findsWidgets,
      reason: 'the finished scan did not show its findings',
    );
  });

  testWidgets('guard: a dismiss the engine flags surfaces the mute offer', (
    tester,
  ) async {
    final mounted = await openScreen(tester, const GuardScreen());
    final engine = mounted.engine;
    expect(
      find.byTooltip('Dismiss'),
      findsOneWidget,
      reason: 'the pushed alert did not reach the screen',
    );

    // The engine decides when a category has been dismissed enough times; the
    // screen only offers the mute when it says so.
    await tester.tap(find.byTooltip('Dismiss'));
    await settle(tester);
    expect(engine.called('guard.event.dismiss'), isTrue);
    expect(
      find.text('Mute'),
      findsOneWidget,
      reason: 'mute_suggested from the engine did not offer the mute',
    );

    await tester.tap(find.text('Mute'));
    await settle(tester);
    expect(
      engine.called('noise.mute'),
      isTrue,
      reason: 'the mute button did not reach noise.mute',
    );
    expect(engine.lastParams('noise.mute'), {
      'category': 'process_suspicious:guard-002',
    }, reason: 'the mute was for the wrong category');
  });

  // The language lives in Settings now, and it is more than a string: it picks
  // the pack, it tells the engine what to store, and it decides which way the
  // whole tree runs. All three are asserted here because a dropdown that only
  // changes the label would pass a screenshot test.
  testWidgets(
    'settings: the language dropdown switches pack, direction and engine',
    (tester) async {
      // The page opens one group at a time, so each test names the group it is
      // about: `section:` is the same deep link the palette uses.
      final mounted = await openScreen(
        tester,
        const SettingsScreen(section: 'appearance'),
      );
      expect(
        find.text('Language'),
        findsOneWidget,
        reason: 'the language picker is not in Settings',
      );
      expect(
        Directionality.of(tester.element(find.text('Language'))),
        TextDirection.ltr,
      );

      await tester.tap(find.byType(DropdownButton<AppLang>));
      await settle(tester);
      await tester.tap(find.text('العربية').last);
      await settle(tester);

      expect(mounted.engine.lastParams('settings.set'), {
        'lang': 'ar',
      }, reason: 'the chosen language never reached the engine');
      expect(
        find.text('اللغة'),
        findsOneWidget,
        reason: 'the screen did not switch to the Arabic pack',
      );
      expect(find.text('Language'), findsNothing);
      expect(
        Directionality.of(tester.element(find.text('اللغة'))),
        TextDirection.rtl,
        reason: 'an RTL language must lay the tree out right-to-left',
      );
      expect(mounted.container.read(rtlProvider), isTrue);
    },
  );

  // The Explorer entry is opt-in, per-user and reversible (D-054). The toggle
  // must reach the engine — the only thing that touches the registry — and it
  // must carry this copy's own executable plus the two labels from the UI's
  // pack; a switch that only repainted itself would leave the menu item absent.
  testWidgets('settings: the Explorer entry toggle reaches the engine', (
    tester,
  ) async {
    final mounted = await openScreen(
      tester,
      const SettingsScreen(section: 'protection'),
    );
    // The row is a label-and-caption line beside a themed Switch, so the switch
    // inside the named row is what a finger lands on.
    final toggle = find.descendant(
      of: find.widgetWithText(
        AppSwitchRow,
        'Add to the Explorer right-click menu',
      ),
      matching: find.byType(Switch),
    );
    expect(
      toggle,
      findsOneWidget,
      reason: 'the Explorer entry switch is not in Settings',
    );

    await tester.tap(toggle);
    await settle(tester);

    final params = mounted.engine.lastParams('explorer.menu.set');
    expect(params, isNotNull, reason: 'the toggle never reached the engine');
    expect(params!['enabled'], isTrue);
    expect(
      params['app_path'],
      Platform.resolvedExecutable,
      reason: 'the entry must name this copy of MI CS, not a guess',
    );
    final labels = (params['labels'] as Map?)?.cast<String, dynamic>();
    expect(labels, isNotNull,
        reason: 'the submenu text comes from the pack, so it must travel');
    for (final key in [
      'root', 'scan', 'deep_scan', 'quarantine', 'sandbox', 'hash',
      'exclude', 'shred', 'report', 'properties',
    ]) {
      expect(labels![key], isNotEmpty, reason: 'missing label $key');
    }
  });

  // The tag nobody can pick: `settings.json` edited by hand, or an RPC caller
  // writing `lang` straight. The screen used to render Arabic - the product's
  // default - over an English key table, with nothing saying why (D-049).
  testWidgets(
    'settings: a stored tag with no pack renders English and is named',
    (tester) async {
      final mounted = await openScreen(
        tester,
        const SettingsScreen(section: 'appearance'),
        engine: FakeEngine(initialLang: 'de'),
      );

      expect(
        find.text('Language'),
        findsOneWidget,
        reason: 'an unrenderable tag must fall back to the English pack',
      );
      expect(find.text('اللغة'), findsNothing);
      expect(
        Directionality.of(tester.element(find.text('Language'))),
        TextDirection.ltr,
      );
      expect(mounted.container.read(rtlProvider), isFalse);
      expect(
        find.textContaining('«de»'),
        findsOneWidget,
        reason: 'nothing on the screen names the tag the engine holds',
      );

      // The picker is the way out of it, and it replaces the tag.
      await tester.tap(find.byType(DropdownButton<AppLang>));
      await settle(tester);
      await tester.tap(find.text('العربية').last);
      await settle(tester);
      expect(mounted.engine.lastParams('settings.set'), {'lang': 'ar'});
      expect(find.text('اللغة'), findsOneWidget);
      expect(
        find.textContaining('«de»'),
        findsNothing,
        reason: 'the notice outlived the tag it was reporting',
      );
      expect(mounted.container.read(rtlProvider), isTrue);
    },
  );

  // The sibling fact of the tag above, and the one a running app used to keep
  // to itself: a language that *is* bundled - so the picker offers it and the
  // engine may have stored it - whose folder this build's asset list does not
  // carry. The pack loads empty, every key of it falls back, and nothing said so
  // (D-050). The screen names the language, and lets the user leave it.
  testWidgets('settings: a bundled language whose pack did not load is named', (
    tester,
  ) async {
    final mounted = await openScreen(
      tester,
      const SettingsScreen(section: 'appearance'),
      engine: FakeEngine(initialLang: 'ar'),
      i18n: _PackWithoutAr.new,
    );

    // The stored tag is fine, so the D-049 line must not be the one shown.
    expect(
      find.textContaining('«ar»'),
      findsNothing,
      reason: 'a bundled language is not an unrenderable tag',
    );
    expect(
      find.text('Language'),
      findsOneWidget,
      reason: 'the rest of the screen falls back to the English pack',
    );
    expect(
      find.textContaining('does not carry the pack for العربية'),
      findsOneWidget,
      reason: 'nothing on the screen names the language whose pack is empty',
    );

    // The picker is the way out of it, and the notice follows the language.
    await tester.tap(find.byType(DropdownButton<AppLang>));
    await settle(tester);
    await tester.tap(find.text('English').last);
    await settle(tester);
    expect(mounted.engine.lastParams('settings.set'), {'lang': 'en'});
    expect(find.text('Language'), findsOneWidget);
    expect(
      find.textContaining('does not carry the pack for'),
      findsNothing,
      reason: 'the notice outlived the language whose pack is empty',
    );
  });

  // The scan schedule (و1, D-027). The engine owns the timer, so the only thing
  // the UI can get wrong is the write: an interval the engine would refuse, a
  // dropdown that shows a value it did not store, or a folder that never leaves
  // the screen. All three are asserted against what the fake engine received.
  testWidgets(
    'settings: the scheduled-scan dropdown and folder reach the engine',
    (tester) async {
      final mounted = await openScreen(
        tester,
        const SettingsScreen(section: 'detection'),
      );
      final engine = mounted.engine;

      // Off is the default, and the control has to say so.
      expect(
        find.text('Scheduled scan'),
        findsOneWidget,
        reason: 'the schedule is not in Settings',
      );
      expect(
        find.text('Off'),
        findsOneWidget,
        reason: 'the dropdown must show the default (off) state',
      );

      await tester.ensureVisible(find.text('Scheduled scan'));
      await settle(tester);
      // Two int dropdowns live on this screen (the intel refresh cadence is the
      // other), so the scan one is found through its own row rather than by index.
      final scanRow = find
          .ancestor(of: find.text('Scheduled scan'), matching: find.byType(Row))
          .first;
      final scanDropdown = find.descendant(
        of: scanRow,
        matching: find.byType(DropdownButton<int>),
      );
      expect(scanDropdown, findsOneWidget);
      await tester.tap(scanDropdown);
      await settle(tester);
      await tester.tap(find.text('24 h').last);
      await settle(tester);
      expect(engine.lastParams('settings.set'), {
        'scan_interval_hours': 24,
      }, reason: 'the chosen interval never reached the engine');
      expect(
        find.text('24 h'),
        findsOneWidget,
        reason: 'the dropdown did not keep the value it stored',
      );

      // The folder field: empty is what the engine reads as "the profile folder",
      // so the hint has to be on screen and the field has to exist next to it.
      expect(
        find.widgetWithText(TextField, 'Empty = your profile folder'),
        findsOneWidget,
        reason: 'the folder field is not on screen',
      );
    },
  );

  // The bug-id surface (ز2-ج). The id on screen has to be the id the engine
  // reported - not a string the screen invented - and the text the user copies
  // has to start with it, because that text is the one thing a user hands to
  // whoever supports the build.
  testWidgets('settings: the diagnostics list shows and copies the engine id', (
    tester,
  ) async {
    final clipboard = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add('${(call.arguments as Map)['text']}');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final mounted = await openScreen(
      tester,
      const SettingsScreen(section: 'diagnostics'),
    );
    final engine = mounted.engine;
    const id = 'MICS-20261102-0d9743';

    // The list came from the engine's `crash.list`, and both of its reports are
    // on screen (the newest first, as the engine orders them). The section sits
    // below the fold, so the taps scroll to it first.
    expect(
      engine.called('crash.list'),
      isTrue,
      reason: 'Diagnostics never asked the engine for its reports',
    );
    await tester.ensureVisible(find.text(id));
    await settle(tester);
    expect(
      find.text(id),
      findsOneWidget,
      reason: 'the report the engine listed is not on screen',
    );
    expect(
      find.text('MICS-20261101-a1b2c3'),
      findsOneWidget,
      reason: 'the second report the engine listed is not on screen',
    );

    // Opening a row is `crash.get`, for that row's id.
    await tester.tap(find.text(id));
    await settle(tester);
    expect(engine.lastParams('crash.get'), {
      'bug_id': id,
    }, reason: 'opening a report did not ask for that report');
    expect(
      find.textContaining('last request: scan.start'),
      findsWidgets,
      reason: 'the opened report does not say what happened',
    );

    // Copying puts the paste text on the clipboard, bug id first.
    await tester.ensureVisible(find.byTooltip('Copy report'));
    await tester.tap(find.byTooltip('Copy report'));
    await settle(tester);
    expect(clipboard, isNotEmpty, reason: 'copy never reached the clipboard');
    expect(
      clipboard.last.startsWith(id),
      isTrue,
      reason:
          'the pasted text must start with the bug id, got:\n'
          '${clipboard.last}',
    );
    expect(
      clipboard.last,
      contains('engine log lines'),
      reason: 'the pasted text dropped the log tail the report carries',
    );

    // Deleting confirms first — it is the one diagnostics action that cannot
    // be taken back — and the confirm names the report. The cancel branch is
    // pinned in `test/confirm_undo_test.dart`; here the confirm sends the id,
    // and the row goes away because the list was re-read, not because the
    // screen hid it.
    await tester.ensureVisible(find.byTooltip('Delete report'));
    await tester.tap(find.byTooltip('Delete report'));
    await settle(tester);
    expect(engine.lastParams('crash.delete'), isNull,
        reason: 'delete sent before the confirm answered');
    await tester.tap(find.widgetWithText(FilledButton, 'Delete report'));
    await settle(tester);
    expect(engine.lastParams('crash.delete'), {'bug_id': id});
    expect(
      find.text(id),
      findsNothing,
      reason: 'the deleted report is still on screen',
    );
    expect(
      find.text('MICS-20261101-a1b2c3'),
      findsOneWidget,
      reason: 'deleting one report removed another',
    );
  });

  // The engine's refusal has to reach the user. It is printed on a stderr the
  // detached spawn throws away, which is why "engine missing" used to arrive
  // with no reason and a retry that could not succeed; `EngineIpc` re-runs the
  // engine once to recover the sentence, and the Settings → Engine section shows
  // it. Nothing about the sentence is a fixture: this is the real copy.
  testWidgets('settings: a refused start shows the engine\'s own reason', (
    tester,
  ) async {
    await openScreen(
      tester,
      const SettingsScreen(section: 'engine'),
      engine: _RefusingEngine(),
    );
    // The plain sentence is the main UI; the raw engine log is one tap away
    // under Technical details, never dumped on the screen by default.
    expect(find.text(_RefusingEngine.refusal), findsNothing);
    expect(find.textContaining('The engine could not start'), findsOneWidget);
    await tester.tap(find.text('Technical details'));
    await tester.pumpAndSettle();
    expect(
      find.text(_RefusingEngine.refusal),
      findsOneWidget,
      reason: 'the raw reason is not reachable under details',
    );
  });

  // The same screen with a healthy engine: the reason line is not a permanent
  // fixture of Settings, so a start that works must leave nothing behind.
  testWidgets('settings: a running engine shows no failure line', (
    tester,
  ) async {
    await openScreen(tester, const SettingsScreen(section: 'engine'));
    expect(
      find.text('Why it would not start'),
      findsNothing,
      reason: 'a running engine is being reported as a failed start',
    );
  });
}

/// The engine refused to start and said why — `FakeEngine` answers everything
/// else from the fixture, so the rest of the screen renders its steady state.
class _RefusingEngine extends FakeEngine {
  static const refusal =
      'MI CS was started from a Low-integrity location: it cannot write its '
      'state database ("attempt to write a readonly database") or reach the '
      'privileged helper';

  @override
  EngineState get state => EngineState.engineMissing;

  @override
  String? get lastFailure => refusal;

  @override
  Stream<EngineState> get statusStream =>
      Stream<EngineState>.value(EngineState.engineMissing);
}

/// The real packs with one language left empty — how a folder this build's
/// asset list does not carry arrives in the app: the loader tolerates the read
/// failure and the table stays empty (D-050).
class _PackWithoutAr extends FixedI18n {
  @override
  Future<Map<String, Map<String, String>>> build() async {
    final tables = await super.build();
    tables[AppLang.ar.code] = <String, String>{};
    return tables;
  }
}
