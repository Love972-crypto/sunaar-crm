import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/movement_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_lifecycle_coordinator.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/movement_trail_map.dart';

// `D-401` — MovementDetailPage (`/app/movement/:id`) adopts the W4 workforce
// body: 28 across and 24 down on BOTH wide bands, 16/16 on a phone, with the
// header's bottom carrying the body's section gap (16 / 12).
//
// Frames: Trip detail `505:2548`, DARK `505:2672` — both at 390, which makes
// the MOBILE row the frame-backed one. The wide rows are the wave's measured
// 28/24/16 convention, named in `workforceBody` rather than invented here; the
// route does open in a desktop window inside the nav shell, so it needs a wide
// row that matches the rest of the adopted wave.
//
// The widths below are not decorative. The page used to pad its ListView
// `EdgeInsets.all(AppSpacing.lg)` — one flat 16 at every width — and the
// screens around it switch on `Responsive`, whose edge is 900. The contract's
// edges are 600 and 1024, so the two schemes only disagree between them: at
// 700 and at 1000 a `Responsive`-banded or flat inset is wrong where the
// contract asks for 28/24. Drop 700 and 1000 and this test can no longer tell
// a reverted page from an adopted one on the wide bands.
class _FakeMovementApi extends MovementApi {
  // ignore: use_super_parameters
  _FakeMovementApi(ApiClient client, {required this.detail, required this.data})
    : super(client);

  final MovementRequest detail;
  final MovementTrail data;

  @override
  Future<MovementRequest> requestById(String id) async => detail;

  @override
  Future<MovementTrail> trail(String id) async => data;
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(super.client);

  @override
  Future<List<Branch>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async => const <Branch>[];
}

void main() {
  // The real GoogleMap needs a platform view flutter test cannot provide.
  MovementTrailMap.debugDisableMap = true;

  const owner = AppUser(
    id: 'u9',
    tenantId: 't1',
    role: 'user',
    name: 'Owner Om',
    isCrmUser: false,
  );

  final request = MovementRequest(
    id: '42',
    requestedByUserId: 'u9',
    branchId: 'b1',
    status: 'approved',
    purpose: 'Client site visit to MG Road',
    plannedDestination: 'MG Road, Bengaluru',
    createdAt: DateTime(2026, 7, 1, 9, 30),
    employeeName: 'Ramesh Kumar',
    employeeCode: 'EMP-0007',
    branchName: 'Bengaluru Head Office',
  );

  // A COMPLETED session on purpose: an active one starts a one-second duration
  // ticker plus a live-refresh timer, and a periodic timer outliving the tree is
  // a teardown failure, not a geometry signal. Completed still renders the whole
  // body — map, stats, timeline — which is what the gutter has to hold.
  final trail = MovementTrail(
    session: MovementSession(
      id: 's1',
      status: 'completed',
      branchLat: 12.97,
      branchLng: 77.59,
      startedAt: DateTime(2026, 7, 1, 9),
      endedAt: DateTime(2026, 7, 1, 11),
      pointCount: 4,
      distanceM: 2400,
      maxDistanceFromBranchM: 1800,
      lastPointAt: DateTime(2026, 7, 1, 10, 45),
    ),
    serverTime: DateTime(2026, 7, 1, 11, 5),
    durationS: 7200,
    expectedIntervalS: 5,
    points: List.generate(
      4,
      (i) => MovementTrailPoint(
        id: '$i',
        lat: 12.97 + i * 0.001,
        lng: 77.59 + i * 0.001,
        recordedAt: DateTime(2026, 7, 1, 9, i * 10),
      ),
    ),
    activity: [
      MovementActivityEvent(
        type: 'started',
        at: DateTime(2026, 7, 1, 9),
        lat: 12.97,
        lng: 77.59,
        label: 'Tracking started',
      ),
      MovementActivityEvent(
        type: 'ended',
        at: DateTime(2026, 7, 1, 11),
        label: 'Tracking completed',
      ),
    ],
  );

  Widget host() {
    final appState = AppState();
    // No tokens → isAuthenticated false → no notification poll timer.
    appState.updateCurrentUser(owner);
    final api = ApiClient(appState);
    final movementApi = _FakeMovementApi(api, detail: request, data: trail);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) =>
              const HrmsClayScope(child: MovementDetailPage(id: '42')),
        ),
        GoRoute(path: '/app/org', builder: (_, _) => const SizedBox.shrink()),
        GoRoute(
          path: '/app/movement/my',
          builder: (_, _) => const SizedBox.shrink(),
        ),
        GoRoute(
          path: '/app/movement/live',
          builder: (_, _) => const SizedBox.shrink(),
        ),
        GoRoute(
          path: '/app/attendance',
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
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    );
  }

  group('D-401 Trip detail pads the W4 workforce body, not a flat 16', () {
    for (final band in const <({double width, EdgeInsets expected})>[
      (width: 320, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 390, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 599, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 600, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 700, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 834, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1000, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1023, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1024, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1280, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    ]) {
      final double width = band.width;
      final EdgeInsets expected = band.expected;

      testWidgets('header pads $expected at ${width.toInt()}w', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(host());
        // The shell runs an entrance animation; one short pump leaves a pending
        // timer that the binding reports as a teardown failure.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner (or on its error state)
        // carries no keyed Padding at all and would fail loudly, but a page that
        // rendered chrome around an empty body would not — so prove the LOADED
        // screen is on stage at THIS width before measuring any geometry.
        expect(
          find.descendant(
            of: find.byKey(movementDetailHeaderKey),
            matching: find.text('Trip details'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        expect(
          find.textContaining('Client site visit'),
          findsWidgets,
          reason: 'the fetched request never rendered at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(movementDetailHeaderKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the old flat EdgeInsets.all(AppSpacing.lg) matches the mobile row '
              'exactly, so a revert only shows up on the wide bands — 700 and '
              '1000 first.',
        );

        // The contract's promise is that the header and the body sit at the SAME
        // x. The body spends no top pad (the header already did) and closes the
        // block with the body's own bottom pad.
        expect(
          tester.widget<Padding>(find.byKey(movementDetailBodyKey)).padding,
          EdgeInsets.fromLTRB(expected.left, 0, expected.right, expected.top),
          reason:
              'the nav/strip/card/map body must share the header gutter at '
              '${width.toInt()}w',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
