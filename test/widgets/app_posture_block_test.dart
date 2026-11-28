import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// Five layers with the dashboard's own names, as literals, so no test here
/// depends on a language pack.
///
/// The names are the real ones (`assets/i18n/en/dashboard.json`) rather than
/// `L1`..`L5`, because the id and the name are two different things on a card and
/// a test that used the same string for both could not tell them apart.
List<AppStratum> _strata({double? l1 = 0.9}) {
  return <AppStratum>[
    AppStratum(id: 'L1', label: 'Network Gate', status: 'active', health: l1),
    AppStratum(id: 'L2', label: 'Attack Radar', status: 'active', health: 0.8),
    AppStratum(id: 'L3', label: 'Response', status: 'idle', health: 0),
    AppStratum(id: 'L4', label: 'File Engines', status: 'active', health: 0.7),
    AppStratum(id: 'L5', label: 'Mind', status: 'unknown', health: null),
  ];
}

AppPostureBlock _block({Widget? header, Widget? note, double? l1}) {
  return AppPostureBlock(
    score: 74,
    // Literals, not keys: the ring resolves a key through the app's store, and
    // these tests run outside it. The key path is the dashboard's own test.
    caption: 'score',
    verdict: 'protected',
    strata: _strata(l1: l1),
    header: header,
    note: note,
  );
}

double _dx(WidgetTester tester, Finder f) => tester.getCenter(f).dx;
double _dy(WidgetTester tester, Finder f) => tester.getCenter(f).dy;

/// The box the five cards occupy together — the layer stack, whatever shape the
/// block chose to arrange it in.
Rect _cardStack(WidgetTester tester) {
  final Finder cards = find.byType(AppLayerCard);
  Rect box = tester.getRect(cards.at(0));
  for (int i = 1; i < 5; i++) {
    box = box.expandToInclude(tester.getRect(cards.at(i)));
  }
  return box;
}

