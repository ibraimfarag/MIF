// The console's reading order, pinned where it is decided.
//
// The dashboard led with the score and closed with a second copy of the rail:
// four tiles pointing at destinations the rail already holds. The owner asked
// for the opposite order — what to do first, the reading under it — and for the
// tiles gone. Both are layout facts, so both are measured here rather than
// described in a changelog, and the narrowest window the app allows has to show
// the score on load: that first screenful is what the tiles were eating.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/features/dashboard/screens/dashboard_screen.dart';
import 'package:mics_app/widgets/widgets.dart';

import '../qa/ui/harness.dart';

/// What the dashboard can use without scrolling: a window's own size
/// (`lib/main.dart`) minus the 52 px title bar (`AppShell`). The rail takes
/// width, not height, so it changes nothing here.
const _default = Size(1440, 808); // main.dart's opening window, 1440x860.
const _floor = Size(1100, 648); // main.dart's minimumSize, 1100x700.

/// English copy the screen renders, loaded from `assets/i18n/en` by the QA
/// harness. The strings are the anchor a reader recognises; the types are the
/// anchor a refactor has to keep.
const _whatNow = 'What should I do now?';
const _summary = 'Findings Summary';

void main() {
  /// Mounts the dashboard with a report on screen and lays it out at [size].
  ///
  /// The harness opens the screen at 1700x2400 so that no control is "missing"
  /// from a sweep; these tests are about what a real window shows, so the
  /// viewport is pinned afterwards and re-pumped.
  Future<void> mount(WidgetTester tester, Size size) async {
    await openScreen(tester, const DashboardScreen(),
        otherRoutes: const <String>['/reports']);
    expect(find.byType(AppPostureBlock), findsOneWidget,
        reason: 'the fake engine answers the audit at startup');
    tester.view.physicalSize = size;
    await settle(tester);
  }

  testWidgets('reads what to do, then the score, then the counts, then the findings',
      (tester) async {
    await mount(tester, _default);

    final double whatNow = tester.getTopLeft(find.text(_whatNow)).dy;
    final double hero = tester.getTopLeft(find.byType(AppHeroAura)).dy;
    final double posture = tester.getTopLeft(find.byType(AppPostureBlock)).dy;
    final double counts = tester.getTopLeft(find.text(_summary)).dy;
    final double table = tester.getTopLeft(find.text('Findings')).dy;

    // The advice is above the reading it came from, and the reading is one
    // card: the posture block sits inside the hero's aura, not beside it.
    expect(whatNow, lessThan(hero));
    expect(hero, lessThan(posture));
    expect(posture, lessThan(counts));
    expect(counts, lessThan(table));
  });

  testWidgets('does not repeat the rail as tiles on the console',
      (tester) async {
    await mount(tester, _default);

    // /scanner, /vulns, /audit and a re-run of the audit — destinations the
    // rail and the page header's own action already offer.
    expect(find.byType(AppActionTile), findsNothing);
    expect(find.text('Quick Actions'), findsNothing);
    // The page wears the screen's name and nothing else: the product tagline
    // spent a line of every screenful saying what the window already says.
    expect(find.text('Smart. Transparent. Open-source defense.'), findsNothing);
  });

  testWidgets('shows the score without a scroll at the window floor',
      (tester) async {
    await mount(tester, _floor);

    final Rect posture = tester.getRect(find.byType(AppPostureBlock));
    expect(posture.top, greaterThanOrEqualTo(0));
    expect(posture.bottom, lessThanOrEqualTo(_floor.height),
        reason: 'the score and its five layers fit the first screenful');
    // And the advice is still above it rather than pushed off the top.
    expect(tester.getTopLeft(find.text(_whatNow)).dy, lessThan(posture.top));
    expect(tester.takeException(), isNull);
  });
}
