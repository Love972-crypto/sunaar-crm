import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/payroll_group.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/payroll_groups_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_group_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

// HRMS Phase-3 · Day-3 — render tests for the IN-PAGE bulk-assign side-sheet (Risk L-NAV-1:
// bulk-assign is an action on the Payroll Groups page, NOT a separate nav route). With a fake
// PayrollGroupApi + UserApi + BranchApi (no network), asserts: an admin can open "Assign
// employees" from a group card; the sheet lists employees as a multi-select with a branch picker;
// tapping Assign calls assignEmployees; no overflow across 1560 / 900 / 360 widths.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakePayrollGroupApi extends PayrollGroupApi {
  _FakePayrollGroupApi({this.items = const []}) : super(_DummyClient());

  final List<PayrollGroup> items;
  int assignEmployeeCalls = 0;
  List<String>? lastUserIds;
  int assignBranchCalls = 0;
  String? lastBranchId;

  @override
  Future<PayrollGroupPage> list({
    bool? isActive,
    int page = 1,
    int limit = 100,
  }) async => PayrollGroupPage(
    items: items,
    page: 1,
    limit: limit,
    total: items.length,
  );

  @override
  Future<int> assignEmployees(
    String id, {
    required List<String> userIds,
  }) async {
    assignEmployeeCalls++;
    lastUserIds = userIds;
    return userIds.length;
  }

  @override
  Future<void> assignBranch(String id, {required String? branchId}) async {
    assignBranchCalls++;
    lastBranchId = branchId;
  }
}

class _FakeUserApi extends UserApi {
  _FakeUserApi({this.items = const []}) : super(_DummyClient());
  final List<ManagedUser> items;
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
  }) async => UserPage(items: items, page: 1, limit: 200, total: items.length);
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi({this.items = const []}) : super(_DummyClient());
  final List<Branch> items;
  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async =>
      BranchPage(items: items, page: 1, limit: 100, total: items.length);
}

AppState _state() {
  final s = AppState();
  s.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Admin'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap({
  required _FakePayrollGroupApi pgApi,
  required _FakeUserApi userApi,
  required _FakeBranchApi branchApi,
}) {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<PayrollGroupApi>.value(value: pgApi),
      Provider<UserApi>.value(value: userApi),
      Provider<BranchApi>.value(value: branchApi),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const PayrollGroupsPage()),
  );
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _openAssignSheet(WidgetTester tester) async {
  final action = find.byTooltip('Assign employees');
  expect(action, findsOneWidget);
  // ACTION is intentionally the final atomic table column. Bring its shared
  // icon button into the horizontal viewport before exercising the real tap.
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
}

void main() {
  final group = PayrollGroup(
    id: 'g1',
    name: 'Factory Workers',
    employeeCount: 2,
  );
  final employees = const [
    ManagedUser(id: 'u1', name: 'Asha Rao', empCode: 'E001'),
    ManagedUser(id: 'u2', name: 'Vikram Singh', empCode: 'E002'),
  ];
  final branches = const [
    Branch(id: 'b1', name: 'Head Office'),
    Branch(id: 'b2', name: 'Plant 2'),
  ];

  testWidgets('admin opens the assign side-sheet from a group card', (
    tester,
  ) async {
    _size(tester, const Size(1400, 1600));
    await tester.pumpWidget(
      _wrap(
        pgApi: _FakePayrollGroupApi(items: [group]),
        userApi: _FakeUserApi(items: employees),
        branchApi: _FakeBranchApi(items: branches),
      ),
    );
    await _settle(tester);

    // Desktop registry actions are intentionally icon-only inside the atomic
    // table; the shared AppButton keeps the full accessible tooltip/label.
    final assignBtn = find.byTooltip('Assign employees');
    expect(assignBtn, findsOneWidget);

    await _openAssignSheet(tester);

    // Sheet header + mode toggle (Unassigned/Assigned members) + search + the
    // multi-select employees (unassigned mode loads on open).
    expect(find.text('Assign employees'), findsWidgets); // app bar + button
    expect(find.text('Assigning to "Factory Workers"'), findsOneWidget);
    expect(find.text('Unassigned'), findsOneWidget); // add-mode toggle
    expect(find.text('Assigned members'), findsOneWidget); // remove-mode toggle
    expect(find.text('Search'), findsWidgets); // search field label
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(find.text('Vikram Singh'), findsOneWidget);
  });

  testWidgets('selecting an employee and tapping Assign calls assignEmployees', (
    tester,
  ) async {
    _size(tester, const Size(1400, 1600));
    final pgApi = _FakePayrollGroupApi(items: [group]);
    await tester.pumpWidget(
      _wrap(
        pgApi: pgApi,
        userApi: _FakeUserApi(items: employees),
        branchApi: _FakeBranchApi(items: branches),
      ),
    );
    await _settle(tester);

    await _openAssignSheet(tester);

    // Tick the first employee.
    await tester.tap(find.text('Asha Rao'));
    await tester.pump();

    // The save-bar button reflects the selection count ("Assign 1"), distinct from
    // the card action that opened the sheet.
    await tester.tap(find.widgetWithText(AppButton, 'Assign 1'));
    await tester.pumpAndSettle();

    expect(pgApi.assignEmployeeCalls, 1);
    expect(pgApi.lastUserIds, contains('u1'));
  });

  testWidgets(
    'no overflow across phone / tablet / desktop widths in the assign sheet',
    (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      const sizes = <Size>[Size(360, 800), Size(900, 1200), Size(1560, 1000)];
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1560, 1000);
      await tester.pumpWidget(
        _wrap(
          pgApi: _FakePayrollGroupApi(items: [group]),
          userApi: _FakeUserApi(items: employees),
          branchApi: _FakeBranchApi(items: branches),
        ),
      );
      await _settle(tester);

      // Open the sheet first (wide), then resize through every breakpoint.
      await _openAssignSheet(tester);

      for (final s in sizes) {
        tester.view.physicalSize = s;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(
          tester.takeException(),
          isNull,
          reason:
              'overflow/paint error at ${s.width.toInt()}x${s.height.toInt()}',
        );
      }
      expect(find.text('Asha Rao'), findsOneWidget);
    },
  );
}
