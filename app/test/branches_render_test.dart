import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/branch_detail_page.dart';
import 'package:anvatrix_crm/pages/app/branch_form_page.dart';
import 'package:anvatrix_crm/pages/app/branches_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/geocoding.dart';
import 'package:anvatrix_crm/services/geocoding_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/anv_branch_card.dart';
import 'package:anvatrix_crm/widgets/anv_chip.dart';
import 'package:anvatrix_crm/widgets/anv_detail_card.dart';
import 'package:anvatrix_crm/widgets/anv_form.dart';
import 'package:anvatrix_crm/widgets/anv_form_card.dart';
import 'package:anvatrix_crm/widgets/anv_record_row.dart';
import 'package:anvatrix_crm/widgets/anv_state_block.dart';
import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/branch_map.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/location_search_box.dart';

import 'support/app_text_field_finders.dart';
import 'support/g7_harness.dart';

// Render-verifies the Day-26 Branch screens in every mandatory state (loading/
// empty/error/data) so a layout crash or blank screen is caught (analyze/build
// never catch those). The branch form + detail embed a BranchMap (google_maps_flutter);
// a real GoogleMap needs a platform view flutter test can't host, so it's gated to a
// placeholder via BranchMap.debugDisableMap here — tiles/markers are NOT render-tested,
// but the surrounding form/detail layout is, with AND without a location point.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

final _b1 = Branch(
  id: '11111111-1111-1111-1111-111111111111',
  name: 'HQ Bengaluru',
  code: 'BLR-HQ',
  city: 'Bengaluru',
  managerName: 'Asha Rao',
  latitude: 12.9716,
  longitude: 77.5946,
  geofenceRadiusM: 150,
  employeeCount: 3,
);
final _b2 = const Branch(
  id: '22222222-2222-2222-2222-222222222222',
  name: 'Pune Sales',
  city: 'Pune',
  employeeCount: 0,
);

/// The widest row this screen can be asked to draw: a long name, a manager, a
/// city, a 4-digit headcount and a geofence. Two tidy fixtures prove nothing
/// about reflow — the cells that break a Row are the full ones.
final _bWidest = const Branch(
  id: '44444444-4444-4444-4444-444444444444',
  name: 'Very Long Head Office Branch Name',
  code: 'BLR-HQ-NORTH',
  city: 'Thiruvananthapuram',
  managerName: 'Chandrashekhar Venkataraman',
  latitude: 12.97,
  longitude: 77.59,
  geofenceRadiusM: 150,
  employeeCount: 1234,
);
final _emp = const ManagedUser(
  id: '33333333-3333-3333-3333-333333333333',
  name: 'Ravi Kumar',
  email: 'ravi@example.com',
  role: 'user',
);

DioException _dioErr() => DioException(
  requestOptions: RequestOptions(path: '/v1/branches'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/branches'),
    statusCode: 500,
    data: const {'error': 'internal_error'},
  ),
  type: DioExceptionType.badResponse,
);

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi({this.branches = const [], this.detail, this.error})
    : super(_DummyClient());
  final List<Branch> branches;
  final BranchDetail? detail;
  final Object? error;

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async {
    if (error != null) throw error!;
    return BranchPage(
      items: branches,
      page: 1,
      limit: limit,
      total: branches.length,
    );
  }

  @override
  Future<BranchPage> listRegistry({
    String? search,
    String? name,
    bool? active,
    String? geofence,
    String? branchType,
    int page = 1,
    int limit = 100,
  }) async {
    if (error != null) throw error!;
    final query = search?.trim().toLowerCase() ?? '';
    final nameQuery = name?.trim().toLowerCase() ?? '';
    final rows = branches.where((branch) {
      final matchesSearch =
          query.isEmpty ||
          [branch.name, branch.code, branch.city, branch.managerName]
              .whereType<String>()
              .any((value) => value.toLowerCase().contains(query));
      // The BRANCH funnel is a contains-match on the name column only.
      final matchesName =
          nameQuery.isEmpty || branch.name.toLowerCase().contains(nameQuery);
      final matchesActive = active == null || branch.isActive == active;
      final matchesGeofence =
          geofence == null ||
          (geofence == 'configured' && branch.hasLocation) ||
          (geofence == 'missing' && !branch.hasLocation);
      final matchesType =
          branchType == null ||
          (branchType == 'default' && branch.isDefault) ||
          (branchType == 'standard' && !branch.isDefault);
      return matchesSearch &&
          matchesName &&
          matchesActive &&
          matchesGeofence &&
          matchesType;
    }).toList();
    final start = (page - 1) * limit;
    return BranchPage(
      items: start >= rows.length
          ? const []
          : rows.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: rows.length,
    );
  }

  @override
  Future<BranchDetail> get(String id) async {
    if (error != null) throw error!;
    return detail ??
        BranchDetail(
          branch: branches.isNotEmpty ? branches.first : _b1,
          employees: const [],
        );
  }
}

