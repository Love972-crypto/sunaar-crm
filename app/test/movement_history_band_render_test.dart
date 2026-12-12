import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/movement_history_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_lifecycle_coordinator.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// `D-401` — MovementHistoryPage (`/app/movement/history`) adopts the W4
// workforce body: 28 across and 24 down on BOTH wide bands, 16/16 on a phone,
// with the header's bottom carrying the body's section gap (16 / 12).
//
// Frames: Trip history desktop `92:799`, tablet `93:1127`. There is no mobile
// frame for this screen; the mobile row is the wave's measured team-frame
// number (16 at gap 12), named in `workforceBody` rather than invented here.
//
// The widths below are not decorative. The page used to inherit its gutter
// from `AttendanceContent`'s default, `context.isCompact ? 16 : 24`, which
// turns over at `Responsive.tablet` = 900. The contract's edges are 600 and
// 1024, so the two schemes only disagree between them: at 700 the old code
// gave a phone's 16 and at 1000 a desktop's 24, where the frames ask for 28 on
// both. Drop 700 and 1000 and this test can no longer tell the two apart.
class _FakeMovementApi extends MovementApi {
  // ignore: use_super_parameters
  _FakeMovementApi(ApiClient client, {this.reportRows = const []})
    : super(client);

  final List<MovementReportRow> reportRows;

  @override
  Future<({List<MovementReportRow> rows, int total})> reports({
    required int page,
    required int limit,
    String? requestStatus,
    String? tripStatus,
    String? branchId,
    String? from,
    String? to,
    String? search,
  }) async => (rows: reportRows, total: reportRows.length);
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(super.client, this.branches);

  final List<Branch> branches;

  @override
  Future<List<Branch>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async => branches;
}

void main() {
  const admin = AppUser(
    id: 'u1',
    tenantId: 't1',
    role: 'admin',
    name: 'Ada Admin',
    isCrmUser: true,
  );

  const branches = [
    Branch(id: 'branch-hq', name: 'HQ'),
    Branch(id: 'branch-field', name: 'Field office', isActive: false),
  ];

  final reportRows = [
    MovementReportRow(
      requestId: '1',
      requestStatus: 'approved',
      purpose: 'Client site visit',
      employeeName: 'Ravi Kumar',
      employeeCode: 'EMP1',
      branchName: 'HQ',
      sessionStatus: 'completed',
      createdAt: DateTime(2026, 7, 1),
      startedAt: DateTime(2026, 7, 1, 9),
      endedAt: DateTime(2026, 7, 1, 11),
      pointCount: 40,
      distanceM: 5400,
      maxDistanceFromBranchM: 3200,
    ),
    MovementReportRow(
      requestId: '2',
      requestStatus: 'pending',
      purpose: 'Bank deposit',
      employeeName: 'Sita Devi',
      employeeCode: 'EMP2',
      branchName: 'HQ',
      createdAt: DateTime(2026, 7, 2),
    ),
  ];

  Widget host() {
    final appState = AppState();
    // No tokens → isAuthenticated false → no notification poll timer.
    appState.updateCurrentUser(admin);
    final api = ApiClient(appState);
    final movementApi = _FakeMovementApi(api, reportRows: reportRows);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) => const HrmsClayScope(child: MovementHistoryPage()),
        ),
        GoRoute(path: '/app/org', builder: (_, _) => const SizedBox.shrink()),
        GoRoute(
          path: '/app/movement/:tail',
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
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    );
  }

  group('D-401 Trip reports pads the W4 workforce body, not the nav switch', () {
    for (final band in const <({double width, EdgeInsets expected})>[
      (width: 320, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 360, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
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
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(host());
        // The shell runs an entrance animation; one short pump leaves a pending
        // timer that the binding reports as a teardown failure.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner throws nothing, so prove the
        // LOADED screen is on stage at THIS width before measuring geometry.
        // 'Trip reports' is also a workspace-nav pill and a rail item, hence the
        // descendant form — it pins the title to the keyed header.
        expect(
          find.descendant(
            of: find.byKey(movementHistoryHeaderKey),
            matching: find.text('Trip reports'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        // Above 1024 the page swaps its cards for a data table. The employee
        // name is present in both renderings; its absence means the report rows
        // never arrived.
        expect(
          find.textContaining('Ravi Kumar'),
          findsWidgets,
          reason: 'no report row rendered at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(movementHistoryHeaderKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'AttendanceContent\'s isCompact default turns over at 900, not at '
              '600/1024, so a revert shows up at 700 and 1000 first.',
        );

        // The contract's promise is that the header and the list/table body sit
        // at the SAME x. The body spends no top pad (the header already did) and
        // closes the block with the body's own bottom pad.
        //
        // Measure what the body RENDERS AS before trusting what it declares: the
        // `.padding` read below cannot see an ancestor gutter, and this page's
        // `AttendanceContent` defaults to 16/24 unless `horizontalPadding: 0`
        // switches it off.
        expectReachesRightEdge(tester, movementHistoryBodyKey, width);
        expect(
          tester.widget<Padding>(find.byKey(movementHistoryBodyKey)).padding,
          EdgeInsets.fromLTRB(expected.left, 0, expected.right, expected.top),
          reason:
              'the nav/strip/table body must share the header gutter at '
              '${width.toInt()}w',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
