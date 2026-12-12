import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/payroll_run.dart';
import 'package:anvatrix_crm/models/payroll_run_line.dart';
import 'package:anvatrix_crm/pages/app/process_payroll_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_group_api.dart';
import 'package:anvatrix_crm/services/payroll_run_api.dart';
import 'package:anvatrix_crm/services/payslip_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_side_sheet.dart';
import 'support/hrms_visual_golden.dart';
import 'package:anvatrix_crm/models/user.dart';

// Day 6 render smoke for the Payroll RUN register (ProcessPayrollPage) with fully
// faked apis — no network. The page loads a run only after "Load run" is tapped (the
// header is a "pick period → Load run" flow), so each test pumps, taps Load run, and
// settles. Covers: the wide money table (desktop), the per-employee card (mobile),
// the persistent totals band, the Recompute action on a draft, and the six states
// (initial / loading→success / resolved-but-zero / no-search-results), all
// takeException()-clean across 1560 / 900 / 360.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

/// AppShell's bell needs a controller, but payroll render tests must never start
/// the real polling timer or touch the network.
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _FakeRunApi extends PayrollRunApi {
  _FakeRunApi({required this.detail, this.createError}) : super(_DummyClient());

  /// The detail returned by recompute/get (the loaded run + its lines).
  final PayrollRunDetail detail;
  final Object? createError;

  @override
  Future<PayrollRunDetail> createRun({
    required String periodStart,
    required String periodEnd,
    String? branchId,
    String? groupId,
    String? type,
  }) async {
    if (createError != null) throw createError!;
    // A fresh draft has no lines yet — the page follows up with recompute().
    return PayrollRunDetail(run: detail.run, lines: const []);
  }

  @override
  Future<PayrollRunDetail> recompute(String id) async => detail;

  @override
  Future<PayrollRunDetail> get(String id) async => detail;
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
    items: [Branch(id: 'br-1', name: 'HQ')],
    page: 1,
    limit: 100,
    total: 1,
  );
}

class _FakeGroupApi extends PayrollGroupApi {
  _FakeGroupApi() : super(_DummyClient());
  @override
  Future<PayrollGroupPage> list({
    bool? isActive,
    int page = 1,
    int limit = 100,
  }) async => const PayrollGroupPage(items: [], page: 1, limit: 100, total: 0);
}

class _FakeUserApi extends UserApi {
  _FakeUserApi({
    this.users = const [
      ManagedUser(
        id: 'u1',
        name: 'Ramesh Kumar',
        empCode: 'E001',
        branchName: 'HQ',
      ),
      ManagedUser(
        id: 'u2',
        name: 'Sita Devi',
        empCode: 'E002',
        branchName: 'HQ',
      ),
    ],
  }) : super(_DummyClient());

  final List<ManagedUser> users;

  @override
  Future<UserPage> list({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    String? empCode,
    String? name,
    String? email,
    String? mobile,
    String? status,
    bool? active,
    bool excludeOwner = false,
    bool unassigned = false,
    String? payrollGroupId,
    int page = 1,
    int limit = 200,
    dynamic cancelToken,
  }) async {
    final start = (page - 1) * limit;
    return UserPage(
      items: start >= users.length
          ? const []
          : users.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: users.length,
    );
  }
}

class _FakePayslipApi extends PayslipApi {
  _FakePayslipApi() : super(_DummyClient());
}

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Owner'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

