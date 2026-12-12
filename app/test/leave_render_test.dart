import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_balance.dart';
import 'package:anvatrix_crm/models/leave_request.dart';
import 'package:anvatrix_crm/models/notification_prefs.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/leave_balance_page.dart';
import 'package:anvatrix_crm/pages/app/leave_history_page.dart';
import 'package:anvatrix_crm/pages/app/leave_approval_page.dart';
import 'package:anvatrix_crm/pages/app/leave_detail_page.dart';

import 'support/hrms_visual_golden.dart';

// Render tests for the Day-63 leave screens (ZERO coverage before this file). Fake LeaveApi,
// no network — mirrors the Day-60 corrections_render_test harness 1:1 (the _wrap MultiProvider,
// the setSession AppState, the _DummyClient/_FakeLeaveApi pair, timed pump()). NEVER
// pumpAndSettle — BrandLoadingView carries a repeating animation that never settles.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

String _optionId(String prefix, String? value) =>
    '$prefix-${(value ?? '').trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-')}';

LeaveRequest _req({
  String id = 'lr-1',
  String userId = 'emp',
  String status = 'pending',
  String typeKey = 'CL',
  String typeName = 'Casual Leave',
  double totalDays = 1,
  bool isHalfDay = false,
  String? rejectedReason,
  String? employeeName,
  String? employeeCode,
  String? branchName,
  String? departmentName,
  String? designationName,
  String? reason,
}) => LeaveRequest.fromJson({
  'id': id,
  'user_id': userId,
  'leave_type_id': 'lt-$typeKey',
  'leave_type_key': typeKey,
  'leave_type_name': typeName,
  'status': status,
  'total_days': totalDays.toString(),
  'from_date': '2026-06-12',
  'to_date': '2026-06-12',
  'is_half_day': isHalfDay,
  'reason': reason,
  'rejected_reason': rejectedReason,
  'employee_name': employeeName,
  'employee_code': employeeCode,
  'branch_name': branchName,
  'department_name': departmentName,
  'designation_name': designationName,
  'created_at': '2026-06-10T10:00:00Z',
});

LeaveBalance _bal({
  String key = 'CL',
  String name = 'Casual Leave',
  String pattern = 'annual',
  String? gender,
  double available = 12,
}) => LeaveBalance.fromJson({
  'leave_type_id': 'lt-$key',
  'key': key,
  'name': name,
  'accrual_pattern': pattern,
  'gender_restriction': gender,
  'default_annual_quota': '12',
  'accrued': '12',
  'used': '0',
  'available': available.toString(),
});

