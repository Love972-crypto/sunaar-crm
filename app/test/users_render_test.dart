import 'package:dio/dio.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/widgets/anv_employee_card.dart';
import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/user_detail_page.dart';
import 'package:anvatrix_crm/pages/app/user_form_page.dart';
import 'package:anvatrix_crm/pages/app/users_page.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart' show FilterFab;

import 'support/app_text_field_finders.dart';
import 'support/g7_harness.dart';

// Render-verifies the Day-27 User-management screens in every mandatory state
// (loading/empty/error/data) + RBAC affordances + the mandatory-field validators,
// at wide AND narrow widths (analyze/build never catch a layout crash or a blank
// screen). Fakes the UserApi/BranchApi so nothing hits the network.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

final _admin = ManagedUser(
  id: '11111111-1111-1111-1111-111111111111',
  name: 'Asha Rao',
  email: 'asha@anvatrix.org',
  mobile: '9876543210',
  role: 'admin',
  branchName: 'HQ Bengaluru',
  empCode: 'EMP-1001',
  isEmailVerified: true,
  createdAt: DateTime(2026, 5, 1),
  lastLoginAt: DateTime(2026, 6, 1, 9, 30),
);
final _pending = const ManagedUser(
  id: '22222222-2222-2222-2222-222222222222',
  name: 'Ravi Kumar',
  email: 'ravi@anvatrix.org',
  mobile: '9000000000',
  role: 'user',
  isEmailVerified: false, // → Pending badge + Resend
);
final _inactive = const ManagedUser(
  id: '33333333-3333-3333-3333-333333333333',
  name: 'Old Account',
  role: 'user',
  isActive: false,
  isEmailVerified: true,
);

DioException _dioErr() => DioException(
  requestOptions: RequestOptions(path: '/v1/users'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/users'),
    statusCode: 500,
    data: const {'error': 'internal_error'},
  ),
  type: DioExceptionType.badResponse,
);

class _FakeUserApi extends UserApi {
  _FakeUserApi({this.users = const [], this.detail, this.error})
    : super(_DummyClient());
  final List<ManagedUser> users;
  final ManagedUser? detail;
  final Object? error;
  final List<_UserListCall> listCalls = [];
  bool inviteCalled = false;

  @override
  Future<UserFilterOptions> filterOptions() async => const UserFilterOptions(
    branches: [],
    departments: [],
    designations: [],
    shifts: [],
  );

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
    if (error != null) throw error!;
    listCalls.add(
      _UserListCall(
        page: page,
        limit: limit,
        search: search,
        role: role,
        status: status,
        branchId: branchId,
        departmentId: departmentId,
        designationId: designationId,
        shiftId: shiftId,
        excludeOwner: excludeOwner,
      ),
    );
    final query = search?.trim().toLowerCase() ?? '';
    final matching = users.where((user) {
      if (role != null && user.role != role) return false;
      final userStatus = !user.isActive
          ? 'inactive'
          : user.isEmailVerified
          ? 'active'
          : 'pending';
      if (status != null && userStatus != status) return false;
      return query.isEmpty ||
          [
            user.name,
            user.empCode ?? '',
            user.email ?? '',
            user.mobile ?? '',
          ].join(' ').toLowerCase().contains(query);
    }).toList();
    final start = (page - 1) * limit;
    final items = start >= matching.length
        ? <ManagedUser>[]
        : matching.skip(start).take(limit).toList();
    return UserPage(
      items: items,
      page: page,
      limit: limit,
      total: matching.length,
    );
  }

  @override
  Future<ManagedUser> get(String id) async {
    if (error != null) throw error!;
    return detail ?? (users.isNotEmpty ? users.first : _admin);
  }

  @override
  Future<InviteResult> invite({
    required String name,
    required String email,
    required String mobile,
    required String role,
    String partnerType = 'employee',
    String? empCode,
    String? branchId,
    String? departmentId,
    String? designationId,
    bool isCrmUser = false,
    String? payBasis,
    num? rateAmount,
    String? payrollGroupId,
    String? compensationEffectiveFrom,
    String compensationReason = 'Joining compensation',
    bool? pfApplicable,
    bool? esiApplicable,
  }) async {
    inviteCalled = true;
    return InviteResult(ok: true, emailed: true, user: _admin);
  }
}

