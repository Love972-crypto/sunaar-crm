import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/rendered_gutter.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/movement_settings_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_lifecycle_coordinator.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// MovementSettingsPage (`/app/movement/settings`) adopts the shared workforce
// body: 28 across and 24 down on BOTH wide bands, 16/16 on a phone, with the
// header's bottom carrying the body's section gap (16 / 12).
//
// Frames: Tenant policy > Tracking settings, desktop `515:3312` and its dark
// twin `515:3542`. There is no tablet or mobile frame for this screen, so the
// mobile row is the house convention rather than frame-backed — the route
// genuinely renders on a phone inside the nav shell and every other adopted
// screen uses 16 there.
//
// The widths below are not decorative. The page used to inherit its gutter from
// `AttendanceContent`'s own default, a two-way switch that turns over at
// `Responsive.tablet` = 900. The contract's edges are 600 and 1024, so the two
// schemes only disagree between them: at 700 the old code handed a phone's inset
// and at 1000 a desktop's, where the frames ask for the same 28 on both. Drop
// 700 and 1000 and this test can no longer tell the two apart.
//
// Three values move beyond the two keyed gutters, so all three are asserted
// here rather than left to a screenshot:
//   * the scroll view's own vertical inset, which used to be a flat 16/16 and
//     is now zero because the header and body spend the banded pad instead;
//   * the gap between the header and the workspace nav, which used to be a flat
//     12 and is now the body's section gap (16 wide / 12 mobile) — that is the
//     header padding's bottom edge, asserted directly;
//   * the sticky save bar's side gutter, which used to be the same inherited
//     two-way default and now follows the body so the Save button's right edge
//     keeps its alignment with the cards above it.
class _FakeMovementApi extends MovementApi {
  // ignore: use_super_parameters
  _FakeMovementApi(ApiClient client) : super(client);

  @override
  Future<MovementSettings> getSettings() async => const MovementSettings(
    trackingIntervalS: 30,
    stopThresholdM: 5,
    longHaltMinutes: 15,
    offlineAlertMinutes: 10,
    pointRetentionDays: 180,
    batchMaxPoints: 100,
    requireCompletionApproval: false,
  );
}

void main() {
  const admin = AppUser(
    id: 'u1',
    tenantId: 't1',
    role: 'admin',
    name: 'Ada Admin',
    isCrmUser: true,
  );

  Widget host() {
    final appState = AppState();
    // No tokens -> isAuthenticated false -> no notification poll timer.
    appState.updateCurrentUser(admin);
    final api = ApiClient(appState);
    final movementApi = _FakeMovementApi(api);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) => const HrmsClayScope(child: MovementSettingsPage()),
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
        Provider<BranchApi>.value(value: BranchApi(api)),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    );
  }

  group('Tracking settings pads the workforce body, not the nav switch', () {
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
        // 'Tracking settings' is also the desktop rail's label for this route,
        // hence the descendant form — it pins the title to the keyed header.
        expect(
          find.descendant(
            of: find.byKey(movementSettingsHeaderKey),
            matching: find.text('Tracking settings'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        // Only the loaded branch builds the policy card and the number fields;
        // the loading branch is a bare BrandLoadingView.
        expect(
          find.text('Trip completion review'),
          findsOneWidget,
          reason: 'settings never loaded at ${width.toInt()}w',
        );
        expect(
          find.text('Allowed range: 5-600 seconds.'),
          findsOneWidget,
          reason: 'the settings fields never rendered at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(movementSettingsHeaderKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              "AttendanceContent's inherited default turns over at 900, not at "
              '600/1024, so a revert shows up at 700 and 1000 first. Its bottom '
              'edge is also the gap down to the workspace nav.',
        );

        // The contract's promise is that the header and everything under it sit
        // at the SAME x. The body spends no top pad (the header already did) and
        // closes the block with the body's own bottom pad.
        // The `.padding` assertion below proves the getter was called. This one
        // proves nothing ABOVE the block is adding a second gutter — without it,
        // dropping `horizontalPadding: 0` renders 16+16 on a phone and passes.
        expectReachesRightEdge(tester, movementSettingsBodyKey, width);
        expect(
          tester.widget<Padding>(find.byKey(movementSettingsBodyKey)).padding,
          EdgeInsets.fromLTRB(expected.left, 0, expected.right, expected.top),
          reason:
              'the nav/strip/settings body must share the header gutter at '
              '${width.toInt()}w',
        );

        // The scroll view must contribute nothing vertically, or the page's real
        // top inset would be the banded pad PLUS a leftover flat one and the two
        // assertions above would describe only half of it.
        expect(
          tester
              .widget<ListView>(find.byKey(movementSettingsScrollKey))
              .padding,
          EdgeInsets.zero,
          reason:
              'the scroll view must add no inset of its own at '
              '${width.toInt()}w; the keyed header and body own the vertical',
        );

        // The sticky save bar is page-level chrome and follows the same side
        // gutter; its vertical rhythm is its own and deliberately unchanged.
        expect(
          tester
              .widget<Padding>(find.byKey(movementSettingsSaveBarKey))
              .padding,
          EdgeInsets.fromLTRB(expected.left, 12, expected.right, 12),
          reason:
              'the save bar must share the body gutter at ${width.toInt()}w or '
              'the Save button parts company with the cards above it',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
