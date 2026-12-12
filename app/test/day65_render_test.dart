import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/leave_balance_summary_page.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/app_table_header_text_filter.dart';

// Day-65 Sprint-13 close: the ADMIN LeaveBalanceSummaryPage (/v1/leave/balance/summary) + the
// new AttendanceSummary.absent_days parse. Locks the report's happy render (admin, employees ×
// types, FY header) and its no_branch_assigned empty state (manager with no branch).
//
// Mirrors day64_render_test / leave_render_test 1:1: a _DummyClient extends ApiClient(AppState()),
// fake …Api subclasses, a _wrap MultiProvider with setSession, timed _settle() pumps at dpr=1.0 —
// NEVER pumpAndSettle (BrandLoadingView carries a repeating animation that never settles).
//
// The page reads ONLY AppState / LeaveApi / BranchApi from context (no LoadingController /
// NotificationsController); the go_router context.canPop/context.go calls live in the AppBar
// leading's onPressed (lazy) so a plain MaterialApp never trips them at build time.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

// The summary endpoint either returns a canned report or throws (the no_branch path).
class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi({this.summary, this.summaryError}) : super(_DummyClient());

  final LeaveBalanceSummary? summary;
  final Object? summaryError;

  @override
  Future<LeaveBalanceSummary> balanceSummary({
    String? branchId,
    String? fyStart,
  }) async {
    if (summaryError != null) throw summaryError!;
    return summary!;
  }
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(this._branches) : super(_DummyClient());
  final List<Branch> _branches;

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => BranchPage(
    items: _branches,
    page: 1,
    limit: limit,
    total: _branches.length,
  );
}

// One (employee × type) row with numeric accrued/used/available/pending.
LeaveBalanceRow _row({
  required String userId,
  required String name,
  required String typeKey,
  required String typeName,
  double accrued = 12,
  double used = 0,
  double available = 12,
  double pending = 0,
  String? employeeCode,
  String? branchName,
  String? accrualPattern,
  String? genderRestriction,
  bool isPaid = true,
}) => LeaveBalanceRow(
  userId: userId,
  employeeName: name,
  employeeCode: employeeCode,
  branchName: branchName,
  leaveTypeKey: typeKey,
  leaveTypeName: typeName,
  accrualPattern: accrualPattern ?? (typeKey == 'EL' ? 'monthly' : 'annual'),
  genderRestriction: genderRestriction,
  accrued: accrued,
  used: used,
  available: available,
  pendingDays: pending,
  isPaid: isPaid,
);

AppState _state({String role = 'admin', String? branchId}) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: branchId,
      role: role,
      name: 'Boss',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap({
  required _FakeLeaveApi leaveApi,
  List<Branch> branches = const [],
  String role = 'admin',
  String? branchId,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state(role: role, branchId: branchId);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<LeaveApi>.value(value: leaveApi),
      Provider<BranchApi>.value(value: _FakeBranchApi(branches)),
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
      home: const LeaveBalanceSummaryPage(),
    ),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

// Let the async fetch (didChangeDependencies → _bootstrap → branch.list / balanceSummary) settle.
// Timed pumps — NEVER pumpAndSettle (BrandLoadingView carries a repeating animation).
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  await tester.pump(const Duration(milliseconds: 60));
}