class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi({
    this.mine = const [],
    this.balances = const [],
    this.detail,
    this.detailError,
    this.selfId,
  }) : super(_DummyClient());

  final List<LeaveRequest> mine;
  final List<LeaveBalance> balances;
  final LeaveRequest? detail;
  final Object? detailError;
  final List<Map<String, Object?>> queueCalls = [];
  final List<Map<String, Object?>> filterOptionCalls = [];

  /// The viewer's own user id — the queue excludes these SERVER-side (Day-3 `exclude_self`), so the
  /// fake models that exclusion here (the page no longer client-filters own rows).
  final String? selfId;

  @override
  Future<List<LeaveRequest>> myRequests({
    String? status,
    String? branchId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
  }) async => mine;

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
  }) async {
    final rows = mine.where((request) {
      if (status != null && request.status != status) return false;
      if (leaveTypeId != null && request.leaveTypeId != leaveTypeId) {
        return false;
      }
      if (isHalfDay != null && request.isHalfDay != isHalfDay) return false;
      return true;
    }).toList();
    final start = (page - 1) * limit;
    if (start >= rows.length) {
      return PagedResult<LeaveRequest>(const [], rows.length);
    }
    final end = (start + limit).clamp(0, rows.length);
    return PagedResult<LeaveRequest>(rows.sublist(start, end), rows.length);
  }

  // Mirrors the production queue: exclude_self, one exact status, or the server-side terminal
  // union. Filtering happens before paging so Done totals remain exact.
  @override
  Future<PagedResult<LeaveRequest>> queue({
    required int page,
    required int limit,
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
    String? empCode,
    String? name,
  }) async {
    queueCalls.add({
      'page': page,
      'limit': limit,
      'status': status,
      'terminalOnly': terminalOnly,
      'branchId': branchId,
      'departmentId': departmentId,
      'designationId': designationId,
      'from': from,
      'to': to,
      'leaveTypeId': leaveTypeId,
      'isHalfDay': isHalfDay,
      'search': search,
      'empCode': empCode,
      'name': name,
    });
    final codeNeedle = empCode?.trim().toLowerCase() ?? '';
    final nameNeedle = name?.trim().toLowerCase() ?? '';
    final rows = mine.where((r) {
      if (selfId != null && r.userId == selfId) return false; // exclude_self
      if (status != null && r.status != status) return false;
      // Per-column identity funnels — contains on ONE column each, like the server.
      if (codeNeedle.isNotEmpty &&
          !(r.employeeCode ?? '').toLowerCase().contains(codeNeedle)) {
        return false;
      }
      if (nameNeedle.isNotEmpty &&
          !(r.employeeName ?? '').toLowerCase().contains(nameNeedle)) {
        return false;
      }
      if (branchId != null && branchId != _optionId('branch', r.branchName)) {
        return false;
      }
      if (departmentId != null &&
          departmentId != _optionId('department', r.departmentName)) {
        return false;
      }
      if (designationId != null &&
          designationId != _optionId('designation', r.designationName)) {
        return false;
      }
      if (leaveTypeId != null && r.leaveTypeId != leaveTypeId) return false;
      if (isHalfDay != null && r.isHalfDay != isHalfDay) return false;
      if (terminalOnly &&
          !const {
            'approved',
            'rejected',
            'cancelled',
            'withdrawn',
          }.contains(r.status)) {
        return false;
      }
      return true;
    }).toList();
    final start = (page - 1) * limit;
    if (start >= rows.length) {
      return PagedResult<LeaveRequest>(const [], rows.length);
    }
    final end = (start + limit).clamp(0, rows.length);
    return PagedResult<LeaveRequest>(rows.sublist(start, end), rows.length);
  }

  @override
  Future<Map<String, String>> requestFilterOptions({
    String? from,
    String? to,
  }) async => {
    for (final balance in balances) balance.leaveTypeId: balance.name,
    for (final request in mine) request.leaveTypeId: request.leaveTypeName,
  };

  @override
  Future<LeaveRequestFilterOptions> approvalFilterOptions({
    String? status,
    bool terminalOnly = false,
    bool excludeSelf = true,
    String? from,
    String? to,
  }) async {
    filterOptionCalls.add({
      'status': status,
      'terminalOnly': terminalOnly,
      'excludeSelf': excludeSelf,
      'from': from,
      'to': to,
    });
    final scoped = mine.where((request) {
      if (excludeSelf && selfId != null && request.userId == selfId) {
        return false;
      }
      if (status != null && request.status != status) return false;
      if (terminalOnly && !request.isTerminal) return false;
      return true;
    }).toList();
    return LeaveRequestFilterOptions(
      branches: {
        for (final request in scoped)
          if ((request.branchName ?? '').trim().isNotEmpty)
            _optionId('branch', request.branchName): request.branchName!,
      },
      departments: {
        for (final request in scoped)
          if ((request.departmentName ?? '').trim().isNotEmpty)
            _optionId('department', request.departmentName):
                request.departmentName!,
      },
      designations: {
        for (final request in scoped)
          if ((request.designationName ?? '').trim().isNotEmpty)
            _optionId('designation', request.designationName):
                request.designationName!,
      },
      leaveTypes: {
        for (final request in scoped)
          request.leaveTypeId: request.leaveTypeName,
      },
    );
  }

  @override
  Future<LeaveBulkResult> bulkDecide({
    required List<String> ids,
    required bool approve,
    String? note,
  }) async {
    return LeaveBulkResult(
      ok: ids.length,
      failed: 0,
      rows: [
        for (final id in ids)
          LeaveBulkRow(
            id: id,
            ok: true,
            status: approve ? 'approved' : 'rejected',
          ),
      ],
    );
  }

  @override
  Future<LeaveRequest> requestById(String id) async {
    if (detailError != null) throw detailError!;
    return detail!;
  }

  @override
  Future<List<LeaveBalance>> balance() async => balances;

  @override
  Future<String> decide(
    String id, {
    required bool approve,
    String? note,
  }) async => approve ? 'approved' : 'rejected';

  @override
  Future<String> cancel(String id) async => 'withdrawn';
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => const BranchPage(items: [], page: 1, limit: 100, total: 0);
}

