import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// Foundation guard for the shared infinite-scroll list (50/page).

Widget _host(Widget child) => MaterialApp(
  theme: buildLightTheme(),
  home: Scaffold(body: child),
);

PagedFetcher<int> _fetcher(int total, {int? failOnPage}) {
  return (page, limit) async {
    if (failOnPage != null && page == failOnPage) {
      throw Exception('boom');
    }
    final start = (page - 1) * limit;
    final end = (start + limit).clamp(0, total);
    final items = [for (var i = start; i < end; i++) i];
    return PagedResult<int>(items, total);
  };
}

void main() {
  testWidgets('renders the first page; no footer when all loaded', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        PagedListView<int>(
          pageSize: 50,
          fetch: _fetcher(3),
          emptyBuilder: (_) => const Text('EMPTY'),
          itemBuilder: (_, item, _) =>
              SizedBox(height: 40, child: Text('row $item')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(find.text('row 0'), findsOneWidget);
    expect(find.text('row 2'), findsOneWidget);
    expect(find.text('EMPTY'), findsNothing);
  });

  testWidgets('shows the empty state when the first page is empty', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        PagedListView<int>(
          fetch: _fetcher(0),
          emptyBuilder: (_) => const Text('EMPTY'),
          itemBuilder: (_, item, _) => Text('row $item'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(find.text('EMPTY'), findsOneWidget);
  });

  testWidgets('groups variable-height cards into two responsive columns', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        PagedListView<int>(
          columnCount: 2,
          crossAxisSpacing: 16,
          fetch: _fetcher(3),
          emptyBuilder: (_) => const Text('EMPTY'),
          itemBuilder: (_, item, _) => SizedBox(
            key: ValueKey('card-$item'),
            height: item == 1 ? 80 : 40,
            child: Text('row $item'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    final first = tester.getTopLeft(find.byKey(const ValueKey('card-0')));
    final second = tester.getTopLeft(find.byKey(const ValueKey('card-1')));
    final third = tester.getTopLeft(find.byKey(const ValueKey('card-2')));
    expect(first.dy, second.dy);
    expect(second.dx, greaterThan(first.dx));
    expect(third.dy, greaterThan(second.dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('loads more on scroll toward the bottom (50/page)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final pages = <int>[];
    await tester.pumpWidget(
      _host(
        PagedListView<int>(
          pageSize: 50,
          fetch: (page, limit) async {
            pages.add(page);
            final start = (page - 1) * limit;
            final end = (start + limit).clamp(0, 120);
            return PagedResult<int>([for (var i = start; i < end; i++) i], 120);
          },
          emptyBuilder: (_) => const Text('EMPTY'),
          itemBuilder: (_, item, _) =>
              SizedBox(height: 40, child: Text('row $item')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(pages, [1]); // only the first page so far
    expect(find.text('row 0'), findsOneWidget);

    // Scroll to the bottom → the 400px look-ahead triggers page 2.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(
      pages.contains(2),
      isTrue,
      reason: 'scrolling near the end fetches page 2',
    );
  });

  testWidgets('refresh() via controller refetches', (tester) async {
    final controller = PagedListController();
    var calls = 0;
    await tester.pumpWidget(
      _host(
        PagedListView<int>(
          controller: controller,
          fetch: (page, limit) async {
            calls++;
            return const PagedResult<int>([1], 1);
          },
          emptyBuilder: (_) => const Text('EMPTY'),
          itemBuilder: (_, item, _) => Text('row $item'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(calls, 1);

    controller.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(calls, 2);
  });
}