void main() {
  // 1 ─ pure model: AttendanceSummary parses the NEW absent_days field. It's a COUNT(*)::int →
  // a plain JSON integer (the elapsed working days with no punch, excl. holiday/weekly-off/leave).
  // A missing key defaults to 0 (the field is absent on older payloads / a brand-new month).
  group('absent_days parse (AttendanceSummary)', () {
    test('a full summary → absentDays == 6 (siblings unaffected)', () {
      final s = AttendanceSummary.fromJson({
        'present_days': 10,
        'absent_days': 6,
        'leave_days': 1.5, // ::float — a half-day stays 0.5, never floored
        'holiday_days': 2, // COUNT(*)::int
        'total_fine': '0.00', // NUMERIC string — display verbatim
      });
      expect(s.absentDays, 6);
      // Guard the neighbours so an index/key mix-up can't pass silently.
      expect(s.presentDays, 10);
      expect(s.leaveDays, 1.5);
      expect(s.holidayDays, 2);
    });

    test('an empty summary → absentDays defaults to 0', () {
      final s = AttendanceSummary.fromJson(const {});
      expect(s.absentDays, 0);
    });
  });

  // 2 ─ LeaveBalanceSummaryPage renders for an admin: 2 employees × CL/EL, ONE branch (so the
  // picker doesn't block the company-wide load), and the FY header. The page builds into content
  // (not stuck on the loader, no throw) and surfaces an employee name + the 'FY 2026' header.
  testWidgets('summary: admin renders employees + FY header', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        branches: const [Branch(id: 'b1', name: 'HQ Bengaluru')],
        leaveApi: _FakeLeaveApi(
          summary: LeaveBalanceSummary(
            fyStart: '2026-04-01',
            rows: [
              _row(
                userId: 'u1',
                name: 'Asha Rao',
                typeKey: 'CL',
                typeName: 'Casual Leave',
                accrued: 12,
                used: 2,
                available: 10,
                pending: 1,
              ),
              _row(
                userId: 'u1',
                name: 'Asha Rao',
                typeKey: 'EL',
                typeName: 'Earned Leave',
                accrued: 5,
                used: 0,
                available: 5,
              ),
              _row(
                userId: 'u2',
                name: 'Vikram Singh',
                typeKey: 'CL',
                typeName: 'Casual Leave',
                accrued: 12,
                used: 0,
                available: 12,
              ),
              _row(
                userId: 'u2',
                name: 'Vikram Singh',
                typeKey: 'EL',
                typeName: 'Earned Leave',
                accrued: 3,
                used: 1,
                available: 2,
              ),
            ],
          ),
        ),
      ),
    );
    await _settle(tester);

    // The page built into content (not the loader, no throw) — the AppBar title is present.
    expect(tester.takeException(), isNull);
    expect(find.text('Leave balances'), findsWidgets);
    // An employee name renders (the report is one card per employee).
    expect(find.text('Asha Rao'), findsNWidgets(2));
    expect(find.text('Vikram Singh'), findsNWidgets(2));
    // The FY header is derived from the '2026-04-01' anchor (an en-dash separates the two years,
    // so match the prefix only — 'FY 2026–27').
    expect(find.textContaining('FY 2026'), findsWidgets);
  });

  testWidgets('summary: compact layout owns one Branch + FY filter FAB', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        branches: const [Branch(id: 'b1', name: 'HQ Bengaluru')],
        leaveApi: _FakeLeaveApi(
          summary: const LeaveBalanceSummary(fyStart: '2026-04-01', rows: []),
        ),
      ),
    );
    await _settle(tester);

    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.textContaining('Filters'), findsNothing);
    expect(find.byTooltip('Download'), findsOneWidget);

    await tester.tap(find.byTooltip('Filters'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Branch'), findsWidgets);
    expect(find.text('Leave type'), findsWidgets);
    expect(find.text('Financial year'), findsWidgets);
    expect(find.text('Accrual pattern'), findsWidgets);
    expect(find.text('Eligibility'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'summary: accrual pattern and eligibility have honest header filters',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          role: 'admin',
          branches: const [Branch(id: 'b1', name: 'HQ')],
          leaveApi: _FakeLeaveApi(
            summary: LeaveBalanceSummary(
              fyStart: '2026-04-01',
              rows: [
                _row(
                  userId: 'u1',
                  name: 'Annual Paid',
                  typeKey: 'CL',
                  typeName: 'Casual Leave',
                  accrualPattern: 'annual',
                ),
                _row(
                  userId: 'u2',
                  name: 'Monthly Unpaid',
                  typeKey: 'UL',
                  typeName: 'Unpaid Leave',
                  accrualPattern: 'monthly',
                  isPaid: false,
                ),
                _row(
                  userId: 'u3',
                  name: 'Earned Restricted',
                  typeKey: 'ML',
                  typeName: 'Maternity Leave',
                  accrualPattern: 'per_present_days',
                  genderRestriction: 'female',
                ),
              ],
            ),
          ),
        ),
      );
      await _settle(tester);

      var registry = tester.widget<AppPagedDataTable<LeaveBalanceRow>>(
        find.byType(AppPagedDataTable<LeaveBalanceRow>),
      );
      expect(registry.columnFilters.keys, [2, 3, 4, 6, 11]);
      expect(registry.columnFilters[6]!.label, 'Accrual pattern');
      expect(registry.columnFilters[11]!.label, 'Eligibility');

      registry.columnFilters[6]!.onChanged('monthly');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Monthly Unpaid'), findsOneWidget);
      expect(find.text('Annual Paid'), findsNothing);
      expect(find.text('Earned Restricted'), findsNothing);
      expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);

      registry = tester.widget<AppPagedDataTable<LeaveBalanceRow>>(
        find.byType(AppPagedDataTable<LeaveBalanceRow>),
      );
      registry.columnFilters[11]!.onChanged('unpaid');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Monthly Unpaid'), findsOneWidget);
      expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // 16-Jul-2026 owner order: the EMP CODE / EMPLOYEE headers carry contains
  // funnels. Drive the shared trigger UI end-to-end — open, type a strict
  // substring, Apply narrows the honest local set + footer, Clear restores.
  testWidgets(
    'summary: identity funnels narrow one atomic column via the header trigger',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          role: 'admin',
          branches: const [Branch(id: 'b1', name: 'HQ')],
          leaveApi: _FakeLeaveApi(
            summary: LeaveBalanceSummary(
              fyStart: '2026-04-01',
              rows: [
                _row(
                  userId: 'u1',
                  name: 'Asha Rao',
                  employeeCode: 'EMP001',
                  typeKey: 'CL',
                  typeName: 'Casual Leave',
                ),
                _row(
                  userId: 'u2',
                  name: 'Vikram Singh',
                  employeeCode: 'EMP002',
                  typeKey: 'CL',
                  typeName: 'Casual Leave',
                ),
              ],
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Asha Rao'), findsOneWidget);
      expect(find.text('Vikram Singh'), findsOneWidget);

      Finder panelField(String hint) =>
          find.ancestor(of: find.text(hint), matching: find.byType(TextField));

      // EMPLOYEE funnel: a mixed-case strict substring narrows to one row.
      await tester.tap(find.byTooltip('Employee filter'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.enterText(panelField('Employee contains…'), 'kRaM sI');
      await tester.tap(find.text('Apply'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Vikram Singh'), findsOneWidget);
      expect(find.text('Asha Rao'), findsNothing);
      expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);

      // Clear from the reopened funnel restores the full set.
      await tester.tap(find.byTooltip('Employee filter'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('Clear'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Asha Rao'), findsOneWidget);
      expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);

      // EMP CODE funnel matches ONLY the code column (a name fragment finds
      // nothing through it; a code fragment narrows to that employee).
      await tester.tap(find.byTooltip('Emp code filter'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.enterText(panelField('Emp code contains…'), 'p001');
      await tester.tap(find.text('Apply'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Asha Rao'), findsOneWidget);
      expect(find.text('Vikram Singh'), findsNothing);
      expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      'summary: 1023 cards/load-next and 1024 exact 50-page table (${themeMode.name})',
      (tester) async {
        tester.view.physicalSize = const Size(1023, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final rows = [
          for (var index = 0; index < 51; index++)
            _row(
              userId: 'u$index',
              name: 'Employee $index',
              employeeCode: 'EMP${index.toString().padLeft(3, '0')}',
              branchName: 'HQ',
              typeKey: 'CL',
              typeName: 'Casual Leave',
            ),
        ];
        await tester.pumpWidget(
          _wrap(
            role: 'admin',
            themeMode: themeMode,
            branches: const [Branch(id: 'b1', name: 'HQ')],
            leaveApi: _FakeLeaveApi(
              summary: LeaveBalanceSummary(fyStart: '2026-04-01', rows: rows),
            ),
          ),
        );
        await _settle(tester);

        expect(find.byType(DataTable), findsNothing);
        expect(find.byType(FloatingActionButton), findsOneWidget);
        expect(find.text('Load next 50'), findsOneWidget);
        expect(find.text('Employee 50'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.text('Load next 50'));
        await tester.pump();
        expect(
          tester.getRect(find.text('Load next 50')).bottom,
          lessThanOrEqualTo(1600),
        );
        await tester.tap(find.text('Load next 50'));
        await tester.pump();
        expect(find.text('Employee 50'), findsOneWidget);
        expect(tester.takeException(), isNull);

        tester.view.physicalSize = const Size(1024, 1600);
        tester.binding.handleMetricsChanged();
        await tester.pump();
        tester.element(find.byType(LeaveBalanceSummaryPage)).markNeedsBuild();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(DataTable), findsOneWidget);
        expect(find.text('EMP CODE'), findsOneWidget);
        final table = tester.widget<DataTable>(find.byType(DataTable));
        // Identity columns carry the shared contains-funnel trigger (16-Jul-2026
        // owner order) — the caption above proves 'EMP CODE' still renders.
        expect(table.columns.first.label, isA<AppTableHeaderTextFilter>());
        expect(find.byType(AppSearchableSelect<String?>), findsNWidgets(5));
        expect(find.text('Search employee, code, branch...'), findsOneWidget);
        expect(find.text('Download'), findsOneWidget);
        expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);
        expect(find.text('Page 1'), findsOneWidget);
        expect(find.text('Load next 50'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.byTooltip('Next page'));
        await tester.pump();
        await tester.tap(find.byTooltip('Next page'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Page 2'), findsOneWidget);
        expect(find.text('Employee 50'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  // 3 ─ a manager whose backend reports no_branch_assigned (400) → the calm
  // "No branch assigned / Contact your admin" empty state, NOT a crash and NOT the misleading
  // "No employees" empty state. Mirrors the day64 holiday no_branch path (status differs: 400).
  testWidgets(
    'summary: manager no_branch → contact-admin state (not "No employees")',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          role: 'manager',
          branchId: null,
          leaveApi: _FakeLeaveApi(
            summaryError: DioException(
              requestOptions: RequestOptions(path: '/v1/leave/balance/summary'),
              response: Response(
                requestOptions: RequestOptions(
                  path: '/v1/leave/balance/summary',
                ),
                statusCode: 400,
                data: const {'error': 'no_branch_assigned'},
              ),
            ),
          ),
        ),
      );
      await _settle(tester);

      expect(tester.takeException(), isNull);
      // The no_branch empty state — title + the contact-admin guidance.
      expect(find.text('No branch assigned'), findsOneWidget);
      expect(find.textContaining('Contact your admin'), findsOneWidget);
      // NOT mistaken for an empty (but assigned) scope.
      expect(find.text('No employees'), findsNothing);
      // The no_branch branch suppresses the error/Retry affordance (a retry would just 400 again).
      expect(find.text('Retry'), findsNothing);
    },
  );
}
