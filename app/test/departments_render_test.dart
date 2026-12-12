import 'dart:io';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/department.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/department_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/departments_page.dart';
import 'package:anvatrix_crm/pages/app/sheets.dart';
import 'package:anvatrix_crm/widgets/anv_chip.dart';
import 'package:anvatrix_crm/widgets/anv_form.dart';
import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/widgets/anv_record_row.dart';
import 'package:anvatrix_crm/widgets/anv_searchable_select.dart';
import 'package:anvatrix_crm/widgets/anv_side_sheet.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

import 'support/app_text_field_finders.dart';
import 'support/g7_harness.dart';

// Render-verifies the Day-29 Department screens in every mandatory state + RBAC
// affordance + the mandatory-field validator, wide AND narrow. Fakes the APIs.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const _d1 = Department(
  id: '11111111-1111-1111-1111-111111111111',
  name: 'Sales',
  branchId: 'b1',
  branchName: 'HQ Bengaluru',
  headUserId: 'u1',
  headName: 'Asha Rao',
  employeeCount: 3,
);
const _d2 = Department(
  id: '22222222-2222-2222-2222-222222222222',
  name: 'Old Team',
  branchId: 'b1',
  branchName: 'HQ Bengaluru',
  isActive: false,
);

/// The row that actually stresses a reflow. `_d1`/`_d2` carry short strings, so
/// a width sweep over them alone would report "clean" for the wrong reason — the
/// content never came near the edge. Every cell here is long, and the headcount
/// is four digits so the EMPLOYEES pill is at its widest.
const _dLong = Department(
  id: '33333333-3333-3333-3333-333333333333',
  name: 'Enterprise Customer Success and Renewals',
  branchId: 'b1',
  branchName: 'Bengaluru Whitefield Technology Campus',
  headUserId: 'u2',
  headName: 'Vikramaditya Raghunathan Nair',
  employeeCount: 1234,
);

// A long list to exercise the in-memory 50-row window + its "Show more" footer.
List<Department> _manyDepts(int n) => [
  for (var i = 0; i < n; i++)
    Department(
      id: 'd$i',
      name: 'Dept $i',
      branchId: 'b1',
      branchName: 'HQ',
      employeeCount: 1,
    ),
];

DioException _dioErr() => DioException(
  requestOptions: RequestOptions(path: '/v1/departments'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/departments'),
    statusCode: 500,
    data: const {'error': 'internal_error'},
  ),
  type: DioExceptionType.badResponse,
);

class _FakeDepartmentApi extends DepartmentApi {
  _FakeDepartmentApi({this.depts = const [], this.error})
    : super(_DummyClient());
  final List<Department> depts;
  final Object? error;
  bool createCalled = false;

  @override
  Future<DepartmentPage> list({
    String? branchId,
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) async {
    if (error != null) throw error!;
    final query = search?.trim().toLowerCase() ?? '';
    final rows = query.isEmpty
        ? depts
        : depts
              .where(
                (department) => department.name.toLowerCase().contains(query),
              )
              .toList();
    final start = (page - 1) * limit;
    return DepartmentPage(
      items: start >= rows.length
          ? const []
          : rows.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: rows.length,
    );
  }

  @override
  Future<DepartmentPage> listRegistry({
    String? branchId,
    String? search,
    bool? active,
    String? headState,
    int page = 1,
    int limit = 200,
  }) async {
    if (error != null) throw error!;
    final query = search?.trim().toLowerCase() ?? '';
    final rows = depts.where((department) {
      final matchesSearch =
          query.isEmpty ||
          [department.name, department.branchName, department.headName]
              .whereType<String>()
              .any((value) => value.toLowerCase().contains(query));
      final matchesBranch = branchId == null || department.branchId == branchId;
      final matchesActive = active == null || department.isActive == active;
      final assigned = department.headUserId != null;
      final matchesHead =
          headState == null ||
          (headState == 'assigned' && assigned) ||
          (headState == 'unassigned' && !assigned);
      return matchesSearch && matchesBranch && matchesActive && matchesHead;
    }).toList();
    final start = (page - 1) * limit;
    return DepartmentPage(
      items: start >= rows.length
          ? const []
          : rows.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: rows.length,
    );
  }

  @override
  Future<Department> create({
    required String name,
    required String branchId,
    String? headUserId,
  }) async {
    createCalled = true;
    return _d1;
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
  }) async {
    return BranchPage(
      items: const [
        Branch(id: 'b1', name: 'HQ Bengaluru', code: 'BLR-HQ'),
        Branch(id: 'b2', name: 'Pune Annexe', code: 'PNQ-01'),
      ],
      page: 1,
      limit: 100,
      total: 1,
    );
  }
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
  }) async {
    return UserPage(
      items: const [
        ManagedUser(id: 'u1', name: 'Asha Rao', role: 'admin', branchId: 'b1'),
        ManagedUser(
          id: 'u2',
          name: 'Vikram Nair',
          role: 'manager',
          branchId: 'b2',
        ),
      ],
      page: 1,
      limit: 200,
      total: 1,
    );
  }
}

