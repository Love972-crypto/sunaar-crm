import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart'
    show FilterFab, FilterSpec;
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';

// Day-109 shared widget: FilterToolbar — the ONE standard "search + filters + actions" row.
// Locks the two responsive behaviours the design pins (Vipin, 2026-06-22): on a WIDE window the
// filter dropdowns render inline; on a COMPACT (≤900) window they collapse behind a single
// "Filters · N" button whose N reflects the active-filter count, and the search box stays.
// (The button label is read off the widget so the test never hard-codes the middot glyph.)

List<FilterSpec> _filters() => [
  FilterSpec(
    label: 'Branch',
    allLabel: 'All branches',
    value: null, // inactive
    options: const [AppSearchableItem<String?>('b1', 'HQ Bengaluru')],
    onChanged: (_) {},
    icon: Icons.apartment_outlined,
  ),
  FilterSpec(
    label: 'Status',
    allLabel: 'All statuses',
    value: 'open', // active → contributes to the count
    options: const [AppSearchableItem<String?>('open', 'Open')],
    onChanged: (_) {},
    icon: Icons.flag_outlined,
  ),
];

Widget _wrap(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(
    body: Padding(padding: const EdgeInsets.all(16), child: child),
  ),
);

void _size(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('FilterToolbar — wide window renders the filter dropdowns inline', (
    tester,
  ) async {
    _size(tester, 1300);
    await tester.pumpWidget(
      _wrap(
        FilterToolbar(
          searchController: TextEditingController(),
          filters: _filters(),
        ),
      ),
    );
    await tester.pump();

    // Both filters are inline dropdowns; there is NO "Filters" collapse button on wide.
    expect(find.byType(AppSearchableSelect<String?>), findsNWidgets(2));
    expect(find.textContaining('Filters'), findsNothing);
    expect(find.byType(TextField), findsOneWidget); // the search box
  });

  testWidgets(
    'FilterToolbar — compact window collapses filters behind a count button + keeps search',
    (tester) async {
      _size(tester, 700);
      await tester.pumpWidget(
        _wrap(
          FilterToolbar(
            searchController: TextEditingController(),
            filters: _filters(),
          ),
        ),
      );
      await tester.pump();

      // Dropdowns collapse: no inline AppSearchableSelect; one "Filters …" button instead.
      expect(find.byType(AppSearchableSelect<String?>), findsNothing);
      expect(find.textContaining('Filters'), findsOneWidget);
      // The badge count must match the one active filter (Status). Read the label off the
      // button so the assertion is robust to the middot glyph.
      final label = tester.widget<Text>(
        find.descendant(
          of: find.byType(OutlinedButton),
          matching: find.byType(Text),
        ),
      );
      expect(label.data, contains('1'));
      // The search box survives the collapse.
      expect(find.byType(TextField), findsOneWidget);
    },
  );

  testWidgets(
    'external compact trigger suppresses a duplicate toolbar filter button',
    (tester) async {
      _size(tester, 700);
      await tester.pumpWidget(
        _wrap(
          FilterToolbar(
            searchController: TextEditingController(),
            filters: _filters(),
            externalCompactFilterTrigger: true,
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(AppSearchableSelect<String?>), findsNothing);
      expect(find.textContaining('Filters'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    },
  );

  testWidgets('FilterFab follows the 1024px data-table boundary', (
    tester,
  ) async {
    _size(tester, 901);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(floatingActionButton: FilterFab(filters: _filters())),
      ),
    );
    await tester.pump();
    expect(find.byType(FloatingActionButton), findsOneWidget);

    tester.view.physicalSize = const Size(1023, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    expect(find.byType(FloatingActionButton), findsOneWidget);

    tester.view.physicalSize = const Size(1024, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets(
    'FilterFab searchable picker stays keyboard-safe and returns to Done',
    (tester) async {
      _size(tester, 390);
      tester.view.physicalSize = const Size(390, 720);
      addTearDown(() => tester.view.resetViewInsets());

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(floatingActionButton: FilterFab(filters: _filters())),
        ),
      );
      await tester.tap(find.byTooltip('Filters'));
      await tester.pumpAndSettle();

      // Open a searchable selector so a real editable owns focus, matching the
      // keyboard state this sheet sees on device.
      await tester.tap(find.byType(AppSearchableSelect<String?>).first);
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);

      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      tester.binding.handleMetricsChanged();
      await tester.pump(const Duration(milliseconds: 220));

      final search = find.byType(TextField);
      expect(tester.getBottomRight(search).dy, lessThanOrEqualTo(440));
      expect(find.byType(SingleChildScrollView), findsWidgets);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('HQ Bengaluru'));
      tester.view.viewInsets = const FakeViewPadding();
      tester.binding.handleMetricsChanged();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Done'), findsOneWidget);
      expect(
        tester.getBottomRight(find.text('Done')).dy,
        lessThanOrEqualTo(720),
      );
    },
  );

  testWidgets('required FilterSpec omits a misleading All option', (
    tester,
  ) async {
    _size(tester, 1300);
    await tester.pumpWidget(
      _wrap(
        FilterToolbar(
          filters: [
            FilterSpec(
              label: 'Date range',
              allLabel: 'Any date',
              value: 'current',
              clearable: false,
              options: const [
                AppSearchableItem<String?>(
                  'current',
                  '01-Jul-2026 - 31-Jul-2026',
                ),
                AppSearchableItem<String?>('choose', 'Choose another range...'),
              ],
              onChanged: (_) {},
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    final select = tester.widget<AppSearchableSelect<String?>>(
      find.byType(AppSearchableSelect<String?>),
    );
    expect(select.items.map((item) => item.value), isNot(contains(null)));
    expect(select.items, hasLength(2));
  });
}
