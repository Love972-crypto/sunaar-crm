import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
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
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';
import 'package:anvatrix_crm/widgets/empty_state.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

// Render tests for the HRMS Phase-3 · Day-3 Payroll Groups admin page with a fake
// PayrollGroupApi (no network). Asserts: the list renders with name + employee count +
// status chip; an admin can open the create side-sheet (heads + statutory + rules);
// a manager sees the list READ-ONLY (no write actions); empty + error states;
// no overflow across 1560 / 900 / 360 widths (takeException isNull).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakePayrollGroupApi extends PayrollGroupApi {
  _FakePayrollGroupApi({this.items = const [], this.error})
    : super(_DummyClient());

  final List<PayrollGroup> items;
  final Object? error;
  int createCalls = 0;
  Map<String, dynamic>? lastConfig;
  final List<
    ({
      int page,
      int limit,
      String? search,
      String? dailyWageBasis,
      bool? epfEnabled,
      bool? esiEnabled,
      bool? isActive,
    })
  >
  pageCalls = [];

  @override
  Future<PayrollGroupPage> listRegistry({
    String? search,
    String? dailyWageBasis,
    bool? epfEnabled,
    bool? esiEnabled,
    bool? isActive,
    int page = 1,
    int limit = 50,
  }) async {
    if (error != null) throw error!;
    pageCalls.add((
      page: page,
      limit: limit,
      search: search,
      dailyWageBasis: dailyWageBasis,
      epfEnabled: epfEnabled,
      esiEnabled: esiEnabled,
      isActive: isActive,
    ));
    var out = items;
    final query = search?.trim().toLowerCase();
    if (query != null && query.isNotEmpty) {
      out = out.where((g) => g.name.toLowerCase().contains(query)).toList();
    }
    if (dailyWageBasis != null) {
      out = out
          .where((g) => g.config.rules.dailyWageBasis == dailyWageBasis)
          .toList();
    }
    if (epfEnabled != null) {
      out = out
          .where((g) => g.config.statutory.pfEnabled == epfEnabled)
          .toList();
    }
    if (esiEnabled != null) {
      out = out
          .where((g) => g.config.statutory.esiEnabled == esiEnabled)
          .toList();
    }
    if (isActive != null) {
      out = out.where((g) => g.isActive == isActive).toList();
    }
    final start = (page - 1) * limit;
    final end = (start + limit).clamp(0, out.length);
    return PayrollGroupPage(
      items: start >= out.length ? const [] : out.sublist(start, end),
      page: page,
      limit: limit,
      total: out.length,
    );
  }

  @override
  Future<PayrollGroup> create({
    required String name,
    required Map<String, dynamic> config,
    bool? isActive,
  }) async {
    createCalls++;
    lastConfig = config;
    return PayrollGroup(id: 'new-id', name: name);
  }
}

// The page also reads UserApi + BranchApi (for the assign sheet); a no-op fake keeps them off
// the network even though the list screen itself never calls them.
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
  }) async => const UserPage(items: [], page: 1, limit: 200, total: 0);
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

