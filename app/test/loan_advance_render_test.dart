import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/loan_advance_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/loans_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

// Render tests for the HRMS Phase-4 · Day-7 Loan/Advance admin page mounted
// DIRECTLY via MultiProvider with fake LoansApi + UserApi (no network). Asserts:
// the list renders identity + Outstanding + status chip; an admin can open the
// record side-sheet and sees Edit/Cancel/View-logs; a manager sees the
// list READ-ONLY (View logs only); the cancel confirm requires the shared dialog;
// View logs opens its ledger sheet; empty + error states; no overflow across
// 360 / 900 / 1560 widths (takeException isNull).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeLoansApi extends LoansApi {
  _FakeLoansApi({this.items = const [], this.error, this.logEntries = const []})
    : super(_DummyClient());

  final List<EmployeeLoan> items;
  final Object? error;
  final List<RecoveryLogEntry> logEntries;
  int createCalls = 0;
  int updateCalls = 0;
  String? lastUpdateStatus;

  @override
  Future<List<EmployeeLoan>> list({String? userId, String? status}) async {
    if (error != null) throw error!;
    var out = items;
    if (status != null && status.isNotEmpty) {
      out = out.where((l) => l.status == status).toList();
    }
    return out;
  }

  @override
  Future<EmployeeLoan> create({
    required String userId,
    required double principal,
    required double installment,
    String? reason,
    String? disbursedOn,
  }) async {
    createCalls++;
    return EmployeeLoan(
      id: 'new-id',
      userId: userId,
      principal: principal,
      installment: installment,
      totalDebit: 0,
      outstanding: principal,
      status: 'active',
    );
  }

  @override
  Future<EmployeeLoan> update(
    String id, {
    double? installment,
    String? status,
    String? reason,
  }) async {
    updateCalls++;
    lastUpdateStatus = status;
    final base = items.firstWhere((l) => l.id == id, orElse: () => items.first);
    return EmployeeLoan(
      id: base.id,
      userId: base.userId,
      principal: base.principal,
      installment: installment ?? base.installment,
      totalDebit: base.totalDebit,
      outstanding: base.outstanding,
      status: status ?? base.status,
      reason: reason ?? base.reason,
      employeeName: base.employeeName,
      empCode: base.empCode,
    );
  }

  @override
  Future<List<RecoveryLogEntry>> logs(String id) async => logEntries;
}

class _FakeUserApi extends UserApi {
  _FakeUserApi({this.employees = const []}) : super(_DummyClient());
  final List<ManagedUser> employees;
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
  }) async => UserPage(
    items: employees,
    page: 1,
    limit: limit,
    total: employees.length,
  );
}

EmployeeLoan _loan({
  required String id,
  String? name = 'Ramesh Kumar',
  String? empCode = 'EMP-0421',
  String? branchName = 'Andheri',
  double principal = 20000,
  double installment = 2000,
  double totalDebit = 6000,
  double outstanding = 14000,
  String status = 'active',
  String? reason = 'Festival advance',
}) => EmployeeLoan(
  id: id,
  userId: 'u-$id',
  principal: principal,
  installment: installment,
  totalDebit: totalDebit,
  outstanding: outstanding,
  status: status,
  reason: reason,
  employeeName: name,
  empCode: empCode,
  branchName: branchName,
);

AppState _state({required String role}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: role, name: 'Admin'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap({
  required String role,
  required _FakeLoansApi loans,
  _FakeUserApi? users,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<LoansApi>.value(value: loans),
      Provider<UserApi>.value(value: users ?? _FakeUserApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: const LoanAdvancePage(),
    ),
  );
}

Finder _appButton(String label) => find.byWidgetPredicate(
  (widget) => widget is AppButton && widget.label == label,
  description: 'AppButton($label)',
);

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1600);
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

Future<void> _revealTableActions(WidgetTester tester) async {
  final horizontal = find.byWidgetPredicate(
    (widget) =>
        widget is SingleChildScrollView &&
        widget.scrollDirection == Axis.horizontal,
  );
  expect(horizontal, findsWidgets);
  await tester.drag(horizontal.last, const Offset(-1400, 0));
  await tester.pumpAndSettle();
}

