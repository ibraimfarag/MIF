// `Tristate` is the engine's tri-state for the flags `flagsCollection` reports;
// `package:flutter/semantics.dart` does not re-export it.
import 'dart:ui' show Tristate;
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

/// One tile, with nothing around it.
Widget _tile({VoidCallback? onTap}) {
  return AppActionTile(label: 'Later', icon: FluentIcons.clock_24_regular, onTap: onTap);
}

void main() {
  testWidgets('a tile with somewhere to go hands a reader the tap', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    int taps = 0;
    await pumpHarness(tester, _tile(onTap: () => taps++));
    await tester.pumpAndSettle();

    // [Semantics.excludeSemantics] drops the child's own semantics — its tap action
    // included — so the node has to carry the action itself. A node that says
    // "button, enabled" and offers no action is a control a reader cannot press.
    final SemanticsNode node = tester.getSemantics(find.byType(AppActionTile));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

    // Fire it through the node's own owner, the path the accessibility bridge
    // takes: a node can declare the action and never wire it to anything.
    node.owner!.performAction(node.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(taps, 1);

    handle.dispose();
  });

  testWidgets('a tile with nowhere to go is inert for a reader too', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pumpHarness(tester, _tile());
    await tester.pumpAndSettle();

    final SemanticsData data = tester
        .getSemantics(find.byType(AppActionTile))
        .getSemanticsData();
    expect(data.label, 'Later');
    expect(data.hasAction(SemanticsAction.tap), isFalse);
    expect(data.flagsCollection.isEnabled, Tristate.isFalse);

    handle.dispose();
  });
}
