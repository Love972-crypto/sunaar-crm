import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_balance.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/leave_balance_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// W4 workforce body contract (`D-401`) for /app/leave/balance — Leave balance
// `535:2979`, DARK `535:3060`, both at 390.
//
//   320 / 390 / 599                             -> fromLTRB(16, 16, 16, 12)
//   600 / 700 / 834 / 1000 / 1023 / 1024 / 1280 -> fromLTRB(28, 24, 28, 16)
//
// This screen is PHONE-ONLY in Figma: only the 390 frames exist, so only the
// mobile row is frame-backed. The wide rows are the wave's convention (28/24/16)
// because the route really does render in a desktop window inside the nav shell,
// where a 16px gutter would sit wrong beside every other adopted screen. The
// `workforce*` getters serve it rather than a second set — the Today family's
// independently measured body (pad 16, gap 12) came out identical to the
// workforce family's mobile row.
//
// Tablet and desktop are DELIBERATELY identical, so the only padding edge that
// moves is 599 -> 600; 1023/1024 is kept as a layout-mode edge. 700 and 1000 are
// the load-bearing widths: the page used to pad its scroll view a flat
// `EdgeInsets.all(AppSpacing.lg)` (16 everywhere), and every page in this family
// that did branch, branched on `Responsive` (edge 900). At 700 that yields a
// phone's inset and at 1000 a desktop's, against a contract whose edges are 600
// and 1024. Drop either width and this test can no longer tell the two schemes
// apart.
//
// Its own file, not an extension of the shared leave_render_test.dart: that file
// covers four leave pages at once and other agents are editing its siblings in
// the same wave.
//
// Timed pumps at dpr 1.0, NEVER pumpAndSettle — BrandLoadingView carries a
// repeating animation that never settles.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

LeaveBalance _bal({
  String key = 'CL',
  String name = 'Casual Leave',
  String pattern = 'annual',
  double available = 12,
}) => LeaveBalance.fromJson({
  'leave_type_id': 'lt-$key',
  'key': key,
  'name': name,
  'accrual_pattern': pattern,
  'gender_restriction': null,
  'default_annual_quota': '12',
  'accrued': '12',
  'used': '0',
  'available': available.toString(),
});

class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi({this.balances = const []}) : super(_DummyClient());

  final List<LeaveBalance> balances;

  @override
  Future<List<LeaveBalance>> balance() async => balances;
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => const BranchPage(items: [], page: 1, limit: 100, total: 0);
}

Widget _wrap() {
  final state = AppState();
  state.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: 'user', name: 'Worker'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<LeaveApi>.value(
        value: _FakeLeaveApi(
          balances: [
            _bal(),
            _bal(key: 'EL', name: 'Earned Leave', available: 5),
          ],
        ),
      ),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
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
      themeMode: ThemeMode.light,
      home: const HrmsClayScope(child: LeaveBalancePage()),
    ),
  );
}

const EdgeInsets _phone = EdgeInsets.fromLTRB(16, 16, 16, 12);
const EdgeInsets _wide = EdgeInsets.fromLTRB(28, 24, 28, 16);

// A list, not a map: a const Map with double keys is a compile error
// ("does not have a primitive equality").
const List<(double, EdgeInsets)> _expected = <(double, EdgeInsets)>[
  (320, _phone),
  (390, _phone),
  (599, _phone),
  (600, _wide),
  (700, _wide),
  (834, _wide),
  (1000, _wide),
  (1023, _wide),
  (1024, _wide),
  (1280, _wide),
];

void main() {
  group('leave balance — W4 workforce body band', () {
    for (final (double width, EdgeInsets want) in _expected) {
      testWidgets('${width.toInt()}px pads $want', (tester) async {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrap());
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity FIRST: a page stuck on its spinner throws nothing, so
        // prove the LOADED page is on screen before measuring any geometry.
        // Both card titles and the qualifier notice come from the fetched
        // balances, none of which the loading or error state renders.
        expect(
          find.text('Casual Leave'),
          findsOneWidget,
          reason: 'page must be loaded (not the spinner) at ${width}px',
        );
        expect(
          find.text('Earned Leave'),
          findsOneWidget,
          reason: 'both balance cards must be built at ${width}px',
        );
        expect(
          find.textContaining('Current financial year · 2 leave types'),
          findsOneWidget,
          reason: 'the qualifier notice must be loaded at ${width}px',
        );

        expect(
          tester.widget<Padding>(find.byKey(leaveBalanceHeaderKey)).padding,
          want,
          reason: 'header gutter at ${width}px',
        );
        // The body block sits under that header: same gutter, no top pad (the
        // header already spent it), the body's pad-Y at the bottom.
        expect(
          tester.widget<Padding>(find.byKey(leaveBalanceBodyKey)).padding,
          EdgeInsets.fromLTRB(want.left, 0, want.right, want.top),
          reason: 'body gutter at ${width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
