import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart' show FilterSpec;
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

void main() {
  Widget host({required bool naturalHeight}) => MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: SizedBox(
        height: 600,
        child: AppPagedDataTable<int>(
          naturalHeight: naturalHeight,
          fetch: (_, _) async => const PagedResult<int>([1], 1),
          controlBand: const Text('Attached search'),
          columns: const [DataColumn(label: Text('VALUE'))],
          cellsBuilder: (_, value, _) => [DataCell(Text('$value'))],
          emptyBuilder: (_) => const Text('No rows'),
        ),
      ),
    ),
  );

  // A wide registry scrolls sideways; without a visible bar nothing tells the user there are more
  // columns to the right (owner, 23-Aug-2026: "left right krne wala bhi chiaye").
  Widget wideHost({required double minTableWidth}) => MaterialApp(
    theme: buildAppTheme(),
    home: Scaffold(
      body: SizedBox(
        height: 600,
        width: 500,
        child: AppPagedDataTable<int>(
          naturalHeight: false,
          minTableWidth: minTableWidth,
          fetch: (_, _) async => const PagedResult<int>([1], 1),
          columns: const [DataColumn(label: Text('VALUE'))],
          cellsBuilder: (_, value, _) => [DataCell(Text('$value'))],
        ),
      ),
    ),
  );

  testWidgets('wide table shows a horizontal scrollbar; a fitting one does not', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // Columns far wider than the 500px viewport → the bar is there and shows its thumb.
    await tester.pumpWidget(wideHost(minTableWidth: 1600));
    await tester.pumpAndSettle();
    final wideBar = tester.widget<Scrollbar>(
      find
          .ancestor(
            of: find.byType(DataTable),
            matching: find.byType(Scrollbar),
          )
          .first,
    );
    expect(
      wideBar.thumbVisibility,
      isTrue,
      reason: 'wide table must advertise sideways scrolling',
    );
    expect(wideBar.scrollbarOrientation, ScrollbarOrientation.bottom);

    // Same table, columns that fit → no permanent bar eating the bottom edge.
    await tester.pumpWidget(wideHost(minTableWidth: 200));
    await tester.pumpAndSettle();
    final narrowBar = tester.widget<Scrollbar>(
      find
          .ancestor(
            of: find.byType(DataTable),
            matching: find.byType(Scrollbar),
          )
          .first,
    );
    expect(narrowBar.thumbVisibility, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('natural-height table leaves vertical scrolling to its page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(naturalHeight: true));
    await tester.pumpAndSettle();

    final scrollViews = tester.widgetList<SingleChildScrollView>(
      find.descendant(
        of: find.byType(AppPagedDataTable<int>),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(scrollViews, hasLength(1));
    expect(scrollViews.single.scrollDirection, Axis.horizontal);
    expect(find.text('Attached search'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bounded table retains its internal vertical scroll owner', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(naturalHeight: false));
    await tester.pumpAndSettle();

    final directions = tester
        .widgetList<SingleChildScrollView>(
          find.descendant(
            of: find.byType(AppPagedDataTable<int>),
            matching: find.byType(SingleChildScrollView),
          ),
        )
        .map((view) => view.scrollDirection)
        .toList();
    expect(directions, containsAll(<Axis>[Axis.vertical, Axis.horizontal]));
    expect(tester.takeException(), isNull);
  });

  testWidgets('successful zero result keeps an exact zero-record footer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: SizedBox(
            height: 600,
            child: AppPagedDataTable<int>(
              naturalHeight: true,
              fetch: (_, _) async => const PagedResult<int>([], 0),
              columns: const [DataColumn(label: Text('VALUE'))],
              cellsBuilder: (_, value, _) => [DataCell(Text('$value'))],
              emptyBuilder: (_) => const Text('No matching rows'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No matching rows'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('first-load failure uses the custom error builder and retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var fetchCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: SizedBox(
            height: 600,
            child: AppPagedDataTable<int>(
              naturalHeight: true,
              fetch: (_, _) {
                fetchCount += 1;
                if (fetchCount == 1) {
                  return Future<PagedResult<int>>.error(StateError('offline'));
                }
                return Future.value(const PagedResult<int>([7], 1));
              },
              errorBuilder: (_, error, retry) => TextButton(
                onPressed: retry,
                child: Text('Custom load failed: $error — Retry'),
              ),
              columns: const [DataColumn(label: Text('VALUE'))],
              cellsBuilder: (_, value, _) => [DataCell(Text('$value'))],
              emptyBuilder: (_) => const Text('No rows'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Custom load failed: Bad state: offline'),
      findsOneWidget,
    );
    expect(find.text('Something went wrong'), findsNothing);
    expect(find.textContaining('Total pages:'), findsNothing);

    await tester.tap(find.textContaining('Custom load failed:'));
    await tester.pumpAndSettle();

    expect(fetchCount, 2);
    expect(find.text('7'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failed page and refresh retain painted rows, exact footer, and Retry',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final controller = PagedListController();
      addTearDown(controller.dispose);
      var pageTwoCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              height: 600,
              child: AppPagedDataTable<String>(
                controller: controller,
                naturalHeight: true,
                loadErrorMessage: 'Could not refresh rows.',
                fetch: (page, _) {
                  if (page == 1) {
                    return Future.value(
                      const PagedResult<String>(['row-one'], 51),
                    );
                  }
                  pageTwoCalls += 1;
                  if (pageTwoCalls.isOdd) {
                    return Future<PagedResult<String>>.error(
                      StateError('offline'),
                    );
                  }
                  return Future.value(
                    const PagedResult<String>(['row-fifty-one'], 51),
                  );
                },
                columns: const [DataColumn(label: Text('VALUE'))],
                cellsBuilder: (_, value, _) => [DataCell(Text(value))],
                emptyBuilder: (_) => const Text('No rows'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('row-one'), findsOneWidget);
      expect(find.text('Page 1'), findsOneWidget);
      expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);

      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();

      expect(find.text('row-one'), findsOneWidget);
      expect(find.text('Page 1'), findsOneWidget);
      expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);
      expect(find.text('Could not refresh rows.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('row-fifty-one'), findsOneWidget);
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);

      controller.refresh();
      await tester.pumpAndSettle();

      expect(find.text('row-fifty-one'), findsOneWidget);
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);
      expect(find.text('Could not refresh rows.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('refresh keeps painted rows and footer attached', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = PagedListController();
    addTearDown(controller.dispose);
    final refreshResult = Completer<PagedResult<int>>();
    var fetchCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: SizedBox(
            height: 600,
            child: AppPagedDataTable<int>(
              controller: controller,
              naturalHeight: true,
              fetch: (_, _) {
                fetchCount += 1;
                if (fetchCount == 1) {
                  return Future.value(const PagedResult<int>([1], 1));
                }
                return refreshResult.future;
              },
              columns: const [DataColumn(label: Text('VALUE'))],
              cellsBuilder: (_, value, _) => [DataCell(Text('$value'))],
              emptyBuilder: (_) => const Text('No rows'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);

    controller.refresh();
    await tester.pump();
    expect(fetchCount, 2);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);

    refreshResult.complete(const PagedResult<int>([2], 1));
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'column filter owns the only select while control-band search and action remain',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final searchController = TextEditingController();
      addTearDown(searchController.dispose);
      final statusFilter = FilterSpec(
        label: 'Status',
        allLabel: 'All statuses',
        value: null,
        options: const [AppSearchableItem<String?>('open', 'Open')],
        onChanged: (_) {},
        icon: Icons.flag_outlined,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              height: 600,
              child: AppPagedDataTable<int>(
                naturalHeight: true,
                fetch: (_, _) async => const PagedResult<int>([1], 1),
                controlBand: FilterToolbar(
                  searchController: searchController,
                  searchHint: 'Search records',
                  filters: [statusFilter],
                  actions: [
                    TextButton(onPressed: () {}, child: const Text('Export')),
                  ],
                ),
                columns: const [
                  DataColumn(label: Text('VALUE')),
                  DataColumn(label: Text('STATUS')),
                ],
                columnFilters: {1: statusFilter},
                cellsBuilder: (_, value, _) => [
                  DataCell(Text('$value')),
                  const DataCell(Text('Open')),
                ],
                emptyBuilder: (_) => const Text('No rows'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final selects = find.byType(AppSearchableSelect<String?>);
      expect(selects, findsOneWidget);
      expect(
        tester.widget<AppSearchableSelect<String?>>(selects).tableHeaderTrigger,
        isTrue,
      );
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Search records'), findsOneWidget);
      expect(find.text('Export'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
