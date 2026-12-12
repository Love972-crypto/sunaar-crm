import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/hr_report.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/reports/working_hours_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/reports_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';

import 'support/rendered_gutter.dart';

// W6 — Insight > Working hours (/app/reports/working-hours) on the measured body
// contract. Frames: Desktop 105:321 / DARK 107:3619, Tablet 107:1438, Mobile
// 107:2670 / DARK 107:4329 (file 00 bIRI07j8SI8A8AOzCxHGfg).
//
// What this file pins, and why each assertion is here rather than implied:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive ones: the padding this
//     screen used to inherit bands on 900, so it handed a 700px window a phone's
//     inset and a 1000px window a desktop's. Both are wrong against the
//     contract's 600/1024 edges, and only a width between 600-900 and a width
//     between 901-1023 can tell the two schemes apart.
//
//  2. The RENDERED rectangle, horizontally. Reading a Padding's own `.padding`
//     proves the getter was called; it cannot see an ancestor adding a second
//     inset. This screen draws inside `AttendanceContent`, whose own default is
//     the old scheme, so it is switched off — and `expectReachesRightEdge`
//     compares both block edges against the rectangle AppShell hands the page,
//     which is what catches the switch being dropped.
//
//  3. The RENDERED seam, vertically. A spacer between the title and the body
//     would be invisible to every assertion above, so the body block's top edge
//     is pinned to the title block's bottom edge. Below the table band the body
//     opens with a lead-in spacer whose height is part of the contract (it must
//     be nothing, because the title block already carries the gap), so the
//     toolbar's top edge is pinned to the body block's top edge too.
//
// Non-vacuity is asserted INSIDE the loop from the totals card, which only
// exists once a page of rows has come back — the loading branch cannot draw it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeReportsApi extends ReportsApi {
  _FakeReportsApi() : super(_DummyClient());

  @override
  Future<HrReportPage<WorkingHoursRow>> workingHours({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async => HrReportPage<WorkingHoursRow>(
    rows: const [
      WorkingHoursRow(
        userId: 'u1',
        employeeCode: 'E001',
        employeeName: 'Asha Rao',
        branch: 'HQ',
        daysPresent: 20,
        workedHours: 160,
        overtimeHours: 5,
      ),
    ],
    total: 1,
    page: page,
    limit: limit,
    metadata: const {
      'totals': {'days_present': 20, 'worked_hours': 160, 'overtime_hours': 5},
    },
  );

  @override
  Future<Uint8List> workingHoursCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async => Uint8List.fromList(const [1, 2, 3]);
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());
  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async =>
      const BranchPage(items: <Branch>[], page: 1, limit: 100, total: 0);
}

Widget _wrap({bool dark = false}) {
  final state = AppState();
  state.setSession(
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
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<ReportsApi>.value(value: _FakeReportsApi()),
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
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: const WorkingHoursReportPage(),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

// (width, header inset, body inset). The header carries the gutter both sides,
// the body's top pad above the title and the body's section gap below it; the
// body repeats the gutter, opens at zero because the title already spent the
// top pad, and closes on the bottom pad.
const List<(double, EdgeInsets, EdgeInsets)> _bands =
    <(double, EdgeInsets, EdgeInsets)>[
      (
        320,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        390,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        599,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        600,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        700,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        834,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1000,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1023,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1024,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1280,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
    ];

void main() {
  testWidgets('Working hours — declared page gutter across ten widths', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on — a first-failure loop
    // would die on 600 and never reach 700 or 1000, the two widths that tell
    // the contract's 600/1024 edges apart from the old 900 one.
    final problems = <String>[];

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      // Non-vacuity: the totals card only exists once a page of rows has come
      // back, so a loading or error frame cannot satisfy this.
      expect(
        find.byKey(const ValueKey('hr-report-totals')),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px',
      );

      final header = t
          .widget<Padding>(find.byKey(workingHoursHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t.widget<Padding>(find.byKey(workingHoursBodyKey)).padding;
      if (body != bodyInset) {
        problems.add('body @ ${width.toInt()}: $body != $bodyInset');
      }

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }

    expect(
      problems,
      isEmpty,
      reason:
          'page gutter must be 16/16/16/12 + 16/0/16/16 below 600 and '
          '28/24/28/16 + 28/0/28/24 from 600 up, on all ten widths',
    );
  });

  testWidgets('Working hours — the gutter the user sees, both edges', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.byKey(const ValueKey('hr-report-totals')),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px',
      );

      // Both blocks must span the rectangle AppShell gives the page. If the
      // ancestor gutter is switched back on they are inset twice and this is
      // where it shows, at both edges.
      expectReachesRightEdge(t, workingHoursHeaderKey, width);
      expectReachesRightEdge(t, workingHoursBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Working hours — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.byKey(const ValueKey('hr-report-totals')),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px',
      );

      final headerRect = t.getRect(find.byKey(workingHoursHeaderKey));
      final bodyRect = t.getRect(find.byKey(workingHoursBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // Below the table band the body opens with the toolbar. The gap above it
      // belongs to the header block, so the toolbar must start exactly where
      // the body block starts — a lead-in spacer here would double the gap and
      // no other assertion in this file would notice.
      if (width < 1024) {
        expect(
          find.byType(FilterToolbar),
          findsOneWidget,
          reason: 'compact toolbar at ${width.toInt()}px',
        );
        expect(
          t.getRect(find.byType(FilterToolbar)).top,
          bodyRect.top,
          reason: 'lead-in spacer above the toolbar at ${width.toInt()}px',
        );
      }

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Working hours — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);

      expect(
        find.byKey(const ValueKey('hr-report-totals')),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(workingHoursHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(workingHoursBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, workingHoursBodyKey, width);
      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });
}
