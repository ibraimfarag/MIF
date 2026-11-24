import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// One stratum, named by a literal so the test never depends on the pack.
AppStratum _stratum({
  String label = 'L1',
  String status = 'active',
  double? health = 0.35,
  VoidCallback? onTap,
}) {
  return AppStratum(
    label: label,
    status: status,
    health: health,
    onTap: onTap,
  );
}

/// The plate on its own, one per layer, with nothing around it.
///
/// What this file pins is the *plate's* contract: drawn and stated in one line,
/// a control when it has somewhere to go, inert when it does not. The
/// composition that places the five plates — the dashboard's
/// [AppPostureBlock] — is tested where it lives.
Widget _column(List<AppStratum> strata) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final AppStratum stratum in strata) AppStratumPlate(stratum: stratum),
    ],
  );
}

Finder _plates() {
  return find.descendant(
    of: find.byType(AppStratumPlate),
    matching: find.byType(GestureDetector),
  );
}

void main() {
  testWidgets('every plate is drawn and stated in one line', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    await pumpHarness(
      tester,
      _column(<AppStratum>[
        _stratum(label: 'L1', status: 'active', health: 0.35),
        _stratum(label: 'L2', status: 'unknown', health: null),
      ]),
    );
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('L1: active'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('L1: active')).value,
      '35%',
    );

    // Unknown is not zero: a layer nobody reported has no figure to announce,
    // and the silence is stated rather than drawn as a stopped layer.
    expect(find.bySemanticsLabel('L2: unknown'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('L2: unknown')).value,
      '',
    );

    // The verification runs before tear-downs, so this handle is closed here and
    // not in one.
    handle.dispose();
  });

  testWidgets('a plate with somewhere to go is a control, in both directions', (
    WidgetTester tester,
  ) async {
    int taps = 0;
    await pumpHarness(
      tester,
      _column(<AppStratum>[
        _stratum(label: 'L1', onTap: () => taps++),
        _stratum(label: 'L2', onTap: () => taps++),
      ]),
    );
    await tester.pumpAndSettle();

    // The pointer's way in.
    await tester.tap(_plates().at(1));
    await tester.pumpAndSettle();
    expect(taps, 1);

    // The keyboard's way in: the affordance Enter and Space are answered by.
    final FocusableActionDetector control = tester.widget<FocusableActionDetector>(
      find
          .descendant(
            of: find.byType(AppStratumPlate),
            matching: find.byType(FocusableActionDetector),
          )
          .at(1),
    );
    expect(control.enabled, isTrue);
    expect(control.actions, contains(ActivateIntent));
    expect(control.mouseCursor, SystemMouseCursors.click);
  });

  testWidgets('a plate with nowhere to go is inert, not a dead button', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _column(<AppStratum>[_stratum(health: null)]),
    );
    await tester.pumpAndSettle();

    expect(tester.widget<GestureDetector>(_plates().first).onTap, isNull);
    expect(
      tester
          .widget<FocusableActionDetector>(
            find.byType(FocusableActionDetector),
          )
          .enabled,
      isFalse,
    );
  });

  testWidgets('the tone is the health ramp, and its floor is the silence token', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _column(<AppStratum>[_stratum(health: 0.0)]),
    );
    await tester.pumpAndSettle();

    // Healthy, degraded, and the floor — which is the same token an unreported
    // layer gets. The plate fills by the reading, so 0 % and unknown both fill
    // nothing; what tells them apart is the figure that is printed, not the hue.
    expect(AppColors.healthColor(1.0), AppColors.green);
    expect(AppColors.healthColor(0.4), AppColors.orange);
    expect(AppColors.healthColor(0.0), AppColors.muted);
  });
}
