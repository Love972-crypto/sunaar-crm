import 'dart:async';

import 'package:anvatrix_crm/widgets/anv_notice.dart';
import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/widgets/anv_state_block.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the adopted desktop list shell.
///
/// Measured from the approved W2 list frames — Departments `60:656`, card
/// `600:20275`, header `600:20289`, row `600:20305`, hover row `600:20325`,
/// footer `600:20427` — and NOT from `Data table row` `15:54`, on the owner's
/// ruling (`D-373` §2).
void main() {
  // The frame's own six columns, at their measured widths. BRANCH is the one
  // that flexes: 128 + 401 + 95 + 80 + 89 + 55 + five 16 gaps + 32 of padding
  // is exactly 960, and the card it sits in is 984.
  const List<AnvColumn> columns = <AnvColumn>[
    AnvColumn('DEPARTMENT', width: 128),
    AnvColumn('BRANCH', flex: 1),
    AnvColumn('HEAD', width: 95),
    AnvColumn('EMPLOYEES', width: 80, alignEnd: true),
    AnvColumn('STATUS', width: 89),
    AnvColumn('ACTION', width: 55),
  ];

  List<Widget> cells(BuildContext _, String item, int _) => <Widget>[
    Text(item),
    AnvTableTag('Branch of $item'),
    const Text('Meera Nair'),
    const Text('96'),
    const Text('Active'),
    const Icon(Icons.more_horiz),
  ];

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 1280,
    double height = 800,
  }) {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    // A MaterialApp rather than AnvPreview: the pager's tooltips need an Overlay,
    // which AnvPreview deliberately does not carry, and an Overlay built from
    // `initialEntries` captures its child on the FIRST build — so a re-pump with
    // a new refreshKey would never reach the table. Every real host is a
    // MaterialApp anyway.
    return tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: <ThemeExtension<dynamic>>[
            AnvTokens.forBrightness(Brightness.light),
          ],
        ),
        home: child,
      ),
    );
  }

  Widget table({
    required PagedFetcher<String> fetch,
    PagedListController? controller,
    Object? refreshKey,
    WidgetBuilder? emptyBuilder,
    Widget? controlBand,
    ValueChanged<int>? onTotalChanged,
    int pageSize = 50,
    double minTableWidth = 960,
    List<AnvColumn>? columnsOverride,
    List<Widget> Function(BuildContext, String, int)? cellsOverride,
  }) => Scaffold(
    body: AnvPagedTable<String>(
      fetch: fetch,
      columns: columnsOverride ?? columns,
      cellsBuilder: cellsOverride ?? cells,
      countNoun: 'department',
      countNounPlural: 'departments',
      controller: controller,
      refreshKey: refreshKey,
      emptyBuilder: emptyBuilder,
      controlBand: controlBand,
      onTotalChanged: onTotalChanged,
      pageSize: pageSize,
      minTableWidth: minTableWidth,
    ),
  );

  PagedFetcher<String> pageOf(List<String> all, {int? total}) =>
      (int page, int limit) async => PagedResult<String>(
        all.skip((page - 1) * limit).take(limit).toList(),
        total ?? all.length,
      );

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  // ── geometry the frames measure ────────────────────────────────────────────

  testWidgets('the header is 54 tall and painted action/primary/bg', (
    tester,
  ) async {
    await pump(tester, table(fetch: pageOf(<String>['Sales'])));
    await settle(tester);

    final Finder header = find
        .ancestor(
          of: find.byKey(anvHeaderTrackKey('DEPARTMENT')),
          matching: find.byType(Container),
        )
        .first;
    expect(tester.getSize(header).height, 54);

    final BuildContext ctx = tester.element(find.byType(AnvPagedTable<String>));
    expect(
      tester.widget<Container>(header).color,
      ctx.anv.colors.actionPrimaryBg,
    );
  });

  testWidgets('a row is 52 tall — the stroke is inside it, not added to it', (
    tester,
  ) async {
    await pump(tester, table(fetch: pageOf(<String>['Sales'])));
    await settle(tester);
    // A Container border would have made this 53. DecoratedBox paints without
    // taking part in layout, which is why the row uses one.
    expect(
      tester
          .getSize(
            find
                .ancestor(
                  of: find.byKey(anvCellTrackKey(0, 0)),
                  matching: find.byType(SizedBox),
                )
                .first,
          )
          .height,
      52,
    );
    // And the CELL still gets the whole 52. That is the half a Container border
    // takes away: the outer box stays 52 either way, so measuring only the row
    // proves nothing — a Container would leave the cell 51.
    expect(tester.getSize(find.byKey(anvCellTrackKey(0, 0))).height, 52);
  });

  testWidgets(
    'the measured column widths are honoured, and BRANCH absorbs the slack',
    (tester) async {
      await pump(tester, table(fetch: pageOf(<String>['Sales'])));
      await settle(tester);

      double trackWidth(String header) =>
          tester.getSize(find.byKey(anvHeaderTrackKey(header))).width;

      expect(trackWidth('DEPARTMENT'), 128);
      expect(trackWidth('HEAD'), 95);
      expect(trackWidth('EMPLOYEES'), 80);
      expect(trackWidth('STATUS'), 89);
      expect(trackWidth('ACTION'), 55);
      // BRANCH is whatever is left, and at 1280 that is more than its 401 at 984.
      expect(trackWidth('BRANCH'), greaterThan(401));
    },
  );

  testWidgets('EMPLOYEES is the only right-aligned column', (tester) async {
    await pump(tester, table(fetch: pageOf(<String>['Sales'])));
    await settle(tester);

    Alignment alignOf(String header) =>
        tester
                .widget<Align>(
                  find
                      .descendant(
                        of: find.byKey(anvHeaderTrackKey(header)),
                        matching: find.byType(Align),
                      )
                      .first,
                )
                .alignment
            as Alignment;

    expect(alignOf('EMPLOYEES'), Alignment.centerRight);
    for (final String h in <String>['DEPARTMENT', 'HEAD', 'STATUS', 'ACTION']) {
      expect(alignOf(h), Alignment.centerLeft, reason: '$h is left-aligned');
    }
  });

  testWidgets('the in-cell tag is 20 tall — it is NOT the 24-tall Status chip', (
    tester,
  ) async {
    await pump(tester, table(fetch: pageOf(<String>['Sales'])));
    await settle(tester);
    // 600:20309 is 20 with no indicator and carries metadata; 11:24 is 24 with
    // an 8px dot and carries state. One frame row uses both, side by side.
    expect(tester.getSize(find.byType(AnvTableTag)).height, 20);
  });

  // ── the ruling this widget exists under ───────────────────────────────────

  testWidgets(
    'there is NO row selection anywhere — not a checkbox, not a bar',
    (tester) async {
      await pump(tester, table(fetch: pageOf(<String>['Sales', 'Finance'])));
      await settle(tester);

      expect(find.text('Sales'), findsOneWidget); // the table IS rendered
      expect(find.byType(Checkbox), findsNothing);
      expect(find.byType(DataTable), findsNothing);
      expect(find.textContaining('selected'), findsNothing);
    },
  );

  testWidgets('there is no sort affordance — the order is the server\'s', (
    tester,
  ) async {
    await pump(tester, table(fetch: pageOf(<String>['Sales'])));
    await settle(tester);
    expect(find.text('DEPARTMENT'), findsOneWidget); // the header IS rendered
    expect(find.byIcon(Icons.arrow_upward), findsNothing);
    expect(find.byIcon(Icons.arrow_downward), findsNothing);
  });

  // ── the footer copy, which is the frame's and not the shipped widget's ────

  testWidgets('the footer reads the frame\'s count line', (tester) async {
    await pump(
      tester,
      table(fetch: pageOf(List<String>.generate(6, (int i) => 'D$i'))),
    );
    await settle(tester);
    // 600:20428, verbatim. The shipped AppTablePaginationFooter says
    // "Total pages: 1 | Records: 6", which is what this replaces (D-373 §1).
    expect(find.text('6 departments · page 1 of 1'), findsOneWidget);
    expect(find.textContaining('Total pages'), findsNothing);
  });

  testWidgets('one record is singular', (tester) async {
    await pump(tester, table(fetch: pageOf(<String>['Sales'])));
    await settle(tester);
    expect(find.text('1 department · page 1 of 1'), findsOneWidget);
  });

  testWidgets('the page number moves, and the count line follows it', (
    tester,
  ) async {
    await pump(
      tester,
      table(
        fetch: pageOf(List<String>.generate(7, (int i) => 'D$i')),
        pageSize: 3,
      ),
    );
    await settle(tester);
    expect(find.text('7 departments · page 1 of 3'), findsOneWidget);

    await tester.tap(find.byTooltip('Next page'));
    await settle(tester);
    expect(find.text('7 departments · page 2 of 3'), findsOneWidget);
    expect(find.text('D3'), findsOneWidget);

    await tester.tap(find.byTooltip('Last page'));
    await settle(tester);
    expect(find.text('7 departments · page 3 of 3'), findsOneWidget);

    await tester.tap(find.byTooltip('First page'));
    await settle(tester);
    expect(find.text('7 departments · page 1 of 3'), findsOneWidget);
  });

  // ── the states ────────────────────────────────────────────────────────────

  testWidgets('a first load shows the contract loading block', (tester) async {
    final Completer<PagedResult<String>> gate =
        Completer<PagedResult<String>>();
    await pump(tester, table(fetch: (_, _) => gate.future));
    await tester.pump();

    expect(find.byType(AnvStateBlock), findsOneWidget);
    expect(find.text('Loading'), findsOneWidget);
    // The header stays put, so a filter that is loading is still reachable.
    expect(find.text('DEPARTMENT'), findsOneWidget);

    gate.complete(PagedResult<String>(<String>['Sales'], 1));
    await settle(tester);
    expect(find.text('Sales'), findsOneWidget);
  });

  testWidgets('an empty result uses the screen\'s own words', (tester) async {
    await pump(
      tester,
      table(
        fetch: pageOf(<String>[]),
        emptyBuilder: (_) => const Text('No departments yet'),
      ),
    );
    await settle(tester);
    expect(find.text('No departments yet'), findsOneWidget);
    // And the header survives, or a filter returning nothing cannot be cleared.
    expect(find.text('DEPARTMENT'), findsOneWidget);
  });

  testWidgets('a failed first load offers Retry, and Retry reloads', (
    tester,
  ) async {
    int calls = 0;
    await pump(
      tester,
      table(
        fetch: (_, _) async {
          calls++;
          if (calls == 1) throw StateError('boom');
          return PagedResult<String>(<String>['Sales'], 1);
        },
      ),
    );
    await settle(tester);
    expect(find.text('Could not load'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(find.text('Sales'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('a failed REFRESH keeps the rows and says so', (tester) async {
    int calls = 0;
    final PagedListController controller = PagedListController();
    addTearDown(controller.dispose);
    await pump(
      tester,
      table(
        controller: controller,
        fetch: (_, _) async {
          calls++;
          if (calls == 2) throw StateError('boom');
          return PagedResult<String>(<String>['Sales'], 1);
        },
      ),
    );
    await settle(tester);
    expect(find.text('Sales'), findsOneWidget);

    controller.refresh();
    await settle(tester);
    // Throwing away data the user can still read is worse than showing it stale.
    expect(find.text('Sales'), findsOneWidget);
    expect(find.byType(AnvNotice), findsOneWidget);
    expect(find.text('Could not refresh'), findsOneWidget);
  });

  // ── the paging behaviours that are easy to lose in a rewrite ──────────────

  testWidgets('a page that no longer exists walks back to the last one', (
    tester,
  ) async {
    // Six rows at three per page, then the caller lands on page 3 and the data
    // shrinks to four rows — page 3 is gone.
    List<String> data = List<String>.generate(6, (int i) => 'D$i');
    final PagedListController controller = PagedListController();
    addTearDown(controller.dispose);
    await pump(
      tester,
      table(
        controller: controller,
        pageSize: 3,
        fetch: (int page, int limit) async => PagedResult<String>(
          data.skip((page - 1) * limit).take(limit).toList(),
          data.length,
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Last page'));
    await settle(tester);
    expect(find.text('6 departments · page 2 of 2'), findsOneWidget);

    data = List<String>.generate(2, (int i) => 'D$i');
    controller.refresh();
    await settle(tester);
    expect(find.text('2 departments · page 1 of 1'), findsOneWidget);
  });

  testWidgets('a response that lost its race does not overwrite a newer one', (
    tester,
  ) async {
    final List<Completer<PagedResult<String>>> gates =
        <Completer<PagedResult<String>>>[];
    final PagedListController controller = PagedListController();
    addTearDown(controller.dispose);
    await pump(
      tester,
      table(
        controller: controller,
        fetch: (_, _) {
          final Completer<PagedResult<String>> g =
              Completer<PagedResult<String>>();
          gates.add(g);
          return g.future;
        },
      ),
    );
    await tester.pump();
    controller.refresh();
    await tester.pump();
    expect(gates.length, 2);

    // Answer the SECOND request first, then let the stale first one land.
    gates[1].complete(PagedResult<String>(<String>['New'], 1));
    await settle(tester);
    gates[0].complete(PagedResult<String>(<String>['Stale'], 1));
    await settle(tester);

    expect(find.text('New'), findsOneWidget);
    expect(find.text('Stale'), findsNothing);
  });

  testWidgets('a refreshKey change reloads from page 1', (tester) async {
    final List<String> data = List<String>.generate(7, (int i) => 'D$i');
    await pump(
      tester,
      table(fetch: pageOf(data), pageSize: 3, refreshKey: 'a'),
    );
    await settle(tester);
    await tester.tap(find.byTooltip('Next page'));
    await settle(tester);
    expect(find.text('7 departments · page 2 of 3'), findsOneWidget);

    await pump(
      tester,
      table(fetch: pageOf(data), pageSize: 3, refreshKey: 'b'),
    );
    await settle(tester);
    expect(find.text('7 departments · page 1 of 3'), findsOneWidget);
  });

  testWidgets('onTotalChanged reports the server total, not the page size', (
    tester,
  ) async {
    int? seen;
    await pump(
      tester,
      table(
        fetch: pageOf(List<String>.generate(3, (int i) => 'D$i'), total: 41),
        pageSize: 3,
        onTotalChanged: (int t) => seen = t,
      ),
    );
    await settle(tester);
    expect(seen, 41);
  });

  // ── the control band and the narrow viewport ──────────────────────────────

  testWidgets('the control band sits in the card, above the header', (
    tester,
  ) async {
    await pump(
      tester,
      table(
        fetch: pageOf(<String>['Sales']),
        controlBand: const Text('SEARCH BAND'),
      ),
    );
    await settle(tester);
    expect(
      tester.getRect(find.text('SEARCH BAND')).bottom,
      lessThanOrEqualTo(tester.getRect(find.text('DEPARTMENT')).top),
    );
  });

  testWidgets('below its minimum width the table scrolls sideways', (
    tester,
  ) async {
    await pump(
      tester,
      table(fetch: pageOf(<String>['Sales']), minTableWidth: 960),
      width: 700,
    );
    await settle(tester);
    expect(find.byType(Scrollbar), findsOneWidget);
    // The columns keep their measured widths rather than being squeezed.
    expect(
      tester.getSize(find.byKey(anvHeaderTrackKey('DEPARTMENT'))).width,
      128,
    );
  });

  // ── the column-header filter (600:20294 / 600:20297 / 600:20302) ──────────

  Widget filterTable({
    String? value,
    required ValueChanged<String?> onChanged,
  }) => Scaffold(
    body: AnvPagedTable<String>(
      fetch: (_, _) async => PagedResult<String>(<String>['Sales'], 1),
      columns: <AnvColumn>[
        const AnvColumn('DEPARTMENT', width: 128),
        AnvColumn(
          'BRANCH',
          flex: 1,
          filter: AnvColumnFilter(
            label: 'Branch',
            allLabel: 'All branches',
            value: value,
            options: const <AnvFilterOption>[
              AnvFilterOption('b1', 'HQ Bengaluru'),
              AnvFilterOption('b2', 'Pune Annexe'),
            ],
            onChanged: onChanged,
          ),
        ),
        const AnvColumn('HEAD', width: 95),
        const AnvColumn('EMPLOYEES', width: 80, alignEnd: true),
        const AnvColumn('STATUS', width: 89),
        const AnvColumn('ACTION', width: 55),
      ],
      cellsBuilder: cells,
      countNoun: 'department',
      countNounPlural: 'departments',
    ),
  );

  testWidgets('only a filtered column carries a funnel, and it is 12x12', (
    tester,
  ) async {
    await pump(tester, filterTable(onChanged: (_) {}));
    await settle(tester);

    final Finder funnel = find.byIcon(Icons.filter_alt_outlined);
    expect(funnel, findsOneWidget); // BRANCH only — not all six columns
    expect(tester.getSize(funnel).width, 12);
    expect(tester.getSize(funnel).height, 12);
    // The BOX is 12 because a SizedBox says so, whatever the glyph asks for —
    // so the glyph's own size needs its own assertion or a hand-authored 18
    // would sail through, merely clipped.
    expect(tester.widget<Icon>(funnel).size, 12);

    // And it sits inside the BRANCH header cell, 6 after the label.
    final Rect label = tester.getRect(find.text('BRANCH'));
    final Rect f = tester.getRect(funnel);
    expect(f.left - label.right, closeTo(6, 0.5));
  });

  testWidgets('the funnel opens the filter, and picking reports the value', (
    tester,
  ) async {
    String? picked = 'untouched';
    await pump(tester, filterTable(onChanged: (String? v) => picked = v));
    await settle(tester);

    await tester.tap(find.byIcon(Icons.filter_alt_outlined));
    await tester.pumpAndSettle();
    expect(find.text('All branches'), findsOneWidget);
    expect(find.text('HQ Bengaluru'), findsOneWidget);

    await tester.tap(find.text('Pune Annexe'));
    await tester.pumpAndSettle();
    expect(picked, 'b2');
    expect(find.text('All branches'), findsNothing); // it closed
  });

  testWidgets('the clear row reports null, not an empty string', (
    tester,
  ) async {
    String? picked = 'untouched';
    await pump(
      tester,
      filterTable(value: 'b1', onChanged: (String? v) => picked = v),
    );
    await settle(tester);

    await tester.tap(find.byIcon(Icons.filter_alt_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All branches'));
    await tester.pumpAndSettle();
    // Null is "no filter"; an empty string would be a filter for nothing.
    expect(picked, isNull);
  });

  testWidgets('an ACTIVE filter is visibly different from an idle one', (
    tester,
  ) async {
    await pump(tester, filterTable(onChanged: (_) {}));
    await settle(tester);
    final Color idle = tester
        .widget<Icon>(find.byIcon(Icons.filter_alt_outlined))
        .color!;

    await pump(tester, filterTable(value: 'b1', onChanged: (_) {}));
    await settle(tester);
    final Color active = tester
        .widget<Icon>(find.byIcon(Icons.filter_alt_outlined))
        .color!;

    // A list that is silently filtered otherwise looks like a list that is
    // simply short.
    expect(active, isNot(idle));
  });

  testWidgets('tapping outside closes the filter without choosing', (
    tester,
  ) async {
    String? picked = 'untouched';
    await pump(tester, filterTable(onChanged: (String? v) => picked = v));
    await settle(tester);

    await tester.tap(find.byIcon(Icons.filter_alt_outlined));
    await tester.pumpAndSettle();
    expect(find.text('All branches'), findsOneWidget);

    await tester.tapAt(const Offset(20, 700));
    await tester.pumpAndSettle();
    expect(find.text('All branches'), findsNothing);
    expect(picked, 'untouched');
  });

  testWidgets('at full width there is no sideways scroll', (tester) async {
    await pump(tester, table(fetch: pageOf(<String>['Sales'])), width: 1280);
    await settle(tester);
    expect(find.text('Sales'), findsOneWidget); // it IS rendered
    expect(find.byType(Scrollbar), findsNothing);
  });

  // ── the two defects Lead inbox exposed (`D-389`) ───────────────────────────

  // Every column FIXED and 1132 of track in a 900 viewport. The shared set above
  // has a flex column that soaks up whatever is left, so it can never overflow —
  // the first version of these cases used it and proved nothing.
  const List<AnvColumn> wideColumns = <AnvColumn>[
    AnvColumn('DEPARTMENT', width: 200),
    AnvColumn('BRANCH', width: 200),
    AnvColumn('HEAD', width: 200),
    AnvColumn('EMPLOYEES', width: 200),
    AnvColumn('STATUS', width: 200),
  ];
  List<Widget> wideCells(BuildContext _, String item, int _) => <Widget>[
    Text(item),
    const Text('Branch'),
    const Text('Meera Nair'),
    const Text('96'),
    const Text('Active'),
  ];

  testWidgets('the EMPTY state keeps the header inside the card, not past it', (
    tester,
  ) async {
    // A table whose columns are wider than the card it sits in. `_table` has
    // always wrapped its header in a width box and a scroller; the state slot
    // drew the bare Row, so every empty, loading and error state overflowed.
    await pump(
      tester,
      table(
        fetch: pageOf(const <String>[]),
        minTableWidth: 1600,
        columnsOverride: wideColumns,
        cellsOverride: wideCells,
        emptyBuilder: (_) => const Text('Nothing here'),
      ),
      width: 900,
    );
    await tester.pumpAndSettle();

    expect(find.text('Nothing here'), findsOneWidget);
    // The header is still drawn above the state — losing it would take the
    // column filters with it, and a filter that returns nothing would become a
    // filter the user cannot clear.
    expect(find.text('DEPARTMENT'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a LOADING state with wide columns does not overflow either', (
    tester,
  ) async {
    await pump(
      tester,
      table(
        fetch: (int page, int limit) async {
          await Future<void>.delayed(const Duration(seconds: 1));
          return PagedResult<String>(const <String>[], 0);
        },
        minTableWidth: 1600,
        columnsOverride: wideColumns,
        cellsOverride: wideCells,
      ),
      width: 900,
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle(const Duration(seconds: 2));
  });

  testWidgets('a TALL empty state scrolls inside the card and keeps the footer', (
    tester,
  ) async {
    await pump(
      tester,
      table(
        fetch: pageOf(const <String>[]),
        emptyBuilder: (_) => const SizedBox(
          height: 2000,
          child: Center(child: Text('A very tall empty state')),
        ),
      ),
      width: 1280,
      height: 600,
    );
    await tester.pumpAndSettle();

    // 2000px of state in a 600px viewport: the card's Column is mainAxisSize.min
    // and used to hand the excess straight through, clipping the footer off the
    // bottom. It scrolls now.
    expect(tester.takeException(), isNull);
    expect(find.text('A very tall empty state'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AnvPagedTable<String>),
        matching: find.byType(SingleChildScrollView),
      ),
      findsWidgets,
    );
  });

  testWidgets('a FULL PAGE of rows scrolls inside a bounded card', (
    tester,
  ) async {
    // The defect the ship-readiness audit found (`D-397`). A page is 50 rows —
    // 2654px of them at the contract's 52 plus a 54-tall header — and every
    // screen that mounts this table in an `Expanded` hands it a TIGHT height of
    // roughly 700. Before the fix a probe at 1280x600 threw
    // `A RenderFlex overflowed by 2110 pixels on the bottom` and found ZERO
    // scrollables inside the table: rows 13-50 were painted nowhere and
    // reachable by nothing, while the footer went on saying "50 rows".
    final List<String> rows = <String>[
      for (int i = 0; i < 50; i++) 'Row ${i + 1}',
    ];
    await pump(
      tester,
      table(fetch: pageOf(rows), pageSize: 50, minTableWidth: 600),
      width: 1280,
      height: 600,
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      find.descendant(
        of: find.byType(AnvPagedTable<String>),
        matching: find.byType(Scrollable),
      ),
      findsWidgets,
      reason: 'the rows need a vertical viewport of their own',
    );

    // The header stays pinned while the rows move, so the column filters are
    // still reachable at row 40.
    expect(find.text('DEPARTMENT'), findsOneWidget);
    await tester.drag(find.text('Row 1'), const Offset(0, -1500));
    await tester.pumpAndSettle();
    expect(find.text('DEPARTMENT'), findsOneWidget);
    expect(find.text('Row 50'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // The OTHER half of the fix — that the rows take NO viewport when the height
  // is unbounded — is guarded by `departments_render_test.dart` and
  // `designations_render_test.dart` (71 cases between them). Those two screens
  // mount this table inside a `ListView`, and a `SingleChildScrollView` in an
  // unbounded parent throws "Vertical viewport was given unbounded height", so
  // if the `constraints.maxHeight.isFinite` branch ever goes away they fail.
  // A synthetic host for it was written and thrown away: a bare table as a
  // direct `ListView` child does not reproduce the real page's constraints, and
  // a test that only looks faithful is worse than pointing at the two that are.

  testWidgets('a CONTAINS funnel opens a text field, and typing applies it', (
    tester,
  ) async {
    // Seven funnels — four on Employees, three on Lead inbox — shipped with an
    // empty `options` list in the belief that the menu would notice and draw an
    // input. It did not: the menu renders one row per option and nothing else,
    // so each opened a menu holding only "All names" and the filter could not
    // be set from the UI at all, while its value went on being sent to the API
    // and frozen into the CSV export (`D-397`).
    String? applied = 'UNSET';
    await pump(
      tester,
      table(
        fetch: pageOf(const <String>['Sales']),
        columnsOverride: <AnvColumn>[
          AnvColumn(
            'NAME',
            width: 200,
            filter: AnvColumnFilter(
              label: 'Name',
              allLabel: 'All names',
              value: null,
              options: const <AnvFilterOption>[],
              contains: true,
              onChanged: (String? v) => applied = v,
            ),
          ),
          const AnvColumn('CODE', flex: 1),
        ],
        cellsOverride: (BuildContext _, String item, int _) => <Widget>[
          Text(item),
          const Text('X'),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Name'));
    await tester.pumpAndSettle();
    expect(
      find.byType(TextField),
      findsOneWidget,
      reason: 'a contains funnel must offer somewhere to type',
    );

    await tester.enterText(find.byType(TextField), '  Meera  ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(applied, 'Meera', reason: 'trimmed, and actually applied');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a VALUE funnel still opens a list, not a text field', (
    tester,
  ) async {
    await pump(
      tester,
      table(
        fetch: pageOf(const <String>['Sales']),
        columnsOverride: <AnvColumn>[
          AnvColumn(
            'STATUS',
            width: 200,
            filter: AnvColumnFilter(
              label: 'Status',
              allLabel: 'All statuses',
              value: null,
              options: const <AnvFilterOption>[
                AnvFilterOption('active', 'Active'),
              ],
              onChanged: (String? _) {},
            ),
          ),
          const AnvColumn('CODE', flex: 1),
        ],
        cellsOverride: (BuildContext _, String item, int _) => <Widget>[
          Text(item),
          const Text('X'),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Status'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('All statuses'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
