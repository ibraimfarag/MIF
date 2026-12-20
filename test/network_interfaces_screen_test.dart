import 'dart:convert';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/widgets/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The adapter table on the Network & Firewall screen.
///
/// What is pinned here is the surface, not the division: the counters and the
/// link speed are the engine's own numbers and are drawn for every row, and the
/// rate is absent until a second read exists - the cell says so rather than
/// showing a zero nobody measured (D-066). The rate arithmetic is pinned in
/// `network_interfaces_test.dart`, and the spelling of a number in
/// `byte_format_test.dart`.

/// English copy the screen renders, loaded from `assets/i18n/en` by the same
/// loader the app uses. A bundled future would tie the first frame to when it
/// resolves and make assertions on copy flaky; the parity test guards the packs
/// themselves, so the real strings are enough here.
Map<String, Map<String, String>> _loadPacks() {
  final tables = <String, Map<String, String>>{};
  for (final lang in bundledLangs.keys) {
    final table = <String, String>{};
    for (final file
        in Directory('assets/i18n/$lang').listSync().whereType<File>()) {
      final decoded =
          (jsonDecode(file.readAsStringSync()) as Map).cast<String, dynamic>();
      decoded.forEach((k, v) => table[k] = v.toString());
    }
    tables[lang] = table;
  }
  return tables;
}

class _FixedI18n extends I18nLoader {
  @override
  Future<Map<String, Map<String, String>>> build() async => _loadPacks();
}

/// Four adapters, one of each kind the table has to tell apart: a real one that
/// is up, a virtual one (which Windows reports only as a name and a
/// description), the loopback adapter the engine marks itself, and one that is
/// down with no speed to report.
class _FakeIpc extends EngineIpc {
  final List<String> requests = <String>[];

  /// What `net.interfaces` answers with, or the sentence it fails with.
  String? failure;

  /// How many times the table has been read. A second read with more bytes on
  /// the counter is the only thing a rate can be measured from.
  int reads = 0;

  @override
  Stream<Map<String, dynamic>> get eventStream => const Stream.empty();

  @override
  Stream<Map<String, dynamic>> get progressStream => const Stream.empty();

  @override
  Future<dynamic> request(String method,
      [Map<String, dynamic>? params,
      Duration timeout = const Duration(seconds: 120)]) async {
    requests.add(method);
    switch (method) {
      case 'settings.get':
        return <String, dynamic>{'lang': 'en'};
      case 'net.interfaces':
        if (failure != null) throw EngineException(failure!);
        reads++;
        return <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'Ethernet',
            'description': 'Intel(R) Ethernet Connection I219-V',
            // 45 MiB arriving per read, so the second read has a delta for the
            // rate to be measured from (the model test pins the arithmetic).
            'received_bytes':
                1536 * 1024 * 1024 + (reads - 1) * 45 * 1024 * 1024,
            'sent_bytes': 13200000,
            'link_speed_bps': 1000000000,
            'operational': true,
            'loopback': false,
          },
          <String, dynamic>{
            'name': 'vEthernet (WSL)',
            'description': 'Hyper-V Virtual Ethernet Adapter',
            'received_bytes': 0,
            'sent_bytes': 0,
            'link_speed_bps': 10000000000,
            'operational': true,
            'loopback': false,
          },
          <String, dynamic>{
            'name': 'Loopback Pseudo-Interface 1',
            'description': 'Software Loopback Interface 1',
            'received_bytes': 0,
            'sent_bytes': 0,
            'link_speed_bps': 0,
            'operational': true,
            'loopback': true,
          },
          <String, dynamic>{
            'name': 'Wi-Fi',
            'description': 'Intel(R) Wi-Fi 6 AX201 160MHz',
            'received_bytes': 0,
            'sent_bytes': 0,
            'link_speed_bps': 0,
            'operational': false,
            'loopback': false,
          },
        ];
      case 'net.connections':
        return <Map<String, dynamic>>[];
    }
    // The firewall tab is not opened by these tests; its provider still asks on
    // open, and an answer it cannot read leaves it in its own error state.
    return <String, dynamic>{};
  }
}

Widget _harness(EngineIpc ipc) => ProviderScope(
      overrides: [
        engineIpcProvider.overrideWithValue(ipc),
        i18nProvider.overrideWith(_FixedI18n.new),
      ],
      child: const MaterialApp(home: Scaffold(body: NetworkMonitorScreen())),
    );