class _FakeUserApi extends UserApi {
  _FakeUserApi([this.users = const []]) : super(_DummyClient());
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
    return UserPage(items: users, page: 1, limit: limit, total: users.length);
  }
}

Widget _wrapShell(
  Widget child, {
  required BranchApi branchApi,
  ThemeMode themeMode = ThemeMode.light,
  bool clay = false,
  AppState? appState,
}) {
  // The DEFAULT is still a session-less AppState, which is the pre-existing hole
  // `D-372` recorded: every case below has `canWrite` false for the wrong reason,
  // so deleting the RBAC gate outright would keep this file green. Closing that
  // is its own piece of work; passing a real role explicitly is what a case
  // about roles must do in the meantime.
  final state = appState ?? AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<BranchApi>.value(value: branchApi),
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
      home: clay ? HrmsClayScope(child: child) : child,
    ),
  );
}

AppState _stateWithRole(String role) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'u1', tenantId: 't1', role: role, name: 'Tester'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrapPage(
  Widget child, {
  required BranchApi branchApi,
  UserApi? userApi,
  AppState? appState,
  ThemeMode themeMode = ThemeMode.light,
  bool clay = false,
}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<BranchApi>.value(value: branchApi),
      Provider<UserApi>.value(value: userApi ?? _FakeUserApi()),
      Provider<GeocodingApi>.value(value: GeocodingApi(_DummyClient())),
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
      home: clay ? HrmsClayScope(child: child) : child,
    ),
  );
}

