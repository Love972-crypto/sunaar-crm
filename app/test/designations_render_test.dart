import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/department.dart';
import 'package:anvatrix_crm/models/designation.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/department_api.dart';
import 'package:anvatrix_crm/services/designation_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/designations_page.dart';
import 'package:anvatrix_crm/pages/app/sheets.dart';
import 'package:anvatrix_crm/widgets/anv_chip.dart';
import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/widgets/anv_record_row.dart';
import 'package:anvatrix_crm/widgets/anv_side_sheet.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

import 'support/app_text_field_finders.dart';
import 'support/g7_harness.dart';

// Render-verifies the Day-29 Designation screens in every mandatory state + RBAC
// affordance + the mandatory-field validator, wide AND narrow. Fakes the APIs.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const _g1 = Designation(
  id: '11111111-1111-1111-1111-111111111111',
  name: 'Sales Manager',
  departmentId: 'd1',
  departmentName: 'Sales',
  branchName: 'HQ Bengaluru',
  level: 3,
  employeeCount: 2,
);
const _g2 = Designation(
  id: '22222222-2222-2222-2222-222222222222',
  name: 'Old Title',
  departmentId: 'd1',
  departmentName: 'Sales',
  isActive: false,
);

List<Designation> _manyDesignations(int count) => [
  for (var index = 0; index < count; index++)
    Designation(
      id: 'g$index',
      name: 'Designation $index',
      departmentId: 'd1',
      departmentName: 'Sales',
      branchName: 'HQ',
    ),
];

DioException _dioErr() => DioException(
  requestOptions: RequestOptions(path: '/v1/designations'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/designations'),
    statusCode: 500,
    data: const {'error': 'internal_error'},
  ),
  type: DioExceptionType.badResponse,
);

class _FakeDesignationApi extends DesignationApi {
  _FakeDesignationApi({this.items = const [], this.error})
    : super(_DummyClient());
  final List<Designation> items;
  final Object? error;
  bool createCalled = false;