AppState _stateWithRole(String role) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: role, name: 'Tester'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrapShell(
  Widget child, {
  required DepartmentApi api,
  AppState? appState,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<DepartmentApi>.value(value: api),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<UserApi>.value(value: _FakeUserApi()),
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
      home: child,
    ),
  );
}

Widget _wrapPage(
  Widget child, {
  required DepartmentApi api,
  AppState? appState,
}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<DepartmentApi>.value(value: api),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<UserApi>.value(value: _FakeUserApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );
}

/// The grab handle by its contract size, not by a key — `34:92` draws one and
/// `36:74` does not, so the size IS the assertion.
bool _hasGrabHandle(WidgetTester t) => t
    .widgetList<Container>(find.byType(Container))
    .any(
      (Container c) =>
          c.constraints?.maxWidth == AnvComponentGeometry.bottomSheetHandleW &&
          c.constraints?.maxHeight == AnvComponentGeometry.bottomSheetHandleH,
    );

/// The real entry point: the list's Add button. Every form case goes through
/// it, because the page is sheet-only content now — pumping it as `home:` would
/// host it in a chrome no frame draws (and with no Material above it).
Widget opener() => Builder(
  builder: (ctx) => Scaffold(
    body: Center(
      child: ElevatedButton(
        onPressed: () => openAddDepartmentSheet(ctx),
        child: const Text('open'),
      ),
    ),
  ),
);

/// The searchable select's tappable trigger, addressed by its own label rather
/// than by an InkWell index — the form has two of them.
Finder _selectTrigger(String label) => find
    .descendant(
      of: find.byWidgetPredicate(
        (w) => w is AnvSearchableSelect<String?> && w.label == label,
        description: 'the "$label" select',
      ),
      matching: find.byType(InkWell),
    )
    .first;

/// A two-route host for the one assertion a bare `home:` cannot make: what the
/// URL says after the deep-linked sheet closes. The ROUTE TABLE case above pins
/// that the real router maps `/app/departments/new` to this same page with the
/// same flag, so the pair covers the wiring and the behaviour between them.
GoRouter _deepLinkRouter() => GoRouter(
  initialLocation: '/app/departments/new',
  routes: <RouteBase>[
    GoRoute(
      path: '/app/departments',
      builder: (_, _) => const DepartmentsPage(),
    ),
    GoRoute(
      path: '/app/departments/new',
      builder: (_, _) => const DepartmentsPage(openAdd: true),
    ),
  ],
);