class _UserListCall {
  const _UserListCall({
    required this.page,
    required this.limit,
    required this.search,
    required this.role,
    required this.status,
    required this.branchId,
    required this.departmentId,
    required this.designationId,
    required this.shiftId,
    required this.excludeOwner,
  });

  final int page;
  final int limit;
  final String? search;
  final String? role;
  final String? status;
  final String? branchId;
  final String? departmentId;
  final String? designationId;
  final String? shiftId;
  final bool excludeOwner;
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
    return BranchPage(items: const [], page: 1, limit: 100, total: 0);
  }
}

AppState _stateWithRole(String role, {String id = 'me'}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: id, tenantId: 't1', role: role, name: 'Tester'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrapShell(
  Widget child, {
  required UserApi userApi,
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
      Provider<UserApi>.value(value: userApi),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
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

Widget _wrapPage(Widget child, {required UserApi userApi, AppState? appState}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<UserApi>.value(value: userApi),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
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

// UserDetailPage reads the live `?tab=` query param via GoRouterState.of and
// reflects the active tab back into the URL with context.replace, so it must be
// mounted under a real GoRouter (a bare MaterialApp(home:) throws
// "There is no GoRouterState above the current context"). This mirrors how the
// page is mounted in app_router.dart.
Widget _wrapRouterPage(
  String id, {
  required UserApi userApi,
  AppState? appState,
}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  final router = GoRouter(
    initialLocation: '/app/users/$id',
    routes: [
      GoRoute(
        path: '/app/users/:id',
        builder: (context, st) => UserDetailPage(id: st.pathParameters['id']!),
      ),
      // Edit destination pushed from the detail page; a bare placeholder is
      // enough so navigation does not crash if exercised.
      GoRoute(
        path: '/app/users/:id/edit',
        builder: (context, st) => const SizedBox.shrink(),
      ),
    ],
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<UserApi>.value(value: userApi),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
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

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('UsersPage renders the user list with role chips + badges', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const UsersPage(),
        userApi: _FakeUserApi(users: [_admin, _pending, _inactive]),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Asha Rao'), findsOneWidget);
    expect(
      find.textContaining('EMP-1001'),
      findsOneWidget,
    ); // employee code on contact line (no '#' prefix)
    expect(find.text('Admin'), findsWidgets); // role chip
    expect(find.text('Pending'), findsOneWidget); // unverified badge
    expect(find.text('Inactive'), findsOneWidget); // deactivated badge
    expect(find.widgetWithText(AppButton, 'Invite user'), findsOneWidget);
  });

  testWidgets('Users switches cards at 1023 to atomic table at 1024', (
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
        const UsersPage(),
        userApi: _FakeUserApi(users: [_admin, _pending]),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(AnvPagedTable<ManagedUser>), findsNothing);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(1024, 900);
    await tester.pumpWidget(
      _wrapShell(
        const UsersPage(),
        userApi: _FakeUserApi(users: [_admin, _pending]),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(AnvPagedTable<ManagedUser>), findsOneWidget);
    expect(find.text('EMP CODE'), findsOneWidget);
    // `630:18583`'s own line, not AppPagedDataTable's "Total pages" (`D-392`).
    expect(find.text('2 users · page 1 of 1'), findsOneWidget);
    expect(find.textContaining('Total pages'), findsNothing);

    // The adopted table carries its filters ON the column set. `columnFilters`
    // was the legacy index map, and an indexed map silently shifts every funnel
    // one column left when the column set changes.
    final register = tester.widget<AnvPagedTable<ManagedUser>>(
      find.byType(AnvPagedTable<ManagedUser>),
    );
    expect(register.columns.length, 11);
    expect(
      <String>[
        for (final AnvColumn c in register.columns)
          if (c.filter != null) c.filter!.label,
      ],
      [
        'Emp code',
        'Name',
        'Role',
        'Branch',
        'Department',
        'Designation',
        'Shift',
        'Email',
        'Mobile',
        'Status',
      ],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Users compact FAB owns the exact desktop filter set', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _FakeUserApi(users: [_admin, _pending, _inactive]);

    await tester.pumpWidget(_wrapShell(const UsersPage(), userApi: api));
    await tester.pump(const Duration(milliseconds: 100));

    // Compact cards use the same mutually-exclusive three-state truth as the
    // desktop Status cell: an inactive/unverified account is Inactive, not
    // simultaneously Pending.
    expect(find.text('Pending'), findsOneWidget);
    expect(find.text('Inactive'), findsOneWidget);

    final fab = tester.widget<FilterFab>(find.byType(FilterFab));
    expect(fab.filters.map((filter) => filter.label), [
      'Role',
      'Branch',
      'Department',
      'Designation',
      'Shift',
      'Status',
    ]);

    fab.filters
        .firstWhere((filter) => filter.label == 'Role')
        .onChanged('user');
    fab.filters
        .firstWhere((filter) => filter.label == 'Status')
        .onChanged('pending');
    await tester.pump(const Duration(milliseconds: 100));

    expect(api.listCalls.last.role, 'user');
    expect(api.listCalls.last.status, 'pending');
    expect(find.text('Ravi Kumar'), findsOneWidget);
    expect(find.text('Asha Rao'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Users CSV export walks every matching server page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1023, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final users = List<ManagedUser>.generate(
      250,
      (i) => ManagedUser(
        id: 'export-$i',
        name: 'Export User $i',
        empCode: 'EXP-${i.toString().padLeft(3, '0')}',
        role: 'user',
        isEmailVerified: true,
      ),
    );
    final api = _FakeUserApi(users: users);
    String? csv;

    await tester.pumpWidget(
      _wrapShell(
        UsersPage(csvSaver: (bytes) async => csv = utf8.decode(bytes)),
        userApi: api,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final fab = tester.widget<FilterFab>(find.byType(FilterFab));
    fab.filters
        .firstWhere((filter) => filter.label == 'Role')
        .onChanged('user');
    fab.filters
        .firstWhere((filter) => filter.label == 'Status')
        .onChanged('active');
    await tester.pump(const Duration(milliseconds: 100));

    await tester.enterText(find.byType(TextField), 'Export User');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Export CSV'));
    await tester.pumpAndSettle();

    expect(csv, isNotNull);
    expect(csv, contains('"EXP-249","Export User 249"'));
    expect(const LineSplitter().convert(csv!).length, 251);
    final exportCalls = api.listCalls
        .where((call) => call.limit == 200)
        .toList();
    expect(exportCalls.map((call) => call.page), [1, 2]);
    expect(exportCalls.every((call) => call.search == 'Export User'), isTrue);
    expect(exportCalls.every((call) => call.role == 'user'), isTrue);
    expect(exportCalls.every((call) => call.status == 'active'), isTrue);
    expect(exportCalls.every((call) => call.excludeOwner), isTrue);
    expect(
      find.textContaining('Exported all 250 matching rows'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Users compact directory server-pages beyond row 200', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1023, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final users = List<ManagedUser>.generate(
      230,
      (i) => ManagedUser(
        id: 'directory-$i',
        name: 'Directory User $i',
        empCode: 'DIR-${i.toString().padLeft(3, '0')}',
        role: 'user',
      ),
    );
    final api = _FakeUserApi(users: users);

    await tester.pumpWidget(_wrapShell(const UsersPage(), userApi: api));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('230 users'), findsOneWidget);

    final directoryScroll = find.descendant(
      of: find.byKey(const Key('users-compact-directory')),
      matching: find.byType(Scrollable),
    );
    expect(directoryScroll, findsOneWidget);
    for (var page = 2; page <= 5; page += 1) {
      await tester.drag(directoryScroll, const Offset(0, -12000));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(
      api.listCalls.where((call) => call.limit == 50).map((c) => c.page),
      containsAllInOrder([1, 2, 3, 4, 5]),
    );
    // Page 5 starts at row 200, proving the compact directory does not stop at
    // the old 200-row client cap. Let entrance animations finish before teardown.
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('UsersPage shows the empty state', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(const UsersPage(), userApi: _FakeUserApi(users: const [])),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('No users yet'), findsOneWidget);
  });

  // Day-50 UX-D — a null-branch manager must NOT see "No users yet / Invite" (misleading);
  // the backend safely returns nobody, so the honest copy is "No branch assigned".
  testWidgets(
    'UsersPage shows "No branch assigned" for a null-branch manager',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrapShell(
          const UsersPage(),
          userApi: _FakeUserApi(users: const []),
          appState: _stateWithRole('manager'),
        ),
      ); // AppUser has no branchId → null
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('No branch assigned'), findsOneWidget);
      expect(find.textContaining('No users yet'), findsNothing);
      expect(
        find.widgetWithText(AppButton, 'Invite your first user'),
        findsNothing,
      );
    },
  );

  testWidgets('UsersPage shows an error + Retry', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(const UsersPage(), userApi: _FakeUserApi(error: _dioErr())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Could not load users'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('UsersPage hides Invite for a manager (RBAC affordance)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const UsersPage(),
        userApi: _FakeUserApi(users: [_admin]),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Asha Rao'), findsOneWidget); // read access works
    expect(find.widgetWithText(AppButton, 'Invite user'), findsNothing);
  });

  testWidgets('UserFormPage (invite) renders fields + Send invite', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapPage(const UserFormPage(), userApi: _FakeUserApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Invite user'), findsOneWidget); // app bar
    expect(findAppTextField('Full name *'), findsOneWidget);
    expect(findAppTextField('Email *'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Send invite'), findsOneWidget);
  });

  testWidgets('UserFormPage (invite) blocks submit on empty required fields', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeUserApi();
    await tester.pumpWidget(_wrapPage(const UserFormPage(), userApi: api));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final btn = find.widgetWithText(AppButton, 'Send invite');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pump();

    // Synchronous Form.validate() blocks before api.invite ever runs.
    expect(find.text('Name is required'), findsOneWidget);
    expect(find.text('Email is required'), findsOneWidget);
    expect(api.inviteCalled, isFalse);
  });

  testWidgets('UserDetailPage renders profile + Edit for an admin', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapRouterPage(_admin.id, userApi: _FakeUserApi(detail: _admin)),
    );
    await tester.pump(); // post-frame fetch
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Asha Rao'), findsWidgets);
    expect(find.text('Overview'), findsOneWidget); // default Employee-360 tab
    expect(find.textContaining('asha@anvatrix.org'), findsWidgets);
    expect(
      find.byIcon(Icons.edit_outlined),
      findsOneWidget,
    ); // write affordance
  });

  testWidgets('UserDetailPage surfaces a pending invite + Resend', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapRouterPage(_pending.id, userApi: _FakeUserApi(detail: _pending)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // The Overview tab shows the pending banner for an unverified user.
    expect(find.textContaining('Invite pending'), findsOneWidget);
    // Resend now lives in the header "More" overflow menu (no inline button).
    final more = find.byTooltip('More');
    expect(more, findsOneWidget);
    await tester.tap(more);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Resend invite'), findsOneWidget);
  });

  testWidgets('UserDetailPage hides write actions for a manager', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapRouterPage(
        _admin.id,
        userApi: _FakeUserApi(detail: _admin),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Asha Rao'), findsWidgets); // read works
    expect(
      find.byIcon(Icons.edit_outlined),
      findsNothing,
    ); // no write affordance
  });

  // ── Narrow-width overflow guards (a RenderFlex overflow fails a widget test). ──
  testWidgets('UsersPage card does not overflow at 360px', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final big = const ManagedUser(
      id: '44444444-4444-4444-4444-444444444444',
      name: 'A Very Long Full Name That Could Wrap Awkwardly',
      email: 'averylongemailaddress@somecompanydomain.example.com',
      mobile: '9876543210',
      role: 'manager',
      branchName: 'Some Very Long Branch Office Name',
      empCode: 'EMP-44444',
      isCrmUser: true,
      isEmailVerified: false,
    );
    await tester.pumpWidget(
      _wrapShell(const UsersPage(), userApi: _FakeUserApi(users: [big])),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('A Very Long Full Name'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.textContaining('Filters'), findsNothing);
  });

  testWidgets('UserFormPage does not overflow at 390px', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapPage(const UserFormPage(), userApi: _FakeUserApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.widgetWithText(AppButton, 'Send invite'), findsOneWidget);
  });

  // ── the screen pinned to its frames (`D-392`) ──────────────────────────────

  Future<void> pumpUsersAt(WidgetTester tester, double width) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _wrapShell(
        const UsersPage(),
        userApi: _FakeUserApi(users: [_admin, _pending]),
      ),
    );
    // The compact cards carry an entrance animation; one 80ms pump leaves its
    // timer pending and the binding reports that as a failure at teardown.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 20, name: 'desktop'),
    (width: 834, gutter: 24, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets('the Users header sits at ${band.gutter} on ${band.name}', (
      tester,
    ) async {
      await pumpUsersAt(tester, band.width);

      // `119:2008` pads 20, `121:2021` pads 24 and `600:6909` pads 16 — and
      // NONE of them is the app-wide `pageHeaderPadding` (24, or 16 under the
      // mobile-nav switch at 900). This screen's desktop gutter is also not
      // the registries' 28: its table card sits flush at dx 0 (`CF-003`).
      final double bodyLeft = tester.getRect(find.byKey(usersBodyKey)).left;
      final Finder inner = find
          .descendant(
            of: find.byKey(usersHeaderKey),
            matching: find.byType(Column),
          )
          .first;
      expect(tester.getRect(inner).left - bodyLeft, band.gutter);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the Users table is FLUSH, not inset like the registries', (
    tester,
  ) async {
    await pumpUsersAt(tester, 1280);

    // `119:2040` sits at dx 0 inside `119:1958`, which pads nothing. Branches,
    // Departments and Designations put their table shell at 28 (`D-390`); this
    // screen does not, and copying them here would contradict the frame.
    final double bodyLeft = tester.getRect(find.byKey(usersBodyKey)).left;
    expect(
      tester.getRect(find.byType(AnvPagedTable<ManagedUser>)).left - bodyLeft,
      0,
    );
  });

  testWidgets('the compact list reserves 88 below it for the filter FAB', (
    tester,
  ) async {
    await pumpUsersAt(tester, 390);

    // `600:6909` pads 88 at the bottom for the FAB at (318,700), and
    // `121:2020` does the same. Without it the last card sits under the button.
    final ListView list = tester.widget<ListView>(
      find
          .descendant(
            of: find.byKey(const Key('users-compact-directory')),
            matching: find.byType(ListView),
          )
          .first,
    );
    expect((list.padding! as EdgeInsets).bottom, 88);
    expect((list.padding! as EdgeInsets).left, 16);
  });

  testWidgets('a person is an AnvEmployeeCard with no avatar', (tester) async {
    await pumpUsersAt(tester, 390);

    // `121:2172` / `600:6929` carry four children and none of them is a tile.
    // The shipped card drew a gradient avatar with a glow.
    expect(find.byType(AnvEmployeeCard), findsWidgets);
    final Iterable<BoxDecoration> decorations = tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(AnvEmployeeCard).first,
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((DecoratedBox d) => d.decoration)
        .whereType<BoxDecoration>();
    expect(decorations.where((BoxDecoration d) => d.gradient != null), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the compact cards stack 8 apart, not 12', (tester) async {
    await pumpUsersAt(tester, 390);

    // `600:6928` and `121:2171` both set itemSpacing 8. `PagedListView`
    // defaults to 12, which is what this screen used to get.
    final Finder cards = find.byType(AnvEmployeeCard);
    expect(cards, findsNWidgets(2));
    expect(
      tester.getRect(cards.at(1)).top - tester.getRect(cards.at(0)).bottom,
      8,
    );
  });

  // ── G7 reflow sweep (SC 1.4.10) ───────────────────────────────────────────
  //
  // `G7.widths` straddles every band edge the layout switches at (599/600,
  // 1023/1024), so a screen that reflows one pixel early is caught rather than
  // assumed correct. A RenderFlex overflow surfaces as a thrown exception in a
  // widget test, which is what `takeException()` reads back here.
  //
  // SCOPE: text scales 1.0 and 1.3 only. `G7.textScales` also carries **2.0**
  // (SC 1.4.4's 200%) and this pass deliberately does NOT run it — the omission
  // is stated here rather than left silent, so nobody reads a green run as a
  // 200%-text pass. That is why this drives its own loop instead of calling
  // `g7Reflow`, which would iterate all three.
  const List<double> g7ScalesInScope = <double>[1.0, 1.3];

  testWidgets('G7 — Users reflows with no overflow at every supported width', (
    tester,
  ) async {
    final report = G7Report();
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final double width in G7.widths) {
      for (final double scale in g7ScalesInScope) {
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpWidget(
          // A unique key at the root forces a full unmount/remount, so each
          // width/scale gets a genuinely fresh screen instead of the previous
          // iteration's State updated in place (which would let one pass
          // borrow the layout the last width had already settled into).
          KeyedSubtree(
            key: ValueKey<String>('g7-$width-$scale'),
            child: _wrapShell(
              // Builder, not a bare MediaQueryData: the screen's band switches
              // read MediaQuery.sizeOf, so the ambient data has to be copied
              // rather than replaced with a zero-size default.
              Builder(
                builder: (BuildContext context) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: const UsersPage(),
                ),
              ),
              userApi: _FakeUserApi(users: [_admin, _pending, _inactive]),
            ),
          ),
        );
        // The fetch resolves on a microtask and the compact cards carry a
        // staggered entrance (up to 8 x 70ms delay + 400ms). Anything shorter
        // leaves a timer pending and the binding reports that at teardown.
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }
        final Object? boom = tester.takeException();
        report.check(
          boom == null,
          'users: overflow at ${width.toInt()}px, textScale $scale — $boom',
        );
        // A screen that rendered nothing also throws nothing. Assert the roster
        // actually drew at this width so a green sweep cannot be a blank one.
        report.check(
          find.text('Asha Rao').evaluate().isNotEmpty,
          'users: nothing rendered at ${width.toInt()}px, textScale $scale '
          '— "Asha Rao" is absent, so the overflow check proved nothing',
        );
      }
    }

    expect(report.passed, isTrue, reason: report.toString());
    // Two checks per combination (no overflow + actually rendered).
    expect(report.checks, G7.widths.length * g7ScalesInScope.length * 2);
  });

  // ── G4 form-body contract (`D-399`) ───────────────────────────────────────
  //
  // `21:302` (Desktop `21:192`) pads 24 down and 28 across; `27:701` (Mobile
  // `27:695`) pads 16 both ways. 700 and 1000 are again the decisive widths:
  // the old `isCompact ? 16 : 24` gave them 16 and 24, where the contract's
  // middle band asks for 20 across and 24 down at both.
  for (final band
      in const <({double width, double padX, double padY, String name})>[
        (width: 320, padX: 16, padY: 16, name: 'mobile floor'),
        (width: 390, padX: 16, padY: 16, name: 'mobile'),
        (width: 599, padX: 16, padY: 16, name: 'mobile ceiling'),
        (width: 600, padX: 20, padY: 24, name: 'tablet floor'),
        (width: 700, padX: 20, padY: 24, name: 'tablet below 900'),
        (width: 1000, padX: 20, padY: 24, name: 'tablet above 900'),
        (width: 1023, padX: 20, padY: 24, name: 'tablet ceiling'),
        (width: 1024, padX: 28, padY: 24, name: 'desktop floor'),
        (width: 1280, padX: 28, padY: 24, name: 'desktop'),
      ]) {
    testWidgets(
      'New employee form body pads ${band.padX}/${band.padY} at ${band.width} '
      '(${band.name})',
      (tester) async {
        tester.view.physicalSize = Size(band.width, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          _wrapPage(const UserFormPage(), userApi: _FakeUserApi()),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Not vacuous — the form is actually on screen.
        expect(find.byType(Form), findsOneWidget);

        final SingleChildScrollView body = tester
            .widget<SingleChildScrollView>(find.byKey(employeeFormBodyKey));
        expect(
          body.padding,
          EdgeInsets.symmetric(horizontal: band.padX, vertical: band.padY),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