PayrollGroup _grp({
  required String id,
  required String name,
  int employeeCount = 0,
  bool isActive = true,
  PayrollGroupConfig config = const PayrollGroupConfig(),
}) => PayrollGroup(
  id: id,
  name: name,
  employeeCount: employeeCount,
  isActive: isActive,
  config: config,
  createdAt: DateTime(2026, 1, 5),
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

Widget _wrap({required String role, required _FakePayrollGroupApi api}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<PayrollGroupApi>.value(value: api),
      Provider<UserApi>.value(value: _FakeUserApi()),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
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

void _atWidth(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _wide(WidgetTester tester) => _atWidth(tester, 1400);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  final sample = [
    _grp(
      id: 'g1',
      name: 'Factory Workers — Monthly',
      employeeCount: 12,
      config: const PayrollGroupConfig(
        grossWagesHeads: [
          PayrollHead(key: 'BASIC', name: 'Basic', isPfWage: true),
        ],
        statutory: PayrollStatutory(pfEnabled: true, esiEnabled: true),
      ),
    ),
    _grp(id: 'g2', name: 'Office Staff', employeeCount: 1),
  ];

  testWidgets('lists groups with name, employee count and status chip', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        api: _FakePayrollGroupApi(items: sample),
      ),
    );
    await _settle(tester);

    expect(find.text('Factory Workers — Monthly'), findsOneWidget);
    expect(find.text('Office Staff'), findsOneWidget);
    // Desktop count fields stay atomic numeric values.
    final table = tester.widget<DataTable>(find.byType(DataTable));
    expect((table.rows[0].cells[1].child as Text).data, '12');
    expect((table.rows[1].cells[1].child as Text).data, '1');
    // Shared AppChip status (not a cloned _statusChip).
    expect(find.text('Active'), findsWidgets);
    // Statutory policy is atomic on the desktop table: one field per column.
    expect(find.text('EPF'), findsOneWidget);
    expect(find.text('ESI'), findsOneWidget);
    expect(find.text('STATUTORY'), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('compact page owns one FilterFab and no toolbar duplicate', (
    tester,
  ) async {
    _atWidth(tester, 320);
    for (final width in const [320.0, 360.0, 390.0, 768.0, 1023.0]) {
      tester.view.physicalSize = Size(width, 1600);
      await tester.pumpWidget(
        _wrap(
          role: 'admin',
          api: _FakePayrollGroupApi(items: sample),
        ),
      );
      await _settle(tester);

      expect(find.byType(FilterFab), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.byType(AppSearchableSelect<String?>), findsNothing);
      expect(find.textContaining('Filters'), findsNothing);
      final fab = tester.widget<FilterFab>(find.byType(FilterFab));
      expect(fab.filters.map((filter) => filter.label), [
        'Daily wage basis',
        'EPF',
        'ESI',
        'Status',
      ]);
      expect(tester.takeException(), isNull);
    }

    tester.view.physicalSize = const Size(1024, 1600);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        api: _FakePayrollGroupApi(items: sample),
      ),
    );
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(FilterFab), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('1024 registry renders five atomic statutory columns', (
    tester,
  ) async {
    _atWidth(tester, 1024);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        api: _FakePayrollGroupApi(items: sample),
      ),
    );
    await _settle(tester);

    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('STATUTORY'), findsNothing);
    for (final header in const ['EPF', 'ESI', 'PT', 'LWF', 'TDS']) {
      expect(find.text(header), findsOneWidget);
    }
    final table = tester.widget<DataTable>(find.byType(DataTable));
    expect(table.columns, hasLength(14));
    expect(table.columns[1].numeric, isTrue);
    expect(table.columns[2].numeric, isTrue);
    expect(table.columns[3].numeric, isTrue);
    final registry = tester.widget<AppPagedDataTable<PayrollGroup>>(
      find.byType(AppPagedDataTable<PayrollGroup>),
    );
    expect(registry.columnFilters.keys, [4, 5, 6, 10]);
    expect(registry.columnFilters.values.map((filter) => filter.label), [
      'Daily wage basis',
      'EPF',
      'ESI',
      'Status',
    ]);
    expect(find.text('Enabled'), findsNWidgets(2));
    expect(find.text('Disabled'), findsNWidgets(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop header funnels share one exact server filter scope', (
    tester,
  ) async {
    _atWidth(tester, 1024);
    final api = _FakePayrollGroupApi(
      items: [
        _grp(id: 'calendar', name: 'Calendar active'),
        _grp(
          id: 'working',
          name: 'Working inactive',
          isActive: false,
          config: const PayrollGroupConfig(
            rules: PayrollRules(dailyWageBasis: 'working_days'),
            statutory: PayrollStatutory(esiEnabled: true),
          ),
        ),
      ],
    );
    await tester.pumpWidget(_wrap(role: 'admin', api: api));
    await _settle(tester);

    final registry = tester.widget<AppPagedDataTable<PayrollGroup>>(
      find.byType(AppPagedDataTable<PayrollGroup>),
    );
    registry.columnFilters[4]!.onChanged('working_days');
    registry.columnFilters[5]!.onChanged('false');
    registry.columnFilters[6]!.onChanged('true');
    registry.columnFilters[10]!.onChanged('false');
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Working inactive'), findsOneWidget);
    expect(find.text('Calendar active'), findsNothing);
    final call = api.pageCalls.last;
    expect(call.dailyWageBasis, 'working_days');
    expect(call.epfEnabled, isFalse);
    expect(call.esiEnabled, isTrue);
    expect(call.isActive, isFalse);
    expect(call.page, 1);
    expect(call.limit, 50);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'active status zero at 390/1024 clears filters and restores inactive rows',
    (tester) async {
      _atWidth(tester, 390);
      for (final width in const [390.0, 1024.0]) {
        tester.view.physicalSize = Size(width, 1600);
        final api = _FakePayrollGroupApi(
          items: [
            _grp(
              id: 'inactive-only',
              name: 'Inactive-only template',
              isActive: false,
            ),
          ],
        );
        await tester.pumpWidget(_wrap(role: 'admin', api: api));
        await _settle(tester);
        await tester.pump(const Duration(milliseconds: 400));

        expect(
          find.text('No matching groups'),
          findsOneWidget,
          reason: 'active-only no-results at width $width',
        );
        final empty = find.byType(EmptyState);
        final clear = find.descendant(
          of: empty,
          matching: find.text('Clear filters & search'),
        );
        expect(clear, findsOneWidget);
        expect(
          find.descendant(
            of: empty,
            matching: find.widgetWithText(AppButton, 'New group'),
          ),
          findsNothing,
        );

        await tester.tap(clear);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('Inactive-only template'), findsOneWidget);
        expect(api.pageCalls.last.isActive, isNull);
        expect(api.pageCalls.last.dailyWageBasis, isNull);
        expect(api.pageCalls.last.epfEnabled, isNull);
        expect(api.pageCalls.last.esiEnabled, isNull);
        expect(api.pageCalls.last.search, isEmpty);
        expect(find.text('No matching groups'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
  );

  testWidgets('admin can open the create side-sheet from the toolbar action', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakePayrollGroupApi(items: sample);
    await tester.pumpWidget(_wrap(role: 'admin', api: api));
    await _settle(tester);

    final newBtn = find.widgetWithText(AppButton, 'New group');
    expect(newBtn, findsOneWidget);

    await tester.tap(newBtn);
    await tester.pumpAndSettle();

    // The editor side-sheet is open with its identity field + the heads/statutory/rules sections.
    expect(find.text('New payroll group'), findsWidgets); // app bar title
    expect(find.widgetWithText(AppButton, 'Create group'), findsOneWidget);
    expect(find.widgetWithText(AppTextField, 'Group name *'), findsOneWidget);
    expect(find.text('Gross-wage heads'), findsOneWidget);
    expect(find.text('Other-deduction heads'), findsOneWidget);
    expect(find.text('Statutory deductions'), findsOneWidget);
    expect(find.text('Payroll rules'), findsOneWidget);
    expect(find.text('Daily-wage basis'), findsOneWidget);
    expect(find.text('Unused flexible-off treatment'), findsOneWidget);
    expect(find.text('Scheduled off-work multiplier'), findsOneWidget);
  });

  testWidgets('a manager sees NO write actions (read-only list)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'manager',
        api: _FakePayrollGroupApi(items: sample),
      ),
    );
    await _settle(tester);

    // The list still renders for a manager...
    expect(find.text('Factory Workers — Monthly'), findsOneWidget);
    // ...but every write affordance is absent.
    expect(find.widgetWithText(AppButton, 'New group'), findsNothing);
    expect(find.widgetWithText(AppButton, 'Edit'), findsNothing);
    expect(find.widgetWithText(AppButton, 'Deactivate'), findsNothing);
    expect(find.widgetWithText(AppButton, 'Assign employees'), findsNothing);
  });

  testWidgets('empty result → EmptyState (no blank list)', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        api: _FakePayrollGroupApi(items: const []),
      ),
    );
    await _settle(tester);
    expect(find.text('No matching groups'), findsOneWidget);
    final clear = find.descendant(
      of: find.byType(EmptyState),
      matching: find.text('Clear filters & search'),
    );
    expect(clear, findsOneWidget);
    await tester.tap(clear);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('No payroll groups'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(EmptyState),
        matching: find.widgetWithText(AppButton, 'New group'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a load error → retry view', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        api: _FakePayrollGroupApi(error: Exception('boom')),
      ),
    );
    await _settle(tester);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('no overflow across phone / tablet / desktop widths', (
    tester,
  ) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const sizes = <Size>[
      Size(320, 800),
      Size(360, 800),
      Size(390, 844),
      Size(768, 1024),
      Size(1024, 1200),
      Size(1440, 1000),
    ];
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = sizes.first;
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        api: _FakePayrollGroupApi(items: sample),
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
    expect(find.text('Factory Workers — Monthly'), findsOneWidget);
  });

  testWidgets('1024 uses a 50-row paged table with attached footer', (
    tester,
  ) async {
    _atWidth(tester, 1024);
    final api = _FakePayrollGroupApi(items: sample);
    await tester.pumpWidget(_wrap(role: 'admin', api: api));
    await _settle(tester);

    expect(find.byType(DataTable), findsOneWidget);
    final registry = tester.widget<AppPagedDataTable<PayrollGroup>>(
      find.byType(AppPagedDataTable<PayrollGroup>),
    );
    expect(registry.pageSize, 50);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
    expect(api.pageCalls.every((call) => call.limit == 50), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('group-name search is server-scoped before exact paging', (
    tester,
  ) async {
    _atWidth(tester, 1400);
    final groups = [
      for (var i = 1; i <= 50; i++) _grp(id: 'g$i', name: 'Regular group $i'),
      _grp(id: 'g51', name: 'Remote target group'),
    ];
    final api = _FakePayrollGroupApi(items: groups);
    await tester.pumpWidget(_wrap(role: 'admin', api: api));
    await _settle(tester);

    await tester.enterText(find.byType(TextField).last, 'Remote target');
    await tester.pump(const Duration(milliseconds: 350));
    await _settle(tester);

    expect(find.text('Remote target group'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(api.pageCalls.last.search, 'Remote target');
    expect(api.pageCalls.last.page, 1);
    expect(api.pageCalls.last.limit, 50);
    expect(api.pageCalls.where((call) => call.search != null), isNotEmpty);
  });

  testWidgets('compact FilterFab predicates run before the 50-row window', (
    tester,
  ) async {
    _atWidth(tester, 900);
    final groups = [
      for (var i = 1; i <= 50; i++)
        _grp(id: 'calendar-$i', name: 'Calendar group $i'),
      _grp(
        id: 'working-target',
        name: 'Working target',
        config: const PayrollGroupConfig(
          rules: PayrollRules(dailyWageBasis: 'working_days'),
        ),
      ),
    ];
    final api = _FakePayrollGroupApi(items: groups);
    await tester.pumpWidget(_wrap(role: 'admin', api: api));
    await _settle(tester);

    expect(find.text('Working target'), findsNothing);
    final fab = tester.widget<FilterFab>(find.byType(FilterFab));
    fab.filters.first.onChanged('working_days');
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Working target'), findsOneWidget);
    expect(api.pageCalls.last.dailyWageBasis, 'working_days');
    expect(api.pageCalls.last.page, 1);
    expect(api.pageCalls.last.limit, 50);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact cards reveal the next 50-row server window on demand', (
    tester,
  ) async {
    _atWidth(tester, 900);
    final groups = [
      for (var i = 1; i <= 51; i++)
        _grp(id: 'g$i', name: i == 51 ? 'Window 51 target' : 'Group $i'),
    ];
    await tester.pumpWidget(
      _wrap(
        role: 'admin',
        api: _FakePayrollGroupApi(items: groups),
      ),
    );
    await _settle(tester);

    expect(find.text('Window 51 target'), findsNothing);
    final loadMore = find.widgetWithText(AppButton, 'Load 50 more');
    await tester.ensureVisible(loadMore);
    await tester.pumpAndSettle();
    await tester.tap(loadMore);
    await _settle(tester);
    expect(find.text('Window 51 target'), findsOneWidget);
  });
}