double _contrast(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance
      ? foregroundLuminance
      : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance
      ? backgroundLuminance
      : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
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
        'Branches filters use ${width >= 1024 ? 'headers' : 'one FAB'} at '
        '${width.toInt()} in ${dark ? 'dark' : 'light'} mode',
        (tester) async {
          _size(tester, width);
          await tester.pumpWidget(
            _wrapShell(
              const BranchesPage(),
              branchApi: _FakeBranchApi(branches: [_b1, _b2]),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          if (width >= 1024) {
            // 60:434 draws a funnel on BRANCH, GEOFENCE, TYPE and STATUS —
            // 600:20082, :20091, :20094, :20097. BRANCH's is a CONTAINS filter
            // on the name (the 16-Jul-2026 owner order) and the other three are
            // value sets; the frame draws the same trigger for both kinds.
            final table = tester.widget<AnvPagedTable<Branch>>(
              find.byType(AnvPagedTable<Branch>),
            );
            final filtered = <int>[
              for (int i = 0; i < table.columns.length; i++)
                if (table.columns[i].filter != null) i,
            ];
            expect(filtered, [0, 5, 6, 7]);
            expect(filtered.map((i) => table.columns[i].filter!.label), [
              'Branch',
              'Geofence',
              'Type',
              'Status',
            ]);
            expect(find.byIcon(Icons.filter_alt_outlined), findsNWidgets(4));
            expect(find.byType(FilterFab), findsNothing);
          } else {
            final fab = tester.widget<FilterFab>(find.byType(FilterFab));
            expect(fab.filters.map((filter) => filter.label), [
              'Geofence',
              'Type',
              'Status',
            ]);
            expect(find.byType(DataTable), findsNothing);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('Branches geofence header filter uses the server list scope', (
    tester,
  ) async {
    _size(tester, 1024);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1, _b2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final table = tester.widget<AnvPagedTable<Branch>>(
      find.byType(AnvPagedTable<Branch>),
    );
    table.columns[5].filter!.onChanged('missing');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Pune Sales'), findsOneWidget);
    expect(find.text('HQ Bengaluru'), findsNothing);
    // 600:20209's line, not AppTablePaginationFooter's (`D-373` s1).
    expect(find.text('1 branch \u00b7 page 1 of 1'), findsOneWidget);
    expect(find.textContaining('Total pages'), findsNothing);
  });

  // A real GoogleMap needs a platform view that flutter test can't provide → render
  // BranchMap as a placeholder in tests; the surrounding form/detail still verify.
  setUpAll(() => BranchMap.debugDisableMap = true);

  testWidgets('BranchesPage renders the branch list', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1, _b2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('HQ Bengaluru'), findsOneWidget);
    expect(find.text('Pune Sales'), findsOneWidget);
    expect(
      find.text('BLR-HQ'),
      findsOneWidget,
    ); // branch code badge (only _b1 has one)
    expect(find.text('Branches'), findsWidgets); // header title
  });

  testWidgets('Branches switches cards at 1023 to an attached table at 1024', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    tester.view.physicalSize = const Size(1023, 900);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1, _b2]),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(DataTable), findsNothing);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1024, 900);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1, _b2]),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    // Material's DataTable cannot draw 600:20081 — a 54 header on a solid fill
    // with measured tracks — so the adopted shell replaces it.
    expect(find.byType(AnvPagedTable<Branch>), findsOneWidget);
    expect(find.byType(DataTable), findsNothing);
    expect(find.text('2 branches \u00b7 page 1 of 1'), findsOneWidget);
    // …and ONLY there. The page-header chip was a second copy of the same
    // number; the owner ruled it out on 11-Sep-2026 (`D-385`). Branches never
    // pinned it, so nothing would have noticed it coming back.
    expect(find.text('2 branches'), findsNothing);
    expect(tester.takeException(), isNull);

    // CITY is the ninth column, and it stays: 600:20218's own note says it was
    // dropped from the DRAWING so the other eight fit at 1280, not from the
    // product. All nine headers are present.
    for (final String h in <String>[
      'BRANCH',
      'CODE',
      'CITY',
      'MANAGER',
      'EMPLOYEES',
      'GEOFENCE',
      'TYPE',
      'STATUS',
      'ACTION',
    ]) {
      expect(find.text(h), findsOneWidget, reason: '\$h header');
    }
    // The frame's own tracks, so a hand-authored width fails.
    expect(tester.getSize(find.byKey(anvHeaderTrackKey('CODE'))).width, 72);
    expect(tester.getSize(find.byKey(anvHeaderTrackKey('MANAGER'))).width, 151);
    // 600:20105 is a pill; 600:20110 is a pill; 600:20113/:20117/:20123 are
    // real Status chips. Assert WHICH cell is which.
    expect(
      find.descendant(
        of: find.byType(AnvTableTag),
        matching: find.text('BLR-HQ'),
      ),
      findsOneWidget,
    );
    // _b1 has a location and _b2 does not, so the tone split is observable —
    // asserting only that "Configured" appears would pass with one tone.
    expect(
      find.descendant(
        of: find.byType(AnvChip),
        matching: find.text('Configured'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(AnvChip), matching: find.text('Not set')),
      findsOneWidget,
    );
    // And the TONE, not only the word: a chip that says "Not set" in the
    // success tone still reads as configured at a glance.
    AnvChipTone toneOf(String label) => tester
        .widgetList<AnvChip>(find.byType(AnvChip))
        .firstWhere((AnvChip ch) => ch.label == label)
        .tone;
    expect(toneOf('Configured'), AnvChipTone.success);
    expect(toneOf('Not set'), AnvChipTone.neutral);
  });

  testWidgets('a MANAGER can still open a branch — opening is a read', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1]),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Branch management is manager-tier READ / admin write (`G5-W2` s3), so
    // the row target must NOT be gated on canWrite the way the two org-structure
    // screens are — there the row opens an edit form, here it opens a detail.
    expect(find.widgetWithText(AppButton, 'Add branch'), findsNothing);
    // The row IS a target for a manager. Asserting the name is still on screen
    // would pass either way, so this asserts the detail sheet actually opened.
    expect(find.byType(BranchDetailPage), findsNothing);
    await tester.tap(find.text('HQ Bengaluru'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(BranchDetailPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('below 1024 the list is CARDS, not rows — Branches differs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1, _b2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 600:6802 is a CARD: radius 12, a border on four sides. Its two sibling
    // list screens draw full-bleed rows instead, and that is the owner's
    // ruling in `D-379` s1 rather than an inconsistency to iron out.
    expect(find.byType(AnvBranchCard), findsNWidgets(2));
    expect(find.byType(AnvRecordRow), findsNothing);
    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvBranchCard).first,
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(d.borderRadius, BorderRadius.circular(12));
    expect(d.border, isNotNull);

    // 600:6809 is a status-toned chip beside the title; 600:6815 and 600:6818
    // are metadata chips with glyphs. Both are the SAME box at this size.
    expect(
      find.descendant(
        of: find.byType(AnvBranchChip),
        matching: find.text('BLR-HQ'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AnvBranchChip),
        matching: find.text('Geofenced'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AnvBranchChip),
        matching: find.text('No geofence'),
      ),
      findsOneWidget,
    );
    // The chip is 20 tall WITH a border — that is exactly what separates it
    // from AnvMetaChip (24, no border) and from AnvChip (24, a dot). Asserting
    // only the label would leave the fourth geometry unpinned.
    final Finder chip = find
        .ancestor(
          of: find.text('Geofenced'),
          matching: find.byType(AnvBranchChip),
        )
        .first;
    expect(tester.getSize(chip).height, 20);
    final BoxDecoration chipBox =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(of: chip, matching: find.byType(DecoratedBox))
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(chipBox.border, isNotNull);

    // 600:6813 joins city and manager with a bullet and drops what is missing —
    // _b2 has a city and no manager, so it must not read "Pune • Mgr: ".
    expect(find.text('Bengaluru • Mgr: Asha Rao'), findsOneWidget);
    expect(find.text('Pune'), findsOneWidget);
    expect(find.textContaining('Mgr: '), findsOneWidget);
  });

  testWidgets('a compact branch card opens the detail', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(BranchDetailPage), findsNothing);
    await tester.tap(find.text('HQ Bengaluru'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(BranchDetailPage), findsOneWidget);
  });

  testWidgets('BranchesPage shows the empty state', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: const []),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('No branches yet'), findsOneWidget);
  });

  testWidgets('BranchesPage shows an error state on failure', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(error: _dioErr()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // At this width the adopted table owns the state: the contract's `error`
    // block, whose title and message BOTH begin "Could not load" — so counting
    // them is the assertion, not a containsOneWidget that would pass either way.
    expect(find.byType(AnvStateBlock), findsOneWidget);
    expect(find.text('Could not load'), findsOneWidget); // the block's title
    expect(
      find.text('Could not load branches. Please try again.'),
      findsOneWidget,
    ); // the screen's own message, carried through
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('BranchFormPage (create) renders the frame\'s three cards', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapPage(
        const BranchFormPage(),
        branchApi: _FakeBranchApi(),
        userApi: _FakeUserApi([_emp]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 528:2553 — a header pair, then Branch details / Location & geofence /
    // Manager & status, then the action bar.
    expect(find.byType(AnvFormCard), findsNWidgets(3));
    expect(find.text('Branch details'), findsOneWidget);
    expect(find.text('Location & geofence'), findsOneWidget);
    expect(find.text('Manager & status'), findsOneWidget);
    expect(
      find.text(
        'Details, geofence and manager · the same form edits an existing branch',
      ),
      findsOneWidget,
    );

    // The frame draws NO map and NO place search anywhere in any band; both are
    // kept because the repository is the authority on what a control does
    // (`D-384`). So is the slider the frame draws as a Text field.
    expect(find.text('Geofence radius'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    expect(find.byType(BranchMap), findsOneWidget);
    expect(find.byType(LocationSearchBox), findsOneWidget);
    expect(find.text('Verify address'), findsOneWidget);

    // 528:2577 carries a Cancel the shipped form never had, and its Primary
    // button is called "Save branch", not "Create branch".
    expect(find.byType(AnvFormActionBar), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Save branch'), findsOneWidget);

    // The helper sentences are the frame's own copy — the shipped form had none.
    final codeDecorator = tester.widget<InputDecorator>(
      findAppTextFieldDecorator('Branch code *'),
    );
    expect(
      codeDecorator.decoration.hintText,
      'A short unique code (A–Z, 0–9, -).',
    );
    expect(codeDecorator.decoration.helperText, 'Codes cannot contain spaces.');
    expect(
      find.text('Approves attendance and leave for this branch.'),
      findsOneWidget,
    );

    // Status is edit-only: a branch being created is always active.
    expect(find.byType(AnvStatusRow), findsNothing);
  });

  testWidgets(
    'BranchFormPage (create) puts the six detail fields in TWO columns',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrapPage(
          const BranchFormPage(),
          branchApi: _FakeBranchApi(),
          userApi: _FakeUserApi([_emp]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // 600:21135 — name/code/address left, city/state/pincode right.
      final Rect name = tester.getRect(findAppTextField('Branch name *'));
      final Rect city = tester.getRect(findAppTextField('City'));
      final Rect code = tester.getRect(findAppTextField('Branch code *'));
      expect(city.left, greaterThan(name.right));
      expect(code.left, name.left);
      expect(code.top, greaterThan(name.top));
    },
  );

  testWidgets('BranchFormPage (create) puts the geofence card in TWO columns too', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapPage(
        const BranchFormPage(),
        branchApi: _FakeBranchApi(),
        userApi: _FakeUserApi([_emp]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 600:21207 — Latitude/Longitude left, Geofence radius/Timezone right. The
    // first break harness moved all four into one column and NOTHING caught it:
    // the only two-column assertion was on Branch details.
    final Rect lat = tester.getRect(findAppTextField('Latitude'));
    final Rect lng = tester.getRect(findAppTextField('Longitude'));
    final Rect radius = tester.getRect(find.text('Geofence radius'));
    final Rect tz = tester.getRect(find.text('Timezone'));

    expect(lng.left, lat.left);
    expect(lng.top, greaterThan(lat.top));
    expect(radius.left, greaterThan(lat.right));
    expect(tz.left, greaterThan(lat.right));
    expect(tz.top, greaterThan(radius.top));

    // …and the map spans BOTH columns above them, which is what `leading` is for.
    final Rect map = tester.getRect(find.byType(BranchMap));
    expect(map.left, lessThan(radius.left));
    expect(map.right, greaterThan(radius.left));
    expect(lat.top, greaterThan(map.bottom));
  });

  testWidgets(
    'BranchFormPage (edit) shows the Status row; the DEFAULT one is locked',
    (tester) async {
      _wide(tester);
      // Branch has no copyWith; the default-badge case builds one the same way.
      const Branch def = Branch(
        id: '55555555-5555-5555-5555-555555555555',
        name: 'Head Office',
        code: 'HQ',
        isDefault: true,
        employeeCount: 2,
      );
      await tester.pumpWidget(
        _wrapPage(
          BranchFormPage(initial: def),
          branchApi: _FakeBranchApi(branches: [def]),
          userApi: _FakeUserApi([_emp]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(AnvStatusRow), findsOneWidget);
      // The backend 409s an attempt to deactivate the default branch, so the
      // switch is disabled rather than offering an action the server refuses.
      final Switch sw = tester.widget<Switch>(
        find.descendant(
          of: find.byType(AnvStatusRow),
          matching: find.byType(Switch),
        ),
      );
      expect(sw.value, isTrue);
      expect(sw.onChanged, isNull);
      expect(find.widgetWithText(FilledButton, 'Save changes'), findsOneWidget);
    },
  );

  testWidgets('BranchFormPage (create) blocks submit when the branch code is empty', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapPage(
        const BranchFormPage(),
        branchApi: _FakeBranchApi(),
        userApi: _FakeUserApi([_emp]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Valid name, but leave the (now MANDATORY) Branch code empty, then submit.
    await tester.enterText(findAppTextField('Branch name *'), 'New Branch');
    final createBtn = find.widgetWithText(FilledButton, 'Save branch');
    await tester.ensureVisible(createBtn);
    await tester.tap(createBtn);
    await tester.pump();

    // Form.validate() is synchronous → it blocks before api.create ever runs, and the
    // mandatory-code error surfaces. (Proven non-vacuous: drop the validator → RED.)
    expect(find.text('Branch code is required'), findsOneWidget);
  });

  testWidgets(
    'BranchDetailPage renders info + geofence; NO employee list (by design)',
    (tester) async {
      _wide(tester);
      final api = _FakeBranchApi(
        branches: [_b1],
        detail: BranchDetail(branch: _b1, employees: [_emp]),
      );
      await tester.pumpWidget(
        _wrapPage(BranchDetailPage(id: _b1.id), branchApi: api),
      );
      await tester.pump(); // initState post-frame fetch
      await tester.pump(const Duration(milliseconds: 50));

      // The per-branch employee LIST was dropped 2026-06-12 (unusable at 100s of
      // employees) — only the compact "Employees" COUNT row in Branch info remains.
      // 600:21308's label is "People", not "Employees" — the frame's word.
      expect(find.text('People'), findsOneWidget);
      expect(find.text('Employees'), findsNothing);
      // And its helper says WHY the number matters, which the old card never did.
      expect(
        find.text('Deactivating is blocked while anyone is assigned.'),
        findsOneWidget,
      );
      expect(find.text('Ravi Kumar'), findsNothing); // the list itself is gone
      expect(find.text('Geofence radius'), findsOneWidget);
      expect(find.text('BLR-HQ'), findsWidgets); // branch code info row
      expect(
        find.byIcon(Icons.edit_outlined),
        findsOneWidget,
      ); // admin sees Edit
    },
  );

  testWidgets('BranchDetailPage handles a branch with NO location', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeBranchApi(
      branches: [_b2],
      detail: BranchDetail(branch: _b2, employees: const []),
    );
    await tester.pumpWidget(
      _wrapPage(BranchDetailPage(id: _b2.id), branchApi: api),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('No location set yet'), findsOneWidget);
    // (the employee-list card — and its empty state — no longer exist by design)
    expect(find.textContaining('No employees assigned'), findsNothing);
  });

  testWidgets('BranchDetailPage hides write actions for a manager', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeBranchApi(
      branches: [_b1],
      detail: BranchDetail(branch: _b1, employees: const []),
    );
    await tester.pumpWidget(
      _wrapPage(
        BranchDetailPage(id: _b1.id),
        branchApi: api,
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text('HQ Bengaluru'),
      findsWidgets,
    ); // read access — page still renders
    expect(
      find.byIcon(Icons.edit_outlined),
      findsNothing,
    ); // but no write affordance
  });

  // ── Day 92: default-branch badge + re-activate + de-duplicated status chip ──────
  testWidgets('BranchesPage shows a "Default" badge for the default branch', (
    tester,
  ) async {
    _wide(tester);
    const def = Branch(
      id: '55555555-5555-5555-5555-555555555555',
      name: 'Head Office',
      code: 'HQ',
      isDefault: true,
      employeeCount: 2,
    );
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [def, _b2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Default'), findsOneWidget);
  });

  testWidgets(
    'BranchDetailPage: default branch shows Default, status once, and NO dead Deactivate menu',
    (tester) async {
      _wide(tester);
      const def = Branch(
        id: '55555555-5555-5555-5555-555555555555',
        name: 'Head Office',
        code: 'HQ',
        isDefault: true,
        employeeCount: 2,
      );
      final api = _FakeBranchApi(
        branches: [def],
        detail: const BranchDetail(branch: def, employees: []),
      );
      await tester.pumpWidget(
        _wrapPage(BranchDetailPage(id: def.id), branchApi: api),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byIcon(Icons.edit_outlined),
        findsOneWidget,
      ); // Edit still offered
      // The frames draw NEITHER status nor the default flag on this screen, so
      // both live in the card's title slot rather than being dropped (`D-382`).
      expect(
        find.descendant(
          of: find.byType(AnvDetailCard),
          matching: find.text('Default'),
        ),
        findsOneWidget,
      );
      // An active default has no menu action (it can't be deactivated) → the "more"
      // button must not render (a dead, empty popup is the bug we removed).
      expect(find.byType(PopupMenuButton<String>), findsNothing);
      // Status chip is shown EXACTLY once now (it was duplicated in header + info card).
      expect(find.text('Active'), findsOneWidget);
    },
  );

  testWidgets(
    'BranchDetailPage: an inactive branch offers Re-activate (not Deactivate)',
    (tester) async {
      _wide(tester);
      const inactive = Branch(
        id: '66666666-6666-6666-6666-666666666666',
        name: 'Old Branch',
        code: 'OLD',
        isActive: false,
        employeeCount: 0,
      );
      final api = _FakeBranchApi(
        branches: [inactive],
        detail: const BranchDetail(branch: inactive, employees: []),
      );
      await tester.pumpWidget(
        _wrapPage(BranchDetailPage(id: inactive.id), branchApi: api),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      expect(find.text('Re-activate'), findsOneWidget);
      expect(find.text('Deactivate'), findsNothing);
    },
  );

  // Narrow-width overflow guards (the bug-hunt flagged a chip Row overflow at 360px;
  // a RenderFlex overflow fails a widget test, so these passing = no overflow).
  testWidgets('BranchesPage card does not overflow at 360px (wide chips)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final big = const Branch(
      id: '44444444-4444-4444-4444-444444444444',
      name: 'Very Long Head Office Branch Name',
      city: 'Bengaluru',
      managerName: 'Asha Rao',
      latitude: 12.97,
      longitude: 77.59,
      geofenceRadiusM: 150,
      employeeCount: 1234, // 4-digit count + Geofenced chip = the overflow case
    );
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [big]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('1234'), findsOneWidget);
  });

  testWidgets('BranchFormPage does not overflow at 390px', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapPage(
        const BranchFormPage(),
        branchApi: _FakeBranchApi(),
        userApi: _FakeUserApi([_emp]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.widgetWithText(FilledButton, 'Save branch'), findsOneWidget);

    // 4072:9484 keeps TWO 101px columns at 390 and its helpers overflow by up to
    // 169px (`D-383`, Q-OVF-1). One column is the only buildable reading.
    final Rect name = tester.getRect(findAppTextField('Branch name *'));
    final Rect city = tester.getRect(findAppTextField('City'));
    expect(city.left, name.left);
    expect(city.top, greaterThan(name.top));
  });

  for (final width in const [320.0, 901.0]) {
    testWidgets(
      'Branch detail takes the frame\'s own gutter and card at ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final api = _FakeBranchApi(
          branches: [_b1],
          detail: BranchDetail(branch: _b1, employees: const []),
        );
        await tester.pumpWidget(
          _wrapPage(
            BranchDetailPage(id: _b1.id),
            branchApi: api,
            themeMode: ThemeMode.dark,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // 532:2877 pads the desktop body 24/28; 4070:9449 pads mobile 14/16.
        // The old case asserted a UNIFORM AppSpacing gutter, which is what the
        // clay surface used before the frame was measured.
        final ListView pageList = tester.widget<ListView>(
          find.ancestor(
            of: find.text('Branch info'),
            matching: find.byType(ListView),
          ),
        );
        expect(
          pageList.padding,
          width < 600
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 14)
              : const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        );

        // 600:21288 — a card at radius 12 on a border, padded 18/20. The screen
        // no longer reaches for HrmsClaySurface at all.
        expect(find.byType(HrmsClaySurface), findsNothing);
        expect(find.byType(AnvDetailCard), findsNWidgets(2));
        final Rect card = tester.getRect(find.byType(AnvDetailCard).first);
        final Rect title = tester.getRect(find.text('Branch info'));
        expect(title.left - card.left, 20);
        expect(title.top - card.top, 18);

        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Branch detail stacks its two cards below 600 and rows them above',
    (tester) async {
      Future<void> at(double width) async {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          _wrapPage(
            BranchDetailPage(id: _b1.id),
            branchApi: _FakeBranchApi(
              branches: [_b1],
              detail: BranchDetail(branch: _b1, employees: const []),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
      }

      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // 532:3047 is HORIZONTAL at gap 24; 4070:9559 is VERTICAL at gap 12.
      await at(1280);
      final Rect infoWide = tester.getRect(find.byType(AnvDetailCard).first);
      final Rect geoWide = tester.getRect(find.byType(AnvDetailCard).last);
      expect(geoWide.left - infoWide.right, 24);
      expect(geoWide.top, infoWide.top); // side by side

      await at(390);
      final Rect infoNarrow = tester.getRect(find.byType(AnvDetailCard).first);
      final Rect geoNarrow = tester.getRect(find.byType(AnvDetailCard).last);
      expect(geoNarrow.top - infoNarrow.bottom, 12);
      expect(geoNarrow.left, infoNarrow.left); // stacked
    },
  );

  testWidgets('the page title is drawn exactly ONCE in every band', (
    tester,
  ) async {
    // 600:21130 puts the 24px title in the BODY above mobile; 4072:9486 puts a
    // 16px one in the Top bar at 390, where the body title is hidden. AppShell
    // renders a title of its own, so asking for both draws it twice — which is
    // exactly what this adoption did until `D-386` measured the frames.
    for (final Size size in const <Size>[Size(1100, 1000), Size(390, 900)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        _wrapPage(
          const BranchFormPage(),
          branchApi: _FakeBranchApi(),
          userApi: _FakeUserApi([_emp]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text('New branch'),
        findsOneWidget,
        reason: 'at ${size.width.toInt()}px',
      );
    }
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });

  testWidgets('Branch detail draws its name exactly ONCE in every band', (
    tester,
  ) async {
    for (final Size size in const <Size>[Size(1100, 1000), Size(390, 900)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        _wrapPage(
          BranchDetailPage(id: _b1.id),
          branchApi: _FakeBranchApi(
            branches: [_b1],
            detail: BranchDetail(branch: _b1, employees: const []),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(_b1.name),
        findsOneWidget,
        reason: 'at ${size.width.toInt()}px',
      );
    }
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });

  testWidgets('BranchFormPage in a sheet shows a close-X (not a back arrow)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapPage(
        const BranchFormPage(inSheet: true),
        branchApi: _FakeBranchApi(),
        userApi: _FakeUserApi([_emp]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.byIcon(Icons.close_rounded),
      findsOneWidget,
    ); // sheet close button
  });

  testWidgets('LocationSearchBox geocodes a query, lists + reports a pick', (
    tester,
  ) async {
    _wide(tester);
    double? pickedLat;
    double? pickedLon;
    Future<List<GeoPlace>> fakeSearch(String q) async => const [
      GeoPlace(
        label: 'MG Road, Bengaluru, Karnataka, India',
        lat: 12.9747,
        lon: 77.6094,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: LocationSearchBox(
            search: fakeSearch,
            onPicked: (lat, lon, label) {
              pickedLat = lat;
              pickedLon = lon;
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'MG Road');
    await tester.pump(
      const Duration(milliseconds: 1100),
    ); // past the 1s debounce
    await tester
        .pumpAndSettle(); // apply the async result + settle the reveal anim

    // Exact label (not textContaining — the field's hint "e.g. MG Road, Bengaluru"
    // also contains that substring).
    expect(find.text('MG Road, Bengaluru, Karnataka, India'), findsOneWidget);
    await tester.tap(find.text('MG Road, Bengaluru, Karnataka, India'));
    await tester.pumpAndSettle();
    expect(pickedLat, 12.9747);
    expect(pickedLon, 77.6094);
  });

  // Regression for the bug-hunt HIGH: clearing the box while a search is IN FLIGHT
  // must drop the stale result (else a late result repopulates a cleared box and a
  // tap pins coordinates for an abandoned query). Proven non-vacuous: without the
  // _seq++ / controller-text guard this asserts findsOneWidget and fails.
  testWidgets('LocationSearchBox: clearing mid-flight drops the stale result', (
    tester,
  ) async {
    _wide(tester);
    final completer = Completer<List<GeoPlace>>();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: LocationSearchBox(
            search: (q) => completer.future, // never resolves until we say so
            onPicked: (lat, lon, label) {},
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Bengaluru');
    await tester.pump(
      const Duration(milliseconds: 1100),
    ); // 1s debounce fires → search in flight
    await tester.enterText(find.byType(TextField), ''); // user clears the box
    await tester.pump();
    completer.complete(const [
      GeoPlace(label: 'Bengaluru, Karnataka, India', lat: 12.97, lon: 77.59),
    ]); // the stale result finally lands
    await tester.pumpAndSettle();

    expect(find.text('Bengaluru, Karnataka, India'), findsNothing);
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
      'BranchesPage header sits at the ${band.gutter} body gutter on ${band.name}',
      (tester) async {
        _size(tester, band.width);
        await tester.pumpWidget(
          _wrapShell(
            const BranchesPage(),
            branchApi: _FakeBranchApi(branches: [_b1, _b2]),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Measured against the page body, not the window: the desktop nav rail
        // shifts every absolute x on this screen.
        final double bodyLeft = tester
            .getRect(find.byKey(branchesBodyKey))
            .left;
        // The header's CHILD, measured — not the Padding's own property, which
        // would only prove the widget says what it says.
        final Finder inner = find
            .descendant(
              of: find.byKey(branchesHeaderKey),
              matching: find.byType(Column),
            )
            .first;
        expect(tester.getRect(inner).left - bodyLeft, band.gutter);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'BranchesPage table is inset by the gutter, not flush to the edge',
    (tester) async {
      _size(tester, 1280);
      await tester.pumpWidget(
        _wrapShell(
          const BranchesPage(),
          branchApi: _FakeBranchApi(branches: [_b1, _b2]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final double bodyLeft = tester.getRect(find.byKey(branchesBodyKey)).left;
      final Finder table = find.byType(AnvPagedTable<Branch>);
      expect(table, findsOneWidget);
      expect(
        tester.getRect(table).left - bodyLeft,
        28,
        reason: 'the table shell is a child of the body at dx 28',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('BranchesPage compact list carries the gutter too', (
    tester,
  ) async {
    _size(tester, 834);
    await tester.pumpWidget(
      _wrapShell(
        const BranchesPage(),
        branchApi: _FakeBranchApi(branches: [_b1, _b2]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // `PagedListView` defaults to a flat 16 when no padding is passed — the
    // mobile number, on every band. The screen passes the banded one now.
    final double bodyLeft = tester.getRect(find.byKey(branchesBodyKey)).left;
    final Finder card = find.byType(AnvBranchCard).first;
    expect(find.byType(AnvBranchCard), findsWidgets);
    expect(tester.getRect(card).left - bodyLeft, 24);
    expect(tester.takeException(), isNull);
  });

  // ── G7 reflow: the branch LIST at every supported width ────────────────────
  //
  // `G7.widths` straddles both band edges (599/600 and 1023/1024) deliberately,
  // so a screen that flips one pixel early is CAUGHT rather than assumed
  // correct. A RenderFlex overflow surfaces as a thrown exception in a widget
  // test, so `tester.takeException()` after each pump IS the assertion — it is
  // collected into a `G7Report` instead of thrown, so one run names every bad
  // combination rather than stopping at the first.
  //
  // TEXT SCALES 1.0 AND 1.3 ONLY. `G7.textScales` also carries 2.0 (SC 1.4.4
  // asks for 200%), and 2.0 is DELIBERATELY OUT OF SCOPE for this pass —
  // written down here so the omission is visible rather than silent. That is
  // also why this case does not call `g7Reflow`, which would run all three.
  testWidgets('BranchesPage reflows without overflow at every supported width', (
    tester,
  ) async {
    const List<double> scales = <double>[1.0, 1.3];
    final G7Report report = G7Report();
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    for (final double width in G7.widths) {
      for (final double scale in scales) {
        // A fresh subtree per combination. Re-pumping the same tree keeps the
        // old State (and the page it already resolved), so the screen would
        // never lay itself out from scratch at the new width — the second
        // pumpWidget is not a fresh screen.
        await tester.pumpWidget(const SizedBox.shrink());
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpWidget(
          _wrapShell(
            Builder(
              builder: (BuildContext context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: const BranchesPage(),
              ),
            ),
            branchApi: _FakeBranchApi(branches: [_b1, _b2, _bWidest]),
            // The helper's DEFAULT AppState is session-less, so `canWrite` is
            // false and the header Row loses its Add button — the widest thing
            // in it. A role is passed so the row under test is the real one.
            appState: _stateWithRole('admin'),
          ),
        );
        await tester.pump(); // the post-frame fetch
        // The cards fade in via flutter_animate, whose per-item delay is a real
        // Timer; leaving it pending fails the binding at teardown.
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));

        final Object? boom = tester.takeException();
        report.check(
          boom == null,
          'branches: overflow at ${width.toInt()}px, textScale $scale — $boom',
        );
        // Non-vacuity. A screen still on its spinner, or one whose fetch never
        // landed, throws nothing at all — so "no overflow" would be a pass
        // about an empty frame. Both bands draw the branch name (the table
        // cell above 1024, the card below it), so this proves the layout the
        // check above measured is the real one.
        report.check(
          find.text('HQ Bengaluru').evaluate().isNotEmpty,
          'branches: NOTHING rendered at ${width.toInt()}px, textScale $scale '
          '— the overflow check above measured an empty screen',
        );
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());

    // 11 widths x 2 scales x 2 checks — so a loop that silently stopped early
    // cannot report "all passed".
    expect(report.checks, G7.widths.length * scales.length * 2);

    // The 42px overflow this test was written against — `AnvBranchCard` rowed
    // a Flexible title against UNCONSTRAINED `meta` chips, so a 12-character
    // branch code at 320px / 130% overran by 42 — is FIXED in the shared widget
    // (`D-398`). The allowance that carried it is gone with it: a subset check
    // that can never subtract anything is dead code pretending to be a guard.
    expect(report.failures, isEmpty, reason: report.toString());
  });
}
