import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/widgets/widgets.dart';

/// One instance of every family, built from the barrel alone: a screen only ever
/// imports `widgets.dart`, so this test fails to compile the moment a primitive
/// stops being exported (or gains an argument a screen cannot supply).
void main() {
  test('the barrel exports every family', () {
    final List<Widget> one = <Widget>[
      const AppText.body('body'),
      const AppNumber('1'),
      const AppPage(title: 'Page', child: SizedBox.shrink()),
      const AppSectionHeader(title: 'Section'),
      const AppSplit(
        primary: SizedBox.shrink(),
        secondary: SizedBox.shrink(),
      ),
      const AppCard(child: SizedBox.shrink()),
      const AppCardHeader(title: 'Card'),
      const AppBadge.neutral('pill'),
      AppBadge.severity('High', severity: 'High'),
      AppButton.primary('Run', onPressed: () {}),
      const AppIconAction(icon: FluentIcons.copy_24_regular, onPressed: null),
      const AppStat(value: '1', label: 'Stat'),
      const AppStatGrid(stats: <Widget>[SizedBox.shrink()]),
      const AppMeter(label: 'Coverage', value: 0.5),
      const AppTable(
        columns: <AppColumn>[AppColumn('Column')],
        rows: <List<AppTableCell>>[],
      ),
      const AppListRow(title: 'Row'),
      const AppToolbar(),
      const AppSearchField(hint: 'Search'),
      AppFilterChips<String>(
        options: const <AppFilterOption<String>>[
          AppFilterOption<String>('a', 'A'),
        ],
        selected: const <String>{'a'},
        onChanged: (_) {},
      ),
      const AppTextField(label: 'Field'),
      AppSelect<String>(
        value: 'a',
        items: const <AppSelectItem<String>>[AppSelectItem<String>('a', 'A')],
        onChanged: (_) {},
      ),
      const AppSwitchRow(label: 'Switch', value: true, onChanged: null),
      AppNumberField(
        controller: TextEditingController(),
        onChanged: (_) {},
      ),
      AppSliderRow(label: 'Slider', value: 1, onChanged: (_) {}),
      const AppEmptyState(title: 'Empty'),
      const AppLoadingState(label: 'Loading'),
      const AppErrorState(title: 'Failed', reason: 'Because'),
      const AppSkeleton(),
      const AppInlineNotice(message: 'Note'),
      const AppScoreRing(score: 80),
      const AppKvRow(label: 'Label', value: 'value'),
      const AppKvList(rows: <Widget>[AppKvRow(label: 'L', value: 'v')]),
      const AppDivider(),
      const AppCopyButton(text: 'copy'),
      const AppDialog(title: 'Dialog', child: SizedBox.shrink()),
      const AppSeverityDot(label: 'High', color: Color(0xFF000000)),
    ];

    expect(one, hasLength(36));
    expect(one.whereType<AppDialog>(), hasLength(1));
  });
}