void main() {
  final sample = [
    _loan(id: 'l1'),
    _loan(
      id: 'l2',
      name: 'Sita Devi',
      empCode: 'EMP-0099',
      branchName: 'Bandra',
      principal: 10000,
      installment: 5000,
      totalDebit: 10000,
      outstanding: 0,
      status: 'active',
      reason: null,
    ),
  ];

  testWidgets('lists loans with identity, Outstanding and status chip', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        loans: _FakeLoansApi(items: sample),
      ),
    );
    await _settle(tester);

    // Employee identity (name + code chip).
    expect(find.text('Ramesh Kumar'), findsOneWidget);
    expect(find.text('Sita Devi'), findsOneWidget);
    expect(
      find.text('EMP-0421'),
      findsOneWidget,
    ); // employee code — never '#'-prefixed

    // Outstanding (the reconciling number) + the money labels.
    expect(find.text('OUTSTANDING'), findsOneWidget);
    expect(
      find.text('₹14,000'),
      findsOneWidget,
    ); // l1 outstanding, Indian grouping
    // Shared AppChip status (not a hand-rolled badge).
    expect(find.byType(AppChip), findsWidgets);
    expect(find.text('Active'), findsWidgets);
    // The reason note renders.
    expect(find.text('Festival advance'), findsOneWidget);
  });

  testWidgets('admin can open the record side-sheet from the toolbar action', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeLoansApi(items: sample);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        loans: api,
        users: _FakeUserApi(
          employees: [
            const ManagedUser(id: 'u1', name: 'New Hire', empCode: 'EMP-1000'),
          ],
        ),
      ),
    );
    await _settle(tester);

    final recordBtn = _appButton('Record loan');
    expect(recordBtn, findsOneWidget);

    await tester.tap(recordBtn);
    await tester.pumpAndSettle();

    // The editor side-sheet is open with its identity + amount + EMI fields.
    expect(find.text('Record loan / advance'), findsWidgets); // app bar title
    expect(find.text('Employee *'), findsOneWidget);
    expect(find.text('Loan / advance amount (₹) *'), findsOneWidget);
    expect(find.text('Installment per run (EMI) (₹) *'), findsOneWidget);
  });

  testWidgets('admin sees Edit / Cancel / View-logs on an active loan', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        loans: _FakeLoansApi(items: sample),
      ),
    );
    await _settle(tester);

    expect(_appButton('View logs'), findsWidgets);
    expect(_appButton('Edit'), findsWidgets);
    expect(_appButton('Cancel loan'), findsWidgets);
  });

  testWidgets('cancel opens the shared confirm dialog with consequence copy', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeLoansApi(items: [sample.first]);
    await tester.pumpWidget(_wrap(role: 'admin', loans: api));
    await _settle(tester);

    await _revealTableActions(tester);
    await tester.tap(_appButton('Cancel loan').first);
    await tester.pumpAndSettle();

    // The shared confirm dialog (danger) with the business consequence + the two
    // labelled buttons.
    expect(find.text('Cancel this loan?'), findsOneWidget);
    expect(_appButton('Keep loan'), findsOneWidget);
    expect(_appButton('Cancel loan'), findsWidgets);

    // Confirming fires the cancel (status → cancelled) through the same guard.
    await tester.tap(_appButton('Cancel loan').last);
    await tester.pumpAndSettle();
    expect(api.updateCalls, 1);
    expect(api.lastUpdateStatus, 'cancelled');
  });

  testWidgets('View logs opens the recovery ledger sheet', (tester) async {
    _wide(tester);
    final api = _FakeLoansApi(
      items: [sample.first],
      logEntries: const [
        RecoveryLogEntry(
          id: 'r1',
          amount: 2000,
          runId: 'run1',
          periodStart: '2026-05-01',
          periodEnd: '2026-05-31',
          appliedAt: '2026-06-02T10:00:00Z',
        ),
      ],
    );
    await tester.pumpWidget(_wrap(role: 'admin', loans: api));
    await _settle(tester);

    await _revealTableActions(tester);
    await tester.tap(_appButton('View logs').first);
    await tester.pumpAndSettle();

    // The ledger sheet with the reconciliation footer + a recovered-by-run row.
    expect(find.text('Recovery logs'), findsWidgets);
    expect(find.text('Recovered so far'), findsOneWidget);
    expect(find.text('-₹2,000'), findsOneWidget); // the run's recovered amount
    // Canonical dd-MMM-yyyy range (§4.7 — never a raw ISO string in visible UI).
    expect(find.text('01-May-2026 - 31-May-2026'), findsOneWidget);
  });

  testWidgets('a manager sees NO write actions (read-only list)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'manager',
        loans: _FakeLoansApi(items: sample),
      ),
    );
    await _settle(tester);

    // The list still renders for a manager...
    expect(find.text('Ramesh Kumar'), findsOneWidget);
    // ...but every write affordance is absent (View logs stays — it's a read).
    expect(_appButton('Record loan'), findsNothing);
    expect(_appButton('Edit'), findsNothing);
    expect(_appButton('Cancel loan'), findsNothing);
    expect(_appButton('View logs'), findsWidgets);
  });

  testWidgets('empty result → EmptyState (no blank list)', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        loans: _FakeLoansApi(items: const []),
      ),
    );
    await _settle(tester);
    expect(find.text('No matching loans'), findsOneWidget);
    expect(find.text('Clear filters & search'), findsOneWidget);
  });

  testWidgets('a load error → retry view', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        loans: _FakeLoansApi(error: Exception('boom')),
      ),
    );
    await _settle(tester);
    expect(find.text('Retry'), findsOneWidget);
  });

  for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
    final modeLabel = themeMode == ThemeMode.dark ? 'dark' : 'light';
    testWidgets('1023 cards and 1024 atomic table render in $modeLabel mode', (
      tester,
    ) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1023, 1000);
      await tester.pumpWidget(
        _wrap(
          role: 'admin',
          loans: _FakeLoansApi(items: sample),
          themeMode: themeMode,
        ),
      );
      await _settle(tester);

      expect(find.byType(DataTable), findsNothing);
      final compactFab = tester.widget<FilterFab>(find.byType(FilterFab));
      expect(compactFab.filters.map((filter) => filter.label), [
        'Branch',
        'Disbursed on',
        'Status',
      ]);
      expect(find.text('Outstanding'), findsWidgets);
      expect(find.byType(AppTablePaginationFooter), findsNothing);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(1024, 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(DataTable), findsOneWidget);
      final registryFinder = find.byType(AppPagedDataTable<EmployeeLoan>);
      final registry = tester.widget<AppPagedDataTable<EmployeeLoan>>(
        registryFinder,
      );
      expect(registry.pageSize, 50);
      expect(registry.naturalHeight, isTrue);
      expect(registry.columnFilters.keys, [2, 7, 9]);
      expect(registry.columnFilters.values.map((filter) => filter.label), [
        'Branch',
        'Disbursed on',
        'Status',
      ]);
      expect(tester.getSize(registryFinder).height, lessThan(600));
      expect(find.text('EMP CODE'), findsOneWidget);
      expect(find.text('OUTSTANDING'), findsOneWidget);
      expect(find.byType(AppTablePaginationFooter), findsOneWidget);
      expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('no overflow across phone / tablet / desktop widths', (
    tester,
  ) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const sizes = <Size>[
      Size(360, 800),
      Size(900, 1200),
      Size(901, 1200),
      Size(1560, 1000),
    ];
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = sizes.first;
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        loans: _FakeLoansApi(items: sample),
      ),
    );
    await _settle(tester);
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
    expect(find.text('Ramesh Kumar'), findsOneWidget);
  });

  testWidgets('compact loan cards render at most 50 until Load more', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final loans = [
      for (var i = 1; i <= 51; i++)
        _loan(
          id: 'l$i',
          name: i == 51 ? 'Window 51 borrower' : 'Borrower $i',
          empCode: 'EMP-${i.toString().padLeft(4, '0')}',
        ),
    ];
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        loans: _FakeLoansApi(items: loans),
      ),
    );
    await _settle(tester);

    expect(find.text('Window 51 borrower'), findsNothing);
    final loadMore = _appButton('Load 50 more');
    await tester.ensureVisible(loadMore);
    await tester.pumpAndSettle();
    await tester.tap(loadMore);
    await _settle(tester);
    expect(find.text('Window 51 borrower'), findsOneWidget);
  });
}