void main() {
  testWidgets('wide: the shield leads, the five layers stack after it', (
    WidgetTester tester,
  ) async {
    // A window wide enough for the score and the column of cards to share a row.
    await pumpHarness(tester, _block(), surface: const Size(1000, 520));
    await tester.pumpAndSettle();

    // Five layers, five cards: not one plate clipped, not one card wrapping.
    final Finder cards = find.byType(AppLayerCard);
    expect(cards, findsNWidgets(5));
    expect(find.byType(AppStratumPlate), findsNWidgets(5));

    final Rect block = tester.getRect(find.byType(AppPostureBlock));
    final Rect dial = tester.getRect(find.byType(AppScoreRing));
    final Rect column = _cardStack(tester);

    // The order the two are read in: the score first, the layers it is a verdict
    // on second. In English that is the ring on the left and the cards on the
    // right — the reading, not a symmetry around the number.
    expect(dial.center.dx, lessThan(block.center.dx));
    expect(column.left, greaterThan(dial.right));
    expect(dial.center.dx - block.left, lessThan(column.width),
        reason: 'the score leads the row; the layers are the larger half');

    // 40 % of the row for the score, 60 % for the layers, with one gutter between
    // them (`_ringFlex` / `_cardsFlex`, and the block's default `spacing` twice).
    const double gutter = AppSpace.md * 2;
    final double inner = block.width - gutter;
    expect(dial.center.dx - block.left,
        closeTo(inner * 0.2, 1.0),
        reason: 'the ring is centred in its own 40 % of the row');
    expect(column.width, closeTo(inner * 0.6, 1.0));
    expect(column.left, closeTo(block.left + inner * 0.4 + gutter, 1.0));
    expect(column.right, closeTo(block.right, 0.5));

    // The cards are a column of equal rows, L1 first, one under the next.
    final Rect first = tester.getRect(cards.at(0));
    for (int i = 0; i < 5; i++) {
      expect(tester.getRect(cards.at(i)).width, closeTo(first.width, 0.5));
      expect(tester.getRect(cards.at(i)).left, closeTo(first.left, 0.5));
      if (i > 0) {
        expect(_dy(tester, cards.at(i - 1)), lessThan(_dy(tester, cards.at(i))));
      }
    }
    // And the whole stack lines up with the dial rather than hanging off it.
    expect(dial.center.dy, closeTo(column.center.dy, 1));
  });

  testWidgets('wide, RTL: the shield leads on the right, cards follow left', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _block(),
      surface: const Size(1000, 520),
      locale: const Locale('ar'),
    );
    await tester.pumpAndSettle();

    final Rect block = tester.getRect(find.byType(AppPostureBlock));
    final Rect dial = tester.getRect(find.byType(AppScoreRing));
    final Rect column = _cardStack(tester);

    // Arabic is right to left, so the leading side is the right: the shield leads
    // there and the cards follow on the left, the same walk as the layer
    // numbering, mirrored.
    expect(dial.center.dx, greaterThan(block.center.dx));
    expect(column.right, lessThan(dial.left));
    expect(column.left, closeTo(block.left, 0.5));

    // The id still leads each card's line, so inside a card the mirroring is the
    // card's own: `L1` is to the right of the name it labels.
    expect(_dx(tester, find.text('L1')), greaterThan(_dx(tester, find.text('Network Gate'))));
  });

  testWidgets('narrow: the ring goes on top and the five cards queue under it', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, _block(), surface: const Size(420, 900));
    await tester.pumpAndSettle();

    final Finder ring = find.byType(AppScoreRing);
    final Rect block = tester.getRect(find.byType(AppPostureBlock));
    expect(_dx(tester, ring), closeTo(block.center.dx, 1));

    final Finder cards = find.byType(AppLayerCard);
    expect(cards, findsNWidgets(5));
    for (int i = 0; i < 5; i++) {
      final Rect card = tester.getRect(cards.at(i));
      // Under the ring, and full width: stacked there is only one column.
      expect(_dy(tester, cards.at(i)), greaterThan(_dy(tester, ring)));
      expect(card.left, closeTo(block.left, 0.5));
      expect(card.width, closeTo(block.width, 0.5));
      // Still one layer above the next, L1 first.
      if (i > 0) {
        expect(_dy(tester, cards.at(i - 1)), lessThan(_dy(tester, cards.at(i))));
      }
    }
  });

  testWidgets('header above, note below, the block between them', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      _block(
        header: const AppText.body('header'),
        note: const AppText.body('note'),
      ),
      surface: const Size(1000, 520),
    );
    await tester.pumpAndSettle();

    expect(_dy(tester, find.text('header')),
        lessThan(_dy(tester, find.byType(AppScoreRing))));
    expect(_dy(tester, find.text('note')),
        greaterThan(_dy(tester, find.byType(AppScoreRing))));
  });

  testWidgets('an unknown layer is silent, and the score still reads', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pumpHarness(tester, _block(), surface: const Size(1000, 520));
    await tester.pumpAndSettle();

    // L5 reported nothing: no figure is announced, and the card says so. The id
    // is announced with the name, so a reader can go straight to the layer.
    expect(find.bySemanticsLabel('L5 Mind: unknown'), findsOneWidget);
    expect(
        tester.getSemantics(find.bySemanticsLabel('L5 Mind: unknown')).value, '');

    // A silent layer does not blank the ring — the score is the caller's, and
    // this widget only draws it.
    expect(find.text('74'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the breakpoint is where the cards stop showing a whole line', (
    WidgetTester tester,
  ) async {
    // 600 is arithmetic, not taste: the ring is a fixed 160 on 40 % of the row, so
    // the row can not be narrower than 400, and the cards' 60 % has to hold a whole
    // line — id, name, state, figure. Measured on the five real names of both
    // packs, the card column clips the longest one at 580 and holds it at 600,
    // where a card is 350 px wide and its name has 334 of them.
    await pumpHarness(tester, _block(), surface: const Size(599, 620));
    await tester.pumpAndSettle();

    Finder ring = find.byType(AppScoreRing);
    Finder cards = find.byType(AppLayerCard);

    for (int i = 0; i < 5; i++) {
      expect(_dy(tester, cards.at(i)), greaterThan(_dy(tester, ring)),
          reason: 'a pixel under the breakpoint, card $i stacks under the ring');
    }
    // And it is given the whole width, because it is the only column there is.
    expect(tester.getRect(cards.at(0)).width,
        closeTo(tester.getRect(find.byType(AppPostureBlock)).width, 0.5));

    await pumpHarness(tester, _block(), surface: const Size(600, 620));
    await tester.pumpAndSettle();

    ring = find.byType(AppScoreRing);
    cards = find.byType(AppLayerCard);
    final Rect block = tester.getRect(find.byType(AppPostureBlock));
    final Rect column = _cardStack(tester);
    final Rect dial = tester.getRect(ring);

    // The claim the breakpoint is chosen on: cards beside the dial, and every card
    // still showing its own line — no name ellipsized at the breakpoint.
    expect(column.width, closeTo(0.6 * (block.width - AppSpace.md * 2), 1));
    expect(column.left, greaterThan(dial.right));
    expect(column.right, closeTo(block.right, 0.5));
    for (final String name in <String>['Network Gate', 'File Engines']) {
      expect(
        tester.renderObject<RenderParagraph>(find.text(name)).didExceedMaxLines,
        isFalse,
        reason: '$name is cut at the breakpoint, so the row starts too early',
      );
    }
    // The whole stack lines up with the dial, and the dial leads the block.
    expect(dial.center.dy, closeTo(column.center.dy, 1));
    expect(dial.center.dx, lessThan(block.center.dx));
  });

  group('the L1 link readings (D-068)', () {
    testWidgets('the L1 card carries the measured rate, both directions', (
      WidgetTester tester,
    ) async {
      final List<AppStratum> strata = _strata();
      strata[0] = AppStratum(
        id: 'L1',
        label: 'Network Gate',
        status: 'active',
        health: 0.9,
        metrics: const <AppStratumMetric>[
          AppStratumMetric(label: 'download', value: '9.0 MB/s', arrow: '↓'),
          AppStratumMetric(label: 'upload', value: '2.1 MB/s', arrow: '↑'),
        ],
      );
      await pumpHarness(
        tester,
        AppPostureBlock(
          score: 74,
          caption: 'score',
          verdict: 'protected',
          strata: strata,
        ),
        surface: const Size(1000, 520),
      );
      await tester.pumpAndSettle();

      // One reading per direction: the dominant-direction-only figure read as
      // "the link's rate" while half of the measurement was missing.
      expect(find.text('↓ 9.0 MB/s'), findsOneWidget);
      expect(find.text('↑ 2.1 MB/s'), findsOneWidget);
    });

    testWidgets('no reading yet leaves the posture figures alone', (
      WidgetTester tester,
    ) async {
      await pumpHarness(tester, _block(), surface: const Size(1000, 520));
      await tester.pumpAndSettle();

      expect(find.textContaining('MB/s'), findsNothing);
    });
  });
}
