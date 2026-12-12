import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/custom_reports_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/saved_report_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/report_export_button.dart';

// Day 176 — the custom report builder. Render test: the catalog + saved reports load, the builder
// renders (columns + group-by + filters + Run), and Add filter / Run wire up — with a FAKE api.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeSavedApi extends SavedReportApi {
  _FakeSavedApi({this.resultRowCount = 1}) : super(_DummyClient());

  final int resultRowCount;

  @override
  Future<List<CatalogColumn>> catalog() async => [
    const CatalogColumn(
      key: 'name',
      label: 'Name',
      type: 'text',
      groupable: false,
      ops: ['eq', 'contains'],
      enumVals: null,
    ),
    const CatalogColumn(
      key: 'lifecycle_stage',
      label: 'Stage',
      type: 'enum',
      groupable: true,
      ops: ['eq', 'in'],
      enumVals: ['lead', 'won'],
    ),
    const CatalogColumn(
      key: 'deal_value',
      label: 'Deal value',
      type: 'number',
      groupable: false,
      ops: ['eq', 'gte', 'lte'],
      enumVals: null,
    ),
  ];

  @override
  Future<List<SavedReport>> list() async => [
    const SavedReport(
      id: 's1',
      name: 'Hot leads',
      columns: ['name'],
      filters: [],
      groupBy: null,
    ),
  ];

  @override
  Future<ReportRunResult> run({
    required List<String> columns,
    required List<ReportFilter> filters,
    String? groupBy,
  }) async => ReportRunResult(
    columns: [
      const CatalogColumn(
        key: 'name',
        label: 'Name',
        type: 'text',
        groupable: false,
        ops: [],
        enumVals: null,
      ),
    ],
    rows: List.generate(
      resultRowCount,
      (index) => {'name': index == 0 ? 'Asha Rao' : 'Lead ${index + 1}'},
    ),
    grouped: false,
  );
}

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(SavedReportApi api) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<SavedReportApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: CustomReportsPage(api: api),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _runReport(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilterChip, 'Deal value'));
  await _settle(tester);
  await tester.tap(find.text('Run'));
  await _settle(tester);
}

void main() {
  testWidgets('builder renders catalog columns + saved reports + Run', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1400, 2400);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _FakeSavedApi();
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Build a report'), findsOneWidget);
    expect(find.text('Run'), findsOneWidget);
    expect(find.text('Deal value'), findsWidgets); // a column chip
    expect(find.text('Hot leads'), findsOneWidget); // saved report chip
    expect(tester.takeException(), isNull);

    // Pick a column, then Run produces a result table (Run is guarded when nothing is selected).
    await _runReport(tester);
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('1023px uses cards with incremental 50-row loading', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1023, 5000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _FakeSavedApi(resultRowCount: 120);
    await tester.pumpWidget(_host(api));
    await _settle(tester);
    await _runReport(tester);

    expect(find.byType(DataTable), findsNothing);
    expect(
      find.byKey(const ValueKey('custom-report-record-49')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('custom-report-record-50')), findsNothing);
    expect(find.text('Showing 50 of 120 preview rows'), findsOneWidget);

    await tester.ensureVisible(find.text('Load 50 more'));
    await tester.tap(find.text('Load 50 more'));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('custom-report-record-99')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('custom-report-record-100')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '1024px pages the 200-row preview while export retains all rows',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1024, 3000);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _FakeSavedApi(resultRowCount: 225);
      await tester.pumpWidget(_host(api));
      await _settle(tester);
      await _runReport(tester);

      final table = tester.widget<DataTable>(find.byType(DataTable));
      expect(table.rows, hasLength(50));
      final footer = tester.widget<AppTablePaginationFooter>(
        find.byType(AppTablePaginationFooter),
      );
      expect(footer.page, 1);
      expect(footer.pageCount, 4);
      expect(footer.totalRecords, 200);

      final export = tester.widget<ReportExportButton>(
        find.byType(ReportExportButton),
      );
      expect(export.buildTable().rows, hasLength(225));

      footer.onPageChanged(2);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('custom-report-table-page-2')),
        findsOneWidget,
      );
      expect(find.text('Lead 51'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact (320px): adding a filter stacks without overflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(320, 1600);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _FakeSavedApi();
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Build a report'), findsOneWidget);
    await tester.tap(find.text('Add filter'));
    await _settle(tester);
    // the filter row stacks vertically on a phone instead of 3 illegible side-by-side dropdowns
    expect(tester.takeException(), isNull);
  });
}