Widget _routedHost({required DepartmentApi api, required GoRouter router}) {
  final state = _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<DepartmentApi>.value(value: api),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<UserApi>.value(value: _FakeUserApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

/// The edit arm of [opener], for the cases that need a pre-filled form.
Widget _editOpener(Department d) => Builder(
  builder: (ctx) => Scaffold(
    body: Center(
      child: ElevatedButton(
        onPressed: () => openEditDepartmentSheet(ctx, d),
        child: const Text('open'),
      ),
    ),
  ),
);

/// What the select's closed trigger READS — the only place a dropped value or a
/// missing synthetic row is observable. The select renders its caption first and
/// the trigger's own line second, so this takes the second.
String _triggerLabel(String label) {
  final Iterable<Text> texts = find
      .descendant(
        of: find.byWidgetPredicate(
          (w) => w is AnvSearchableSelect<String?> && w.label == label,
          description: 'the "$label" select',
        ),
        matching: find.byType(Text),
      )
      .evaluate()
      .map((Element e) => e.widget as Text);
  return texts.length < 2 ? '' : (texts.elementAt(1).data ?? '');
}

Future<void> _openSheet(WidgetTester t) async {
  await t.tap(find.text('open'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

void _compact(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _size(WidgetTester tester, double width, [double height = 1200]) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

/// Applies a text scale to the screen from INSIDE the `MaterialApp`.
///
/// A `MediaQuery` above the app would be thrown away: `WidgetsApp` builds its
/// own via `MediaQuery.fromView`, which derives the data from the view rather
/// than inheriting an ancestor's. Wrapping `home:` is the only placement the
/// page actually reads.
Widget _scaled(double scale, Widget child) => Builder(
  builder: (BuildContext ctx) => MediaQuery(
    data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
    child: child,
  ),
);

void main() {
  for (final dark in [false, true]) {
    for (final width in [1023.0, 1024.0]) {
      testWidgets(
        'Departments filters use ${width >= 1024 ? 'headers' : 'one FAB'} at '
        '${width.toInt()} in ${dark ? 'dark' : 'light'} mode',
        (tester) async {
          _size(tester, width);
          await tester.pumpWidget(
            _wrapShell(
              const DepartmentsPage(),
              api: _FakeDepartmentApi(depts: [_d1, _d2]),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          if (width >= 1024) {
            // The frames put a 12x12 funnel in BRANCH, HEAD and STATUS
            // (600:20294, 600:20297, 600:20302) and nowhere else, which is the
            // same three the screen has always filtered on.
            final table = tester.widget<AnvPagedTable<Department>>(
              find.byType(AnvPagedTable<Department>),
            );
            final filtered = <int>[
              for (int i = 0; i < table.columns.length; i++)
                if (table.columns[i].filter != null) i,
            ];
            expect(filtered, [1, 2, 4]);
            expect(filtered.map((i) => table.columns[i].filter!.label), [
              'Branch',
              'Head',
              'Status',
            ]);
            expect(find.byIcon(Icons.filter_alt_outlined), findsNWidgets(3));
            expect(find.byType(FilterFab), findsNothing);
          } else {
            final fab = tester.widget<FilterFab>(find.byType(FilterFab));
            expect(fab.filters.map((filter) => filter.label), [
              'Branch',
              'Head',
              'Status',
            ]);
            expect(find.byType(DataTable), findsNothing);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('Departments head header filter scopes rows before paging', (
    tester,
  ) async {
    _size(tester, 1024);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1, _d2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final table = tester.widget<AnvPagedTable<Department>>(
      find.byType(AnvPagedTable<Department>),
    );
    table.columns[2].filter!.onChanged('unassigned');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Old Team'), findsOneWidget);
    expect(find.text('Sales'), findsNothing);
    // 600:20428's line, not AppTablePaginationFooter's (D-373 s1).
    expect(find.text('1 department \u00b7 page 1 of 1'), findsOneWidget);
    expect(find.textContaining('Total pages'), findsNothing);
  });

  testWidgets('DepartmentsPage renders the list', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1, _d2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Sales'), findsOneWidget);
    expect(find.textContaining('Asha Rao'), findsOneWidget); // head
    expect(find.text('Inactive'), findsOneWidget); // _d2
    expect(find.text('HQ Bengaluru'), findsWidgets); // branch tag
    // Material's DataTable cannot draw 600:20289 — a 54 header on a solid fill
    // with measured column tracks — so the adopted shell replaces it.
    expect(find.byType(AnvPagedTable<Department>), findsOneWidget);
    expect(find.byType(DataTable), findsNothing);
    expect(find.text('DEPARTMENT'), findsOneWidget);
    expect(find.text('BRANCH'), findsOneWidget);
    expect(find.text('HEAD'), findsOneWidget);
    expect(find.text('EMPLOYEES'), findsOneWidget);
    expect(find.text('STATUS'), findsOneWidget);
    expect(find.text('ACTION'), findsOneWidget);
    // The branch is a metadata TAG and the status is a real chip — one row of
    // 60:656 uses both, which is why they are different widgets. Assert WHICH
    // cell is which: "findsWidgets" on the type passes while either one is
    // still a tag, so it proves nothing about the branch cell.
    Finder tagWith(String text) => find.descendant(
      of: find.byType(AnvTableTag),
      matching: find.text(text),
    );
    // Both fixture rows sit in HQ Bengaluru, so this is two tags, not one.
    expect(tagWith('HQ Bengaluru'), findsNWidgets(2)); // 600:20309
    expect(tagWith('3'), findsOneWidget); // 600:20314, _d1's headcount pill
    expect(
      find.descendant(of: find.byType(AnvChip), matching: find.text('Active')),
      findsOneWidget,
    ); // 600:20317 IS a Status chip instance
    // And the frame's own column track, so a hand-authored width fails.
    expect(
      tester.getSize(find.byKey(anvHeaderTrackKey('DEPARTMENT'))).width,
      128,
    );
    // The count is drawn ONCE, in the card footer `600:20428`. The page-header
    // chip was a second copy of the same number on the same screen; the owner
    // ruled it out on 11-Sep-2026 (`D-385`), closing the consequence `D-373`
    // ruling 1 flagged.
    expect(find.text('2 departments'), findsNothing);
    expect(find.text('2 departments \u00b7 page 1 of 1'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Add department'), findsOneWidget);
  });

  testWidgets('DepartmentsPage shows the empty state', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: const []),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('No departments yet'), findsOneWidget);
  });

  testWidgets('DepartmentsPage no-results can clear search', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.enterText(find.byType(TextField).last, 'missing');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('No matching departments'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Sales'), findsOneWidget);
  });

  testWidgets('DepartmentsPage shows an error + Retry', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(error: _dioErr()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Could not load departments'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('DepartmentsPage hides Add for a manager', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1]),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Sales'), findsOneWidget); // read access
    expect(find.widgetWithText(AppButton, 'Add department'), findsNothing);
  });

  testWidgets('the add form carries all three fields in frame order', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    // 289:14884's body: name, then Branch *, then Department head — and the
    // labels are the frame's own strings, asterisks included.
    expect(findAppTextField('Department name *'), findsOneWidget);
    expect(find.text('Branch *'), findsOneWidget);
    expect(find.text('Department head'), findsOneWidget);
    // Status is drawn in NO band; it belongs to edit only.
    expect(find.text('Active'), findsNothing);
  });

  testWidgets('DepartmentFormPage (add) blocks submit on empty name', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeDepartmentApi();
    await tester.pumpWidget(_wrapPage(opener(), api: api));
    await _openSheet(tester);

    final btn = find.widgetWithText(FilledButton, 'Create department');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pump();
    expect(find.text('Department name is required'), findsOneWidget);
    expect(api.createCalled, isFalse);
  });

  // ── The chrome the ten approved frames draw (`D-371`) ──────────────────────
  //
  // `Sheet - Add department (Desktop 1280)` 289:14884 and `(Tablet 834)`
  // 289:14944 are BOTH 520 wide with radius 16 on four corners — a centred
  // card. `(Mobile 390)` 289:14974 is 390 wide, rounded [16, 16, 0, 0] — top
  // only — content height, not full height, with a 36x4 grab
  // handle. One opener, two presentations, and the flip is the contract's
  // mobile edge (599), not the legacy 560 or 900.

  testWidgets('Add department is a 520 centred card above the mobile band', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Add department'), findsOneWidget);
    expect(findAppTextField('Department name *'), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, 'Create department'),
      findsOneWidget,
    );
    // Not a page: the route chrome the frames never draw must not come back.
    expect(find.byType(AppBar), findsNothing);
    // 520 is the frame's own width, and it is the reason this is a dialog and
    // not the 420 square-edged drawer `36:74`.
    expect(tester.getSize(find.byType(AnvSideSheetScaffold)).width, 520);
    // A card is anchored to nothing, so it must be centred, not flush right.
    final dx = tester.getCenter(find.byType(AnvSideSheetScaffold)).dx;
    expect(dx, closeTo(1400 / 2, 0.5));
  });

  testWidgets('Add department is a full-width bottom sheet at 390', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Add department'), findsOneWidget);
    // Edge to edge — a margined 520 card here would be the legacy behaviour.
    expect(tester.getSize(find.byType(AnvSideSheetScaffold)).width, 390);
    // The grab handle the mobile frame draws (289:14976, 36x4 r999), which the
    // desktop card must NOT have.
    expect(_hasGrabHandle(tester), isTrue);
  });

  testWidgets('the desktop card carries NO grab handle', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Assert it is OPEN first. A "findsNothing" on a sheet that never opened is
    // green for the wrong reason — that trap cost a case in `D-370`.
    expect(find.text('Add department'), findsOneWidget);
    expect(_hasGrabHandle(tester), isFalse);
  });

  testWidgets('the body stacks at the frame gap of 16, not a rounder number', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    // 289:14884's body is a VERTICAL auto-layout at itemSpacing 16, uniform
    // from the heading pair through to the Button. AnvSpace.s200 IS that 16, so
    // a hand-authored 20 or 24 anywhere in the column is a divergence.
    final double nameBottom = tester
        .getRect(findAppTextFieldDecorator('Department name *'))
        .bottom;
    final double branchLabelTop = tester.getRect(find.text('Branch *')).top;
    expect(branchLabelTop - nameBottom, closeTo(AnvSpace.s200, 0.5));

    // And the heading pair's own internal gap is 2 (289:14890), not 16.
    final double titleBottom = tester.getRect(find.text('Details')).bottom;
    final double subTop = tester
        .getRect(find.text('What this department is and where it sits'))
        .top;
    expect(subTop - titleBottom, closeTo(AnvSpace.s25, 0.5));
  });

  testWidgets('the section heading is a PAIR, not a card', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    // `section - Details` 289:14890 is a bare VERTICAL frame: no fill, no
    // stroke, no corner radius. AnvSection is a bordered r16 card, so reaching
    // for it here would invent a container the frame does not draw.
    expect(find.text('Details'), findsOneWidget);
    expect(find.byType(AnvSection), findsNothing);
  });

  testWidgets('closing a DIRTY form asks before discarding', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    await tester.enterText(
      findAppTextField('Department name *'),
      'Field Operations',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Discard changes?'), findsOneWidget);
    // Keep editing must leave the typing intact, which is the whole point.
    await tester.tap(find.widgetWithText(TextButton, 'Keep editing'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Field Operations'), findsOneWidget);
    expect(find.text('Discard changes?'), findsNothing);
  });

  testWidgets('closing a CLEAN form does not ask', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    expect(find.text('Add department'), findsOneWidget); // it IS open
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Discard changes?'), findsNothing);
    expect(find.text('Add department'), findsNothing); // and it closed
  });

  testWidgets('the head picker offers nobody until a branch is chosen', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    await tester.tap(_selectTrigger('Department head'));
    await tester.pumpAndSettle();
    // Only the null row. The relationship is never ambiguous.
    expect(find.text('No head'), findsWidgets);
    expect(find.text('Asha Rao'), findsNothing);
    expect(find.text('Vikram Nair'), findsNothing);
  });

  testWidgets('the head picker is scoped to the chosen branch', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    await tester.tap(_selectTrigger('Branch *'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('HQ Bengaluru').last);
    await tester.pumpAndSettle();

    await tester.tap(_selectTrigger('Department head'));
    await tester.pumpAndSettle();
    // Only users IN that branch can lead it; Vikram Nair belongs to b2.
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(find.text('Vikram Nair'), findsNothing);
  });

  testWidgets('changing the branch DROPS a head who no longer belongs to it', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    await tester.tap(_selectTrigger('Branch *'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('HQ Bengaluru').last);
    await tester.pumpAndSettle();

    await tester.tap(_selectTrigger('Department head'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Asha Rao').last);
    await tester.pumpAndSettle();
    expect(_triggerLabel('Department head'), 'Asha Rao');

    // Asha Rao is in b1. Moving the department to b2 must not leave her
    // standing as its head — the server would reject it, and until it did the
    // form would be showing a valid-looking value that is not valid.
    await tester.tap(_selectTrigger('Branch *'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pune Annexe').last);
    await tester.pumpAndSettle();

    expect(_triggerLabel('Department head'), 'No head');
    expect(find.text('Asha Rao'), findsNothing);
  });

  testWidgets('a branch missing from the loaded list still renders its NAME', (
    tester,
  ) async {
    _wide(tester);
    // b9 is in no page of _FakeBranchApi — a branch since deactivated, or one
    // past the limit. AnvSearchableSelect never asserts that `value` is in
    // `items` precisely so this case can inject a synthetic row.
    const orphan = Department(
      id: '99999999-9999-9999-9999-999999999999',
      name: 'Legacy Ops',
      branchId: 'b9',
      branchName: 'Closed Branch',
    );
    await tester.pumpWidget(
      _wrapPage(_editOpener(orphan), api: _FakeDepartmentApi()),
    );
    await _openSheet(tester);

    expect(find.text('Edit department'), findsOneWidget);
    // Without the synthetic row the trigger falls back to "Select Branch *" and
    // the user cannot tell which branch the department is actually in.
    expect(_triggerLabel('Branch *'), 'Closed Branch');
  });

  testWidgets('ESCAPE on a dirty form asks too — it does not just discard', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    await tester.enterText(
      findAppTextField('Department name *'),
      'Inside Sales',
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // The close BUTTON routes through _attemptClose by hand; Escape and the
    // scrim route through the route's own pop, which only consults PopScope.
    // Both must ask, or the guard is a button-shaped illusion.
    expect(find.text('Discard changes?'), findsOneWidget);
  });

  testWidgets('tapping the SCRIM on a dirty form asks too', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    await tester.enterText(
      findAppTextField('Department name *'),
      'Inside Sales',
    );
    await tester.pump();
    // Well outside the 520-wide centred card, but inside the barrier.
    await tester.tapAt(const Offset(40, 40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Discard changes?'), findsOneWidget);
  });

  testWidgets('ESCAPE on a CLEAN form just closes it', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);
    expect(find.text('Add department'), findsOneWidget); // it IS open

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Discard changes?'), findsNothing);
    expect(find.text('Add department'), findsNothing);
  });

  testWidgets('the mobile sheet is CONTENT height and meets the bottom edge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);

    final Rect r = tester.getRect(find.byType(AnvSideSheetScaffold));
    // It MEETS the bottom edge.
    expect(r.bottom, closeTo(844, 0.5));
    // And it is content height, not full height. The light frame's root is 844
    // but its children end at 439; the dark twin 289:15006 is 427 tall, sized
    // to its own content. The 844 is dead canvas below the sheet, not sheet.
    expect(r.height, lessThan(700));

    // 289:14974 has cornerRadius [16, 16, 0, 0] — rounded on top, SQUARE at the
    // bottom, because that edge is the screen edge. getRect cannot see this: a
    // box rounded on four corners occupies the same rect, so the radius needs
    // its own assertion or the break goes unnoticed.
    final Iterable<BorderRadius> radii = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((DecoratedBox d) => d.decoration)
        .whereType<BoxDecoration>()
        .map((BoxDecoration b) => b.borderRadius)
        .whereType<BorderRadius>();
    expect(
      radii.any(
        (BorderRadius b) =>
            b.topLeft.x == AnvComponentGeometry.bottomSheetRadiusTop &&
            b.topRight.x == AnvComponentGeometry.bottomSheetRadiusTop &&
            b.bottomLeft == Radius.zero &&
            b.bottomRight == Radius.zero,
      ),
      isTrue,
      reason: 'the sheet is rounded on top only',
    );
  });

  testWidgets(
    'a desktop row opens the edit form — the whole row, not just the name',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrapShell(
          const DepartmentsPage(),
          api: _FakeDepartmentApi(depts: [_d1]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // The shipped table made only the NAME cell tappable. 60:656 hovers the
      // whole row (bg/hover) and merely EMPHASISES the name (600:20326, r6), so
      // the target is the row. Tapping the HEAD cell must work too.
      await tester.tap(find.textContaining('Asha Rao'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Edit department'), findsOneWidget);
    },
  );

  testWidgets('a manager cannot open the edit form by tapping a row', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1]),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Sales'), findsOneWidget); // read access stands
    await tester.tap(find.text('Sales'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Edit department'), findsNothing);
  });

  testWidgets('below 1024 the list is full-bleed ROWS, not floating cards', (
    tester,
  ) async {
    _compact(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1, _d2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(AnvRecordRow), findsNWidgets(2));
    expect(find.byType(DataTable), findsNothing);
    // 600:7197 has no side padding, so a row spans the band.
    expect(tester.getSize(find.byType(AnvRecordRow).first).width, 390);

    // 600:7205 / 600:7208 — branch and headcount are META chips (a glyph),
    // while 600:7270's Inactive is a real Status chip (a dot and a border).
    expect(
      find.descendant(
        of: find.byType(AnvMetaChip),
        matching: find.text('HQ Bengaluru'),
      ),
      findsNWidgets(2),
    );
    expect(
      find.descendant(
        of: find.byType(AnvMetaChip),
        matching: find.text('3 employees'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AnvChip),
        matching: find.text('Inactive'),
      ),
      findsOneWidget,
    );
    // The head line is conditional — _d2 has none, so it must not be drawn.
    // Asserting only that _d1's line EXISTS would stay green while _d2 grew an
    // empty "Head: ", so this counts them: exactly one row carries the line.
    expect(find.text('Head: Asha Rao'), findsOneWidget);
    expect(find.textContaining('Head:'), findsOneWidget);
  });

  testWidgets('a compact row opens the edit form', (tester) async {
    _compact(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('Sales'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Edit department'), findsOneWidget);
  });

  testWidgets('a manager gets no compact row target at all', (tester) async {
    // A separate test, not a re-pump: the first route survives pumpWidget and
    // its own name field would answer find.text('Sales') a second time.
    _compact(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1]),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(AnvRecordRow), findsOneWidget); // read access stands
    expect(
      find.descendant(
        of: find.byType(AnvRecordRow),
        matching: find.byType(InkWell),
      ),
      findsNothing,
    );
  });

  // ── The cold deep link, which had NO test in any of the 218 files ──────────

  testWidgets('/app/departments/new mounts the LIST with the form over it', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(openAdd: true),
        api: _FakeDepartmentApi(depts: [_d1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // The form is open …
    expect(findAppTextField('Department name *'), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, 'Create department'),
      findsOneWidget,
    );
    // … AND the list is behind it, which is the whole reason the route mounts
    // this page: a bare host would leave a scrim over nothing, and one Escape
    // would drop the user on an empty screen.
    expect(find.text('Sales'), findsOneWidget);
  });

  testWidgets('the list alone does NOT open the form', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [_d1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Sales'), findsOneWidget); // the list DID render
    expect(findAppTextField('Department name *'), findsNothing);
  });

  test('the route table mounts the list, not the form page', () {
    // Scoped to executable lines: a guard that greps raw source matches the
    // comment explaining a token's absence as readily as the token itself.
    final code = File(
      'lib/core/router.dart',
    ).readAsLinesSync().where((l) => !l.trimLeft().startsWith('//')).join('\n');
    expect(code, contains('DepartmentsPage(openAdd: true)'));
    expect(code, contains('DesignationsPage(openAdd: true)'));
    expect(code, isNot(contains('DepartmentFormPage')));
    expect(code, isNot(contains('DesignationFormPage')));
  });

  testWidgets('closing the deep-linked sheet rewrites the URL to the list', (
    tester,
  ) async {
    _wide(tester);
    final router = _deepLinkRouter();
    await tester.pumpWidget(
      _routedHost(
        api: _FakeDepartmentApi(depts: [_d1]),
        router: router,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(findAppTextField('Department name *'), findsOneWidget);
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/app/departments/new',
    );

    await tester.tap(find.byTooltip('Close').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Otherwise a back press or a reload re-opens the form the user just
    // dismissed, and `/new` becomes a URL you cannot leave.
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/app/departments',
    );
    expect(findAppTextField('Department name *'), findsNothing);
  });

  testWidgets('DepartmentsPage card does not overflow at 360px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const big = Department(
      id: '44444444-4444-4444-4444-444444444444',
      name: 'A Very Long Department Name That Could Wrap',
      branchId: 'b1',
      branchName: 'Some Very Long Branch Office Name Indeed',
      headName: 'Someone With A Long Name',
      employeeCount: 1234,
    );
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: [big]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('A Very Long Department Name'), findsOneWidget);
  });

  testWidgets('the add form does not overflow at 390px', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDepartmentApi()));
    await _openSheet(tester);
    expect(
      find.widgetWithText(FilledButton, 'Create department'),
      findsOneWidget,
    );
  });

  testWidgets('DepartmentsPage compact window reveals 50 then resets on search', (
    tester,
  ) async {
    // Tall compact viewport lets the lazy list build the complete first window.
    tester.view.physicalSize = const Size(390, 8000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapShell(
        const DepartmentsPage(),
        api: _FakeDepartmentApi(depts: _manyDepts(60)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(DataTable), findsNothing);
    expect(find.text('Dept 0'), findsOneWidget);
    expect(find.text('Dept 49'), findsOneWidget);
    expect(find.text('Dept 50'), findsNothing);
    final loadMore = find.widgetWithText(AppButton, 'Load more');
    expect(loadMore, findsOneWidget);

    await tester.tap(loadMore);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Dept 50'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Load more'), findsNothing);

    await tester.enterText(find.byType(TextField).last, 'Dept 1');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Dept 50'), findsNothing);
    expect(find.widgetWithText(AppButton, 'Load more'), findsNothing);
  });

  // ── the body gutter, one per band (`CF-003`) ───────────────────────────────
  //
  // `600:20065` / `600:20270` / `4034:183` pad **28** on desktop, `66:1658` /
  // `66:1724` / `4036:802` pad **24** on tablet and `600:6793` pads **16** on
  // mobile — and in every one of them the page header and the table shell start
  // at the SAME inset. The app used to give the header the app-wide 24 (16
  // under the mobile-nav switch at 900) and give the table nothing at all.

  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 24, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets(
      'DepartmentsPage header sits at the ${band.gutter} body gutter on ${band.name}',
      (tester) async {
        _size(tester, band.width);
        await tester.pumpWidget(
          _wrapShell(
            const DepartmentsPage(),
            api: _FakeDepartmentApi(depts: [_d1, _d2]),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Measured against the page body, not the window: the desktop nav rail
        // shifts every absolute x on this screen.
        final double bodyLeft = tester
            .getRect(find.byKey(departmentsBodyKey))
            .left;
        // The header's CHILD, measured — not the Padding's own property, which
        // would only prove the widget says what it says.
        final Finder inner = find
            .descendant(
              of: find.byKey(departmentsHeaderKey),
              matching: find.byType(Column),
            )
            .first;
        expect(tester.getRect(inner).left - bodyLeft, band.gutter);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'DepartmentsPage table is inset by the gutter, not flush to the edge',
    (tester) async {
      _size(tester, 1280);
      await tester.pumpWidget(
        _wrapShell(
          const DepartmentsPage(),
          api: _FakeDepartmentApi(depts: [_d1, _d2]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final double bodyLeft = tester
          .getRect(find.byKey(departmentsBodyKey))
          .left;
      final Finder table = find.byType(AnvPagedTable<Department>);
      expect(table, findsOneWidget);
      expect(
        tester.getRect(table).left - bodyLeft,
        28,
        reason: 'the table shell is a child of the body at dx 28',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DepartmentsPage compact list stays FULL BLEED, gutter or no gutter',
    (tester) async {
      _size(tester, 390);
      await tester.pumpWidget(
        _wrapShell(
          const DepartmentsPage(),
          api: _FakeDepartmentApi(depts: [_d1, _d2]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // The compact list is deliberately edge-to-edge — itemSpacing 0, no side
      // padding, the divider each row draws being the only thing between them.
      // The gutter belongs to the header and the table, and applying it here as
      // well would be a plausible tidy-up that contradicts the frame.
      final Finder list = find.byType(InMemoryWindowedListView<Department>);
      expect(list, findsOneWidget);
      final EdgeInsets? pad =
          tester.widget<InMemoryWindowedListView<Department>>(list).padding
              as EdgeInsets?;
      expect(pad?.left ?? 0, 0);
      expect(pad?.right ?? 0, 0);
      expect(tester.takeException(), isNull);
    },
  );

  // ── G7 reflow — every supported width, at 1.0 and 1.3 ──────────────────────
  //
  // SC 1.4.10 (reflow) by this repo's own idiom: a RenderFlex overflow is a
  // thrown exception in a widget test, so the assertion is that no
  // width × textScale combination throws. `G7.widths` straddles each band edge
  // (599/600, 1023/1024) deliberately, so a layout that flips one pixel early is
  // caught rather than assumed correct.
  //
  // textScale **2.0 is deliberately NOT covered here**. `G7.textScales` carries
  // it (SC 1.4.4 asks for 200%), which is exactly why this loop iterates its own
  // list instead of calling `g7Reflow` — the omission is visible on this line
  // rather than hidden inside the harness constant. 200% text on this screen is
  // a separate piece of work and this pass does not claim it.
  const List<double> reflowScales = <double>[1.0, 1.3];

  testWidgets('DepartmentsPage reflows at every G7 width (textScale 1.0 + 1.3)', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final G7Report report = G7Report();
    for (final double width in G7.widths) {
      for (final double scale in reflowScales) {
        tester.view.physicalSize = Size(width, 1200);
        await tester.pumpWidget(
          _wrapShell(
            // A fresh key per combination forces a NEW State, so each width is
            // a cold mount at that width rather than a resize of the last one.
            _scaled(
              scale,
              DepartmentsPage(key: ValueKey<String>('g7-$width-$scale')),
            ),
            api: _FakeDepartmentApi(depts: [_d1, _d2, _dLong]),
          ),
        );
        // The fake list() future, then the staggered entrance: fadeIn runs for
        // AppDuration.entrance (400ms) behind a delay of up to 8 × 70ms, so the
        // last row settles at 960ms. Short of that the binding fails at teardown
        // with "A Timer is still pending".
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pump(const Duration(milliseconds: 200));

        final Object? boom = tester.takeException();
        report.check(
          boom == null,
          'departments: overflow at ${width.toInt()}px, textScale $scale — $boom',
        );

        // "No exception" is green on a screen that drew NOTHING, so the rows
        // have to be on screen for the absence of an overflow to mean anything.
        // The long row especially: it is the one carrying the pressure, and if
        // it silently fell out of the viewport the sweep would prove nothing.
        report.check(
          find.text('Sales').evaluate().isNotEmpty &&
              find.text('Old Team').evaluate().isNotEmpty &&
              find
                  .textContaining('Enterprise Customer Success')
                  .evaluate()
                  .isNotEmpty,
          'departments: rows missing at ${width.toInt()}px, textScale $scale — '
          'the overflow check above proved nothing',
        );
        final bool tableBand = width >= 1024;
        report.check(
          find.byType(AnvPagedTable<Department>).evaluate().isNotEmpty ==
              tableBand,
          'departments: at ${width.toInt()}px, textScale $scale the screen drew '
          'the ${tableBand ? 'compact rows' : 'desktop table'} — wrong band',
        );
      }
    }

    expect(report.passed, isTrue, reason: report.toString());
    // 11 widths x 2 scales x 3 checks. A loop that silently stopped early would
    // otherwise report "all passed".
    expect(report.checks, G7.widths.length * reflowScales.length * 3);
  });
}