AppState _state({String userId = 'me', String role = 'user'}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: userId, tenantId: 't1', role: role, name: 'Boss'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(
  Widget page, {
  String userId = 'me',
  String role = 'user',
  required _FakeLeaveApi api,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state(userId: userId, role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<LeaveApi>.value(value: api),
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
      home: HrmsClayScope(child: page),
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

// Let the async fetch (didChangeDependencies → myRequests/requestById/balance) settle.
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
  setUpAll(loadHrmsVisualFonts);

  // 1 ─ pure model unit tests: NUMERIC strings must survive (a 0.5 half-day must not floor to 0).
  group('model parsing (NUMERIC-string fidelity)', () {
    test('LeaveRequest.fromJson — a 0.50 half-day survives as 0.5', () {
      final r = LeaveRequest.fromJson({
        'id': 'x',
        'total_days': '0.50',
        'is_half_day': true,
        'status': 'pending',
        'from_date': '2026-06-12',
        'to_date': '2026-06-12',
      });
      expect(r.totalDays, 0.5);
      expect(r.isHalfDay, isTrue);
      expect(r.status, 'pending');
    });

    test('LeaveBalance.fromJson — "5.50" available survives as 5.5', () {
      final b = LeaveBalance.fromJson({
        'key': 'CL',
        'name': 'Casual Leave',
        'available': '5.50',
        'accrued': '6.00',
        'used': '0.50',
      });
      expect(b.available, 5.5);
      expect(b.accrued, 6.0);
      expect(b.used, 0.5);
    });
  });

  // 2 ─ balance page renders the CL card AND surfaces the gender-restricted ML row (muted + note).
  testWidgets('balance: CL card + gender-restricted ML row with its note', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveBalancePage(),
        api: _FakeLeaveApi(
          balances: [
            _bal(key: 'CL', name: 'Casual Leave', available: 12),
            _bal(
              key: 'ML',
              name: 'Maternity Leave',
              gender: 'female',
              available: 0,
            ),
          ],
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('CL'), findsOneWidget);
    expect(find.text('Casual Leave'), findsOneWidget);
    // The restricted ML type is STILL shown (not hidden on the balance page) with its
    // "becomes available once your gender is recorded" note.
    expect(find.text('Maternity Leave'), findsOneWidget);
    expect(find.textContaining('gender is recorded'), findsOneWidget);
  });

  // 2b ─ the approved W4 qualifier restored after B-3 removed the header slot it
  // used to live in. It is verified TRUE: the balance query is driven by
  // employee_leave_assignments (leave.js:700-703), so a type nobody assigned you
  // is ABSENT rather than shown as zero — which a reader would otherwise take for
  // a lost entitlement. The separator is a middot, the file's convention; the old
  // discarded subtitle used a pipe.
  testWidgets('balance: says an unassigned type simply does not appear', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveBalancePage(),
        api: _FakeLeaveApi(
          balances: [
            _bal(key: 'CL', name: 'Casual Leave', available: 12),
            _bal(key: 'EL', name: 'Earned Leave', available: 5),
          ],
        ),
      ),
    );
    await _settle(tester);
    expect(
      find.text('A type you have not been given does not appear.'),
      findsOneWidget,
    );
    expect(find.textContaining('Current financial year · 2 leave types'), findsOneWidget);
    expect(find.textContaining('|'), findsNothing); // middot, never a pipe
    expect(tester.takeException(), isNull);
  });

  // 3b ─ the history balance strip says what it counts. TRUE per leave.js:16-17:
  // `used` increments on APPROVE and closing is GENERATED from it
  // (migrate-leave-tables.sql:74), so approved FUTURE leave is already deducted
  // while a pending request is not. An approver or employee reading a balance
  // without that has no way to know which of their requests it reflects.
  testWidgets('history: the balance strip says pending is not counted', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveHistoryPage(),
        api: _FakeLeaveApi(
          balances: [_bal(key: 'CL', name: 'Casual Leave', available: 12)],
        ),
      ),
    );
    await _settle(tester);
    expect(
      find.textContaining('approved for future dates is included'),
      findsOneWidget,
    );
    expect(find.textContaining('still pending are not'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 3 ─ history renders the rows + the Apply button + the rejected row's admin note.
  testWidgets('history: rows + Apply button + rejected admin note', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveHistoryPage(),
        api: _FakeLeaveApi(
          mine: [
            _req(
              id: 'lr-ok',
              status: 'approved',
              typeName: 'Casual Leave',
              employeeName: 'Boss',
            ),
            _req(
              id: 'lr-no',
              status: 'rejected',
              typeName: 'Sick Leave',
              rejectedReason: 'No cover that week',
              employeeName: 'Boss',
            ),
          ],
          balances: [_bal()],
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Apply for leave'), findsOneWidget);
    expect(find.text('Casual Leave'), findsOneWidget);
    expect(find.text('Sick Leave'), findsOneWidget);
    expect(find.textContaining('No cover that week'), findsOneWidget);
  });

  testWidgets(
    'history switches cards at 1023 to an honest paged table at 1024 in light and dark',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final width in [1023.0, 1024.0]) {
          tester.view.physicalSize = Size(width, 900);
          await tester.pumpWidget(
            _wrap(
              const LeaveHistoryPage(),
              themeMode: mode,
              api: _FakeLeaveApi(
                mine: [
                  _req(
                    id: 'history-$width-$mode',
                    status: 'approved',
                    typeName: 'Boundary Leave',
                  ),
                ],
                balances: [_bal()],
              ),
            ),
          );
          await _settle(tester);

          expect(find.text('Boundary Leave'), findsOneWidget);
          expect(
            find.byType(AppPagedDataTable<LeaveRequest>),
            width == 1024 ? findsOneWidget : findsNothing,
          );
          expect(
            find.byType(DataTable),
            width == 1024 ? findsOneWidget : findsNothing,
          );
          expect(
            find.byType(AppTablePaginationFooter),
            width == 1024 ? findsOneWidget : findsNothing,
          );
          if (width == 1024) {
            expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
            expect(find.byTooltip('Leave type filter'), findsOneWidget);
            expect(find.byTooltip('From date filter'), findsOneWidget);
            expect(find.byTooltip('Half day filter'), findsOneWidget);
            expect(find.byTooltip('Status filter'), findsOneWidget);
          }
          expect(
            Theme.of(tester.element(find.text('My leave'))).brightness,
            mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  // 4 ─ Day-3: the queue DROPS the manager's own row SERVER-side (exclude_self), so the page renders
  // only the employee row with its Approve/Reject. The fake models the server exclusion via selfId.
  testWidgets(
    "queue: manager's own row is excluded server-side; emp row is actionable",
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const LeaveApprovalPage(),
          userId: 'mgr',
          role: 'admin',
          api: _FakeLeaveApi(
            selfId: 'mgr',
            mine: [
              _req(id: 'own', userId: 'mgr', employeeName: 'The Manager'),
              _req(id: 'theirs', userId: 'emp', employeeName: 'An Employee'),
            ],
          ),
        ),
      );
      await _settle(tester);
      // Only the employee's row survives → exactly one Approve / one Reject.
      expect(find.text('Approve'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);
      // The employee row is shown; the manager's own row is dropped by the server.
      expect(find.text('An Employee'), findsOneWidget);
      expect(find.text('The Manager'), findsNothing);
    },
  );

  testWidgets(
    'approval owns one compact FilterFab and atomic desktop headers across the responsive matrix',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
          tester.view.physicalSize = Size(width, 1000);
          await tester.pumpWidget(
            _wrap(
              const LeaveApprovalPage(),
              userId: 'mgr',
              role: 'admin',
              themeMode: mode,
              api: _FakeLeaveApi(
                selfId: 'mgr',
                mine: [
                  _req(
                    id: 'approval-$width-$mode',
                    userId: 'employee',
                    employeeName: 'Boundary Approver Row',
                  ),
                ],
              ),
            ),
          );
          await _settle(tester);
          await tester.pump(const Duration(milliseconds: 400));

          expect(find.text('Boundary Approver Row'), findsOneWidget);
          expect(
            find.byType(AppPagedDataTable<LeaveRequest>),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          expect(
            find.byType(DataTable),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          if (width < 1024) {
            expect(find.byType(FilterFab), findsOneWidget);
            final fab = tester.widget<FilterFab>(find.byType(FilterFab));
            expect(
              fab.filters.map((filter) => filter.label),
              orderedEquals(const [
                'Branch',
                'Department',
                'Designation',
                'Leave type',
                'From date',
                'Half day',
              ]),
            );
          } else {
            expect(find.byType(FilterFab), findsNothing);
            final table = tester.widget<AppPagedDataTable<LeaveRequest>>(
              find.byType(AppPagedDataTable<LeaveRequest>),
            );
            expect(table.columnFilters.keys, orderedEquals([2, 3, 4, 5, 6, 9]));
            expect(find.byTooltip('Status filter'), findsNothing);
          }
          expect(
            Theme.of(tester.element(find.text('Leave requests'))).brightness,
            mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'approval Pending and Done both use exact 50-row AppPagedDataTable footers',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final rows = [
        for (var i = 0; i < 51; i++)
          _req(
            id: 'pending-$i',
            userId: 'employee-$i',
            employeeName: 'Pending Employee $i',
          ),
        _req(
          id: 'approved-1',
          userId: 'approved-employee',
          status: 'approved',
          employeeName: 'Approved Leave Employee',
        ),
        _req(
          id: 'rejected-1',
          userId: 'rejected-employee',
          status: 'rejected',
          employeeName: 'Rejected Leave Employee',
        ),
        _req(
          id: 'cancelled-1',
          userId: 'cancelled-employee',
          status: 'cancelled',
          employeeName: 'Cancelled Leave Employee',
        ),
        _req(
          id: 'withdrawn-1',
          userId: 'withdrawn-employee',
          status: 'withdrawn',
          employeeName: 'Withdrawn Leave Employee',
        ),
      ];
      await tester.pumpWidget(
        _wrap(
          const LeaveApprovalPage(),
          userId: 'mgr',
          role: 'admin',
          api: _FakeLeaveApi(selfId: 'mgr', mine: rows),
        ),
      );
      await _settle(tester);

      expect(find.byType(AppPagedDataTable<LeaveRequest>), findsOneWidget);
      _expectExactFooter(pages: 2, records: 51);

      await tester.tap(find.text('Done'));
      await _settle(tester);
      expect(find.byType(AppPagedDataTable<LeaveRequest>), findsOneWidget);
      _expectExactFooter(pages: 1, records: 4);
      expect(find.text('Approved Leave Employee'), findsOneWidget);
      expect(find.text('Rejected Leave Employee'), findsOneWidget);
      expect(find.text('Cancelled Leave Employee'), findsOneWidget);
      expect(find.text('Withdrawn Leave Employee'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'approval registry filters share exact desktop columns and reset server paging',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final rows = [
        for (var i = 0; i < 51; i++)
          _req(
            id: 'pending-filter-$i',
            userId: 'employee-$i',
            employeeName: 'Pending Filter Employee $i',
            employeeCode: 'EMP$i',
            branchName: 'Mohali',
            departmentName: 'Sales',
            designationName: 'Executive',
            reason: 'Policy request',
          ),
        _req(
          id: 'done-filter',
          userId: 'done-employee',
          status: 'rejected',
          employeeName: 'Done Filter Employee',
          employeeCode: 'DONE1',
          branchName: 'Mohali',
          departmentName: 'Sales',
          designationName: 'Executive',
          reason: 'Policy request',
        ),
      ];
      final api = _FakeLeaveApi(selfId: 'mgr', mine: rows);
      await tester.pumpWidget(
        _wrap(
          const LeaveApprovalPage(),
          userId: 'mgr',
          role: 'admin',
          api: api,
        ),
      );
      await _settle(tester);

      await tester.tap(find.byTooltip('Next page'));
      await _settle(tester);
      expect(api.queueCalls.last['page'], 2);

      var table = tester.widget<AppPagedDataTable<LeaveRequest>>(
        find.byType(AppPagedDataTable<LeaveRequest>),
      );
      final filters = table.columnFilters;
      expect(filters.keys, orderedEquals([2, 3, 4, 5, 6, 9]));
      filters[2]!.onChanged('branch-mohali');
      filters[3]!.onChanged('department-sales');
      filters[4]!.onChanged('designation-executive');
      filters[5]!.onChanged('lt-CL');
      filters[9]!.onChanged('false');
      await _settle(tester);

      expect(api.queueCalls.last, containsPair('page', 1));
      expect(api.queueCalls.last, containsPair('limit', 50));
      expect(api.queueCalls.last, containsPair('status', 'pending'));
      expect(api.queueCalls.last, containsPair('branchId', 'branch-mohali'));
      expect(
        api.queueCalls.last,
        containsPair('departmentId', 'department-sales'),
      );
      expect(
        api.queueCalls.last,
        containsPair('designationId', 'designation-executive'),
      );
      expect(api.queueCalls.last, containsPair('leaveTypeId', 'lt-CL'));
      expect(api.queueCalls.last, containsPair('isHalfDay', false));

      await tester.tap(find.text('Done'));
      await _settle(tester);
      table = tester.widget<AppPagedDataTable<LeaveRequest>>(
        find.byType(AppPagedDataTable<LeaveRequest>),
      );
      expect(table.columnFilters.keys, orderedEquals([2, 3, 4, 5, 6, 9, 12]));
      expect(find.byTooltip('Status filter'), findsOneWidget);
      table.columnFilters[12]!.onChanged('rejected');
      await _settle(tester);

      expect(api.queueCalls.last, containsPair('page', 1));
      expect(api.queueCalls.last, containsPair('status', 'rejected'));
      expect(api.queueCalls.last, containsPair('terminalOnly', true));
      expect(api.filterOptionCalls.last, containsPair('terminalOnly', true));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'approval compact Done adds Status to the same single FilterFab',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        _wrap(
          const LeaveApprovalPage(),
          userId: 'mgr',
          role: 'admin',
          api: _FakeLeaveApi(
            selfId: 'mgr',
            mine: [
              _req(
                status: 'approved',
                employeeName: 'Done Compact Employee',
                branchName: 'Mohali',
                departmentName: 'Sales',
                designationName: 'Executive',
              ),
            ],
          ),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);

      expect(find.byType(FilterFab), findsOneWidget);
      final fab = tester.widget<FilterFab>(find.byType(FilterFab));
      expect(
        fab.filters.map((filter) => filter.label),
        orderedEquals(const [
          'Branch',
          'Department',
          'Designation',
          'Leave type',
          'From date',
          'Half day',
          'Status',
        ]),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'approval filtered-empty clear restores the base scope and genuine empty stays plain',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _FakeLeaveApi(
        selfId: 'mgr',
        mine: [
          _req(
            userId: 'employee',
            employeeName: 'Restored Employee',
            branchName: 'Mohali',
            departmentName: 'Sales',
            designationName: 'Executive',
          ),
        ],
      );
      await tester.pumpWidget(
        _wrap(
          const LeaveApprovalPage(),
          userId: 'mgr',
          role: 'admin',
          api: api,
        ),
      );
      await _settle(tester);

      final fab = tester.widget<FilterFab>(find.byType(FilterFab));
      fab.filters
          .firstWhere((filter) => filter.label == 'Leave type')
          .onChanged('missing-leave-type');
      await _settle(tester);
      expect(find.text('No matching requests'), findsOneWidget);
      expect(find.text('Clear filters & search'), findsOneWidget);

      await tester.tap(find.text('Clear filters & search'));
      await _settle(tester);
      expect(find.text('Restored Employee'), findsOneWidget);
      expect(api.queueCalls.last['leaveTypeId'], isNull);

      await tester.pumpWidget(
        _wrap(
          const LeaveApprovalPage(key: ValueKey('genuine-empty-approval')),
          userId: 'mgr',
          role: 'admin',
          api: _FakeLeaveApi(selfId: 'mgr'),
        ),
      );
      await _settle(tester);
      expect(find.text('No pending requests'), findsOneWidget);
      expect(find.text('Clear filters & search'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'approval Done keeps the exact 1/0 footer when no terminal rows match',
    (tester) async {
      tester.view.physicalSize = const Size(1024, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        _wrap(
          const LeaveApprovalPage(),
          userId: 'mgr',
          role: 'admin',
          api: _FakeLeaveApi(
            selfId: 'mgr',
            mine: [
              _req(
                id: 'pending-only',
                userId: 'employee-1',
                employeeName: 'Pending Only Employee',
              ),
            ],
          ),
        ),
      );
      await _settle(tester);
      await tester.tap(find.text('Done'));
      await _settle(tester);

      expect(find.byType(AppPagedDataTable<LeaveRequest>), findsOneWidget);
      _expectExactFooter(pages: 1, records: 0);
      expect(find.text('Pending Only Employee'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  // 4b ─ Day-4: select-all on the Pending page reveals the bulk "Approve N" / "Reject N" buttons; the
  // count reflects the selected rows. (The actual bulk call goes through showAppConfirm → bulkDecide,
  // exercised at the api layer; here we assert the select-all → bulk-bar wiring renders.)
  testWidgets('queue: select-all shows bulk Approve N / Reject N', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveApprovalPage(),
        userId: 'mgr',
        role: 'admin',
        api: _FakeLeaveApi(
          selfId: 'mgr',
          mine: [
            _req(id: 'a', userId: 'e1', employeeName: 'Employee One'),
            _req(id: 'b', userId: 'e2', employeeName: 'Employee Two'),
          ],
        ),
      ),
    );
    await _settle(tester);
    // Both employee rows render (server returned 2; none excluded).
    expect(find.text('Employee One'), findsOneWidget);
    expect(find.text('Employee Two'), findsOneWidget);
    // The select-all affordance is present before any selection.
    expect(find.text('Select all on this page'), findsOneWidget);
    // Tick select-all (the bulk-bar checkbox is the first Checkbox in the tree).
    await tester.tap(find.byType(Checkbox).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Both rows selected → the bulk buttons read the count.
    expect(find.text('Approve 2'), findsOneWidget);
    expect(find.text('Reject 2'), findsOneWidget);
    expect(find.text('2 selected'), findsOneWidget);
  });

  // 4c ─ the balance consequence is stated in the bulk-approve CONFIRM, not as a
  // banner on the queue. Approving increments `used` (leave.js:995/1090) and
  // `closing` is GENERATED from it, so every approval debits a quota this screen
  // never displays. A persistent banner was tried and starved the list at 390px
  // (D-326); the confirm costs no height and cannot be scrolled past (D-338).
  testWidgets('queue: bulk approve confirm says the balance is debited', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveApprovalPage(),
        userId: 'mgr',
        api: _FakeLeaveApi(
          selfId: 'mgr',
          mine: [
            _req(id: 'lr-a', userId: 'e1', employeeName: 'Asha Rao'),
            _req(id: 'lr-b', userId: 'e2', employeeName: 'Ravi Kumar'),
          ],
        ),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byType(Checkbox).first);
    await _settle(tester);
    await tester.tap(find.text('Approve 2'));
    await _settle(tester);

    expect(find.textContaining('deducts the days'), findsOneWidget);
    expect(find.textContaining('queue does not show'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 5 ─ detail: an approver (not the requester) sees the type + Approve/Reject on a pending row.
  testWidgets('detail: approver + pending → type + Approve/Reject', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveDetailPage(id: 'lr-1'),
        userId: 'mgr',
        role: 'admin',
        api: _FakeLeaveApi(
          detail: _req(
            id: 'lr-1',
            userId: 'emp',
            typeName: 'Casual Leave',
            employeeName: 'An Employee',
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Approve'), findsOneWidget);
    expect(find.text('Reject'), findsOneWidget);
    // The leave type is surfaced (label row value; appears in the card subtitle + the Type row).
    expect(find.textContaining('Casual Leave'), findsWidgets);
  });

  // 6 ─ detail: a 404 → the "Request not available" empty state (the deep-link safety net).
  testWidgets('detail: a 404 → "Request not available"', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveDetailPage(id: 'gone'),
        userId: 'mgr',
        role: 'admin',
        api: _FakeLeaveApi(
          detailError: DioException(
            requestOptions: RequestOptions(path: '/'),
            response: Response(
              requestOptions: RequestOptions(path: '/'),
              statusCode: 404,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Request not available'), findsOneWidget);
  });

  // 7 ─ detail: the approved W4 withdrawal notice. It is true only of a PENDING
  // request — leave.js:1117-1136 withdraws without touching a balance, while the
  // approved branch (:1140-1153) re-credits `used`. So it rides the same
  // condition as the Withdraw button and must not appear beside Cancel.
  testWidgets('detail: owner + pending → Withdraw explains nothing was deducted', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveDetailPage(id: 'lr-1'),
        userId: 'emp',
        role: 'user',
        api: _FakeLeaveApi(detail: _req(id: 'lr-1', userId: 'emp')),
      ),
    );
    await _settle(tester);
    expect(find.text('Withdraw request'), findsOneWidget);
    expect(find.textContaining('Nothing was deducted'), findsOneWidget);
  });

  testWidgets('detail: owner + approved → Cancel, and no withdrawal notice', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveDetailPage(id: 'lr-1'),
        userId: 'emp',
        role: 'user',
        api: _FakeLeaveApi(
          detail: _req(id: 'lr-1', userId: 'emp', status: 'approved'),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Cancel leave'), findsOneWidget);
    expect(
      find.textContaining('Nothing was deducted'),
      findsNothing,
      reason: 'cancelling an approved request DOES re-credit the balance',
    );
  });

  // 8 ─ the "Leave updates" notification category covers both leave event_types (mirror of the
  // Day-59 correction-category guard).
  test(
    'kNotifCategories has a "Leave updates" entry covering both leave events',
    () {
      final ok = kNotifCategories.any(
        (c) =>
            c.label == 'Leave updates' &&
            c.events.contains('leave.leave_requested') &&
            c.events.contains('leave.leave_decided'),
      );
      expect(ok, isTrue);
    },
  );

  testWidgets('visual capture - leave approval bulk band at 768 light', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(768, 1024), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _wrap(
            const LeaveApprovalPage(),
            userId: 'mgr',
            role: 'admin',
            themeMode: ThemeMode.light,
            api: _FakeLeaveApi(
              selfId: 'mgr',
              mine: [
                _req(id: 'a', userId: 'e1', employeeName: 'Employee One'),
                _req(id: 'b', userId: 'e2', employeeName: 'Employee Two'),
              ],
            ),
          ),
        ),
      );
      await _settle(tester);
      final selectAll = find.byType(Checkbox).first;
      await tester.ensureVisible(selectAll);
      await tester.tap(selectAll);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Employee One'), findsOneWidget);
      expect(find.text('Employee Two'), findsOneWidget);
      expect(find.text('Approve 2'), findsOneWidget);
      expect(find.text('Reject 2'), findsOneWidget);
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.textContaining('Filters'), findsNothing);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/leave-approval-768-light-bulk-selected.png',
        ),
      );
    });
  });
}
