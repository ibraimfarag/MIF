// The visual gate: render every screen, the shell and the tray panel to a PNG,
// so a change can be looked at without launching the app.
//
// This file lives outside `test/` on purpose. `flutter test` only scans the
// `test/` directory, so the default suite never runs it and never turns red on
// a pixel; the gate is run on demand:
//
//   flutter test --no-pub qa/ui/visual_gate_test.dart
//
// Output: `build/visual/dark/<name>.png` and `build/visual/light/<name>.png`,
// one per route plus `shell` and `tray`. The PNGs are a review artefact, not an
// assertion: the gate reports what the UI looks like, it does not fail when the
// UI changes. Read them, or hand them to a human who cannot run the app.

@Tags(['visual'])
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/audit/screens/audit_screen.dart';
import 'package:mics_app/features/canaries/screens/canaries_screen.dart';
import 'package:mics_app/features/dashboard/screens/dashboard_screen.dart';
import 'package:mics_app/features/guard/screens/guard_screen.dart';
import 'package:mics_app/features/hardening/screens/hardening_screen.dart';
import 'package:mics_app/features/ids/screens/ids_screen.dart';
import 'package:mics_app/features/incidents/screens/incidents_screen.dart';
import 'package:mics_app/features/intel/screens/intel_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/features/reports/screens/reports_screen.dart';
import 'package:mics_app/features/scanner/screens/scanner_screen.dart';
import 'package:mics_app/features/settings/screens/settings_screen.dart';
import 'package:mics_app/features/vulns/screens/vuln_scanner_screen.dart';

import 'visual_capture.dart';

/// The thirteen routes in `lib/core/router/app_router.dart`, by the name their
/// PNG is written under. A rename here is a rename of an artefact a reviewer
/// has to find, so keep it in step with the router.
final Map<String, Widget Function()> _screens = {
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
  'settings': () => const SettingsScreen(),
};

/// The eight bytes every PNG starts with. Checking them is the one thing the
/// gate asserts: it proves a real image was written, and cannot change when the
/// UI is redesigned.
const List<int> _pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

void main() {
  setUpAll(loadVisualFonts);

  for (final mode in VisualMode.values) {
    group('${mode.dir} mode', () {
      for (final entry in _screens.entries) {
        testWidgets(entry.key, (tester) async {
          final bytes = await captureScreenPng(
            tester,
            screen: entry.value(),
            route: '/${entry.key}',
            mode: mode,
          );
          _writeAndCheck(mode, entry.key, bytes);
        });
      }

      testWidgets('shell', (tester) async {
        final bytes = await captureShellPng(tester, mode: mode);
        _writeAndCheck(mode, 'shell', bytes);
      });

      testWidgets('tray', (tester) async {
        final bytes = await captureTrayPng(tester, mode: mode);
        _writeAndCheck(mode, 'tray', bytes);
      });
    });
  }
}

void _writeAndCheck(VisualMode mode, String name, Uint8List bytes) {
  final file = writeVisualPng(mode, name, bytes);
  expect(bytes.sublist(0, _pngMagic.length), _pngMagic,
      reason: '${file.path} is not a PNG');
}
