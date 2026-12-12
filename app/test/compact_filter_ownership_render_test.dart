import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_balance.dart';
import 'package:anvatrix_crm/models/leave_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/audit_log_page.dart';
import 'package:anvatrix_crm/pages/app/dpdp_dsr_page.dart';
import 'package:anvatrix_crm/pages/app/leave_history_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/audit_log_api.dart';
import 'package:anvatrix_crm/services/dpdp_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

class _Client extends ApiClient {
  _Client() : super(AppState());
}

class _Notifications extends NotificationsController {
  _Notifications(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _AuditApi extends AuditLogApi {
  _AuditApi() : super(_Client());

  @override
  Future<({List<AuditLogEntry> entries, String? nextCursor})> list({
    AuditLogFilters? filters,
    String? cursor,
    int limit = 50,
  }) async => (entries: const <AuditLogEntry>[], nextCursor: null);

  @override
  Future<PagedResult<AuditLogEntry>> listPage({
    AuditLogFilters? filters,
    required int page,
    required int limit,
  }) async => const PagedResult<AuditLogEntry>([], 0);
}

class _DpdpApi extends DpdpApi {
  _DpdpApi({List<DsrEntry>? items})
    : items =
          items ??
          [
            DsrEntry(
              id: 'dsr-1',
              requestType: 'access',
              status: 'pending',
              requestedBy: 'admin-1',
              subjectName: 'Asha Rao',
              subjectEmail: 'asha@example.com',
              createdAt: DateTime(2026, 7, 10),
            ),
          ],
      super(_Client());

  final List<DsrEntry> items;
  int? requestedPage;
  int? requestedLimit;
  String? requestedQuery;

  @override
  Future<DsrListResponse> listDsr({
    String? status,
    String? requestType,
    String? query,
    String? from,
    String? to,
    String? cursor,
    int limit = 50,
  }) async => DsrListResponse(
    items: items,
    nextCursor: items.isEmpty ? null : 'cursor-2',
  );

  @override
  Future<PagedResult<DsrEntry>> listDsrPage({
    String? status,
    String? requestType,
    String? query,
    String? from,
    String? to,
    required int page,
    required int limit,
  }) async {
    requestedPage = page;
    requestedLimit = limit;
    requestedQuery = query;
    return PagedResult<DsrEntry>(items, items.length);
  }
}

class _LeaveApi extends LeaveApi {
  _LeaveApi() : super(_Client());

  @override
  Future<List<LeaveRequest>> myRequests({
    String? status,
    String? branchId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
  }) async => const [];

  @override
  Future<PagedResult<LeaveRequest>> myRequestsPage({
    required int page,
    required int limit,
    String? status,
    String? branchId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
  }) async => const PagedResult<LeaveRequest>([], 0);

  @override
  Future<List<LeaveBalance>> balance() async => const [];

  @override
  Future<Map<String, String>> requestFilterOptions({
    String? from,
    String? to,
  }) async => const {};
}

Widget _host(
  Widget page, {
  AuditLogApi? auditApi,
  DpdpApi? dpdpApi,
  LeaveApi? leaveApi,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = AppState()
    ..setSession(
      user: const AppUser(
        id: 'admin-1',
        tenantId: 'tenant-1',
        role: 'admin',
        name: 'Admin',
        isCrmUser: true,
      ),
      accessToken: 'access',
      refreshToken: 'refresh',
    );
  final notificationApi = NotificationApi(_Client());
  final notifications = _Notifications(notificationApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider(create: (_) => LoadingController()),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider(create: (_) => ThemeController.initial()),
      if (auditApi != null) Provider<AuditLogApi>.value(value: auditApi),
      if (dpdpApi != null) Provider<DpdpApi>.value(value: dpdpApi),
      if (leaveApi != null) Provider<LeaveApi>.value(value: leaveApi),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: page,
    ),
  );
}

void _configureView(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 900);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _load(WidgetTester tester, Widget page) async {
  await tester.pumpWidget(page);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('DPDP passes the required populated light/dark width matrix', (
    tester,
  ) async {
    _configureView(tester);
    for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
      for (final width in const [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
        tester.view.physicalSize = Size(width, 1000);
        await _load(
          tester,
          _host(const DpdpDsrPage(), dpdpApi: _DpdpApi(), themeMode: mode),
        );

        expect(find.text('Asha Rao'), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: 'DPDP failed at $width in ${mode.name}',
        );
      }
    }
  });

  testWidgets('DPDP filters use one compact FAB and desktop column headers', (
    tester,
  ) async {
    _configureView(tester);
    final dpdpApi = _DpdpApi();
    await _load(tester, _host(const DpdpDsrPage(), dpdpApi: dpdpApi));

    for (final width in [320.0, 360.0, 390.0]) {
      tester.view.physicalSize = Size(width, 900);
      tester.binding.handleMetricsChanged();
      await tester.pump();
      await tester.pump();
      expect(find.byType(FilterFab), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.byType(AppSearchableSelect<String?>), findsNothing);
      expect(find.byTooltip('New request'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    tester.view.physicalSize = const Size(1023, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    expect(find.byType(DataTable), findsNothing);
    expect(find.byType(FilterFab), findsOneWidget);
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Filters'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Request type'), findsWidgets);
    expect(find.text('Status'), findsWidgets);
    expect(find.text('Request date'), findsWidgets);
    final compactFilters = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .toList(growable: false);
    expect(compactFilters, hasLength(3));
    expect(
      compactFilters.map((filter) => filter.label),
      unorderedEquals(['Request type', 'Status', 'Request date']),
    );
    final compactDateFilter = compactFilters.singleWhere(
      (filter) => filter.label == 'Request date',
    );
    expect(
      compactDateFilter.items.map((item) => item.label),
      contains('Choose date range...'),
    );
    await tester.tap(find.text('Done'));
    await tester.pump();

    tester.view.physicalSize = const Size(1024, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    tester.element(find.byType(DpdpDsrPage)).markNeedsBuild();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FilterFab), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    final desktopFilters = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .toList(growable: false);
    expect(desktopFilters, hasLength(3));
    expect(desktopFilters.every((filter) => filter.tableHeaderTrigger), isTrue);
    expect(
      desktopFilters.map((filter) => filter.label),
      unorderedEquals(['Request type', 'Status', 'Request date']),
    );
    expect(
      desktopFilters.map((filter) => filter.tableHeaderLabel),
      unorderedEquals(['CATEGORY', 'STATUS', 'CREATED']),
    );
    final desktopDateFilter = desktopFilters.singleWhere(
      (filter) => filter.label == 'Request date',
    );
    expect(
      desktopDateFilter.items.map((item) => item.label),
      contains('Choose date range...'),
    );
    for (final desktopFilter in desktopFilters) {
      final compactFilter = compactFilters.singleWhere(
        (filter) => filter.label == desktopFilter.label,
      );
      expect(
        desktopFilter.items.map((item) => item.label).toList(),
        compactFilter.items.map((item) => item.label).toList(),
      );
    }
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.byType(AppPagedDataTable<DsrEntry>), findsOneWidget);
    expect(find.text('Search privacy requests'), findsOneWidget);
    expect(find.text('CATEGORY'), findsOneWidget);
    expect(find.text('STATUS'), findsOneWidget);
    expect(find.text('CREATED'), findsOneWidget);
    expect(find.text('Any type'), findsNothing);
    expect(find.text('Any status'), findsNothing);
    expect(find.text('All dates'), findsNothing);
    expect(find.byTooltip('Clear date range'), findsNothing);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('1 loaded'), findsNothing);
    expect(find.text('Load next 50'), findsNothing);
    expect(dpdpApi.requestedPage, 1);
    expect(dpdpApi.requestedLimit, 50);
    expect(dpdpApi.requestedQuery, isEmpty);
    expect(find.text('New request'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DPDP 1023/1024 boundary remains overflow-safe in dark mode', (
    tester,
  ) async {
    _configureView(tester);
    tester.view.physicalSize = const Size(1023, 900);
    await _load(
      tester,
      _host(
        const DpdpDsrPage(),
        dpdpApi: _DpdpApi(),
        themeMode: ThemeMode.dark,
      ),
    );

    expect(find.byType(DataTable), findsNothing);
    expect(find.byType(FilterFab), findsOneWidget);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1024, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    tester.element(find.byType(DpdpDsrPage)).markNeedsBuild();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(DataTable), findsOneWidget);
    expect(find.byType(AppPagedDataTable<DsrEntry>), findsOneWidget);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('1 loaded'), findsNothing);
    expect(find.text('Load next 50'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DPDP desktop empty table keeps the exact zero footer', (
    tester,
  ) async {
    _configureView(tester);
    tester.view.physicalSize = const Size(1024, 900);
    final api = _DpdpApi(items: const []);
    await _load(tester, _host(const DpdpDsrPage(), dpdpApi: api));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(AppPagedDataTable<DsrEntry>), findsOneWidget);
    expect(find.text('No privacy requests'), findsOneWidget);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(api.requestedPage, 1);
    expect(api.requestedLimit, 50);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Audit Log moves its compact header filter to one FAB', (
    tester,
  ) async {
    _configureView(tester);
    await _load(tester, _host(const AuditLogPage(), auditApi: _AuditApi()));

    for (final width in [320.0, 360.0, 390.0]) {
      tester.view.physicalSize = Size(width, 900);
      tester.binding.handleMetricsChanged();
      await tester.pump();
      await tester.pump();
      expect(find.byType(FilterFab), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.byTooltip('Filters'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    tester.view.physicalSize = const Size(1024, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    tester.element(find.byType(AuditLogPage)).markNeedsBuild();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FilterFab), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    final desktopFilters = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .where((filter) => filter.tableHeaderTrigger);
    expect(desktopFilters, hasLength(4));
    expect(find.byTooltip('Action filter'), findsOneWidget);
    expect(find.byTooltip('User filter'), findsOneWidget);
    expect(find.byTooltip('Entity type filter'), findsOneWidget);
    expect(find.byTooltip('Date range filter'), findsOneWidget);
    expect(find.byType(AppPagedDataTable<AuditLogEntry>), findsOneWidget);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Leave History filter FAB clears the pinned apply action', (
    tester,
  ) async {
    _configureView(tester);
    await _load(tester, _host(const LeaveHistoryPage(), leaveApi: _LeaveApi()));

    for (final width in [320.0, 360.0, 390.0]) {
      tester.view.physicalSize = Size(width, 900);
      tester.binding.handleMetricsChanged();
      await tester.pump();
      await tester.pump();
      expect(find.byType(FilterFab), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.byType(AppSearchableSelect<String?>), findsNothing);
      final fab = tester.getRect(find.byType(FloatingActionButton));
      final apply = tester.getRect(find.text('Apply for leave'));
      expect(fab.bottom, lessThanOrEqualTo(apply.top));
      expect(tester.takeException(), isNull);
    }

    tester.view.physicalSize = const Size(1024, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    tester.element(find.byType(LeaveHistoryPage)).markNeedsBuild();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FilterFab), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byType(AppSearchableSelect<String?>), findsNWidgets(4));
    expect(find.byTooltip('Leave type filter'), findsOneWidget);
    expect(find.byTooltip('From date filter'), findsOneWidget);
    expect(find.byTooltip('Half day filter'), findsOneWidget);
    expect(find.byTooltip('Status filter'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
