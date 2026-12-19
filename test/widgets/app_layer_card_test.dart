import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// One layer, as the dashboard builds them: an id, a name, a state, a tone and
/// the readings the engine published (or the silence that stands in for them).
AppStratum _stratum({
  String? id = 'L1',
  String label = 'Network Gate',
  String status = 'active',
  double? health = 0.35,
  List<AppStratumMetric> metrics = const <AppStratumMetric>[],
  VoidCallback? onTap,
}) {
  return AppStratum(
    id: id,
    label: label,
    status: status,
    health: health,
    metrics: metrics,
    onTap: onTap,
  );
}

/// One card on its own, at a width a card of five really gets.
Widget _card(AppStratum stratum) {
  return Center(
    child: SizedBox(width: 350, child: AppLayerCard(stratum: stratum)),
  );
}

void main() {
  testWidgets('a layer card is a card, and the plate inside it is not a second one',
      (WidgetTester tester) async {
    await pumpHarness(tester, _card(_stratum()));
    await tester.pumpAndSettle();

    // A real card: the app's own surface, at the palette's radius and ground —
    // not a plate that happens to have a background.
    expect(find.byType(AppCard), findsOneWidget);
    final AppCard card = tester.widget<AppCard>(find.byType(AppCard));
    expect(card.variant, AppCardVariant.surface,
        reason: 'the approved dashboard layer card is a white/plum surface card');
    expect(card.padding, EdgeInsets.zero,
        reason: 'the plate carries the inset, so its highlight reaches the edges');
    expect(card.onTap, isNull,
        reason: 'the card is a surface; the way in is the plate');

    // The plate is passed through, not redrawn, and it is not framed again: on a
    // card the card is the frame.
    final Finder plate = find.byType(AppStratumPlate);
    expect(plate, findsOneWidget);
    expect(tester.widget<AppStratumPlate>(plate).framed, isFalse);
    expect(
      find.descendant(of: find.byType(AppCard), matching: plate),
      findsOneWidget,
    );
    expect(tester.widget<AppStratumPlate>(plate).stratum.id, 'L1');
  });

  testWidgets('the card carries the id, the name, the state and the readings', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pumpHarness(
      tester,
      _card(
        _stratum(
          id: 'L3',
          label: 'Response',
          metrics: const <AppStratumMetric>[
            AppStratumMetric(label: 'rules', value: '12'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Everything the card is: which layer, what it is called, what state it is
    // in, and what it measured — with the reading named, not bare.
    expect(find.text('L3'), findsOneWidget);
    expect(find.text('Response'), findsOneWidget);
    expect(find.text('active'), findsOneWidget);
    expect(find.text('rules'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);

    // And the same four for a reader who cannot see them: the id leads.
    expect(find.bySemanticsLabel('L3 Response: active'), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel('L3 Response: active')).value,
      'rules 12',
    );
    handle.dispose();
  });

  testWidgets('an id-less layer still reads, without an empty slot before it', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pumpHarness(tester, _card(_stratum(id: null)));
    await tester.pumpAndSettle();

    // A caller that does not know the id gets the same card minus the label, not a
    // blank the name has to be read over.
    expect(find.text('Network Gate'), findsOneWidget);
    expect(find.bySemanticsLabel('Network Gate: active'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the way in is the plate, in both directions', (
    WidgetTester tester,
  ) async {
    int taps = 0;
    await pumpHarness(tester, _card(_stratum(onTap: () => taps++)));
    await tester.pumpAndSettle();

    // The pointer's way in: the click lands on the card and the plate answers it —
    // the card does not swallow the tap behind a handler of its own.
    await tester.tap(find.byType(AppLayerCard));
    await tester.pumpAndSettle();
    expect(taps, 1);

    // The keyboard's way in, on the plate the card wraps.
    final FocusableActionDetector control = tester.widget<FocusableActionDetector>(
      find.descendant(
        of: find.byType(AppLayerCard),
        matching: find.byType(FocusableActionDetector),
      ),
    );
    expect(control.enabled, isTrue);
    expect(control.actions, contains(ActivateIntent));
    expect(control.mouseCursor, SystemMouseCursors.click);
  });

  testWidgets('a layer with nowhere to go is a card of text, not a dead button', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    int taps = 0;
    await pumpHarness(tester, _card(_stratum(onTap: null)));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(AppLayerCard));
    await tester.pumpAndSettle();
    expect(taps, 0);
    expect(
      tester
          .widget<GestureDetector>(find.descendant(
            of: find.byType(AppLayerCard),
            matching: find.byType(GestureDetector),
          ))
          .onTap,
      isNull,
    );
    expect(
      tester
          .widget<FocusableActionDetector>(find.descendant(
            of: find.byType(AppLayerCard),
            matching: find.byType(FocusableActionDetector),
          ))
          .enabled,
      isFalse,
    );
    // Still stated, still there to read: inert is not invisible.
    expect(find.bySemanticsLabel('L1 Network Gate: active'), findsOneWidget);
    handle.dispose();
  });
}
