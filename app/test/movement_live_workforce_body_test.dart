import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/movement_live_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_lifecycle_coordinator.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/movement_live_map.dart';

import 'support/hrms_visual_golden.dart';
import 'support/rendered_gutter.dart';

// W4 workforce body contract — `/app/movement/live` (Live map).
//
// The Figma Live map frames (Desktop `92:739`, Tablet `93:1059`, no mobile
// frame) pad their `Content` node 24 down / 28 across at a 16 gap on BOTH wide
// bands; the wave's mobile frames pad 16 at a 12 gap. The page-level inset is
// therefore banded on 600 and 1024 (`anvBandFor`), NOT on the 900 that
// `Responsive.isCompact` / `pageHeaderPadding` use — which is why 700 and 1000
// are in the width list: they are the two widths where the two schemes disagree.
class _FakeMovementApi extends MovementApi {
  // ignore: use_super_parameters
  _FakeMovementApi(ApiClient client, {this.liveTrips = const []})
    : super(client);

  final List<MovementLiveTrip> liveTrips;

  @override
  Future<MovementLiveBoard> live({String? branchId}) async => MovementLiveBoard(
    active: liveTrips,
    serverTime: DateTime.utc(2026, 7, 1, 10, 41),
  );

  @override
  Future<MovementPointPage> livePoints(
    String requestId, {
    String? afterId,
    int limit = 500,
  }) async => MovementPointPage(
    requestId: requestId,
    sessionId: 'session-$requestId',
    status: 'active',
    points: const [],
    nextAfterId: '0',
    hasMore: false,
    serverTime: DateTime.utc(2026, 7, 1, 10, 41),
  );
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(super.client, this.branches);

  final List<Branch> branches;

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => BranchPage(
    items: branches,
    total: branches.length,
    page: page,
    limit: limit,
  );

  @override
  Future<List<Branch>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async => branches;
}

void main() {
  setUpAll(loadHrmsVisualFonts);

  // The real map needs a platform view flutter test cannot provide.
  MovementLiveMap.debugDisableMap = true;

  const admin = AppUser(
    id: 'u1',
    tenantId: 't1',
    role: 'admin',
    name: 'Ada Admin',
    isCrmUser: true,
  );

  const branches = [
    Branch(id: 'branch-hq', name: 'HQ'),
    Branch(id: 'branch-field', name: 'Field office'),
  ];

  final liveTrips = [
    MovementLiveTrip(
      requestId: '1',
      sessionId: 's1',
      userId: 'e1',
      employeeName: 'Ravi Kumar',
      employeeCode: 'EMP1',
      purpose: 'Client visit',
      branchName: 'HQ',
      branchLat: 12.97,
      branchLng: 77.59,
      lastLat: 12.98,
      lastLng: 77.60,
      lastPointAt: DateTime(2026, 7, 1, 10, 40),
      distanceM: 2100,
      maxDistanceFromBranchM: 1500,
      collectorState: 'running',
    ),
    MovementLiveTrip(
      requestId: '2',
      sessionId: 's2',
      userId: 'e2',
      employeeName: 'Sita Devi',
      employeeCode: 'EMP2',
      purpose: 'Bank run',
      branchName: 'HQ',
      branchLat: 12.97,
      branchLng: 77.59,
      lastLat: 12.96,
      lastLng: 77.58,
      lastPointAt: DateTime(2026, 7, 1, 10, 30),
      distanceM: 900,
      collectorState: 'running',
    ),
  ];

  Widget host() {
    final appState = AppState();
    appState.updateCurrentUser(admin); // no tokens → no auth poll timer
    final api = ApiClient(appState);
    final movementApi = _FakeMovementApi(api, liveTrips: liveTrips);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) => const HrmsClayScope(child: MovementLivePage()),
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
        Provider<BranchApi>.value(value: _FakeBranchApi(api, branches)),
      ],
      child: MaterialApp.router(
        theme: buildAppTheme(),
        darkTheme: buildDarkTheme(),
        routerConfig: router,
      ),
    );
  }

  // 599 → 600 is the band edge that moves; 700 and 1000 separate the contract's
  // 600/1024 bands from `Responsive`'s single 900 switch.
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

  group('MovementLivePage adopts the W4 workforce body contract', () {
    for (final c in cases) {
      final w = c.width;
      testWidgets('page gutter @ ${w.toInt()}px', (tester) async {
        tester.view.physicalSize = Size(w, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(host());
        // Entrance animations leave pending timers; pump them out rather than
        // pumpAndSettle (the brand loader animates forever).
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page stuck on its spinner throws nothing, so prove the
        // LOADED board is on screen before measuring anything.
        expect(
          find.text('Ravi Kumar'),
          findsAtLeastNWidgets(1),
          reason: 'live board never loaded @ ${w.toInt()}px',
        );
        expect(
          find.byType(MovementLiveMap),
          findsOneWidget,
          reason: 'live map absent @ ${w.toInt()}px',
        );

        // The `.padding` assertion below only proves the contract getter was
        // called. `AttendanceContent` wraps this block and would add a second
        // 16/24 gutter if `horizontalPadding: 0` were ever dropped — invisible
        // to a widget-property read, but it insets BOTH sides, so the right
        // edge catches it. (The keyed header is the only keyed block on this
        // page; it is a direct child of the same `AttendanceContent` column as
        // the body Padding, so it carries any ancestor inset identically.)
        expectReachesRightEdge(tester, movementLiveHeaderKey, w);
        expect(
          tester.widget<Padding>(find.byKey(movementLiveHeaderKey)).padding,
          c.header,
          reason: 'header gutter wrong @ ${w.toInt()}px',
        );

        await tester.pumpWidget(
          const SizedBox.shrink(),
        ); // dispose → cancel the live poll timer
        expect(
          tester.takeException(),
          isNull,
          reason: 'MovementLivePage overflowed @ ${w.toInt()}px',
        );
      });
    }
  });
}
