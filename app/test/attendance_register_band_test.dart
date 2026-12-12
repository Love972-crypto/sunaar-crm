import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_register.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/shift.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/attendance_register_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/shift_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/hrms_visual_golden.dart';
import 'support/rendered_gutter.dart';

// W4 workforce body contract (`D-401`) for /app/attendance/register —
// Attendance register Desktop `504:2439`, DARK `504:2679`. The `Content` node
// pads 28 across and 24 down at gap 16, the same numbers its six wave-mates
// carry; the mobile row is the house phone body (16 / 16 at gap 12).
//
//   320 / 390 / 599                             -> fromLTRB(16, 16, 16, 12)
//   600 / 700 / 834 / 1000 / 1023 / 1024 / 1280 -> fromLTRB(28, 24, 28, 16)
//
// Tablet and desktop are DELIBERATELY identical (28 across, not the W3 call
// screens' 20), so the only edge that moves is 599 -> 600. 700 and 1000 are the
// load-bearing widths: the page used to inherit `AttendanceContent`'s app-wide
// `isCompact ? 16 : 24`, whose edge is 900 — at 700 that handed the page a
// phone's inset and at 1000 a desktop's, both wrong against a contract banded on
// 600 / 1024. Drop either width and this test can no longer tell the two schemes
// apart.
//
// A separate file from `attendance_register_render_test.dart` on purpose: that
// file owns six visual goldens and was re-baselined minutes before this landed,
// so the band group stays out of its way.
//
// Harness mirrors the render test: timed pumps at dpr 1.0, NEVER pumpAndSettle
// (BrandLoadingView carries a repeating animation that never settles).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi(this.data) : super(_DummyClient());

  final AttendanceRegister data;

  @override
  Future<AttendanceRegister> register({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
  }) async => data;
}

class _FakeShiftApi extends ShiftApi {
  _FakeShiftApi() : super(_DummyClient());

  @override
  Future<ShiftPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) async => const ShiftPage(items: <Shift>[], page: 1, limit: 200, total: 0);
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
    items: <Branch>[Branch(id: 'b1', name: 'HQ')],
    page: 1,
    limit: 100,
    total: 1,
  );
}

AttendanceRegister _sampleRegister() => AttendanceRegister(
  from: '2026-06-01',
  to: '2026-06-03',
  days: const ['2026-06-01', '2026-06-02', '2026-06-03'],
  rows: [
    MusterRow(
      userId: 'u1',
      name: 'Ramesh Kumar',
      empCode: 'E001',
      branch: 'HQ',
      shiftName: '09:00 AM To 06:00 PM',
      punchInTimes: {'2026-06-01': DateTime(2026, 6, 1, 9, 2)},
      punchOutTimes: {'2026-06-01': DateTime(2026, 6, 1, 18, 4)},
      cells: const {'2026-06-01': 'FD', '2026-06-02': 'A', '2026-06-03': 'HD'},
      fullDays: 1,
      halfDays: 1,
      absentDays: 1,
    ),
    const MusterRow(
      userId: 'u2',
      name: 'Sita Devi',
      empCode: 'E002',
      branch: 'HQ',
      shiftName: '10:00 AM To 07:00 PM',
      cells: {'2026-06-01': 'WO', '2026-06-02': 'FD', '2026-06-03': 'LWP'},
      fullDays: 1,
      weekOff: 1,
      leaves: 1,
    ),
  ],
);

Widget _wrap() {
  final state = AppState();
  state.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Owner'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AttendanceApi>.value(
        value: _FakeAttendanceApi(_sampleRegister()),
      ),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<ShiftApi>.value(value: _FakeShiftApi()),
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
      home: HrmsClayScope(
        // Pinned to the sample register's own month so the range chip in the
        // header never follows the wall clock (see the page's `initialFrom`).
        child: AttendanceRegisterPage(
          initialFrom: DateTime(2026, 6),
          initialTo: DateTime(2026, 6, 30),
        ),
      ),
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
  // The bundled Inter, exactly as `attendance_register_render_test.dart` loads
  // it. Without this the binding substitutes its own fallback face, whose wider
  // glyphs make the control panel's `Daily | Summary` Row overflow by 46px at
  // 320 and 6px at 360 — a font the app never ships, so the `takeException`
  // assertion below would be measuring a phantom. With production metrics the
  // same Row fits at 320/360/390 (verified against the pre-change page too, so
  // the phantom is not something this change introduced).
  setUpAll(loadHrmsVisualFonts);

  group('attendance register — W4 workforce body band', () {
    for (final (double width, EdgeInsets want) in _expected) {
      testWidgets('${width.toInt()}px pads $want', (tester) async {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrap());
        // Timed pumps, never pumpAndSettle: the entrance animations leave
        // pending timers that fail at teardown otherwise.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a screen stuck on its spinner throws nothing, so prove
        // the LOADED muster is on screen before measuring any geometry. Below
        // 1024 the name is a compact record card's title; at/above it the same
        // name sits in the frozen first column.
        expect(
          find.text('Ramesh Kumar'),
          findsWidgets,
          reason: 'muster must be loaded (not the spinner) at ${width}px',
        );

        // The `.padding` assertion below proves the contract getter was CALLED;
        // it cannot see an ANCESTOR gutter. This page's `AttendanceContent`
        // defaults to the app-wide `isCompact ? 16 : 24` banded on 900 and is
        // switched off with `horizontalPadding: 0` — drop that argument and the
        // page renders at 16 + 16 on a phone while `.padding` still reads 16.
        // `kAttendanceMaxWidth` is infinity, so the keyed block reaching the
        // window's right edge means no ancestor is insetting it.
        expectReachesRightEdge(tester, attendanceRegisterHeaderKey, width);

        expect(
          tester
              .widget<Padding>(find.byKey(attendanceRegisterHeaderKey))
              .padding,
          want,
          reason: 'header gutter at ${width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