PayrollRunLine _line({
  required String userId,
  required num net,
  num gross = 30000,
  num earned = 28000,
  int paid = 28,
  int unpaid = 2,
  // Phase-4 MONEY (Day 7/9) typed dimensions — default 0 so the existing rows stay unchanged.
  num arrearsPaid = 0,
  num loanRecovery = 0,
  num overtime = 0,
  num overtimeMinutes = 0,
  num incentive = 0,
  num otherEarningAdjustment = 0,
  num attendanceFine = 0,
  num manualFine = 0,
  num recurringDeduction = 0,
  num salaryDeduction = 0,
  num otherAdjustmentDeduction = 0,
}) => PayrollRunLine(
  id: 'l-$userId',
  runId: 'r1',
  userId: userId,
  fullDays: paid,
  unpaidDays: unpaid,
  paidDays: paid,
  paidLeaveDays: 1,
  dailyWage: 1000,
  grossWages: gross,
  earnedWages: earned,
  arrearsPaid: arrearsPaid,
  otherEarnings: otherEarningAdjustment,
  overtime: overtime,
  grossEarnings:
      earned + arrearsPaid + incentive + otherEarningAdjustment + overtime,
  epf: 1800,
  esi: 210,
  pt: 200,
  penalties: attendanceFine + manualFine,
  otherDeductions:
      recurringDeduction + salaryDeduction + otherAdjustmentDeduction,
  loanRecovery: loanRecovery,
  netPayable: net,
  // Formula inputs and OT audit live in the frozen snapshot — the exact source the preview uses.
  snapshot: {
    'basis': 'fixed_custom',
    'pay_basis': 'monthly',
    'rate_amount': gross,
    'divisor': 30,
    'lop_days': unpaid,
    'lop_deduction': gross - earned,
    'flex_off_entitlement': 4,
    'flex_off_taken': 1,
    'incentive': incentive,
    'earning_application': {
      'off_day_pay': 0,
      'unused_flex_off_pay': 0,
      'other_earning_adjustment': otherEarningAdjustment,
      'residual_legacy_other_earning': 0,
      'other_earnings_override_applied': false,
      'other_earnings_total': otherEarningAdjustment,
    },
    'deduction_application': {
      'attendance_fine_applied': attendanceFine,
      'manual_fine_applied': manualFine,
      'recurring_legacy_deduction_applied': recurringDeduction,
      'salary_deduction_applied': salaryDeduction,
      'other_adjustment_deduction_applied': otherAdjustmentDeduction,
    },
    'adjustments': [
      if (incentive > 0)
        {'kind': 'incentive', 'amount': incentive, 'reason': 'Approved'},
      if (otherEarningAdjustment > 0)
        {
          'kind': 'other_earning',
          'amount': otherEarningAdjustment,
          'reason': 'Approved',
        },
      if (manualFine > 0)
        {'kind': 'manual_fine', 'amount': manualFine, 'reason': 'Approved'},
      if (salaryDeduction > 0)
        {
          'kind': 'salary_deduction',
          'amount': salaryDeduction,
          'reason': 'Approved',
        },
    ],
    if (overtimeMinutes > 0) 'overtime': {'total_minutes': overtimeMinutes},
  },
);

PayrollRunDetail _draftDetail({
  String status = 'draft',
  String periodStart = '2025-07-01',
  String periodEnd = '2025-07-31',
  List<PayrollRunLine>? lines,
}) {
  final ls =
      lines ??
      [_line(userId: 'u1', net: 25790), _line(userId: 'u2', net: 24500)];
  return PayrollRunDetail(
    run: PayrollRun(
      id: 'r1',
      periodStart: periodStart,
      periodEnd: periodEnd,
      type: 'Monthly Payroll',
      status: status,
      totals: RunTotals(
        employeeCount: ls.length,
        netPayable: ls.fold<num>(0, (a, l) => a + l.netPayable),
      ),
    ),
    lines: ls,
  );
}

Widget _wrap(
  PayrollRunDetail detail, {
  Object? createError,
  ThemeMode themeMode = ThemeMode.light,
  List<ManagedUser>? users,
}) {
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
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<PayrollRunApi>.value(
        value: _FakeRunApi(detail: detail, createError: createError),
      ),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<PayrollGroupApi>.value(value: _FakeGroupApi()),
      Provider<UserApi>.value(
        value: _FakeUserApi(
          users:
              users ??
              const [
                ManagedUser(
                  id: 'u1',
                  name: 'Ramesh Kumar',
                  empCode: 'E001',
                  branchName: 'HQ',
                ),
                ManagedUser(
                  id: 'u2',
                  name: 'Sita Devi',
                  empCode: 'E002',
                  branchName: 'HQ',
                ),
              ],
        ),
      ),
      Provider<PayslipApi>.value(value: _FakePayslipApi()),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: HrmsClayScope(
        child: ProcessPayrollPage(
          initialPeriod: DateTimeRange(
            start: DateTime(2026, 7, 1),
            end: DateTime(2026, 7, 31),
          ),
        ),
      ),
    ),
  );
}

