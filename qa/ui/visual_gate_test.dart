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
// one per route, one per view behind a control (`network-interfaces`), plus
// `shell` and `tray`. The PNGs are a review artefact, not an
// assertion: the gate reports what the UI looks like, it does not fail when the
// UI changes. Read them, or hand them to a human who cannot run the app.

@Tags(['visual'])
library;

import 'dart:typed_data';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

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
import 'package:mics_app/features/lab/screens/lab_screen.dart';
import 'package:mics_app/features/network/screens/network_monitor_screen.dart';
import 'package:mics_app/features/performance/screens/performance_screen.dart';
import 'package:mics_app/features/reports/screens/reports_screen.dart';
import 'package:mics_app/features/scanner/screens/scanner_screen.dart';
import 'package:mics_app/features/settings/screens/settings_screen.dart';
import 'package:mics_app/features/vulns/screens/vuln_scanner_screen.dart';

import 'fake_engine.dart';
import 'visual_capture.dart';

/// The fifteen routes in `lib/core/router/app_router.dart`, by the name their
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
  'performance': () => const PerformanceScreen(),
  'lab': () => const LabScreen(),
  'settings': () => const SettingsScreen(),
};

/// The eight bytes every PNG starts with. Checking them is the one thing the
/// gate asserts: it proves a real image was written, and cannot change when the
/// UI is redesigned.
const List<int> _pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

/// A surface that is not a route: a view behind a control on a screen the gate
/// already captures. A plate shows the view its screen opens on, so a second
/// view - the adapter table behind the Network screen's third segment - is
/// invisible to a reviewer until it has one of its own. [open] performs the
/// interaction on the mounted, settled frame; the capture settles again after.
class _View {
  const _View(this.route, this.screen, this.open);

  final String route;
  final Widget Function() screen;
  final After open;
}

final Map<String, _View> _views = {
  'network-interfaces': _View(
    '/network',
    () => const NetworkMonitorScreen(),
    (tester) async => tester.tap(find.byIcon(FluentIcons.plug_connected_24_regular)),
  ),
};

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

      for (final entry in _views.entries) {
        testWidgets(entry.key, (tester) async {
          final view = entry.value;
          final bytes = await captureScreenPng(
            tester,
            screen: view.screen(),
            route: view.route,
            mode: mode,
            after: view.open,
          );
          _writeAndCheck(mode, entry.key, bytes);
        });
      }

      testWidgets('shell', (tester) async {
        final bytes = await captureShellPng(tester, mode: mode);
        _writeAndCheck(mode, 'shell', bytes);
      });

      testWidgets('alert-card', (tester) async {
        // The corner card (D-024) arrives on an engine push, not behind a
        // control, so no screen capture ever showed it. Push one the way
        // the gate does — an integrity card in the app's own Arabic — and
        // pump past its slide-in before the frame is taken.
        final engine = FakeEngine(initialLang: 'ar');
        final bytes = await captureScreenPng(
          tester,
          screen: const SizedBox.shrink(),
          route: '/dashboard',
          mode: mode,
          engine: engine,
          after: (tester) async {
            engine.emitAlert(const {
              'kind': 'integrity',
              'severity': 'high',
              'title': 'تنبيه حماية',
              'body': 'ملف اتغير عن النسخة المنشورة — راجع سلامة التطبيق '
                  'من المصدر الرسمي',
            });
            await tester.pump(const Duration(milliseconds: 400));
          },
        );
        _writeAndCheck(mode, 'alert-card', bytes);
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
