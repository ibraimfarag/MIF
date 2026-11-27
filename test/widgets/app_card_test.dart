import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// The card's own ground carrier: the `Material` it paints the rounded shape
/// (and, when it has one, the edge) with.
Material _ground(WidgetTester tester) {
  return tester
      .widgetList<Material>(
        find.descendant(of: find.byType(AppCard), matching: find.byType(Material)),
      )
      .firstWhere((Material m) => m.shape is RoundedRectangleBorder);
}

void main() {
  testWidgets('AppCard is a rounded ground on the page, never a shadow', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, const AppCard(child: AppText.body('panel')));
    await tester.pumpAndSettle();

    final material = _ground(tester);
    expect(material.color, AppColors.surface);
    expect(material.elevation, 0);
    final shape = material.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, AppRadius.borderLg);
  });

  testWidgets('dark mode draws no card edge: the ground carries the block', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, const AppCard(child: AppText.body('panel')));
    await tester.pumpAndSettle();

    final shape = _ground(tester).shape! as RoundedRectangleBorder;
    expect(shape.side, BorderSide.none);
    expect(AppColors.cardEdge, isFalse);
  });

  testWidgets('light mode draws no card edge either: the ground carries it', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppCard(child: AppText.body('panel')),
      brightness: Brightness.light,
    );
    await tester.pumpAndSettle();

    final shape = _ground(tester).shape! as RoundedRectangleBorder;
    expect(AppColors.cardEdge, isFalse);
    expect(shape.side, BorderSide.none);
  });

  testWidgets('a card with its own colour keeps that edge in dark mode', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppCard(borderColor: AppColors.red, child: const AppText.body('blocked')),
    );
    await tester.pumpAndSettle();

    final shape = _ground(tester).shape! as RoundedRectangleBorder;
    expect(shape.side.color, AppColors.red);
  });

  testWidgets('the three variants pick the three grounds', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const Column(
        children: <Widget>[
          AppCard(variant: AppCardVariant.raised, child: AppText.body('raised')),
          AppCard(variant: AppCardVariant.sunken, child: AppText.body('sunken')),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final materials = tester
        .widgetList<Material>(
          find.descendant(
            of: find.byType(AppCard),
            matching: find.byType(Material),
          ),
        )
        .where((Material m) => m.shape is RoundedRectangleBorder)
        .toList();
    expect(materials.map((Material m) => m.color),
        <Color>[AppColors.surfaceRaised, AppColors.surfaceSunken]);
  });

  testWidgets('selected paints the accent wash', (WidgetTester tester) async {
    await pumpHarness(
      tester,
      const AppCard(selected: true, child: AppText.body('picked')),
    );
    await tester.pumpAndSettle();
    expect(_ground(tester).color, AppColors.accentWash);
  });

  testWidgets('a tappable card taps', (WidgetTester tester) async {
    int taps = 0;
    await pumpHarness(
      tester,
      AppCard(onTap: () => taps++, child: const AppText.body('open')),
    );
    await tester.tap(find.text('open'));
    expect(taps, 1);
  });

  testWidgets('tight swaps the padding, not the shape', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppCard(tight: true, child: AppText.body('row')),
    );
    final padding = tester.widget<Padding>(
      find
          .descendant(of: find.byType(AppCard), matching: find.byType(Padding))
          .first,
    );
    expect(padding.padding, AppSpace.cardTight);
  });

  testWidgets('AppCardHeader shows title, subtitle and trailing controls', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppCardHeader(
        title: 'Recent scans',
        subtitle: 'Last 24 hours',
        trailing: <Widget>[AppButton.ghost('See all', onPressed: null)],
      ),
    );
    expect(find.text('Recent scans'), findsOneWidget);
    expect(find.text('Last 24 hours'), findsOneWidget);
    expect(find.text('See all'), findsOneWidget);
  });
}
