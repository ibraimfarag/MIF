import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/widgets/widgets.dart';

import 'harness.dart';

const List<AppColumn> _columns = <AppColumn>[
  AppColumn('Finding'),
  AppColumn('CVSS', align: AlignmentDirectional.centerEnd),
  AppColumn('', fixedWidth: 80),
];

List<List<AppTableCell>> _rows() => <List<AppTableCell>>[
      <AppTableCell>[
        AppTableCell.text('TLS 1.0 enabled'),
        AppTableCell.number('7.4'),
        AppTableCell.badge('High', badgeTone: AppBadgeTone.warning),
      ],
      <AppTableCell>[
        AppTableCell.text('Telemetry off'),
        AppTableCell.number('2.0'),
        AppTableCell.badge('Low'),
      ],
    ];

/// The ground painted behind a data row.
Iterable<Material> _rowMaterials(WidgetTester tester) => tester
    .widgetList<Material>(
      find.descendant(of: find.byType(AppTable), matching: find.byType(Material)),
    )
    .where((Material m) => m.color != null);

void main() {
  testWidgets('AppTable draws its header from the columns', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppTable(columns: _columns, rows: _rows()),
    );

    expect(find.text('Finding'), findsOneWidget);
    expect(find.text('CVSS'), findsOneWidget);
    expect(find.text('TLS 1.0 enabled'), findsOneWidget);
    expect(find.text('7.4'), findsOneWidget);
    expect(find.text('Telemetry off'), findsOneWidget);
  });

  testWidgets('rows are striped on the sunken well and selected on the wash', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppTable(columns: _columns, rows: _rows(), selectedIndex: 0),
    );
    await tester.pumpAndSettle();

    final grounds = _rowMaterials(tester).map((Material m) => m.color).toList();
    expect(grounds, contains(AppColors.accentWash));
    expect(grounds, contains(AppColors.surfaceSunken));
  });

  testWidgets('a row reports its index when tapped', (
    WidgetTester tester,
  ) async {
    int? tapped;
    await pumpHarness(
      tester,
      AppTable(
        columns: _columns,
        rows: _rows(),
        onTapRow: (int index) => tapped = index,
      ),
    );

    await tester.tap(find.text('Telemetry off'));
    expect(tapped, 1);
  });

  testWidgets('an empty table says so instead of showing a bare header', (
    WidgetTester tester,
  ) async {
    await pumpHarness(
      tester,
      AppTable(
        columns: _columns,
        rows: const <List<AppTableCell>>[],
        emptyLabel: 'No findings yet',
      ),
    );

    expect(find.text('No findings yet'), findsOneWidget);
    expect(find.text('Finding'), findsOneWidget);
  });

  testWidgets('AppListRow is the dense item, not a table', (
    WidgetTester tester,
  ) async {
    int taps = 0;
    await pumpHarness(
      tester,
      AppListRow(
        icon: Icons.check,
        title: 'Rotate the server key',
        subtitle: 'Due today',
        onTap: () => taps++,
      ),
    );

    expect(find.text('Rotate the server key'), findsOneWidget);
    expect(find.text('Due today'), findsOneWidget);
    await tester.tap(find.text('Rotate the server key'));
    expect(taps, 1);
  });
}
