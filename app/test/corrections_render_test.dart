import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/correction.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/correction_detail_page.dart';
import 'package:anvatrix_crm/pages/app/pending_corrections_queue_page.dart';
import 'package:anvatrix_crm/pages/app/my_corrections_history_page.dart';
import 'package:anvatrix_crm/widgets/correction_actions.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

// Render tests for the Day-58/59 correction screens (ZERO coverage before Day 60). Fake
// AttendanceApi, no network. Timed pump() — NEVER pumpAndSettle (BrandLoadingView animates).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

// PendingCorrectionsQueuePage.initState defaults its date filter to the CURRENT month
// (1st -> today), and the fake queue below filters on that range exactly like the server does. A
// fixture pinned to a literal date therefore falls out of range the moment the month rolls past it,
// and every row-level assertion in this file starts finding zero rows - which is precisely what
// happened on 1 August 2026 to a fixture dated 2026-07-10. Anchoring to today keeps the row inside
// the page's default window on any day the suite is ever run.
String _todayYmd() {
  final now = DateTime.now();
  final m = now.month.toString().padLeft(2, '0');
  final d = now.day.toString().padLeft(2, '0');
  return '${now.year}-$m-$d';
}

Correction _corr({
  String id = 'c-1',
  String status = 'pending',
  String branchId = 'br-1',
  String? branchNote,
  String? employeeName,
  String? employeeCode = 'E001',
  String? branchName = 'Mohali',
  String? departmentName = 'Sales',
  String? designationName = 'Executive',
  String? attendanceDate,
  String reason = 'Left at 6, system logged 5',
  String? reasonCategory,
  int patternWeekCount = 0,
}) => Correction.fromJson({
  'id': id,
  'attendance_record_id': '42',
  'branch_id': branchId,
  'final_status': status,
  'reason': reason,
  'reason_category': ?reasonCategory,
  'attendance_date': attendanceDate ?? _todayYmd(),
  'requested_punch_out_at': '2026-06-01T12:30:00Z',
  'current_punch_out_at': '2026-06-01T11:30:00Z',
  'created_at': '2026-06-02T10:00:00Z',
  'branch_admin_note': ?branchNote,
  'employee_name': ?employeeName,
  'employee_code': ?employeeCode,
  'branch_name': ?branchName,
  'department_name': ?departmentName,
  'designation_name': ?designationName,
  'pattern_week_count': patternWeekCount,
});

const _queueFilterOptions = CorrectionQueueFilterOptions(
  branches: {'br-1': 'Mohali', 'br-2': 'Delhi', 'br-3': 'Chandigarh'},
  departments: {
    'dept-sales': 'Sales',
    'dept-ops': 'Operations',
    'dept-legal': 'Legal',
  },
  designations: {
    'desig-exec': 'Executive',
    'desig-manager': 'Manager',
    'desig-director': 'Director',
  },
);

class _FakeApi extends AttendanceApi {
  _FakeApi({this.detail, this.detailError, this.queue = const [], this.mine})
    : super(_DummyClient());
  final Correction? detail;
  final Object? detailError;
  final List<Correction> queue;
  final MyCorrections? mine;
  final CorrectionQueueFilterOptions filterOptions = _queueFilterOptions;
  final List<
    ({
      String? status,
      bool terminalOnly,
      String? branchId,
      String? departmentId,
      String? designationId,
      String? from,
      String? to,
      String? reasonCategory,
      String? search,
      int page,
      int limit,
    })
  >
  queueCalls = [];
  final List<({String? status, bool terminalOnly, String? from, String? to})>
  optionCalls = [];

  @override
  Future<Correction> correctionById(String id) async {
    if (detailError != null) throw detailError!;
    return detail!;
  }

