// UI phase: the button standard, the window radius constant, and the
// previous/current scan separation on the vulnerability screen.
import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/core/window/window_corners.dart';
import 'package:mics_app/features/vulns/screens/vuln_scanner_screen.dart';
import 'package:mics_app/widgets/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PreviousScanIpc extends EngineIpc {
  final requests = <String>[];

  @override
  Stream<Map<String, dynamic>> get progressStream => const Stream.empty();

  @override
  Stream<Map<String, dynamic>> get eventStream => const Stream.empty();

  @override
  Future<dynamic> request(String method,
      [Map<String, dynamic>? params,
      Duration timeout = const Duration(seconds: 120)]) async {
    requests.add(method);
    final recent =
        DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/
            1000;
    switch (method) {
      case 'settings.get':
        return <String, dynamic>{};
      case 'job.list':
        return <Map<String, dynamic>>[
          <String, dynamic>{
            'job_id': 'vuln_scan-old',
            'kind': 'vuln_scan',
            'state': 'done',
            'total': 1,
            'processed': 1,
            'created_at': recent - 60,
            'updated_at': recent,
          },
        ];
      case 'job.get':
        return <String, dynamic>{
          'job': <String, dynamic>{
            'job_id': 'vuln_scan-old',
            'kind': 'vuln_scan',
            'state': 'done',
            'total': 1,
            'processed': 1,
            'created_at': recent - 60,
            'updated_at': recent,
          },
          'findings': <Map<String, dynamic>>[
            <String, dynamic>{
              'software': 'OldApp 1.0',
              'version': '1.0',
              'from_cache': true,
              'vulnerabilities': <Map<String, dynamic>>[],
            },
          ],
        };
      case 'vuln.scan.start':
        return <String, dynamic>{'job_id': 'vuln_scan-new', 'state': 'running'};
    }
    return <String, dynamic>{};
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the window corner radius is the approved exact 28', () {
    expect(WindowCorners.baseRadius, 28);
  });

  test('the runner owns the corner region and tracks every resize', () {
    // The shape is native because Dart learns about a resize before it
    // happens (WM_SIZING) or not at all (a programmatic setSize), which
    // left a stale region clipping the new size. Pin the contract: the
    // same 28, rebuilt on the native size/DPI messages, square while
    // maximized, and no DWM border/caption outline.
    final runner =
        File('windows/runner/flutter_window.cpp').readAsStringSync();
    expect(runner, contains('kWindowCornerRadius = 28'));
    expect(runner, contains('CreateRoundRectRgn'));
    expect(runner, contains('case WM_SIZE:'));
    expect(runner, contains('case WM_WINDOWPOSCHANGED:'));
    expect(runner, contains('case WM_DPICHANGED:'));
    expect(runner, contains('IsZoomed'));
    expect(runner, contains('DWMWA_COLOR_NONE'));
    expect(runner, contains('DWMWCP_DONOTROUND'));
  });

  testWidgets('labelled buttons share height/min-width; icon-only is square',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: Row(
            children: <Widget>[
              AppButton.primary('OK', onPressed: () {}),
              AppButton.secondary('Refresh', onPressed: () {}),
              AppIconAction(icon: FluentIcons.arrow_sync_24_regular, onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    final primary = tester.getSize(find.byType(FilledButton));
    final secondary = tester.getSize(find.byType(OutlinedButton));
    final iconOnly = tester.getSize(find.byType(IconButton));
    expect(primary.height, AppControl.height);
    expect(secondary.height, AppControl.height);
    expect(primary.width, greaterThanOrEqualTo(AppControl.minWidth));
    expect(secondary.width, greaterThanOrEqualTo(AppControl.minWidth));
    expect(iconOnly, AppControl.iconOnlySize);
  });

  testWidgets('a fresh previous vuln scan shows dated, without auto-scan',
      (tester) async {
    final ipc = _PreviousScanIpc();
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [engineIpcProvider.overrideWithValue(ipc)],
        child: const MaterialApp(home: Scaffold(body: VulnScannerScreen())),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(ipc.requests, contains('job.list'));
    expect(ipc.requests, contains('job.get'),
        reason: 'the cached previous scan is read on first open');
    expect(ipc.requests, isNot(contains('vuln.scan.start')),
        reason: 'a one-day-old scan is not stale, so no auto-scan');
    expect(find.textContaining(RegExp(r'Previous scan|الفحص السابق')), findsWidgets);
    expect(find.textContaining('OldApp 1.0'), findsOneWidget);
  });
}
