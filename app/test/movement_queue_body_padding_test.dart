import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/movement_queue_page.dart';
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
import 'support/rendered_gutter.dart';

// `D-401` — Trip approvals (`/app/movement/queue`) on the W4 workforce body
// contract. Frames: Desktop `92:626` · Tablet `93:938` · Mobile `96:1679`.
//
// The page used to take its page-level gutter from `AttendanceContent`'s
// default, `context.isCompact ? 16 : 24`. `isCompact` switches at **900**; the
// contract's bands are 320-599 / 600-1023 / 1024+ and pad **28 across on BOTH
// the tablet and desktop bands**, 16 on mobile. The two schemes therefore
// disagree over a wide stretch, and the widths that expose it are 700 (old: a
// phone's 16, contract: 28) and 1000 (old: a desktop's 24, contract: 28) — so
// both are in the band list below and neither may be dropped.
//
// Tablet being 28 rather than the 20 the W3 call screens use is measured, not
// a typo: a W3 tablet pads its `body` 20 inside an unpadded `Content`, a W4
// tablet has no `body` node and pads `Content` itself 28.
class _FakeMovementApi extends MovementApi {
  // ignore: use_super_parameters
  _FakeMovementApi(ApiClient client, {this.items = const []}) : super(client);

  final List<MovementRequest> items;

  @override
  Future<PagedResult<MovementRequest>> queue({
    required int page,
    required int limit,
    String? status,
    String? branchId,
    String? search,
  }) async {
    final rows = switch (status) {
      null => items,
      'terminal' =>
        items.where((request) => request.status != 'pending').toList(),
      _ => items.where((request) => request.status == status).toList(),
    };
    return PagedResult<MovementRequest>(rows, rows.length);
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

  const admin = AppUser(
    id: 'u1',
    tenantId: 't1',
    role: 'admin',
    name: 'Ada Admin',
    isCrmUser: true,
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
    appState.updateCurrentUser(admin);
    final api = ApiClient(appState);
    final movementApi = _FakeMovementApi(api, items: populated);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) => const HrmsClayScope(child: MovementQueuePage()),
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

  // 599→600 is the band edge that moves (tablet and desktop are deliberately
  // identical here). 700 and 1000 are the two widths where the OLD `isCompact`
  // scheme and the contract give different answers — they are the reason this
  // group can tell the two apart at all.
  const cases = <({double width, EdgeInsets header})>[
    (width: 320, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 360, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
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

  group('MovementQueuePage · W4 workforce body', () {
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

        // Non-vacuity. A screen stuck on its spinner throws nothing, and
        // `PagedListView` does NOT paint the header while the first page is
        // loading (`preserveHeaderInInitialStates` is off here) — so the title
        // and a real row are both proof the LOADED page is on screen.
        expect(
          find.text('Movement approvals'),
          findsOneWidget,
          reason: 'the loaded page header is on screen @ ${c.width.toInt()}px',
        );
        expect(
          find.textContaining('Client site visit'),
          findsWidgets,
          reason: 'queue rows rendered @ ${c.width.toInt()}px',
        );

        // The `.padding` assertion below proves the contract getter was CALLED;
        // it cannot see an ancestor adding a second gutter. The keyed block sits
        // inside `AttendanceContent`, whose default inset is the legacy
        // `isCompact ? 16 : 24`, switched off here with `horizontalPadding: 0`.
        // If that argument is ever dropped, the block stops reaching the window's
        // right edge and this fails — where `.padding` alone would still pass.
        expectReachesRightEdge(tester, movementQueueHeaderKey, c.width);

        expect(
          tester.widget<Padding>(find.byKey(movementQueueHeaderKey)).padding,
          c.header,
          reason: 'header gutter @ ${c.width.toInt()}px',
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'MovementQueuePage overflowed @ ${c.width.toInt()}px',
        );
      });
    }
  });
}