  // Mirror the real server's single-status or terminal-union filter + {items,total} shape so
  // counts and rows are filtered before exact paging, just like production.
  @override
  Future<CorrectionQueuePage> correctionsQueue({
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? from,
    String? to,
    String? reasonCategory,
    String? search,
    String? empCode,
    String? name,
    int page = 1,
    int limit = 50,
  }) async {
    queueCalls.add((
      status: status,
      terminalOnly: terminalOnly,
      branchId: branchId,
      departmentId: departmentId,
      designationId: designationId,
      from: from,
      to: to,
      reasonCategory: reasonCategory,
      search: search,
      page: page,
      limit: limit,
    ));
    final filtered = queue.where((c) {
      if (status != null && c.finalStatus != status) return false;
      if (terminalOnly &&
          !const {
            'branch_rejected',
            'company_rejected',
            'applied',
          }.contains(c.finalStatus)) {
        return false;
      }
      if (branchId != null && c.branchId != branchId) return false;
      if (departmentId != null &&
          c.departmentName != filterOptions.departments[departmentId]) {
        return false;
      }
      if (designationId != null &&
          c.designationName != filterOptions.designations[designationId]) {
        return false;
      }
      if (from != null && c.attendanceDate.compareTo(from) < 0) return false;
      if (to != null && c.attendanceDate.compareTo(to) > 0) return false;
      if (reasonCategory != null && c.reasonCategoryKey != reasonCategory) {
        return false;
      }
      final query = search?.trim().toLowerCase() ?? '';
      if (query.isNotEmpty &&
          !'${c.employeeCode ?? ''} ${c.employeeName ?? ''} ${c.reason}'
              .toLowerCase()
              .contains(query)) {
        return false;
      }
      // Per-column identity funnels — contains on ONE column each, like the server.
      final codeNeedle = empCode?.trim().toLowerCase() ?? '';
      if (codeNeedle.isNotEmpty &&
          !(c.employeeCode ?? '').toLowerCase().contains(codeNeedle)) {
        return false;
      }
      final nameNeedle = name?.trim().toLowerCase() ?? '';
      if (nameNeedle.isNotEmpty &&
          !(c.employeeName ?? '').toLowerCase().contains(nameNeedle)) {
        return false;
      }
      return true;
    }).toList();
    final start = (page - 1) * limit;
    final items = start >= filtered.length
        ? const <Correction>[]
        : filtered.sublist(start, (start + limit).clamp(0, filtered.length));
    return CorrectionQueuePage(items: items, total: filtered.length);
  }

  @override
  Future<CorrectionQueueFilterOptions> correctionQueueFilterOptions({
    String? status,
    bool terminalOnly = false,
    String? from,
    String? to,
  }) async {
    optionCalls.add((
      status: status,
      terminalOnly: terminalOnly,
      from: from,
      to: to,
    ));
    return filterOptions;
  }

  @override
  Future<CorrectionBulkResult> bulkBranchDecision(
    List<String> ids, {
    required bool approve,
    String? note,
  }) async => CorrectionBulkResult(
    ok: ids.length,
    failed: 0,
    results: [for (final id in ids) CorrectionDecisionResult(id: id, ok: true)],
  );

  @override
  Future<CorrectionBulkResult> bulkCompanyDecision(
    List<String> ids, {
    required bool approve,
    String? note,
  }) async => CorrectionBulkResult(
    ok: ids.length,
    failed: 0,
    results: [for (final id in ids) CorrectionDecisionResult(id: id, ok: true)],
  );

  @override
  Future<MyCorrections> myCorrections() async =>
      mine ??
      const MyCorrections(corrections: [], cap: CorrectionCap(used: 0, max: 5));

  @override
  Future<String> branchDecision(
    String id, {
    required bool approve,
    String? note,
  }) async => approve ? 'branch_approved' : 'branch_rejected';

  @override
  Future<String> companyDecision(
    String id, {
    required bool approve,
    String? note,
  }) async => approve ? 'applied' : 'company_rejected';
}

class _StaleOptionsApi extends _FakeApi {
  _StaleOptionsApi() : super(queue: const []);

  final Completer<CorrectionQueueFilterOptions> pendingOptions = Completer();

  @override
  Future<CorrectionQueueFilterOptions> correctionQueueFilterOptions({
    String? status,
    bool terminalOnly = false,
    String? from,
    String? to,
  }) {
    optionCalls.add((
      status: status,
      terminalOnly: terminalOnly,
      from: from,
      to: to,
    ));
    if (terminalOnly) {
      return Future.value(
        const CorrectionQueueFilterOptions(
          branches: {'done-branch': 'Done scope branch'},
          departments: {'done-department': 'Done scope department'},
          designations: {'done-designation': 'Done scope designation'},
        ),
      );
    }
    return pendingOptions.future;
  }
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => const BranchPage(
    items: [Branch(id: 'br-1', name: 'Mohali')],
    page: 1,
    limit: 100,
    total: 1,
  );
}

