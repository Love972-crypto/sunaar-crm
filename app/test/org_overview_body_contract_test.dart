import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/hr_overview.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/org_overview_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/dashboard_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// W5 body contract for OrgOverviewPage (`/app/org`).
//
// Figma Organisation Desktop `97:3` / DARK `103:2021`, Tablet `101:787`,
// Mobile `102:1572` / DARK `103:3108`. The page header and everything under it
// share ONE banded gutter: 28 / 28 / 16 across, 24 / 24 / 16 down, gap 16/16/12.
//
// The decisive widths are 700 and 1000. The page used to inherit
// `AttendanceContent`'s app-wide `context.isCompact ? 16 : 24`, which bands on
// `Responsive`'s 900 — so a 700px tablet was handed a phone's 16 and a 1000px
// window a desktop's 24, while the contract's edges are 600 and 1024.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeDashboardApi extends DashboardApi {
  _FakeDashboardApi(this.overview) : super(_DummyClient());
  final HrOverview overview;

  @override
  Future<HrOverview> hrOverview() async => overview;
}

AppState _state() {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: null,
      role: 'admin',
      name: 'Owner',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

// Closed punch rows only: the page starts its 1s ticker for OPEN rows, and this
// test does not need a live timer to measure an inset.
HrOverview _overview() => HrOverview(
  headcount: 42,
  present: 30,
  absent: 5,
  onLeave: 4,
  notYet: 3,
  branches: const [
    BranchToday(
      branchId: 'b1',
      name: 'HQ Bengaluru',
      headcount: 25,
      present: 18,
      absent: 3,
      onLeave: 2,
      notYet: 2,
      late: 2,
    ),
  ],
  shifts: const [
    ShiftToday(
      shiftId: 's1',
      name: 'General',
      headcount: 30,
      present: 22,
      absent: 4,
      onLeave: 2,
      notYet: 2,
      late: 3,
    ),
  ],
  todayLogins: [
    HrTodayLogin(
      userId: 'u1',
      employeeCode: 'EMP001',
      employeeName: 'Riya Sharma',
      designationName: 'Sales Executive',
      shiftName: 'General',
      branchName: 'HQ Bengaluru',
      status: 'punched_out',
      attendanceStatus: 'present',
      punchInAt: DateTime(2026, 9, 14, 9, 30),
      punchOutAt: DateTime(2026, 9, 14, 18, 15),
    ),
  ],
);

Widget _wrap() {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<DashboardApi>.value(value: _FakeDashboardApi(_overview())),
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
      home: const OrgOverviewPage(),
    ),
  );
}

// (width -> the gutter block both the header and the body must sit on).
const _mobileGutter = EdgeInsets.fromLTRB(16, 16, 16, 12);
const _wideGutter = EdgeInsets.fromLTRB(28, 24, 28, 16);

const _cases = <({double width, EdgeInsets gutter})>[
  (width: 320, gutter: _mobileGutter),
  (width: 390, gutter: _mobileGutter),
  (width: 599, gutter: _mobileGutter),
  (width: 600, gutter: _wideGutter),
  // decisive: `Responsive` (edge 900) would hand a phone's inset here.
  (width: 700, gutter: _wideGutter),
  (width: 834, gutter: _wideGutter),
  // decisive: `Responsive` (edge 900) would hand a desktop's inset here.
  (width: 1000, gutter: _wideGutter),
  (width: 1023, gutter: _wideGutter),
  (width: 1024, gutter: _wideGutter),
  (width: 1280, gutter: _wideGutter),
];

void main() {
  testWidgets(
    'OrgOverviewPage header + body share the banded workforce gutter at every width',
    (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Collected, not asserted per width: a regression that bands on the wrong
      // edge is wrong at SEVERAL widths, and `expect` inside the loop would abort
      // at the first one and hide the rest. The report has to name every width
      // that moved — 700 and 1000 in particular.
      final mismatches = <String>[];

      for (final entry in _cases) {
        final width = entry.width;
        final expectedHeader = entry.gutter;
        final expectedBody = EdgeInsets.fromLTRB(
          entry.gutter.left,
          0,
          entry.gutter.right,
          entry.gutter.top,
        );

        tester.view.physicalSize = Size(width, 2000);
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(_wrap());
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: the LOADED page, not a spinner / error / empty state.
        expect(
          find.text('Organisation'),
          findsOneWidget,
          reason: 'page header should be loaded at ${width.toInt()}px',
        );
        expect(
          find.text('TODAY LOGINS'),
          findsOneWidget,
          reason: 'today-logins section should be loaded at ${width.toInt()}px',
        );

        final header = tester
            .widget<Padding>(find.byKey(orgOverviewHeaderKey))
            .padding;
        // The `.padding` reads below prove the contract getter was CALLED, not
        // that the page is inset by that much: `AttendanceContent` would add its
        // own app-wide inset on both sides if `horizontalPadding: 0` were ever
        // dropped. The body block is uncapped, so it must still reach the
        // window's right edge.
        expectReachesRightEdge(tester, orgOverviewBodyKey, width);
        final body = tester
            .widget<Padding>(find.byKey(orgOverviewBodyKey))
            .padding;

        if (header != expectedHeader) {
          mismatches.add(
            '${width.toInt()}px header: expected $expectedHeader, got $header',
          );
        }
        if (body != expectedBody) {
          mismatches.add(
            '${width.toInt()}px body: expected $expectedBody, got $body',
          );
        }
      }

      expect(
        mismatches,
        isEmpty,
        reason:
            'OrgOverviewPage must sit on the banded workforce gutter '
            '(16/16/16/12 below 600, 28/24/28/16 from 600 up):\n'
            '${mismatches.join('\n')}',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
