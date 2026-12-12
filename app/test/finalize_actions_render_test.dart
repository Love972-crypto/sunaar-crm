import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/payroll_run.dart';
import 'package:anvatrix_crm/models/payroll_run_line.dart';
import 'package:anvatrix_crm/models/payslip.dart';
import 'package:anvatrix_crm/models/user.dart';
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

// Day 7/9 render smoke for the finalize / definalize / pay / generate-payslips
// actions on ProcessPayrollPage. A draft shows Recompute + Finalize; a finalized
// run hides Recompute, shows the "Finalized — locked" chip + lock banner +
// Definalize / Mark-as-paid / Generate-payslips, and Finalize opens a confirm
// dialog with the consequence copy. Faked apis, mounted directly, clean across
// breakpoints.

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

class _FakeRunApi extends PayrollRunApi {
  _FakeRunApi({required this.detail}) : super(_DummyClient());
  final PayrollRunDetail detail;

  @override
  Future<PayrollRunDetail> createRun({
    required String periodStart,
    required String periodEnd,
    String? branchId,
    String? groupId,
    String? type,
  }) async => PayrollRunDetail(run: detail.run, lines: const []);

  @override
  Future<PayrollRunDetail> recompute(String id) async => detail;

  @override
  Future<PayrollRunDetail> get(String id) async => detail;

  @override
  Future<PayrollRunDetail> finalize(String id) async => detail;

  @override
  Future<PayrollRunDetail> definalize(String id) async => detail;

  @override
  Future<PayrollRunDetail> pay(String id) async => detail;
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
  _FakeUserApi() : super(_DummyClient());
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
  }) async => const UserPage(
    items: [
      ManagedUser(
        id: 'u1',
        name: 'Ramesh Kumar',
        empCode: 'E001',
        branchName: 'HQ',
      ),
      ManagedUser(id: 'me', name: 'Owner', empCode: 'E000'),
    ],
    page: 1,
    limit: 500,
    total: 2,
  );
}

class _FakePayslipApi extends PayslipApi {
  _FakePayslipApi() : super(_DummyClient());
  @override
  Future<PayslipGenerateResult> generateForRun(String runId) async =>
      const PayslipGenerateResult(ok: true, generated: 1);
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

PayrollRunLine _line() => const PayrollRunLine(
  id: 'l1',
  runId: 'r1',
  userId: 'u1',
  fullDays: 28,
  paidDays: 28,
  grossWages: 30000,
  earnedWages: 28000,
  grossEarnings: 28000,
  epf: 1800,
  esi: 210,
  pt: 200,
  netPayable: 25790,
);

PayrollRunDetail _detail({
  required String status,
  String? finalizedBy,
  String? finalizedAt,
  String? paidBy,
  String? paidAt,
}) {
  return PayrollRunDetail(
    run: PayrollRun(
      id: 'r1',
      periodStart: '2026-06-01',
      periodEnd: '2026-06-30',
      type: 'Monthly Payroll',
      status: status,
      finalizedBy: finalizedBy,
      finalizedAt: finalizedAt,
      paidBy: paidBy,
      paidAt: paidAt,
      totals: const RunTotals(employeeCount: 1, netPayable: 25790),
    ),
    lines: [_line()],
  );
}

Widget _wrap(PayrollRunDetail detail, {PayslipApi? payslipApi}) {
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
      Provider<PayrollRunApi>.value(value: _FakeRunApi(detail: detail)),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<PayrollGroupApi>.value(value: _FakeGroupApi()),
      Provider<UserApi>.value(value: _FakeUserApi()),
      Provider<PayslipApi>.value(value: payslipApi ?? _FakePayslipApi()),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      home: const HrmsClayScope(child: ProcessPayrollPage()),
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
  await _settle(t);
  await t.tap(find.text('Load run'));
  await _settle(t);
}

void main() {
  testWidgets(
    'draft — shows Recompute + Finalize, Finalize opens a confirm dialog',
    (t) async {
      _size(t, const Size(1560, 1000));
      await t.pumpWidget(_wrap(_detail(status: 'draft')));
      await _searchAndSettle(t);

      expect(find.text('Recompute'), findsOneWidget);
      expect(find.text('Finalize'), findsWidgets);

      // Tapping Finalize opens the consequence-copy confirm dialog.
      await t.tap(find.widgetWithText(FilledButton, 'Finalize'));
      await _settle(t);
      expect(find.text('Finalize this run?'), findsOneWidget);
      expect(find.textContaining('LOCKS the period'), findsOneWidget);
    },
  );

  testWidgets(
    'finalized — locked chip + lock banner + Definalize/Pay/Generate, no Recompute',
    (t) async {
      _size(t, const Size(1560, 1000));
      await t.pumpWidget(
        _wrap(
          _detail(
            status: 'finalized',
            finalizedBy: 'me',
            finalizedAt: '2026-07-01T10:00:00Z',
          ),
        ),
      );
      await _searchAndSettle(t);

      // Read-only: no Recompute once finalized.
      expect(find.text('Recompute'), findsNothing);
      // Status chip + attribution banner.
      expect(find.text('Finalized — locked'), findsWidgets);
      expect(
        find.textContaining('Finalized by Owner on 01-Jul-2026'),
        findsOneWidget,
      );
      // The finalized action set.
      expect(find.text('Definalize'), findsOneWidget);
      expect(find.text('Mark as paid'), findsOneWidget);
      expect(find.text('Generate payslips'), findsOneWidget);
    },
  );

  testWidgets('finalized — Pay confirm dialog warns it cannot be undone', (
    t,
  ) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(
      _wrap(
        _detail(
          status: 'finalized',
          finalizedBy: 'me',
          finalizedAt: '2026-07-01T10:00:00Z',
        ),
      ),
    );
    await _searchAndSettle(t);

    await t.tap(find.widgetWithText(FilledButton, 'Mark as paid'));
    await _settle(t);
    expect(find.text('Mark this run as paid?'), findsOneWidget);
    expect(find.textContaining('CANNOT be undone'), findsOneWidget);
  });

  testWidgets('paid — Paid chip, Paid-by banner, no edit actions', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(
      _wrap(
        _detail(
          status: 'paid',
          finalizedBy: 'me',
          finalizedAt: '2026-07-01T10:00:00Z',
          paidBy: 'me',
          paidAt: '2026-07-02T09:00:00Z',
        ),
      ),
    );
    await _searchAndSettle(t);

    expect(find.text('Paid'), findsWidgets);
    expect(find.textContaining('Paid by Owner on 02-Jul-2026'), findsOneWidget);
    expect(find.text('Recompute'), findsNothing);
    expect(find.text('Definalize'), findsNothing);
    // Generate payslips is still allowed on a paid (locked) run.
    expect(find.text('Generate payslips'), findsOneWidget);
  });

  testWidgets('clean at 1560 / 901 / 900 / 360', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;
    t.view.physicalSize = const Size(1560, 1000);
    await t.pumpWidget(
      _wrap(
        _detail(
          status: 'finalized',
          finalizedBy: 'me',
          finalizedAt: '2026-07-01T10:00:00Z',
        ),
      ),
    );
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
}
