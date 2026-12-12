import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/import_preview.dart';
import 'package:anvatrix_crm/pages/app/import_history_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/import_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

class _FakeImportApi extends ImportApi {
  _FakeImportApi(super.client, {this.runs});

  final List<ImportRunSummary>? runs;
  final deletedWithLeads = <bool>[];

  @override
  Future<List<ImportRunSummary>> history() async =>
      runs ??
      [
        ImportRunSummary(
          id: 'r1',
          fileName: 'leads-may.csv',
          status: 'done',
          total: 100,
          imported: 80,
          updated: 15,
          errored: 5,
          undoable: true,
          createdAt: DateTime(2026, 6, 1, 9),
        ),
        ImportRunSummary(
          id: 'r2',
          fileName: 'old.xlsx',
          status: 'undone',
          total: 10,
          imported: 0,
          updated: 0,
          errored: 0,
          undoable: false,
          createdAt: DateTime(2026, 5, 20),
        ),
      ];

  @override
  Future<int> deleteRun(String runId, {bool withLeads = false}) async {
    deletedWithLeads.add(withLeads);
    return withLeads ? 2 : 0;
  }
}

Widget _host(
  ThemeMode mode, {
  List<ImportRunSummary>? runs,
  _FakeImportApi? fakeApi,
  String? source,
}) {
  final state = AppState();
  final client = ApiClient(state);
  final notificationApi = NotificationApi(client);
  final importApi = fakeApi ?? _FakeImportApi(client, runs: runs);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<ImportApi>.value(value: importApi),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, state),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: mode,
      home: ImportHistoryPage(source: source),
    ),
  );
}

// ── Page body contract (W5) ─────────────────────────────────────────────────
//
// These are `//` lines on purpose. A `///` block here would not be a note about
// the file — it would bind to the next declaration and silently become its
// dartdoc, which is how several files in this programme ended up documenting a
// fake API class with a paragraph about page geometry.
//
// The contract: ONE page-level gutter carries the control band and the records
// under it, banded by `anvBandFor` at 600 and 1024 —
//   320 / 390 / 599                          -> fromLTRB(16, 16, 16, 12)
//   600 / 700 / 834 / 1000 / 1023 / 1024 / 1280 -> fromLTRB(28, 24, 28, 16)
// The padding edge that moves is 599 -> 600.
//
// 700 and 1000 are the decisive pair. Every breakpoint this page switches on
// (`useMobileNav`, `isCompact`, the app-wide header inset) lives at 900, so a
// 900-banded gutter hands 700 a phone's inset and 1000 a desktop's — both wrong
// against the contract's edges of 600 and 1024. A flat, unbanded inset is wrong
// at every one of these widths.
const _contractWidths = <double>[
  320,
  390,
  599,
  600,
  700,
  834,
  1000,
  1023,
  1024,
  1280,
];

EdgeInsets _expectedGutter(double width) => width < 600
    ? const EdgeInsets.fromLTRB(16, 16, 16, 12)
    : const EdgeInsets.fromLTRB(28, 24, 28, 16);