  @override
  Future<DesignationPage> list({
    String? departmentId,
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) async {
    if (error != null) throw error!;
    final query = search?.trim().toLowerCase() ?? '';
    final rows = query.isEmpty
        ? items
        : items
              .where(
                (designation) => designation.name.toLowerCase().contains(query),
              )
              .toList();
    final start = (page - 1) * limit;
    return DesignationPage(
      items: start >= rows.length
          ? const []
          : rows.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: rows.length,
    );
  }

  @override
  Future<DesignationPage> listRegistry({
    String? departmentId,
    String? branchId,
    String? search,
    bool? active,
    String? levelBand,
    int page = 1,
    int limit = 200,
  }) async {
    if (error != null) throw error!;
    final query = search?.trim().toLowerCase() ?? '';
    final rows = items.where((designation) {
      final level = designation.level;
      final matchesSearch =
          query.isEmpty || designation.name.toLowerCase().contains(query);
      final matchesDepartment =
          departmentId == null || designation.departmentId == departmentId;
      final matchesBranch =
          branchId == null ||
          (branchId == 'b1' && designation.branchName == 'HQ Bengaluru');
      final matchesActive = active == null || designation.isActive == active;
      final matchesLevel =
          levelBand == null ||
          (levelBand == 'one_to_three' && level != null && level <= 3) ||
          (levelBand == 'four_to_six' &&
              level != null &&
              level >= 4 &&
              level <= 6) ||
          (levelBand == 'seven_plus' && level != null && level >= 7) ||
          (levelBand == 'unset' && level == null);
      return matchesSearch &&
          matchesDepartment &&
          matchesBranch &&
          matchesActive &&
          matchesLevel;
    }).toList();
    final start = (page - 1) * limit;
    return DesignationPage(
      items: start >= rows.length
          ? const []
          : rows.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: rows.length,
    );
  }

  @override
  Future<Designation> create({
    required String name,
    required String departmentId,
    int? level,
  }) async {
    createCalled = true;
    return _g1;
  }
}

class _FakeDepartmentApi extends DepartmentApi {
  _FakeDepartmentApi() : super(_DummyClient());
  @override
  Future<DepartmentPage> list({
    String? branchId,
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) async {
    return DepartmentPage(
      items: const [
        Department(
          id: 'd1',
          name: 'Sales',
          branchId: 'b1',
          branchName: 'HQ Bengaluru',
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
  required DesignationApi api,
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
      Provider<DesignationApi>.value(value: api),
      Provider<DepartmentApi>.value(value: _FakeDepartmentApi()),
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
  required DesignationApi api,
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
      Provider<DesignationApi>.value(value: api),
      Provider<DepartmentApi>.value(value: _FakeDepartmentApi()),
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

/// The real entry point: the list's Add button. Every form case goes through it,
/// because the page is sheet-only content now - pumping it as `home:` would host
/// it in a chrome no frame draws (and with no Material above it).
Widget opener() => Builder(
  builder: (ctx) => Scaffold(
    body: Center(
      child: ElevatedButton(
        onPressed: () => openAddDesignationSheet(ctx),
        child: const Text('open'),
      ),
    ),
  ),
);

Future<void> _openSheet(WidgetTester t) async {
  await t.tap(find.text('open'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

/// The grab handle by its contract size, not by a key - `34:92` draws one and
/// `36:74` does not, so the size IS the assertion.
bool _hasGrabHandle(WidgetTester t) => t
    .widgetList<Container>(find.byType(Container))
    .any(
      (Container c) =>
          c.constraints?.maxWidth == AnvComponentGeometry.bottomSheetHandleW &&
          c.constraints?.maxHeight == AnvComponentGeometry.bottomSheetHandleH,
    );

void _compactView(WidgetTester tester) {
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

void main() {
  for (final dark in [false, true]) {
    for (final width in [1023.0, 1024.0]) {
      testWidgets(
        'Designations filters use ${width >= 1024 ? 'headers' : 'one FAB'} at '
        '${width.toInt()} in ${dark ? 'dark' : 'light'} mode',
        (tester) async {
          _size(tester, width);
          await tester.pumpWidget(
            _wrapShell(
              const DesignationsPage(),
              api: _FakeDesignationApi(items: [_g1, _g2]),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          if (width >= 1024) {
            // 4034:148 draws a 12x12 funnel in DEPARTMENT, BRANCH, LEVEL and
            // STATUS (4034:339, :343, :347, :353) and nowhere else — the same
            // four the screen has always filtered on.
            final table = tester.widget<AnvPagedTable<Designation>>(
              find.byType(AnvPagedTable<Designation>),
            );
            final filtered = <int>[
              for (int i = 0; i < table.columns.length; i++)
                if (table.columns[i].filter != null) i,
            ];
            expect(filtered, [1, 2, 3, 5]);
            expect(filtered.map((i) => table.columns[i].filter!.label), [
              'Department',
              'Branch',
              'Level',
              'Status',
            ]);
            expect(find.byIcon(Icons.filter_alt_outlined), findsNWidgets(4));
            expect(find.byType(FilterFab), findsNothing);
          } else {
            final fab = tester.widget<FilterFab>(find.byType(FilterFab));
            expect(fab.filters.map((filter) => filter.label), [
              'Department',
              'Branch',
              'Level',
              'Status',
            ]);
            expect(find.byType(DataTable), findsNothing);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('Designations level header filter scopes rows before paging', (
    tester,
  ) async {
    _size(tester, 1024);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1, _g2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final table = tester.widget<AnvPagedTable<Designation>>(
      find.byType(AnvPagedTable<Designation>),
    );
    table.columns[3].filter!.onChanged('unset');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Old Title'), findsOneWidget);
    expect(find.text('Sales Manager'), findsNothing);
    // 4034:492's line, not AppTablePaginationFooter's (`D-373` s1).
    expect(find.text('1 designation \u00b7 page 1 of 1'), findsOneWidget);
    expect(find.textContaining('Total pages'), findsNothing);
  });

  testWidgets('below 1024 the list is full-bleed ROWS, not floating cards', (
    tester,
  ) async {
    _compactView(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1, _g2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(AnvRecordRow), findsNWidgets(2));
    expect(find.byType(DataTable), findsNothing);
    expect(tester.getSize(find.byType(AnvRecordRow).first).width, 390);

    // 289:13998 is an INFO Status chip carrying the level; 289:14088 is a
    // NEUTRAL one carrying Inactive. Both live in the name row, and the two
    // metadata chips below are META chips, which carry a glyph and no border.
    expect(
      find.descendant(of: find.byType(AnvChip), matching: find.text('L3')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AnvChip),
        matching: find.text('Inactive'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AnvMetaChip),
        matching: find.text('Sales'),
      ),
      findsWidgets,
    );
    // A designation has no head, so no row may grow a subtitle line.
    expect(find.textContaining('Head:'), findsNothing);
  });

  testWidgets('a compact designation row opens the edit form', (tester) async {
    _compactView(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('Sales Manager'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Edit designation'), findsOneWidget);
  });

  testWidgets('a manager gets no compact designation row target', (
    tester,
  ) async {
    // A separate test, not a re-pump: the first route survives pumpWidget and
    // its own name field would answer the finder a second time.
    _compactView(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1]),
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

  testWidgets('DesignationsPage renders the list', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1, _g2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Sales Manager'), findsOneWidget);
    expect(find.byType(AnvPagedTable<Designation>), findsOneWidget);
    expect(find.byType(DataTable), findsNothing);
    for (final String h in <String>[
      'DESIGNATION',
      'DEPARTMENT',
      'BRANCH',
      'LEVEL',
      'EMPLOYEES',
      'STATUS',
      'ACTION',
    ]) {
      expect(find.text(h), findsOneWidget, reason: '$h header');
    }

    // 4034:362 / :365 / :368 / :371 are all the same 20-tall metadata pill —
    // department, branch, LEVEL and headcount. Assert which cell is which, or a
    // "findsWidgets" on the type passes while any one of them is still a pill.
    Finder tagWith(String text) => find.descendant(
      of: find.byType(AnvTableTag),
      matching: find.text(text),
    );
    expect(tagWith('3'), findsOneWidget); // the level pill, 4034:368
    expect(tagWith('Sales'), findsWidgets); // department
    // 4034:374 IS a Status chip instance.
    expect(
      find.descendant(
        of: find.byType(AnvChip),
        matching: find.text('Inactive'),
      ),
      findsOneWidget,
    ); // _g2
    // And the frame's own column track, so a hand-authored width fails.
    expect(
      tester.getSize(find.byKey(anvHeaderTrackKey('DESIGNATION'))).width,
      115,
    );

    // The count is drawn ONCE, in the card footer `600:20428`. The page-header
    // chip was a second copy of the same number on the same screen; the owner
    // ruled it out on 11-Sep-2026 (`D-385`), closing the consequence `D-373`
    // ruling 1 flagged.
    expect(find.text('2 designations'), findsNothing);
    expect(find.text('2 designations \u00b7 page 1 of 1'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Add designation'), findsOneWidget);
  });

  testWidgets('DesignationsPage shows the empty state', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: const []),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('No designations yet'), findsOneWidget);
  });

  testWidgets('DesignationsPage no-results can clear search', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.enterText(find.byType(TextField).last, 'missing');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('No matching designations'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Sales Manager'), findsOneWidget);
  });

  testWidgets('DesignationsPage shows an error + Retry', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(error: _dioErr()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Could not load designations'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('DesignationsPage hides Add for a manager', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1]),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Sales Manager'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Add designation'), findsNothing);
  });

  testWidgets('the add form carries both fields in frame order', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDesignationApi()));
    await _openSheet(tester);

    // 289:15038's body: Designation name *, then Department *. And no Level —
    // the shipped form has none, which `w2-redraw-spec` says explicitly.
    expect(findAppTextField('Designation name *'), findsOneWidget);
    expect(find.text('Department *'), findsOneWidget);
    expect(find.textContaining('Level'), findsNothing);
    // Status is drawn in NO band; it belongs to edit only.
    expect(find.text('Active'), findsNothing);
  });

  testWidgets('DesignationFormPage (add) blocks submit on empty name', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeDesignationApi();
    await tester.pumpWidget(_wrapPage(opener(), api: api));
    await _openSheet(tester);

    final btn = find.widgetWithText(FilledButton, 'Create designation');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pump();
    expect(find.text('Designation name is required'), findsOneWidget);
    expect(api.createCalled, isFalse);
  });

  testWidgets('DesignationsPage card does not overflow at 360px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const big = Designation(
      id: '44444444-4444-4444-4444-444444444444',
      name: 'A Very Long Designation / Job Title That Wraps',
      departmentId: 'd1',
      departmentName: 'Some Very Long Department Name Indeed',
      level: 12,
      employeeCount: 1234,
    );
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [big]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('A Very Long Designation'), findsOneWidget);
  });

  testWidgets('the add form does not overflow at 390px', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDesignationApi()));
    await _openSheet(tester);
    expect(
      find.widgetWithText(FilledButton, 'Create designation'),
      findsOneWidget,
    );
  });

  // -- The chrome the ten approved frames draw (`D-371`) ---------------------
  //
  // `Sheet - Add designation (Desktop 1280)` 289:15038 and `(Tablet 834)`
  // 289:15084 are BOTH 520 wide with radius 16 on four corners - a centred
  // card. `(Mobile 390)` 289:15107 is 390 wide, rounded [16, 16, 0, 0] — top
  // only — content height, not full height, with a 36x4 grab
  // handle. The flip is the contract's mobile edge (599).

  testWidgets('Add designation is a 520 centred card above the mobile band', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDesignationApi()));
    await _openSheet(tester);

    expect(find.text('Add designation'), findsOneWidget);
    // Not a page: the route chrome no frame draws must not come back.
    expect(find.byType(AppBar), findsNothing);
    expect(tester.getSize(find.byType(AnvSideSheetScaffold)).width, 520);
    expect(
      tester.getCenter(find.byType(AnvSideSheetScaffold)).dx,
      closeTo(1400 / 2, 0.5),
    );
    // Asserted OPEN above before asserting what it lacks.
    expect(_hasGrabHandle(tester), isFalse);
  });

  testWidgets('Add designation is a full-width bottom sheet at 390', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrapPage(opener(), api: _FakeDesignationApi()));
    await _openSheet(tester);

    expect(find.text('Add designation'), findsOneWidget);
    expect(tester.getSize(find.byType(AnvSideSheetScaffold)).width, 390);
    expect(_hasGrabHandle(tester), isTrue);
  });

  // -- The cold deep link, which had NO test in any of the 218 files ---------

  testWidgets('/app/designations/new mounts the LIST with the form over it', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(openAdd: true),
        api: _FakeDesignationApi(items: [_g1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(findAppTextField('Designation name *'), findsOneWidget);
    // ... AND the list behind it, which is why the route mounts this page.
    expect(find.text('Sales Manager'), findsOneWidget);
  });

  testWidgets('the designations list alone does NOT open the form', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: [_g1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Sales Manager'), findsOneWidget); // the list DID render
    expect(findAppTextField('Designation name *'), findsNothing);
  });

  testWidgets('DesignationsPage compact registry windows at 50 rows', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapShell(
        const DesignationsPage(),
        api: _FakeDesignationApi(items: _manyDesignations(60)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(DataTable), findsNothing);
    final registry = tester.widget<InMemoryWindowedListView<Designation>>(
      find.byType(InMemoryWindowedListView<Designation>),
    );
    expect(registry.pageSize, 50);
    expect(registry.items, hasLength(60));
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
      'DesignationsPage header sits at the ${band.gutter} body gutter on ${band.name}',
      (tester) async {
        _size(tester, band.width);
        await tester.pumpWidget(
          _wrapShell(
            const DesignationsPage(),
            api: _FakeDesignationApi(items: [_g1, _g2]),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Measured against the page body, not the window: the desktop nav rail
        // shifts every absolute x on this screen.
        final double bodyLeft = tester
            .getRect(find.byKey(designationsBodyKey))
            .left;
        // The header's CHILD, measured — not the Padding's own property, which
        // would only prove the widget says what it says.
        final Finder inner = find
            .descendant(
              of: find.byKey(designationsHeaderKey),
              matching: find.byType(Column),
            )
            .first;
        expect(tester.getRect(inner).left - bodyLeft, band.gutter);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'DesignationsPage table is inset by the gutter, not flush to the edge',
    (tester) async {
      _size(tester, 1280);
      await tester.pumpWidget(
        _wrapShell(
          const DesignationsPage(),
          api: _FakeDesignationApi(items: [_g1, _g2]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final double bodyLeft = tester
          .getRect(find.byKey(designationsBodyKey))
          .left;
      final Finder table = find.byType(AnvPagedTable<Designation>);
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
    'DesignationsPage compact list stays FULL BLEED, gutter or no gutter',
    (tester) async {
      _size(tester, 390);
      await tester.pumpWidget(
        _wrapShell(
          const DesignationsPage(),
          api: _FakeDesignationApi(items: [_g1, _g2]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // The compact list is deliberately edge-to-edge — itemSpacing 0, no side
      // padding, the divider each row draws being the only thing between them.
      // The gutter belongs to the header and the table, and applying it here as
      // well would be a plausible tidy-up that contradicts the frame.
      final Finder list = find.byType(InMemoryWindowedListView<Designation>);
      expect(list, findsOneWidget);
      final EdgeInsets? pad =
          tester.widget<InMemoryWindowedListView<Designation>>(list).padding
              as EdgeInsets?;
      expect(pad?.left ?? 0, 0);
      expect(pad?.right ?? 0, 0);
      expect(tester.takeException(), isNull);
    },
  );

  // ── G7 reflow — SC 1.4.10, every supported width ──────────────────────────
  //
  // `G7.widths` straddles both band edges (599/600, 1023/1024) on purpose, so a
  // screen that flips one pixel early fails here rather than being assumed
  // correct. A RenderFlex overflow surfaces as a thrown exception in a widget
  // test, which is what `takeException()` reads; `G7Report` collects them so one
  // run names every bad cell instead of stopping at the first.
  //
  // SCOPE, stated so the omissions are visible rather than silent:
  //  * Text scale covers **1.0 and 1.3 only**. 2.0 — SC 1.4.4's 200% target, and
  //    the third entry in `G7.textScales` — is deliberately OUT of scope for
  //    this pass. Nothing below may be read as evidence the screen clears 200%.
  //  * Height is pinned at 1200 for every width, because this varies width only,
  //    exactly as `g7Reflow` does. A short phone viewport (e.g. 320x568) is
  //    therefore also untested here.
  //  * The list state only. The add/edit sheets have their own cases above.
  group('G7 reflow', () {
    // Not `G7.textScales` — that list carries 2.0, which this pass excludes.
    const List<double> scales = <double>[1.0, 1.3];

    Widget scaled(Widget child, double scale) => Builder(
      builder: (BuildContext ctx) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
        child: child,
      ),
    );

    Future<void> pumpAt(WidgetTester tester, double width, double scale) async {
      tester.view.physicalSize = Size(width, 1200);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        _wrapShell(
          scaled(
            // A fresh key per cell, so each width/scale is a real mount and not
            // a resized survivor of the previous one.
            DesignationsPage(key: ValueKey<String>('g7-$width-$scale')),
            scale,
          ),
          api: _FakeDesignationApi(items: [_g1, _g2]),
        ),
      );
      await tester.pump(); // the fake fetch resolves
      // AnvRecordRow enters with a 400ms fade staggered up to 8*70ms, so the
      // binding still holds tickers before this settles and teardown would
      // fail on a pending timer.
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(milliseconds: 700));
    }

    testWidgets('the designations list reflows at every supported width', (
      WidgetTester tester,
    ) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final G7Report report = G7Report();
      for (final double width in G7.widths) {
        for (final double scale in scales) {
          await pumpAt(tester, width, scale);
          final Object? boom = tester.takeException();
          report.check(
            boom == null,
            'designations/list: overflow at ${width.toInt()}px, '
            'textScale $scale — $boom',
          );
          // A clean `takeException` over an empty tree is not a pass. Assert the
          // screen actually drew a row at this cell, or "no overflow" means only
          // that nothing was laid out.
          report.check(
            find.text('Sales Manager').evaluate().isNotEmpty,
            'designations/list: nothing rendered at ${width.toInt()}px, '
            'textScale $scale — the reflow result above is meaningless',
          );
        }
      }
      expect(report.passed, isTrue, reason: report.toString());
      expect(report.checks, G7.widths.length * scales.length * 2);
    });
  });
}
