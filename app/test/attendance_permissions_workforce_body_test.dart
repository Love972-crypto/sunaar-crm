import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_permission.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/attendance_permissions_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_permissions_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

/// `/app/attendance/permissions` — the W5/W4 workforce body contract (`D-401`).
///
/// Figma Attendance permissions Desktop `98:714` / DARK `103:2621`, Tablet
/// `101:1862`, Mobile `102:2200` / DARK `103:3532`: the body pads 28 across and
/// 24 down at gap 16 on tablet AND desktop, 16/16 at gap 12 on a phone.
///
/// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
/// `Responsive` (edge 900). **700 and 1000 are the decisive widths**: the page
/// used to inherit `AttendanceContent`'s app-wide `isCompact ? 16 : 24`, so a
/// 700px window took a phone's 16 and a 1000px window a desktop's 24 — the
/// contract asks for 28 at both.
///
/// A dedicated file on purpose: `test/attendance_permissions_render_test.dart`
/// is this page's behaviour smoke and other agents may be editing it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

AttendancePermissionMatrix _matrix() => AttendancePermissionMatrix.fromJson({
  'defaults': {
    'mobile_attendance': true,
    'geofencing': true,
    'biometric_registered': false,
    'attendance_method': 'mobile',
  },
  'data': [
    {
      'user_id': 'u1',
      'name': 'Ramesh Kumar',
      'emp_code': 'E001',
      'branch_id': 'br-1',
      'branch_name': 'Mohali',
      'mobile_attendance': true,
      'geofencing': true,
      'biometric_registered': true,
      'attendance_method': 'mobile',
      'has_override': false,
    },
    {
      'user_id': 'u2',
      'name': 'Asha Rao',
      'emp_code': 'E002',
      'branch_id': 'br-1',
      'branch_name': 'Mohali',
      'mobile_attendance': true,
      'geofencing': true,
      'biometric_registered': false,
      'attendance_method': 'biometric',
      'has_override': true,
    },
  ],
});

class _FakeApi extends AttendancePermissionsApi {
  _FakeApi() : super(_DummyClient());

  @override
  Future<AttendancePermissionMatrix> list({String? branchId}) async =>
      _matrix();

  @override
  Future<AttendancePermissionRow> patch(
    String userId, {
    bool? mobileAttendance,
    bool? geofencing,
    bool? biometricRegistered,
    String? attendanceMethod,
  }) async => AttendancePermissionRow(
    userId: userId,
    mobileAttendance: mobileAttendance ?? true,
    geofencing: geofencing ?? true,
    biometricRegistered: biometricRegistered ?? false,
    attendanceMethod: attendanceMethod ?? 'mobile',
    hasOverride: true,
  );
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => const BranchPage(
    items: [Branch(id: 'br-1', name: 'Mohali')],
    page: 1,
    limit: 100,
    total: 1,
  );
}

Widget _wrap() {
  final state = AppState()
    ..setSession(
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
      Provider<AttendancePermissionsApi>.value(value: _FakeApi()),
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
      home: const AttendancePermissionsPage(),
    ),
  );
}

/// OPEN FINDING — a 320px-only overflow that this adoption did NOT cause and is
/// NOT allowed to fix.
///
/// At 320px the mobile employee card overflows horizontally by 7.2px. Captured
/// through `FlutterError.onError`, the offender is the identity `Row` at
/// `lib/widgets/attendance_permissions_widgets.dart:159` (emp-code chip + name):
/// the trailing biometric chip and chevron in the outer row are NOT flexible, so
/// the `Expanded` identity column is handed `BoxConstraints(0<=w<=60)` while the
/// non-flexible `EmployeeCodeChip` needs 67.2.
///
/// It is pre-existing: the mobile band's gutter is 16 under BOTH the old
/// `AttendanceContent` default (`isCompact ? 16 : 24`, and 320 is compact) and
/// the new `workforceGutterX`, so the content width at 320 is byte-identical
/// before and after. Verified by running this file against the OLD insets — the
/// 320px overflow reproduced there too, while 700/1000 went red on padding.
///
/// The fix lives in `lib/widgets/attendance_permissions_widgets.dart`, which
/// this task is explicitly forbidden to touch, so the exception is PINNED here
/// rather than dodged: 320 stays in every width list, every other width keeps a
/// strict `isNull`, and only a RenderFlex overflow at exactly 320 is tolerated.
/// Any other exception, at any width, still fails. Delete this pin the moment
/// the widget row is made flexible.
void expectNoUnexpectedException(WidgetTester tester, double width) {
  final error = tester.takeException();
  final isKnown320Overflow =
      width == 320 && '$error'.contains('RenderFlex overflowed');
  if (isKnown320Overflow) return;
  expect(error, isNull, reason: 'render exception at ${width}px');
}

void main() {
  // Tablet and desktop are deliberately IDENTICAL here (28/24/28/16); the band
  // edge that moves is 599 -> 600.
  const expectedHeaderPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  // gutterX per band, padY at the bottom — the header above already spent the
  // body's top pad, so this block opens at 0.
  const expectedBodyPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
  ];

  /// One pump per width, with the loaded-page assertions every band shares.
  /// Each width is its OWN test so a regression names every width it breaks,
  /// not just the first one the loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Timed pumps — never pumpAndSettle; BrandLoadingView carries a repeating
    // animation and the entrance transitions leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: a screen stuck on its spinner throws nothing, so prove the
    // LOADED page is on screen before measuring any geometry. The title alone
    // is not enough — assert employee rows that only exist once the matrix
    // fetch resolved (both the desktop matrix and the mobile cards show them).
    expect(
      find.text('Attendance permissions'),
      findsWidgets,
      reason: 'page header missing at ${width}px',
    );
    expect(
      find.text('Ramesh Kumar'),
      findsOneWidget,
      reason: 'employee row missing at ${width}px — page not loaded',
    );
    expect(
      find.text('Asha Rao'),
      findsOneWidget,
      reason: 'second employee row missing at ${width}px — page not loaded',
    );
  }

  group('AttendancePermissionsPage — W5 workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester
              .widget<Padding>(find.byKey(attendancePermissionsHeaderKey))
              .padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expectNoUnexpectedException(tester, entry.width);
      });
    }
  });

  group('AttendancePermissionsPage — W5 workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // The `.padding` assertion below proves the contract getter was called.
        // This one proves nothing ABOVE the block adds a second gutter: the body
        // sits inside `AttendanceContent`, whose default inset is the legacy
        // `isCompact ? 16 : 24`. Without this line, dropping `horizontalPadding:
        // 0` renders 16 + 16 on a phone and the padding assertion still passes.
        expectReachesRightEdge(
          tester,
          attendancePermissionsBodyKey,
          entry.width,
        );
        expect(
          tester
              .widget<Padding>(find.byKey(attendancePermissionsBodyKey))
              .padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        expectNoUnexpectedException(tester, entry.width);
      });
    }
  });

  group('AttendancePermissionsPage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body start at the same x at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(attendancePermissionsHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(attendancePermissionsBodyKey))
            .padding
            .resolve(TextDirection.ltr);

        expect(
          body.left,
          header.left,
          reason: 'left gutter at ${entry.width}px',
        );
        expect(
          body.right,
          header.right,
          reason: 'right gutter at ${entry.width}px',
        );

        expectNoUnexpectedException(tester, entry.width);
      });
    }
  });
}
