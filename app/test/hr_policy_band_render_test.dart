import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/hr_policy_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/config_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// `D-401` — HrPolicyPage (`/app/hr-policy`) adopts the shared workforce body:
// 28 across and 24 down on BOTH wide bands, 16/16 on a phone, with the header's
// bottom carrying the body's section gap (16 / 12).
//
// Frames: Tenant policy > HR policy Desktop `99:976` / DARK `103:3047`,
// Tablet `101:2716`, Mobile `102:2733` / DARK `103:3857`.
//
// The widths below are not decorative. The page used to inherit its gutter from
// `AttendanceContent`'s app-wide compact-vs-wide default, which switches on
// `Responsive` at 900 and spends 16 or 24. The contract's edges are 600 and
// 1024, so **700 and 1000 are the decisive pair**: at 700 the old code handed a
// phone's 16 and at 1000 a desktop's 24, where the contract asks 28 at both.
// Drop 700 and 1000 and this test can no longer tell a 900-boundary regression
// from the real thing.
//
// This file is page-dedicated ON PURPOSE and is written with `//` rather than
// `///`: a dartdoc block here would bind to `_DummyClient` below instead of
// documenting the file. `test/hr_policy_render_test.dart` stays the screen's
// functional smoke (prefill, validation, read-only role, load failure); the
// band group lives here so neither file has to be merged by two owners while
// the wave is in flight.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

HrPolicy _baseline() => HrPolicy.fromJson(const {
  'corrections_enabled': true,
  'correction_max_per_month': 5,
  'correction_window_days': 7,
  'correction_auto_approve_max_min': null,
  'overtime_enabled': false,
  'overtime_threshold_min': null,
  'overtime_pre_approval': false,
  'overtime_monthly_cap_hours': null,
  'compoff_enabled': false,
  'photo_punch_enabled': true,
  'daily_wage_basis_default': 'calendar_days',
});

class _FakeConfigApi extends ConfigApi {
  _FakeConfigApi() : super(_DummyClient());

  @override
  Future<HrPolicy> getHrPolicy() async => _baseline();
}

Widget _host() {
  final state = AppState();
  state.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Boss'),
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
      Provider<ConfigApi>.value(value: _FakeConfigApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const HrPolicyPage()),
  );
}

void main() {
  group('D-401 HR policy pads the workforce body, not a 900-banded 16/24', () {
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

        await tester.pumpWidget(_host());
        // The shell runs an entrance animation and the page opens on
        // BrandLoadingView, which animates forever — one short pump leaves the
        // fake `getHrPolicy()` future unlanded and pumpAndSettle would never
        // return.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: the loading branch returns a bare BrandLoadingView and
        // the error branch a bare EmptyState — neither carries a keyed Padding,
        // so `find.byKey` on nothing would make every geometry expectation
        // below vacuous. Prove the LOADED screen is on stage at THIS width
        // first: the page title lives inside the keyed header, and the
        // Corrections section only exists once the fake policy has landed.
        expect(
          find.descendant(
            of: find.byKey(hrPolicyHeaderKey),
            matching: find.text('HR Policy'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        expect(
          find.descendant(
            of: find.byKey(hrPolicyBodyKey),
            matching: find.text('Allow self-corrections'),
          ),
          findsOneWidget,
          reason: 'the loaded policy body did not render at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(hrPolicyHeaderKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the compact-vs-wide 16/24 this replaced turns over at 900, not '
              'at 600/1024 — so it shows up at 700 and 1000 first.',
        );

        // The contract's promise is that the header and the sections below it
        // sit at the SAME x. The body spends no top pad (the header already
        // did) and closes the block with the body's own bottom pad.
        //
        // The `.padding` assertion below proves the getter was CALLED. This one
        // proves nothing ABOVE the block is adding a second gutter — without
        // it, dropping `horizontalPadding: 0` from the page's AttendanceContent
        // renders 16+16 on a phone and still passes 10 of 10.
        //
        // `expectReachesRightEdge` is the right probe here even though this page
        // passes an explicit `maxWidth`: `_hrPolicyMaxWidth` IS
        // `kAttendanceMaxWidth`, which is `double.infinity`, so the cap never
        // binds and the body genuinely reaches the window's right edge at every
        // width below. `expectNoAncestorGutter(body, header)` would be blind on
        // this page — both keyed blocks are siblings INSIDE the same
        // `AttendanceContent`, so an ancestor gutter insets both lefts equally
        // and the comparison stays green through exactly the regression this
        // guards.
        expectReachesRightEdge(tester, hrPolicyBodyKey, width);
        expect(
          tester.widget<Padding>(find.byKey(hrPolicyBodyKey)).padding,
          EdgeInsets.fromLTRB(expected.left, 0, expected.right, expected.top),
          reason:
              'the policy sections must share the header gutter at '
              '${width.toInt()}w',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
