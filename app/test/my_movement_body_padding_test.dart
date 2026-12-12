import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/my_movement_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_lifecycle_coordinator.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

import 'support/hrms_visual_golden.dart';

// `D-401` — My trips (`/app/movement/my`) on the W4 workforce body contract.
// Frames: My trips `90:570` · DARK `93:1901`, both at 390.
//
// This is a phone-only screen, so the MOBILE row (16 / 16 / 12) is the
// frame-backed one; the Today family's body was measured independently and
// landed on the same numbers, which is why one getter set serves both. The
// 600+ rows (28 / 24 / 16) are the wave's convention — the route does render
// in a desktop window inside the nav shell, and a 16px gutter there would sit
// wrong beside every adopted sibling.
//
// The page used to hand its page gutter to `PagedListView.padding` as a bare
// `EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, ...)` —
// 16 across and 16 down at EVERY width, so 600+ was short by 12 across and 8
// down. The widths that separate the contract from the schemes these pages
// normally switch on (`Responsive.isCompact` / `useMobileNav`, boundary 900)
// are **700** and **1000**: at 700 the 900-banded schemes give a phone's
// inset, at 1000 a desktop's, and both are wrong against band edges of 600 and
// 1024. Neither may be dropped from the list below.
class _FakeMovementApi extends MovementApi {
  // ignore: use_super_parameters
  _FakeMovementApi(ApiClient client, {this.items = const []}) : super(client);

  final List<MovementRequest> items;

  @override
  Future<({bool consented, bool available})> getConsent() async =>
      (consented: false, available: true);

  @override
  Future<bool> setConsent(bool consent) async => consent;

  @override
  Future<String?> revokeConsent() async => null;

  @override
  Future<PagedResult<MovementRequest>> myRequestsPage({
    required int page,
    required int limit,
    String? status,
  }) async {
    final rows = status == null
        ? items
        : items.where((request) => request.status == status).toList();
    final start = (page - 1) * limit;
    final end = (start + limit).clamp(0, rows.length);
    return PagedResult<MovementRequest>(
      start >= rows.length
          ? const <MovementRequest>[]
          : rows.sublist(start, end),
      rows.length,
    );
  }
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(super.client);

  @override
  Future<List<Branch>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async => const [Branch(id: 'b1', name: 'Bengaluru Head Office')];
}

MovementRequest _mk(String id, String status) => MovementRequest(
  id: id,
  requestedByUserId: 'u9',
  branchId: 'b1',
  status: status,
  purpose:
      'Client site visit to a deliberately long destination to exercise ellipsis at 320px',
  plannedDestination: 'MG Road, Bengaluru',
  decisionNote: status == 'rejected' ? 'Not billable to this client' : null,
  createdAt: DateTime(2026, 7, 1, 9, 30),
  employeeName: 'Ramesh Kumar Verylongsurname',
  employeeCode: 'EMP-0007',
  branchName: 'Bengaluru Head Office',
  departmentName: 'Field Sales',
  designationName: 'Senior Field Executive',
);

void main() {
  setUpAll(loadHrmsVisualFonts);

  // An employee: the movement workspace nav collapses to nothing for this role
  // (one permitted section), so "My trips" in the page header is not competing
  // with a nav chip of the same label.
  const employee = AppUser(
    id: 'u0',
    tenantId: 't1',
    role: 'user',
    name: 'Uma User',
    isCrmUser: false,
  );

  final populated = [
    _mk('1', 'pending'),
    _mk('2', 'approved'),
    _mk('3', 'rejected'),
    _mk('4', 'cancelled'),
  ];

  Widget host() {
    final appState = AppState();
    // No tokens → isAuthenticated false → the notifications poll timer never
    // arms, so nothing is pending at teardown.
    appState.updateCurrentUser(employee);
    final api = ApiClient(appState);
    final movementApi = _FakeMovementApi(api, items: populated);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) => const HrmsClayScope(child: MyMovementPage()),
        ),
        GoRoute(path: '/app/org', builder: (_, _) => const SizedBox.shrink()),
        GoRoute(
          path: '/app/movement/my',
          builder: (_, _) => const SizedBox.shrink(),
        ),
        GoRoute(
          path: '/app/movement/:id',
          builder: (_, _) => const SizedBox.shrink(),
        ),
      ],
    );
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        Provider<ApiClient>.value(value: api),
        Provider<AuthApi>.value(value: AuthApi(api)),
        Provider<NotificationApi>.value(value: NotificationApi(api)),
        ChangeNotifierProvider<NotificationsController>(
          create: (_) =>
              NotificationsController(NotificationApi(api), appState),
        ),
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController.initial(),
        ),
        Provider<MovementApi>.value(value: movementApi),
        ChangeNotifierProvider<MovementLifecycleCoordinator>(
          create: (_) => MovementLifecycleCoordinator(movementApi, appState),
        ),
        Provider<BranchApi>.value(value: _FakeBranchApi(api)),
      ],
      child: MaterialApp.router(
        theme: buildAppTheme(),
        darkTheme: buildDarkTheme(),
        themeMode: ThemeMode.light,
        routerConfig: router,
      ),
    );
  }

  // 599→600 is the only padding edge that moves (tablet and desktop are
  // deliberately identical at 28). 1023/1024 is kept because it is a
  // layout-mode edge (`useDataTable`, the floating Filters FAB). 700 and 1000
  // are the decisive pair — see the file comment.
  const cases = <({double width, EdgeInsets header})>[
    (width: 320, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 390, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 599, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 600, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 700, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 834, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1000, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1023, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1024, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1280, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  group('MyMovementPage · W4 workforce body', () {
    for (final c in cases) {
      testWidgets('page gutter is ${c.header} @ ${c.width.toInt()}px', (
        tester,
      ) async {
        tester.view.physicalSize = Size(c.width, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(host());
        // Entrance animations leave pending timers that fail at teardown if the
        // frames are not pumped out.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity, BEFORE any geometry. `PagedListView` does not paint its
        // header while the first page is loading
        // (`preserveHeaderInInitialStates` is off here), and the consent panel
        // renders a different title while the consent probe is in flight — so
        // this exact string is only on screen once the LOADED page is up.
        expect(
          find.text('Consent is required before Start'),
          findsOneWidget,
          reason: 'the loaded page header is on screen @ ${c.width.toInt()}px',
        );
        expect(
          find.textContaining('Client site visit'),
          findsWidgets,
          reason: 'trip cards rendered @ ${c.width.toInt()}px',
        );

        expect(
          tester.widget<Padding>(find.byKey(myMovementHeaderKey)).padding,
          c.header,
          reason: 'header gutter @ ${c.width.toInt()}px',
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'MyMovementPage overflowed @ ${c.width.toInt()}px',
        );
      });
    }
  });
}