void _size(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

Future<void> _searchAndSettle(WidgetTester t) async {
  await _settle(t); // reference-data load
  await t.tap(find.text('Load run'));
  await _settle(t);
}

Future<void> _openPreview(WidgetTester t, double width) async {
  if (width < 1024) {
    await t.ensureVisible(find.text('Ramesh Kumar'));
    await t.pump();
    await t.tap(find.text('Ramesh Kumar'));
    await _settle(t);
    await t.ensureVisible(find.text('Preview'));
    await t.pump();
    await t.tap(find.text('Preview'));
  } else {
    final register = find.byKey(const Key('payroll-desktop-register'));
    final horizontal = find.descendant(
      of: register,
      matching: find.byType(SingleChildScrollView),
    );
    await t.drag(horizontal, const Offset(-2400, 0));
    await t.pump();
    await t.tap(find.byTooltip('Preview').first);
  }
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
}

void main() {
  setUpAll(loadHrmsVisualFonts);

  testWidgets('initial state — pick-a-period prompt before any Search', (
    t,
  ) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(_draftDetail()));
    await _settle(t);
    expect(
      find.text('Run payroll'),
      findsOneWidget,
    ); // standard in-body page header
    expect(find.text('Pick a period to start'), findsOneWidget);
    expect(find.text('Payroll setup'), findsOneWidget);

    await t.tap(find.text('Payroll setup'));
    await t.pumpAndSettle();
    expect(find.text('Payroll workspace'), findsOneWidget);
    expect(find.text('1. Employee pay'), findsOneWidget);
    expect(find.text('2. Payroll policy'), findsOneWidget);
    expect(find.text('3. Leave & flexible offs'), findsOneWidget);
    expect(find.text('Finalized payroll'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
      testWidgets(
        'payroll workspace is overflow-safe at ${width.toInt()}px ${themeMode.name}',
        (t) async {
          _size(t, Size(width, 1000));
          await t.pumpWidget(_wrap(_draftDetail(), themeMode: themeMode));
          await _settle(t);

          await t.tap(find.byIcon(Icons.hub_outlined));
          await t.pumpAndSettle();
          expect(find.text('Payroll workspace'), findsOneWidget);
          expect(find.text('1. Employee pay'), findsOneWidget);
          await t.scrollUntilVisible(
            find.text('Finalized payroll'),
            300,
            scrollable: find.byType(Scrollable).last,
          );
          expect(find.text('Finalized payroll'), findsOneWidget);
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('desktop — register rows + totals band + Recompute after Search', (
    t,
  ) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(_draftDetail()));
    await _searchAndSettle(t);

    // Both employees resolved into the frozen Employee column.
    expect(find.text('Ramesh Kumar'), findsOneWidget);
    expect(find.text('Sita Devi'), findsOneWidget);

    // The persistent totals band — count + sum(net payable) — always visible (D6.1).
    // ('NET PAYABLE' appears both as the band label and the grid column header.)
    expect(find.text('EMPLOYEES'), findsOneWidget);
    expect(find.text('NET PAYABLE'), findsWidgets);
    expect(
      find.text('₹50,290'),
      findsOneWidget,
    ); // 25790 + 24500 (the band sum)

    // Closed draft → Recompute + Finalize actions present.
    expect(find.text('Recompute'), findsOneWidget);
    expect(find.text('Finalize'), findsOneWidget);
  });

  testWidgets(
    'payroll switches cards at 1023 to attached atomic register at 1024',
    (t) async {
      t.view.devicePixelRatio = 1.0;
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });

      t.view.physicalSize = const Size(1023, 1100);
      await t.pumpWidget(_wrap(_draftDetail()));
      await _searchAndSettle(t);
      expect(
        find.byKey(const Key('payroll-desktop-table-shell')),
        findsNothing,
      );
      expect(
        find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_PayrollLineCard',
        ),
        findsNWidgets(2),
      );

      t.view.physicalSize = const Size(1024, 1100);
      await t.pump();
      final shell = find.byKey(const Key('payroll-desktop-table-shell'));
      expect(shell, findsOneWidget);
      expect(
        find.descendant(
          of: shell,
          matching: find.byKey(const Key('payroll-desktop-control-band')),
        ),
        findsOneWidget,
      );
      expect(find.text('EMP CODE'), findsOneWidget);
      expect(find.text('EMPLOYEE NAME'), findsOneWidget);
      expect(find.text('BRANCH'), findsOneWidget);
      expect(find.text('EMPLOYEE'), findsNothing);
      expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('compact payroll reveals 50 cards then loads the next window', (
    t,
  ) async {
    _size(t, const Size(390, 1200));
    final users = List<ManagedUser>.generate(
      51,
      (i) => ManagedUser(
        id: 'bulk-$i',
        name: 'Employee $i',
        empCode: 'E${i.toString().padLeft(3, '0')}',
        branchName: 'HQ',
      ),
    );
    final lines = List<PayrollRunLine>.generate(
      51,
      (i) => _line(userId: 'bulk-$i', net: 20000 + i),
    );
    await t.pumpWidget(_wrap(_draftDetail(lines: lines), users: users));
    await _searchAndSettle(t);
    final cards = find.byWidgetPredicate(
      (widget) => widget.runtimeType.toString() == '_PayrollLineCard',
    );
    expect(cards, findsNWidgets(50));
    expect(find.text('Load more'), findsOneWidget);
    expect(find.textContaining('Page 1 of'), findsNothing);

    await t.ensureVisible(find.text('Load more'));
    await t.pump();
    await t.tap(find.text('Load more'));
    await t.pump();
    expect(cards, findsNWidgets(51));
    expect(find.text('Load more'), findsNothing);
    expect(find.text('51 employees'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('current/future draft is projected and cannot finalize', (
    t,
  ) async {
    _size(t, const Size(390, 1000));
    await t.pumpWidget(
      _wrap(_draftDetail(periodStart: '2099-07-01', periodEnd: '2099-07-31')),
    );
    await _searchAndSettle(t);

    expect(find.text('Projected · period open'), findsOneWidget);
    expect(find.text('Period still open'), findsOneWidget);
    expect(find.textContaining('Attendance can still change'), findsOneWidget);
    expect(find.text('Finalize'), findsNothing);
  });

  testWidgets('mobile — per-employee card with Net Payable headline', (
    t,
  ) async {
    _size(t, const Size(360, 1200));
    await t.pumpWidget(_wrap(_draftDetail()));
    await _searchAndSettle(t);

    expect(find.text('Ramesh Kumar'), findsOneWidget);
    expect(find.text('Sita Devi'), findsOneWidget);
    // Net Payable headline on the collapsed card.
    expect(find.text('₹25,790'), findsOneWidget);
  });

  testWidgets(
    'Day 7/9 — Arrears + Loan recovery + real OT as own labelled rows (mobile expand)',
    (t) async {
      _size(t, const Size(360, 2000));
      await t.pumpWidget(
        _wrap(
          _draftDetail(
            lines: [
              _line(
                userId: 'u1',
                net: 25790,
                arrearsPaid: 1500,
                loanRecovery: 2000,
                overtime: 900,
                overtimeMinutes: 240,
              ),
            ],
          ),
        ),
      );
      await _searchAndSettle(t);

      // Expand the per-employee card → the grouped Earnings/Deductions rows paint.
      await t.tap(find.text('Ramesh Kumar'));
      await _settle(t);

      // Arrears is its OWN earnings row (not folded into Other earnings).
      expect(find.text('Arrears paid'), findsOneWidget);
      expect(find.text('₹1,500'), findsOneWidget);
      // Loan recovery is its OWN deduction row (not folded into Other deductions).
      expect(find.text('Loan recovery (EMI)'), findsOneWidget);
      expect(find.text('₹2,000'), findsOneWidget);
      // OT is now a real payout (no "tracked, not paid"); the row shows the value + tracked minutes.
      expect(find.text('Overtime'), findsOneWidget);
      expect(find.text('₹900'), findsOneWidget);
      expect(find.text('· 240 min'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Day 7/9 — Preview sheet shows Arrears + Loan recovery + OT(min) rows', (
    t,
  ) async {
    _size(t, const Size(360, 2000));
    await t.pumpWidget(
      _wrap(
        _draftDetail(
          lines: [
            _line(
              userId: 'u1',
              net: 25790,
              arrearsPaid: 1500,
              loanRecovery: 2000,
              overtime: 900,
              overtimeMinutes: 240,
              incentive: 500,
              otherEarningAdjustment: 700,
              attendanceFine: 200,
              manualFine: 100,
              recurringDeduction: 50,
              salaryDeduction: 300,
              otherAdjustmentDeduction: 25,
            ),
          ],
        ),
      ),
    );
    await _searchAndSettle(t);

    // Open the per-line Preview sheet (exact inr() detail — D6.3). Reaching Preview on mobile
    // requires expanding the card first, so the expanded card's rows remain mounted behind the
    // modal — the Preview-specific assertion is the OT label that ONLY the sheet renders.
    await t.tap(find.text('Ramesh Kumar'));
    await _settle(t);
    await t.tap(find.text('Preview'));
    await _settle(t);

    expect(find.byType(AppSideSheetScaffold), findsOneWidget);
    expect(find.text('Arrears paid'), findsWidgets); // card + sheet
    expect(find.text('Loan recovery (EMI)'), findsWidgets); // card + sheet
    // The sheet's OT label carries the tracked minutes inline (a Preview-only string).
    expect(find.text('Overtime (240 min)'), findsOneWidget);
    expect(find.text('Incentive'), findsWidgets);
    expect(find.text('Other earning adjustment'), findsOneWidget);
    expect(find.text('Attendance fine'), findsOneWidget);
    expect(find.text('Manual fine'), findsOneWidget);
    expect(find.text('Recurring / policy deductions'), findsOneWidget);
    expect(find.text('Salary deduction'), findsOneWidget);
    expect(find.text('Other deduction adjustment'), findsOneWidget);
    expect(find.text('Adjust earnings or deductions'), findsOneWidget);
    await t.tap(find.text('Adjust earnings or deductions'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(find.text('Adjust payroll line'), findsOneWidget);
    expect(find.text('Incentive (₹)'), findsOneWidget);
    expect(find.text('Manual fine (₹)'), findsOneWidget);
    expect(find.text('Salary deduction (₹)'), findsOneWidget);
    expect(find.text('Audit reason'), findsOneWidget);
    expect(find.text('Save adjustments'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 1024.0]) {
      testWidgets(
        'payroll preview uses responsive side sheet at ${width.toInt()}px ${themeMode.name}',
        (t) async {
          _size(t, Size(width, 1000));
          await t.pumpWidget(_wrap(_draftDetail(), themeMode: themeMode));
          await _searchAndSettle(t);
          await _openPreview(t, width);

          final scaffold = find.byType(AppSideSheetScaffold);
          expect(scaffold, findsOneWidget);
          final host = find.byKey(const ValueKey('app-side-sheet-host'));
          expect(host, findsOneWidget);
          expect(t.getSize(host).width, width == 320 ? 320 : 480);
          final title = find.descendant(
            of: scaffold,
            matching: find.text('Ramesh Kumar'),
          );
          expect(title, findsOneWidget);
          expect(t.widget<Text>(title).style?.fontSize, 16);
          expect(
            find.text('Adjust earnings or deductions').hitTestable(),
            findsOneWidget,
          );
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('resolved-but-zero employees → empty run reason', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(_draftDetail(lines: const [])));
    await _searchAndSettle(t);
    expect(find.text('No employees in this run'), findsOneWidget);
  });

  testWidgets('load error on create → retry view', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(
      _wrap(
        _draftDetail(),
        createError: DioException(
          requestOptions: RequestOptions(path: '/v1/payroll-runs'),
          type: DioExceptionType.connectionError,
        ),
      ),
    );
    await _searchAndSettle(t);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('clean at 1560 / 901 / 900 / 360', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;
    t.view.physicalSize = const Size(1560, 1000);
    await t.pumpWidget(_wrap(_draftDetail()));
    await _searchAndSettle(t);

    for (final s in const [
      Size(1560, 1000),
      Size(901, 1200),
      Size(900, 1200),
      Size(360, 1200),
    ]) {
      t.view.physicalSize = s;
      await t.pump();
      await t.pump(const Duration(milliseconds: 30));
      expect(
        t.takeException(),
        isNull,
        reason:
            'paint/overflow error at ${s.width.toInt()}x${s.height.toInt()}',
      );
    }
  });

  testWidgets('visual capture — payroll draft table at 1440 light', (t) async {
    await runHrmsVisualTest(t, const Size(1440, 900), () async {
      await t.pumpWidget(hrmsVisualBoundary(_wrap(_draftDetail())));
      await _searchAndSettle(t);
      await t.pump(const Duration(milliseconds: 30));

      expect(t.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/payroll-run-1440-light-draft.png'),
      );
    });
  });

  testWidgets('visual capture - payroll draft cards at 320 light', (t) async {
    await runHrmsVisualTest(t, const Size(320, 844), () async {
      await t.pumpWidget(hrmsVisualBoundary(_wrap(_draftDetail())));
      await _searchAndSettle(t);
      await t.pump(const Duration(milliseconds: 30));

      expect(find.text('Run payroll'), findsOneWidget);
      expect(t.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/payroll-run-320-light-draft.png'),
      );
    });
  });

  testWidgets('visual capture — payroll preview at 390 dark', (t) async {
    await runHrmsVisualTest(t, const Size(390, 844), () async {
      await t.pumpWidget(
        hrmsVisualBoundary(
          _wrap(
            _draftDetail(
              lines: [
                _line(
                  userId: 'u1',
                  net: 25790,
                  arrearsPaid: 1500,
                  loanRecovery: 2000,
                  overtime: 900,
                  overtimeMinutes: 240,
                ),
              ],
            ),
            themeMode: ThemeMode.dark,
          ),
        ),
      );
      await _searchAndSettle(t);
      await t.ensureVisible(find.text('Ramesh Kumar'));
      await t.pump();
      await t.tap(find.text('Ramesh Kumar'));
      await _settle(t);
      await t.ensureVisible(find.text('Preview'));
      await t.pump();
      await t.tap(find.text('Preview'));
      await _settle(t);
      await t.pump(const Duration(milliseconds: 300));

      expect(find.text('Overtime (240 min)'), findsOneWidget);
      expect(t.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/payroll-run-390-dark-preview.png'),
      );
    });
  });
}
