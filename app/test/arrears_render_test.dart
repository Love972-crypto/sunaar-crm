import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/arrears_page.dart';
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

// Render tests for the HRMS Phase-4 · Day-7 Arrears admin page mounted DIRECTLY
// via MultiProvider with fake ArrearsApi + UserApi (no network). Asserts: the
// list renders identity + Outstanding + status chip; an admin can open the add
// side-sheet and sees Edit/Cancel/View-logs; the cancel confirm uses the shared
// dialog; View logs opens its payout ledger; a manager sees the list
// READ-ONLY; empty + error; no overflow across 360 / 900 / 1560 widths.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeArrearsApi extends ArrearsApi {
  _FakeArrearsApi({
    this.items = const [],
    this.error,
    this.logEntries = const [],
  }) : super(_DummyClient());

  final List<EmployeeArrears> items;
  final Object? error;
  final List<RecoveryLogEntry> logEntries;
  int createCalls = 0;
  int updateCalls = 0;
  String? lastUpdateStatus;

  @override
  Future<List<EmployeeArrears>> list({String? userId, String? status}) async {
    if (error != null) throw error!;
    var out = items;
    if (status != null && status.isNotEmpty) {
      out = out.where((a) => a.status == status).toList();
    }
    return out;
  }

  @override
  Future<EmployeeArrears> create({
    required String userId,
    required double amount,
    String? reason,
    String? effectiveOn,
  }) async {
    createCalls++;
    return EmployeeArrears(
      id: 'new-id',
      userId: userId,
      amountCreated: amount,
      amountPaid: 0,
      outstanding: amount,
      status: 'pending',
    );
  }

  @override
  Future<EmployeeArrears> update(
    String id, {
    double? amount,
    String? status,
    String? reason,
  }) async {
    updateCalls++;
    lastUpdateStatus = status;
    final base = items.firstWhere((a) => a.id == id, orElse: () => items.first);
    return EmployeeArrears(
      id: base.id,
      userId: base.userId,
      amountCreated: amount ?? base.amountCreated,
      amountPaid: base.amountPaid,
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

EmployeeArrears _arrears({
  required String id,
  String? name = 'Ramesh Kumar',
  String? empCode = 'EMP-0421',
  String? branchName = 'Andheri',
  double amountCreated = 5000,
  double amountPaid = 2000,
  double outstanding = 3000,
  String status = 'pending',
  String? reason = 'Revised increment',
}) => EmployeeArrears(
  id: id,
  userId: 'u-$id',
  amountCreated: amountCreated,
  amountPaid: amountPaid,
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
  required _FakeArrearsApi arrears,
  _FakeUserApi? users,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<ArrearsApi>.value(value: arrears),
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
      home: const ArrearsPage(),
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
  await tester.drag(horizontal.last, const Offset(-1200, 0));
  await tester.pumpAndSettle();
}

void main() {
  final sample = [
    _arrears(id: 'a1'),
    _arrears(
      id: 'a2',
      name: 'Sita Devi',
      empCode: 'EMP-0099',
      branchName: 'Bandra',
      amountCreated: 8000,
      amountPaid: 0,
      outstanding: 8000,
      reason: null,
    ),
  ];

  testWidgets('lists arrears with identity, Outstanding and status chip', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        arrears: _FakeArrearsApi(items: sample),
      ),
    );
    await _settle(tester);

    expect(find.text('Ramesh Kumar'), findsOneWidget);
    expect(find.text('Sita Devi'), findsOneWidget);
    expect(
      find.text('EMP-0421'),
      findsOneWidget,
    ); // employee code — never '#'-prefixed

    expect(find.text('OUTSTANDING'), findsOneWidget);
    expect(find.text('₹3,000'), findsOneWidget); // a1 outstanding
    expect(find.byType(AppChip), findsWidgets);
    expect(find.text('Pending'), findsWidgets);
    expect(find.text('Revised increment'), findsOneWidget);
  });

  testWidgets('admin can open the add side-sheet from the toolbar action', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeArrearsApi(items: sample);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        arrears: api,
        users: _FakeUserApi(
          employees: [
            const ManagedUser(id: 'u1', name: 'New Hire', empCode: 'EMP-1000'),
          ],
        ),
      ),
    );
    await _settle(tester);

    final addBtn = _appButton('Add arrears');
    expect(addBtn, findsOneWidget);

    await tester.tap(addBtn);
    await tester.pumpAndSettle();

    expect(find.text('Add arrears'), findsWidgets); // app bar title + button
    expect(find.text('Employee *'), findsOneWidget);
    expect(find.text('Arrears amount (₹) *'), findsOneWidget);
  });

  testWidgets('admin sees Edit / Cancel / View-logs on a pending arrears', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        arrears: _FakeArrearsApi(items: sample),
      ),
    );
    await _settle(tester);

    expect(_appButton('View logs'), findsWidgets);
    expect(_appButton('Edit'), findsWidgets);
    expect(_appButton('Cancel arrears'), findsWidgets);
  });

  testWidgets('cancel opens the shared confirm dialog and fires the update', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeArrearsApi(items: [sample.first]);
    await tester.pumpWidget(_wrap(role: 'admin', arrears: api));
    await _settle(tester);

    await _revealTableActions(tester);
    await tester.tap(_appButton('Cancel arrears').first);
    await tester.pumpAndSettle();

    expect(find.text('Cancel these arrears?'), findsOneWidget);
    expect(_appButton('Keep arrears'), findsOneWidget);

    await tester.tap(_appButton('Cancel arrears').last);
    await tester.pumpAndSettle();
    expect(api.updateCalls, 1);
    expect(api.lastUpdateStatus, 'cancelled');
  });

  testWidgets('View logs opens the payout ledger sheet', (tester) async {
    _wide(tester);
    final api = _FakeArrearsApi(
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
    await tester.pumpWidget(_wrap(role: 'admin', arrears: api));
    await _settle(tester);

    await _revealTableActions(tester);
    await tester.tap(_appButton('View logs').first);
    await tester.pumpAndSettle();

    expect(find.text('Payout logs'), findsWidgets);
    expect(find.text('Paid so far'), findsOneWidget);
    expect(find.text('+₹2,000'), findsOneWidget); // the run's paid amount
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
        arrears: _FakeArrearsApi(items: sample),
      ),
    );
    await _settle(tester);

    expect(find.text('Ramesh Kumar'), findsOneWidget);
    expect(_appButton('Add arrears'), findsNothing);
    expect(_appButton('Edit'), findsNothing);
    expect(_appButton('Cancel arrears'), findsNothing);
    expect(_appButton('View logs'), findsWidgets);
  });

  testWidgets('empty result → EmptyState (no blank list)', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        arrears: _FakeArrearsApi(items: const []),
      ),
    );
    await _settle(tester);
    expect(find.text('No matching arrears'), findsOneWidget);
    expect(find.text('Clear filters & search'), findsOneWidget);
  });

  testWidgets('a load error → retry view', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        arrears: _FakeArrearsApi(error: Exception('boom')),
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
          arrears: _FakeArrearsApi(items: sample),
          themeMode: themeMode,
        ),
      );
      await _settle(tester);

      expect(find.byType(DataTable), findsNothing);
      final compactFab = tester.widget<FilterFab>(find.byType(FilterFab));
      expect(compactFab.filters.map((filter) => filter.label), [
        'Branch',
        'Effective on',
        'Status',
      ]);
      expect(find.text('Outstanding'), findsWidgets);
      expect(find.byType(AppTablePaginationFooter), findsNothing);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(1024, 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(DataTable), findsOneWidget);
      final registryFinder = find.byType(AppPagedDataTable<EmployeeArrears>);
      final registry = tester.widget<AppPagedDataTable<EmployeeArrears>>(
        registryFinder,
      );
      expect(registry.pageSize, 50);
      expect(registry.naturalHeight, isTrue);
      expect(registry.columnFilters.keys, [2, 6, 8]);
      expect(registry.columnFilters.values.map((filter) => filter.label), [
        'Branch',
        'Effective on',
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
        arrears: _FakeArrearsApi(items: sample),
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

  testWidgets('compact arrears cards render at most 50 until Load more', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final entries = [
      for (var i = 1; i <= 51; i++)
        _arrears(
          id: 'a$i',
          name: i == 51 ? 'Window 51 employee' : 'Employee $i',
          empCode: 'EMP-${i.toString().padLeft(4, '0')}',
        ),
    ];
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        arrears: _FakeArrearsApi(items: entries),
      ),
    );
    await _settle(tester);

    expect(find.text('Window 51 employee'), findsNothing);
    final loadMore = _appButton('Load 50 more');
    await tester.ensureVisible(loadMore);
    await tester.pumpAndSettle();
    await tester.tap(loadMore);
    await _settle(tester);
    expect(find.text('Window 51 employee'), findsOneWidget);
  });
}
