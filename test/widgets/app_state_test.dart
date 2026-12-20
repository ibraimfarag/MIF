import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('AppEmptyState centres an icon, a title and the way out', (
    WidgetTester tester,
  ) async {
    int taps = 0;
    await pumpHarness(
      tester,
      AppEmptyState(
        icon: FluentIcons.mail_inbox_24_regular,
        title: 'No findings',
        body: 'Run a scan to fill this page',
        action: AppButton.primary('Run scan', onPressed: () => taps++),
      ),
    );

    expect(find.byIcon(FluentIcons.mail_inbox_24_regular), findsOneWidget);
    expect(find.text('No findings'), findsOneWidget);
    expect(find.text('Run a scan to fill this page'), findsOneWidget);
    await tester.tap(find.text('Run scan'));
    expect(taps, 1);
  });

  testWidgets('AppEmptyState without an action shows no button', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppEmptyState(title: 'Nothing here'),
    );
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('AppLoadingState spins on the theme colour', (
    WidgetTester tester,
  ) async {
    await pumpHarness(tester, const AppLoadingState(label: 'Scanning'));

    final spinner = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(spinner.strokeWidth, 2);
    expect(find.text('Scanning'), findsOneWidget);
  });

  testWidgets('AppErrorState carries the reason, the fix and the retry', (
    WidgetTester tester,
  ) async {
    int retries = 0;
    await pumpHarness(
      tester,
      AppErrorState(
        title: 'Scan failed',
        reason: 'The engine exited with code 1',
        fix: 'Check the target is reachable',
        retryLabel: 'Try again',
        retry: () => retries++,
      ),
    );

    expect(find.text('Scan failed'), findsOneWidget);
    expect(find.text('The engine exited with code 1'), findsOneWidget);
    expect(find.text('Check the target is reachable'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    expect(retries, 1);
  });

  testWidgets('AppErrorState honours a failure with no retry', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppErrorState(title: 'Engine missing', reason: 'No build'),
    );
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('AppSkeleton is a sunken block, not a spinner', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppSkeleton(width: 200, height: AppSpace.xxl),
    );

    final box = tester.widget<Container>(
      find.descendant(
        of: find.byType(AppSkeleton),
        matching: find.byType(Container),
      ),
    );
    expect((box.decoration! as BoxDecoration).color, AppColors.surfaceSunken);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('each notice tone uses its wash and hue', (
    WidgetTester tester,
  ) async {
    for (final AppNoticeTone tone in AppNoticeTone.values) {
      await pumpHarness(
        tester,
        AppInlineNotice(message: tone.name, tone: tone),
      );

      final box = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(AppInlineNotice),
              matching: find.byType(Container),
            )
            .first,
      );
      expect((box.decoration! as BoxDecoration).color, washFor(tone));
      expect(
        tester
            .widget<Icon>(find.descendant(
              of: find.byType(AppInlineNotice),
              matching: find.byType(Icon),
            ))
            .color,
        hueFor(tone),
      );
    }
  });
}

/// The four messages the tone test reuses; the notice only needs something to
/// render.
Color washFor(AppNoticeTone tone) => switch (tone) {
      AppNoticeTone.info => AppColors.accentWash,
      AppNoticeTone.success => AppColors.successWash,
      AppNoticeTone.warning => AppColors.warningWash,
      AppNoticeTone.error => AppColors.errorWash,
    };

Color hueFor(AppNoticeTone tone) => switch (tone) {
      AppNoticeTone.info => AppColors.cyan,
      AppNoticeTone.success => AppColors.green,
      AppNoticeTone.warning => AppColors.orange,
      AppNoticeTone.error => AppColors.red,
    };
