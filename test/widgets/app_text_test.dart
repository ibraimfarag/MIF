import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('AppText takes its size and colour from the slot', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const Column(
        children: <Widget>[
          AppText.title('Findings'),
          AppText.caption('3 minutes ago'),
        ],
      ),
    );

    final title = tester.widget<Text>(find.text('Findings'));
    expect(title.style!.fontSize,
        AppTheme.darkTheme.textTheme.titleLarge!.fontSize);
    expect(title.style!.color, AppColors.textStrong);

    final caption = tester.widget<Text>(find.text('3 minutes ago'));
    expect(caption.style!.fontSize,
        AppTheme.darkTheme.textTheme.bodySmall!.fontSize);
    expect(caption.style!.color, AppColors.muted);
  });

  testWidgets('AppText.body is the default slot', (WidgetTester tester) async {
    await pumpHarness(
      tester,
      const Column(
        children: <Widget>[
          AppText('plain'),
          AppText.body('spelled out'),
        ],
      ),
    );
    expect(tester.widget<Text>(find.text('plain')).style!.fontSize,
        AppTheme.darkTheme.textTheme.bodyMedium!.fontSize);
    expect(tester.widget<Text>(find.text('spelled out')).style!.fontSize,
        AppTheme.darkTheme.textTheme.bodyMedium!.fontSize);
  });

  testWidgets('a colour override reaches the rendered Text',
      (WidgetTester tester) async {
    await pumpHarness(
      tester,
      AppText.body('Critical', color: AppColors.red),
    );
    expect(tester.widget<Text>(find.text('Critical')).style!.color,
        AppColors.red);
  });

  testWidgets('AppNumber is tabular and forced LTR', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, const AppNumber('42'), locale: const Locale('ar'));

    final text = tester.widget<Text>(find.text('42'));
    expect(
      text.style!.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    final numbersDirection = tester.widget<Directionality>(
      find
          .ancestor(of: find.text('42'), matching: find.byType(Directionality))
          .first,
    );
    expect(numbersDirection.textDirection, TextDirection.ltr);
  });

  testWidgets('copy follows the language: Arabic lays the page out RTL', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppText.body('محتوى'),
      locale: const Locale('ar'),
    );
    final pageDirection = tester.widget<Directionality>(
      find
          .ancestor(of: find.text('محتوى'), matching: find.byType(Directionality))
          .last,
    );
    expect(pageDirection.textDirection, TextDirection.rtl);
  });

  testWidgets('appLabel prefers a literal over a key', (
    WidgetTester tester,
  ) async {
    late String resolved;
    await pumpHarness(
      tester,
      Builder(builder: (BuildContext context) {
        resolved = appLabel(context, key: 'settings.title', text: 'Settings');
        return const SizedBox.shrink();
      }),
    );
    expect(resolved, 'Settings');
  });
}