void main() {
  for (final width in _contractWidths) {
    testWidgets(
      'Import history body gutter honours the shared contract at ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host(ThemeMode.light));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity, read from the LOADED page. The loading branch renders a
        // BrandLoadingView captioned 'Loading imports…' and no run at all, so a
        // run's file name cannot be on screen unless the history arrived —
        // whether it arrived as a card (below 1024) or a table row (at/above).
        expect(find.text('leads-may.csv'), findsOneWidget);

        expect(
          tester.widget<Padding>(find.byKey(importHistoryGutterKey)).padding,
          _expectedGutter(width),
          reason: 'page gutter at ${width.toInt()}px',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Import history lists runs and limits Undo to eligible imports', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(_host(ThemeMode.light));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.text('Import history'), findsOneWidget);
    expect(find.text('leads-may.csv'), findsOneWidget);
    expect(find.text('old.xlsx'), findsOneWidget);
    expect(find.byTooltip('Undo import'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Import history shows Back only for the CRM Settings source', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(_host(ThemeMode.light, source: 'crm-settings'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.byTooltip('Back'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets(
      'Import History uses cards through 1023 and a paged table from 1024 (${dark ? 'dark' : 'light'})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        for (final width in const [1023.0, 1024.0]) {
          tester.view.physicalSize = Size(width, 900);
          await tester.pumpWidget(
            _host(dark ? ThemeMode.dark : ThemeMode.light),
          );
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }

          if (width < 1024) {
            expect(find.byType(DataTable), findsNothing);
            expect(find.text('Total pages: 1 | Records: 2'), findsNothing);
            expect(find.byType(FilterFab), findsOneWidget);
            await tester.tap(find.byType(FloatingActionButton));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 250));
            expect(
              tester
                  .widgetList<AppSearchableSelect<String?>>(
                    find.byType(AppSearchableSelect<String?>),
                  )
                  .map((select) => select.label),
              ['Status', 'Errors', 'Created', 'Undo'],
            );
          } else {
            expect(find.byType(DataTable), findsOneWidget);
            expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
            expect(find.text('FILE'), findsOneWidget);
            expect(find.text('TOTAL ROWS'), findsOneWidget);
            expect(find.text('ERRORS'), findsOneWidget);
            final registry = tester.widget<AppPagedDataTable<ImportRunSummary>>(
              find.byType(AppPagedDataTable<ImportRunSummary>),
            );
            expect(registry.columnFilters.keys, [1, 5, 6, 7]);
            expect(registry.columnFilters[1]!.label, 'Status');
            expect(registry.columnFilters[5]!.label, 'Errors');
            expect(registry.columnFilters[6]!.label, 'Created');
            expect(registry.columnFilters[7]!.label, 'Undo');
          }
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  for (final dark in [false, true]) {
    for (final width in [320.0, 360.0, 390.0, 768.0, 1440.0]) {
      testWidgets(
        'Import History filter registry is overflow-safe at ${width.toInt()}px ${dark ? 'dark' : 'light'}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 1000);
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.pumpWidget(
            _host(dark ? ThemeMode.dark : ThemeMode.light),
          );
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }

          if (width < 1024) {
            expect(find.byType(DataTable), findsNothing);
            expect(find.byType(FilterFab), findsOneWidget);
          } else {
            expect(find.byType(DataTable), findsOneWidget);
            expect(find.byType(FilterFab), findsNothing);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('compact Import History reveals loaded records 50 at a time', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final runs = List.generate(
      51,
      (index) => ImportRunSummary(
        id: 'window-${index + 1}',
        fileName: 'import-${index + 1}.csv',
        status: 'done',
        total: 1,
        imported: 1,
        updated: 0,
        errored: 0,
        undoable: false,
        createdAt: DateTime(2026, 7, 11),
      ),
    );

    await tester.pumpWidget(_host(ThemeMode.light, runs: runs));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.text('import-51.csv'), findsNothing);
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('in-memory-window-list-view')),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable &&
            widget.physics is AlwaysScrollableScrollPhysics,
      ),
    );
    expect(scrollable, findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('in-memory-window-load-more')),
      1600,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const ValueKey('in-memory-window-load-more')));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('import-51.csv'),
      800,
      scrollable: scrollable,
    );

    expect(find.text('import-51.csv'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop Import History filters the full set before paging', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final runs = [
      ImportRunSummary(
        id: 'with-errors',
        fileName: 'needs-review.csv',
        status: 'done',
        total: 12,
        imported: 8,
        updated: 1,
        errored: 3,
        undoable: true,
        createdAt: DateTime.now(),
      ),
      ImportRunSummary(
        id: 'clean',
        fileName: 'clean-import.csv',
        status: 'undone',
        total: 5,
        imported: 0,
        updated: 0,
        errored: 0,
        undoable: false,
        createdAt: DateTime.now().subtract(const Duration(days: 12)),
      ),
    ];

    await tester.pumpWidget(_host(ThemeMode.light, runs: runs));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final registry = tester.widget<AppPagedDataTable<ImportRunSummary>>(
      find.byType(AppPagedDataTable<ImportRunSummary>),
    );
    registry.columnFilters[5]!.onChanged('no_errors');
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.text('clean-import.csv'), findsOneWidget);
    expect(find.text('needs-review.csv'), findsNothing);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '320px delete decision preserves cancel, entry-only and entry-plus-leads results',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final run = ImportRunSummary(
        id: 'delete-run',
        fileName: 'delete-me.csv',
        status: 'done',
        total: 3,
        imported: 3,
        updated: 0,
        errored: 0,
        undoable: false,
        createdAt: DateTime(2026, 7, 11),
      );
      final api = _FakeImportApi(ApiClient(AppState()), runs: [run]);

      await tester.pumpWidget(_host(ThemeMode.light, fakeApi: api));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      Future<void> openDecision() async {
        await tester.tap(find.text('Delete'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Delete this import?'), findsOneWidget);
        expect(find.text('Entry only'), findsOneWidget);
        expect(find.text('Delete + leads'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await openDecision();
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(api.deletedWithLeads, isEmpty);

      await openDecision();
      await tester.tap(find.text('Entry only'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(api.deletedWithLeads, [false]);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));

      await openDecision();
      await tester.tap(find.text('Delete + leads'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(api.deletedWithLeads, [false, true]);
      expect(tester.takeException(), isNull);
    },
  );
}