/// Opens the screen and switches to the adapter table's segment.
Future<void> _openInterfaces(WidgetTester tester, EngineIpc ipc) async {
  await tester.pumpWidget(_harness(ipc));
  await tester.pumpAndSettle();
  await tester.tap(find.byIcon(FluentIcons.plug_connected_24_regular));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  testWidgets('the adapter table is read when its segment opens',
      (tester) async {
    final ipc = _FakeIpc();
    await tester.pumpWidget(_harness(ipc));
    await tester.pumpAndSettle();

    // The screen opens on the socket table, which is the only table it reads
    // until the adapter segment is asked for.
    expect(ipc.requests, contains('net.connections'));
    expect(ipc.requests, isNot(contains('net.interfaces')));

    await tester.tap(find.byIcon(FluentIcons.plug_connected_24_regular));
    await tester.pumpAndSettle();

    expect(ipc.requests, contains('net.interfaces'));

    // The engine's numbers, in the spelling the formatter owns: nothing before
    // this table has divided a counter or a link speed.
    expect(find.text('Ethernet'), findsOneWidget);
    expect(find.textContaining('1.5 GB'), findsOneWidget);
    expect(find.textContaining('12.6 MB'), findsOneWidget);
    expect(find.textContaining('1.0 Gbps'), findsOneWidget);
  });

  testWidgets('a rate needs two reads, and the cell says so until it has them',
      (tester) async {
    final ipc = _FakeIpc();
    await _openInterfaces(tester, ipc);

    // One read: no rate can exist, so the cell carries the dash. "0 bps" would
    // assert a measurement nobody took (D-066). The link-speed column spells
    // its bps too, so the rate cell is told apart by its arrow, not by "bps".
    // The counters keep their arrows; the rate segment between the link
    // speed and the counters is the dash until a second read exists.
    expect(find.textContaining('·  —  ·'), findsWidgets);

    // The ticker is what turns one read into two, and two reads with the clock
    // between them are what a rate is.
    //
    // The number itself is not asserted here: the provider measures its gap
    // with a real `Stopwatch` (D-066), which the test clock does not drive, so
    // how far apart the two reads ended up is the runner's own wall time. What
    // is asserted is the shape the surface promises: the adapter whose counter
    // moved shows a rate, the three that did not show a zero, and that zero is
    // not the dash, because it was measured. Live rates print in bits — the
    // task manager's unit — while the received/sent columns stay in bytes.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(ipc.reads, greaterThanOrEqualTo(2));

    // Virtual adapters sit collapsed; expand them so every rate shows.
    await tester.tap(find.textContaining('Virtual ('));
    await tester.pumpAndSettle();
    final cells = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .whereType<String>()
        .where((d) => d.contains('↓') && d.contains('bps'))
        .toList();
    expect(cells.where((c) => c.contains('↓ 0 bps')), hasLength(3));
    expect(
      cells.where((c) => !c.contains('↓ 0 bps')),
      hasLength(1),
      reason: 'only the adapter whose counter moved was read twice with more '
          'bytes on it',
    );
  });

  testWidgets('an adapter is labelled by what it is before how it is doing',
      (tester) async {
    final ipc = _FakeIpc();
    await _openInterfaces(tester, ipc);

    // The virtual adapter is recognised from its name and its description
    // together - Windows reports no media type for it in the table the engine
    // reads - and the loopback adapter keeps the engine's own mark instead.
    // Physical first; the virtual pile is collapsed behind its heading.
    expect(find.textContaining('Virtual ('), findsOneWidget);
    expect(find.text('Virtual'), findsNothing);
    await tester.tap(find.textContaining('Virtual ('));
    await tester.pumpAndSettle();
    expect(find.text('Virtual'), findsOneWidget);
    expect(find.text('Loopback'), findsOneWidget);
    expect(find.text('Up'), findsOneWidget);
    expect(find.text('Down'), findsOneWidget);

    // One badge per row: a second would wrap the row onto two lines.
    expect(find.byType(AppBadge), findsNWidgets(4));
  });

  testWidgets('a read that fails says so, and offers the read again',
      (tester) async {
    final ipc = _FakeIpc()..failure = 'the engine did not answer';
    await _openInterfaces(tester, ipc);

    // Nothing is on screen yet, so the table is replaced by the reason rather
    // than left empty - an empty table would read as "no adapters".
    expect(
      find.textContaining('Could not read the interface table'),
      findsOneWidget,
    );
    expect(find.textContaining('the engine did not answer'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
  });
}