AppState _state({String role = 'user'}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: role, name: 'Boss'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(
  Widget page, {
  String role = 'user',
  _FakeApi? api,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<AttendanceApi>.value(value: api ?? _FakeApi()),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: page,
    ),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1023, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

// Let the async fetch (didChangeDependencies → correctionById/queue/myCorrections) settle.
// Timed pumps — NEVER pumpAndSettle (BrandLoadingView carries a repeating animation).
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  await tester.pump(const Duration(milliseconds: 60));
}

void _expectExactFooter({
  required int pages,
  required int records,
  int page = 1,
}) {
  expect(find.byType(AppTablePaginationFooter), findsOneWidget);
  expect(find.text('Total pages: $pages | Records: $records'), findsOneWidget);
  expect(find.text('Page $page'), findsOneWidget);
  for (final tooltip in const [
    'First page',
    'Previous page',
    'Next page',
    'Last page',
  ]) {
    expect(find.byTooltip(tooltip), findsOneWidget);
  }
}

void main() {
  testWidgets(
    'detail: a 404 → "Request not available" (the deep-link safety net)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const CorrectionDetailPage(id: 'gone'),
          api: _FakeApi(
            detailError: DioException(
              requestOptions: RequestOptions(path: '/x'),
              response: Response(
                requestOptions: RequestOptions(path: '/x'),
                statusCode: 404,
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Request not available'), findsOneWidget);
    },
  );

  testWidgets('detail: admin + branch_approved → Apply/Reject actions', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const CorrectionDetailPage(id: 'c-1'),
        role: 'admin',
        api: _FakeApi(
          detail: _corr(status: 'branch_approved', employeeName: 'Ravi'),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Apply'), findsOneWidget);
    expect(find.text('Reject'), findsOneWidget);
  });

  testWidgets(
    'detail: employee + applied (terminal) → read-only, no action buttons',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const CorrectionDetailPage(id: 'c-1'),
          role: 'user',
          api: _FakeApi(detail: _corr(status: 'applied')),
        ),
      );
      await _settle(tester);
      expect(find.text('Apply'), findsNothing);
      expect(find.text('Reject'), findsNothing);
      expect(find.text('Approve'), findsNothing);
    },
  );

  testWidgets('queue: empty → the three tabs + the pending empty state', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const PendingCorrectionsQueuePage(),
        role: 'admin',
        api: _FakeApi(queue: const []),
      ),
    );
    await _settle(tester);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('Awaiting company'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('No pending requests'), findsOneWidget);
  });

  testWidgets('queue compact layout owns one filter FAB', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrap(
        const PendingCorrectionsQueuePage(),
        role: 'admin',
        api: _FakeApi(queue: const []),
      ),
    );
    await _settle(tester);

    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.textContaining('Filters'), findsNothing);
  });

  testWidgets(
    'queue exposes the exact compact filter set/order and only Done adds Status',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(queue: const []),
        ),
      );
      await _settle(tester);

      FilterFab fab() => tester.widget<FilterFab>(find.byType(FilterFab));
      expect(fab().filters.map((filter) => filter.label).toList(), const [
        'Branch',
        'Department',
        'Designation',
        'Date',
        'Reason category',
      ]);
      expect(
        find.widgetWithText(
          TextField,
          'Search employee code, name or reason...',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(fab().filters.map((filter) => filter.label).toList(), const [
        'Branch',
        'Department',
        'Designation',
        'Date',
        'Reason category',
        'Status',
      ]);

      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(key: ValueKey('manager-compact')),
          role: 'manager',
          api: _FakeApi(queue: const []),
        ),
      );
      await _settle(tester);
      expect(fab().filters.map((filter) => filter.label).toList(), const [
        'Department',
        'Designation',
        'Date',
        'Reason category',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue desktop funnels are attached only to matching atomic headers',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(queue: const []),
        ),
      );
      await _settle(tester);

      AppPagedDataTable<Correction> table() =>
          tester.widget<AppPagedDataTable<Correction>>(
            find.byType(AppPagedDataTable<Correction>),
          );
      expect(
        table().columnFilters.map(
          (index, filter) => MapEntry(index, filter.label),
        ),
        const {
          2: 'Branch',
          3: 'Department',
          4: 'Designation',
          5: 'Date',
          7: 'Reason category',
        },
      );
      expect(table().columnFilters.containsKey(6), isFalse);

      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(
        table().columnFilters.map(
          (index, filter) => MapEntry(index, filter.label),
        ),
        const {
          2: 'Branch',
          3: 'Department',
          4: 'Designation',
          5: 'Date',
          6: 'Status',
          7: 'Reason category',
        },
      );

      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(key: ValueKey('manager-desktop')),
          role: 'manager',
          api: _FakeApi(queue: const []),
        ),
      );
      await _settle(tester);
      expect(
        table().columnFilters.map(
          (index, filter) => MapEntry(index, filter.label),
        ),
        const {
          3: 'Department',
          4: 'Designation',
          5: 'Date',
          7: 'Reason category',
        },
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue compact filters use authoritative catalogs and map exact scope to page-one requests',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _FakeApi(
        queue: [
          _corr(
            id: 'target-pending',
            status: 'pending',
            branchId: 'br-2',
            branchName: 'Delhi',
            departmentName: 'Operations',
            designationName: 'Manager',
            employeeCode: 'EMP-900',
            employeeName: 'Filter Target',
            reason: 'Traffic delayed the punch',
            reasonCategory: 'wrong_time',
          ),
          _corr(
            id: 'target-applied',
            status: 'applied',
            branchId: 'br-2',
            branchName: 'Delhi',
            departmentName: 'Operations',
            designationName: 'Manager',
            employeeCode: 'EMP-900',
            employeeName: 'Applied Filter Target',
            reason: 'Traffic delayed the punch',
            reasonCategory: 'wrong_time',
          ),
          _corr(
            id: 'other-pending',
            status: 'pending',
            employeeCode: 'EMP-100',
            employeeName: 'Other Employee',
            reasonCategory: 'forgot_punch',
          ),
        ],
      );
      await tester.pumpWidget(
        _wrap(const PendingCorrectionsQueuePage(), role: 'admin', api: api),
      );
      await _settle(tester);

      var fab = tester.widget<FilterFab>(find.byType(FilterFab));
      List<String> optionLabels(String label) => fab.filters
          .singleWhere((filter) => filter.label == label)
          .options
          .map((option) => option.label)
          .toList();
      expect(optionLabels('Branch'), contains('Chandigarh'));
      expect(optionLabels('Department'), contains('Legal'));
      expect(optionLabels('Designation'), contains('Director'));

      fab.filters
          .singleWhere((filter) => filter.label == 'Branch')
          .onChanged('br-2');
      fab.filters
          .singleWhere((filter) => filter.label == 'Department')
          .onChanged('dept-ops');
      fab.filters
          .singleWhere((filter) => filter.label == 'Designation')
          .onChanged('desig-manager');
      fab.filters
          .singleWhere((filter) => filter.label == 'Reason category')
          .onChanged('wrong_time');
      await tester.enterText(
        find.widgetWithText(
          TextField,
          'Search employee code, name or reason...',
        ),
        'EMP-900',
      );
      await tester.pump(const Duration(milliseconds: 320));
      await _settle(tester);

      final pendingRequest = api.queueCalls
          .where((call) => call.status == 'pending' && call.limit == 50)
          .last;
      final now = DateTime.now();
      expect(pendingRequest.branchId, 'br-2');
      expect(pendingRequest.departmentId, 'dept-ops');
      expect(pendingRequest.designationId, 'desig-manager');
      expect(pendingRequest.reasonCategory, 'wrong_time');
      expect(pendingRequest.search, 'EMP-900');
      expect(pendingRequest.page, 1);
      expect(pendingRequest.limit, 50);
      expect(
        pendingRequest.from,
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-01',
      );
      expect(
        pendingRequest.to,
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
      );
      expect(find.text('Filter Target'), findsOneWidget);
      expect(find.text('Other Employee'), findsNothing);

      await tester.tap(find.text('Done'));
      await _settle(tester);
      fab = tester.widget<FilterFab>(find.byType(FilterFab));
      fab.filters
          .singleWhere((filter) => filter.label == 'Status')
          .onChanged('applied');
      await _settle(tester);
      final appliedRequest = api.queueCalls
          .where((call) => call.status == 'applied' && call.limit == 50)
          .last;
      expect(appliedRequest.terminalOnly, isFalse);
      expect(appliedRequest.branchId, 'br-2');
      expect(appliedRequest.departmentId, 'dept-ops');
      expect(appliedRequest.designationId, 'desig-manager');
      expect(appliedRequest.reasonCategory, 'wrong_time');
      expect(appliedRequest.search, 'EMP-900');
      expect(find.text('Applied Filter Target'), findsOneWidget);

      await tester.tap(find.text('Pending'));
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);
      fab = tester.widget<FilterFab>(find.byType(FilterFab));
      expect(
        fab.filters.singleWhere((filter) => filter.label == 'Status').value,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue filtered empty state clears every optional constraint and returns to the base empty state',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _FakeApi(queue: const []);
      await tester.pumpWidget(
        _wrap(const PendingCorrectionsQueuePage(), role: 'admin', api: api),
      );
      await _settle(tester);
      expect(find.text('No pending requests'), findsOneWidget);

      final fab = tester.widget<FilterFab>(find.byType(FilterFab));
      fab.filters
          .singleWhere((filter) => filter.label == 'Department')
          .onChanged('dept-legal');
      await _settle(tester);
      expect(find.text('No matching requests'), findsOneWidget);
      expect(find.text('Clear search and filters'), findsOneWidget);

      // The animated no-data block above the CTA can push it below the fold
      // at 900px — the empty state lives in a scrollable list, so bring the
      // action into view exactly like a real user scrolling to it.
      await tester.ensureVisible(find.text('Clear search and filters'));
      await tester.pump();
      await tester.tap(find.text('Clear search and filters'));
      await _settle(tester);
      expect(find.text('No pending requests'), findsOneWidget);
      final clearedRequest = api.queueCalls
          .where((call) => call.status == 'pending' && call.limit == 50)
          .last;
      expect(clearedRequest.branchId, isNull);
      expect(clearedRequest.departmentId, isNull);
      expect(clearedRequest.designationId, isNull);
      expect(clearedRequest.reasonCategory, isNull);
      expect(clearedRequest.search, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue ignores a stale filter-option response after a tab change',
    (tester) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _StaleOptionsApi();
      await tester.pumpWidget(
        _wrap(const PendingCorrectionsQueuePage(), role: 'admin', api: api),
      );
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);

      List<String> branchLabels() => tester
          .widget<FilterFab>(find.byType(FilterFab))
          .filters
          .singleWhere((filter) => filter.label == 'Branch')
          .options
          .map((option) => option.label)
          .toList();
      expect(branchLabels(), const ['Done scope branch']);

      api.pendingOptions.complete(
        const CorrectionQueueFilterOptions(
          branches: {'stale-branch': 'Stale pending branch'},
          departments: {'stale-department': 'Stale pending department'},
          designations: {'stale-designation': 'Stale pending designation'},
        ),
      );
      await _settle(tester);
      expect(branchLabels(), const ['Done scope branch']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue is overflow-safe at the full width/theme matrix and switches to the table at 1024',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final width in [
          320.0,
          360.0,
          390.0,
          768.0,
          1023.0,
          1024.0,
          1440.0,
        ]) {
          tester.view.physicalSize = Size(width, 900);
          await tester.pumpWidget(
            _wrap(
              const PendingCorrectionsQueuePage(),
              role: 'admin',
              themeMode: mode,
              api: _FakeApi(
                queue: [
                  _corr(
                    id: 'boundary-$width-$mode',
                    status: 'pending',
                    employeeName: 'Boundary Employee',
                  ),
                ],
              ),
            ),
          );
          await _settle(tester);
          await tester.pump(const Duration(milliseconds: 300));

          expect(find.text('Boundary Employee'), findsOneWidget);
          expect(
            find.byType(AppPagedDataTable<Correction>),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          expect(
            find.byType(DataTable),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          expect(
            find.byType(FilterFab).hitTestable(),
            width < 1024 ? findsOneWidget : findsNothing,
          );
          final titleContext = tester.element(find.text('Correction requests'));
          expect(
            Theme.of(titleContext).brightness,
            mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'queue Pending and Done both use exact 50-row AppPagedDataTable footers',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final rows = [
        for (var i = 0; i < 51; i++)
          _corr(
            id: 'pending-$i',
            status: 'pending',
            employeeName: 'Pending Employee $i',
          ),
        _corr(
          id: 'applied-1',
          status: 'applied',
          employeeName: 'Applied Employee',
        ),
        _corr(
          id: 'branch-rejected-1',
          status: 'branch_rejected',
          employeeName: 'Branch Rejected Employee',
        ),
        _corr(
          id: 'company-rejected-1',
          status: 'company_rejected',
          employeeName: 'Company Rejected Employee',
        ),
        _corr(
          id: 'awaiting-1',
          status: 'branch_approved',
          employeeName: 'Awaiting Company Employee',
        ),
      ];
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(queue: rows),
        ),
      );
      await _settle(tester);

      expect(find.byType(AppPagedDataTable<Correction>), findsOneWidget);
      _expectExactFooter(pages: 2, records: 51);

      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(find.byType(AppPagedDataTable<Correction>), findsOneWidget);
      _expectExactFooter(pages: 1, records: 3);
      expect(find.text('Applied Employee'), findsOneWidget);
      expect(find.text('Branch Rejected Employee'), findsOneWidget);
      expect(find.text('Company Rejected Employee'), findsOneWidget);
      expect(find.text('Awaiting Company Employee'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue Done keeps the exact 1/0 footer when no terminal rows match',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(
            queue: [
              _corr(
                id: 'awaiting-only',
                status: 'branch_approved',
                employeeName: 'Awaiting Only Employee',
              ),
            ],
          ),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);

      expect(find.byType(AppPagedDataTable<Correction>), findsOneWidget);
      _expectExactFooter(pages: 1, records: 0);
      expect(find.text('Awaiting Only Employee'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'queue D4: a pending row + select-all → tier-scoped "Branch-approve N" bulk button',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(
            queue: [_corr(id: 'c-1', status: 'pending', employeeName: 'Ravi')],
          ),
        ),
      );
      await _settle(tester);
      // The select-all-on-page affordance is present on the actionable Pending tab.
      expect(find.text('Select all on this page'), findsOneWidget);
      // Tick select-all → the bulk button reads the tier-scoped "Branch-approve N" (NOT a generic
      // approve), proving the Pending tier maps to branch-decision (R10).
      await tester.tap(find.byType(Checkbox).first);
      await _settle(tester);
      expect(find.textContaining('Branch-approve 1'), findsOneWidget);
      expect(find.textContaining('Reject 1'), findsOneWidget);
    },
  );

  testWidgets(
    'queue D4: the awaiting-company tier bulk reads "Apply N" (irreversible), never "Branch-approve"',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(
            queue: [
              _corr(id: 'c-2', status: 'branch_approved', employeeName: 'Sita'),
            ],
          ),
        ),
      );
      await _settle(tester);
      // Switch to the Awaiting company tab.
      await tester.tap(find.text('Awaiting company'));
      await _settle(tester);
      await tester.tap(find.byType(Checkbox).first);
      await _settle(tester);
      expect(find.textContaining('Apply 1'), findsOneWidget);
      expect(find.textContaining('Branch-approve'), findsNothing);
    },
  );

  testWidgets(
    'queue D5: a row renders the reason-category chip + the rolling-7d pattern flag',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(
            queue: [
              _corr(
                id: 'c-3',
                status: 'pending',
                employeeName: 'Ravi',
                reasonCategory: 'forgot_punch',
                patternWeekCount: 3,
              ),
            ],
          ),
        ),
      );
      await _settle(tester);
      // The category chip uses the shared label map (key 'forgot_punch' → 'Forgot to punch').
      expect(find.textContaining('Forgot to punch'), findsWidgets);
      // The amber pattern flag (server rolling-7d count > 1).
      expect(find.textContaining('3 corrections this week'), findsOneWidget);
    },
  );

  testWidgets(
    'queue D5: a LEGACY row (null reason_category) renders as the "Other" chip + its free-text',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const PendingCorrectionsQueuePage(),
          role: 'admin',
          api: _FakeApi(
            queue: [
              _corr(
                id: 'c-4',
                status: 'pending',
                employeeName: 'Ravi',
                reason: 'legacy free text reason',
                // reasonCategory omitted → null → treated as 'other'
              ),
            ],
          ),
        ),
      );
      await _settle(tester);
      expect(find.textContaining('Other'), findsWidgets);
      expect(find.textContaining('legacy free text reason'), findsOneWidget);
    },
  );

  testWidgets('history: a branch-rejected row shows the admin note', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const MyCorrectionsHistoryPage(),
        role: 'user',
        api: _FakeApi(
          mine: MyCorrections(
            corrections: [
              _corr(
                status: 'branch_rejected',
                branchNote: 'wrong time, fix it',
              ),
            ],
            cap: const CorrectionCap(used: 1, max: 5),
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('wrong time, fix it'), findsOneWidget);
  });

  testWidgets('reject dialog renders the date + Cancel/Reject', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const Scaffold(body: CorrectionRejectDialog(date: '1 Jun 2026')),
      ),
    );
    await tester.pump();
    expect(find.text('Reject correction'), findsOneWidget);
    expect(find.text('1 Jun 2026'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
  });
}
