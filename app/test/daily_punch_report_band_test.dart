import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/hr_report.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/reports/daily_punch_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/reports_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';

import 'support/rendered_gutter.dart';

// W6 — Insight > Daily punch (/app/reports/daily-punch) on the measured body
// contract. Frames: Desktop 508:1751 / DARK 508:1903 (file 00
// bIRI07j8SI8A8AOzCxHGfg). No tablet or mobile frame exists for this screen, so
// the mobile row is the house convention, not a read frame.
//
// Derived from test/working_hours_report_band_test.dart — the same scaffold,
// the same contract, so the band table and the first three assertions are that
// file's, not re-derived. What is NEW here is assertion 4: nothing in the suite
// had ever measured where the CONTENT inside a keyed block actually sits.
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
//     is pinned to the title block's bottom edge.
//
//  4. The RENDERED CONTENT rectangle. Assertions 1-3 all measure the keyed
//     `Padding` WIDGET, whose rectangle is full-bleed 0..width by construction,
//     or its `.padding` property. Anything INSIDE the keyed block is unmeasured
//     by all of them, so a page can satisfy every one of them and still draw its
//     title and its rows somewhere else entirely. This test therefore takes a
//     real element the user looks at — the title row, and the first section
//     under it — and pins its left and right edges to block.left + gutter and
//     block.right - gutter. Vertically it pins the gap from the bottom of the
//     title row to the top of that first section, which is the only assertion
//     here that a spacer put back INSIDE either block cannot hide from.
//
// Non-vacuity is asserted INSIDE every loop from a real row's employee name,
// which exists only once a page of rows has come back. `hr-report-compact-list`
// and `hr-report-desktop-table` would be vacuous guards: the scaffold attaches
// both unconditionally, loading and error frames included. Daily punch declares
// no `summaryBuilder`, so unlike Working hours it has no totals card to use.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeReportsApi extends ReportsApi {
  _FakeReportsApi() : super(_DummyClient());

  @override
  Future<HrReportPage<DailyPunchRow>> dailyPunch({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async => HrReportPage<DailyPunchRow>(
    rows: const [
      DailyPunchRow(
        userId: 'u1',
        employeeCode: 'E001',
        employeeName: 'Asha Rao',
        branch: 'HQ',
        date: '2026-06-01',
        status: 'present',
        punchInAt: '2026-06-01T03:30:00.000Z',
        punchOutAt: '2026-06-01T12:30:00.000Z',
        workedHours: 9,
        overtimeHours: 1,
        lateMinutes: 0,
      ),
    ],
    total: 1,
    page: page,
    limit: limit,
  );

  @override
  Future<Uint8List> dailyPunchCsv({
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
      home: const DailyPunchReportPage(),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

// The employee name of the single fake row. The loading and error branches of
// the scaffold cannot draw it, which is what makes it a real non-vacuity guard.
const String _rowName = 'Asha Rao';

void _expectRowsArrived(WidgetTester t, double width, {String suffix = ''}) {
  expect(
    find.text(_rowName),
    findsWidgets,
    reason: 'rows had not arrived at ${width.toInt()}px$suffix',
  );
}

// The first thing the body block draws under the title. Below the table edge
// that is the compact toolbar, which opens the block flush; from 1024 up the
// table band does, after the scaffold's own 12px lead-in.
Finder _firstBodySection(double width) => width < 1024
    ? find.byType(FilterToolbar)
    : find.byKey(const ValueKey('hr-report-desktop-table'));

double _bodyLeadIn(double width) => width < 1024 ? 0 : AppSpacing.md;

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
  testWidgets('Daily punch — declared page gutter across ten widths', (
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

      _expectRowsArrived(t, width);

      final header = t.widget<Padding>(find.byKey(dailyPunchHeaderKey)).padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t.widget<Padding>(find.byKey(dailyPunchBodyKey)).padding;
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

  testWidgets('Daily punch — the gutter the user sees, both edges', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      _expectRowsArrived(t, width);

      // Both blocks must span the rectangle AppShell gives the page. If the
      // ancestor gutter is switched back on they are inset twice and this is
      // where it shows, at both edges.
      expectReachesRightEdge(t, dailyPunchHeaderKey, width);
      expectReachesRightEdge(t, dailyPunchBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Daily punch — the content sits where the gutter says', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      _expectRowsArrived(t, width);

      // The block rectangles are full-bleed by construction, so every other
      // assertion in this file is satisfied by a page that draws its content at
      // the wrong x. These four are the numbers the user's eye actually reads.
      final headerRect = t.getRect(find.byKey(dailyPunchHeaderKey));
      final titleRect = t.getRect(find.byType(AttendancePageHeader));
      expect(
        titleRect.left,
        headerRect.left + headerInset.left,
        reason:
            'the title row starts at x=${titleRect.left} where the header '
            'block plus its declared ${headerInset.left}px gutter puts it at '
            'x=${headerRect.left + headerInset.left}, at ${width.toInt()}px',
      );
      expect(
        titleRect.right,
        headerRect.right - headerInset.right,
        reason: 'title row right edge at ${width.toInt()}px',
      );

      final bodyRect = t.getRect(find.byKey(dailyPunchBodyKey));
      final section = _firstBodySection(width);
      expect(
        section,
        findsOneWidget,
        reason: 'first body section at ${width.toInt()}px',
      );
      final sectionRect = t.getRect(section);
      expect(
        sectionRect.left,
        bodyRect.left + bodyInset.left,
        reason:
            'the first body section starts at x=${sectionRect.left} where the '
            'body block plus its declared ${bodyInset.left}px gutter puts it '
            'at x=${bodyRect.left + bodyInset.left}, at ${width.toInt()}px',
      );
      expect(
        sectionRect.right,
        bodyRect.right - bodyInset.right,
        reason: 'first body section right edge at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Daily punch — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      _expectRowsArrived(t, width);

      final headerRect = t.getRect(find.byKey(dailyPunchHeaderKey));
      final bodyRect = t.getRect(find.byKey(dailyPunchBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // The seam alone cannot see a spacer put back INSIDE either block: the
      // blocks would still meet, and the content would still be pushed apart.
      // So the gap is measured where the user sees it — from the bottom of the
      // rendered title row to the top of the first section under it. Below the
      // table edge that is the header block's own bottom pad and nothing else;
      // from 1024 up the scaffold adds its 12px lead-in above the table band.
      final titleRect = t.getRect(find.byType(AttendancePageHeader));
      final sectionRect = t.getRect(_firstBodySection(width));
      expect(
        sectionRect.top - titleRect.bottom,
        headerInset.bottom + _bodyLeadIn(width),
        reason:
            'the rendered gap under the title is '
            '${sectionRect.top - titleRect.bottom}px at ${width.toInt()}px, '
            'not ${headerInset.bottom + _bodyLeadIn(width)}px — a spacer '
            'inside the header or the body block moves this and leaves the '
            'seam itself untouched',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Daily punch — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);

      _expectRowsArrived(t, width, suffix: ', dark');
      expect(
        t.widget<Padding>(find.byKey(dailyPunchHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(dailyPunchBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, dailyPunchBodyKey, width);

      final bodyRect = t.getRect(find.byKey(dailyPunchBodyKey));
      expect(
        t.getRect(_firstBodySection(width)).left,
        bodyRect.left + bodyInset.left,
        reason: 'first body section left at ${width.toInt()}px, dark',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });
}
