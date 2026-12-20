import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

void main() {
  testWidgets('AppKvRow pairs a caption label with the value', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppKvRow(label: 'Host', value: 'git.internal'),
    );

    final label = tester.widget<Text>(find.text('Host'));
    expect(label.style!.color, AppColors.muted);
    expect(find.text('git.internal'), findsOneWidget);
  });

  testWidgets('mono sets the value in tabular figures', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppKvRow(label: 'SHA-256', value: '3f2a91', mono: true),
    );

    final value = tester.widget<Text>(find.text('3f2a91'));
    expect(value.style!.fontFeatures,
        contains(const FontFeature.tabularFigures()));
  });

  testWidgets('copyable copies the value and confirms it', (
    WidgetTester tester,
  ) async {
    final List<MethodCall> calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await pumpHarness(
      tester,
      const AppKvRow(
        label: 'Host',
        value: 'git.internal',
        copyable: true,
      ),
    );

    await tester.tap(find.byIcon(FluentIcons.copy_24_regular));
    await tester.pump();

    final clipboardCall = calls.firstWhere(
      (MethodCall call) => call.method == 'Clipboard.setData',
    );
    expect((clipboardCall.arguments as Map<Object?, Object?>)['text'],
        'git.internal');
    // The glyph flips to a tick until the calm delay elapses.
    expect(find.byIcon(FluentIcons.checkmark_24_regular), findsOneWidget);
    await tester.pump(AppMotion.calm);
    expect(find.byIcon(FluentIcons.copy_24_regular), findsOneWidget);
  });

  testWidgets('AppKvList adds a divider between rows on request', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      const AppKvList(
        dividers: true,
        rows: <Widget>[
          AppKvRow(label: 'Host', value: 'git.internal'),
          AppKvRow(label: 'Port', value: '443'),
        ],
      ),
    );

    expect(find.byType(AppKvRow), findsNWidgets(2));
    expect(find.byType(AppDivider), findsOneWidget);
  });
}
