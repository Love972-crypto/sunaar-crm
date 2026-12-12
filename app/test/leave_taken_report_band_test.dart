import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/hr_report.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/reports/leave_taken_report_page.dart';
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

// W6 — Insight > Leave taken (/app/reports/leave-taken) on the measured body
// contract. Frames: Desktop 508:2055 / DARK 508:2199.
//
// Derived from test/working_hours_report_band_test.dart, which pins the same
// contract on the sibling report that shares hr_report_scaffold.dart — two
// tests that should agree drift when they are written twice. The three
// assertions below that file does NOT have are marked (4).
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
//  2. The RENDERED rectangle of each block, horizontally. Reading a Padding's
//     own `.padding` proves the getter was called; it cannot see an ancestor
//     adding a second inset. This screen draws inside `AttendanceContent`, whose
//     own default is the old scheme, so it is switched off — and
//     `expectReachesRightEdge` compares both block edges against the rectangle
//     AppShell hands the page, which is what catches the switch being dropped.
//
//  3. The RENDERED seam, vertically: the body block's top edge is pinned to the
//     title block's bottom edge, because a spacer between them is invisible to
//     every assertion above.
//
//  4. The RENDERED CONTENT rectangle — the gap this file exists to close. Every
//     assertion in (1)-(3) measures the KEYED BLOCK, which is full-bleed by
//     construction, or the inset it declares. Anything INSIDE the block is
//     unmeasured, so a page can satisfy all of them and still draw its content
//     somewhere else. So: the title row's left/right edges are pinned to the
//     block's edges minus the gutter, the first body section's left edge is
//     pinned the same way, and the vertical distance from the bottom of the
//     title row to the top of the first body section is pinned too — a spacer
//     put back INSIDE either block moves that distance while leaving the seam
//     in (3) exactly where it was.
//
// Non-vacuity is asserted INSIDE every loop from a real row's text. This report
// has no totals card (no `summaryBuilder`), and the two surface keys
// `hr-report-compact-list` / `hr-report-desktop-table` are attached
// UNCONDITIONALLY by the scaffold — they are present in the loading frame too,
// so neither can serve as the guard. A row value can only exist once a page of
// rows has come back.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeReportsApi extends ReportsApi {
  _FakeReportsApi() : super(_DummyClient());

  @override
  Future<HrReportPage<LeaveTakenRow>> leaveTaken({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async => HrReportPage<LeaveTakenRow>(
    rows: const [
      LeaveTakenRow(
        userId: 'u1',
        employeeCode: 'E001',
        employeeName: 'Asha Rao',
        branch: 'HQ',
        leaveType: 'Casual Leave',
        isPaid: true,
        totalDays: 2.5,
        requestCount: 2,
      ),
    ],
    total: 1,
    page: page,
    limit: limit,
  );

  @override
  Future<Uint8List> leaveTakenCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async => Uint8List.fromList(const [1, 2, 3]);

  @override
  Future<List<String>> leaveTakenTypes({
    required String from,
    required String to,
    String? branchId,
  }) async => const <String>['Casual Leave', 'Sick Leave'];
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
      home: const LeaveTakenReportPage(),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

// The one row the fake returns. Its employee name cannot be produced by the
// loading, empty or error branch, so it is the non-vacuity guard.
const String _rowName = 'Asha Rao';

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

// The title row inside the header block: the badge + title the user reads. Its
// left edge is where the page's content actually begins.
Finder get _titleRow => find.descendant(
  of: find.byKey(leaveTakenHeaderKey),
  matching: find.byType(AttendancePageHeader),
);

// The first thing under the title. Below the table band that is the compact
// toolbar; from 1024 up the compact toolbar does not exist and the first
// section is the table shell with its attached control band.
Finder _firstBodySection(double width) => find.descendant(
  of: find.byKey(leaveTakenBodyKey),
  matching: width >= 1024
      ? find.byKey(const ValueKey('hr-report-desktop-table'))
      : find.byType(FilterToolbar),
);

void main() {
  testWidgets('Leave taken — declared page gutter across ten widths', (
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

      expect(
        find.text(_rowName),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px',
      );

      final header = t.widget<Padding>(find.byKey(leaveTakenHeaderKey)).padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t.widget<Padding>(find.byKey(leaveTakenBodyKey)).padding;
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

  testWidgets('Leave taken — the gutter the user sees, both edges', (t) async {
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
        find.text(_rowName),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px',
      );

      // Both blocks must span the rectangle AppShell gives the page. If the
      // ancestor gutter is switched back on they are inset twice and this is
      // where it shows, at both edges.
      expectReachesRightEdge(t, leaveTakenHeaderKey, width);
      expectReachesRightEdge(t, leaveTakenBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Leave taken — the content sits at the gutter, not the block', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // The keyed blocks are full-bleed by construction, so every assertion in
    // the two tests above holds even if the content inside them were drawn at
    // some other x. This measures where the user's eye actually lands.
    final problems = <String>[];

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.text(_rowName),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px',
      );

      final headerBlock = t.getRect(find.byKey(leaveTakenHeaderKey));
      final bodyBlock = t.getRect(find.byKey(leaveTakenBodyKey));

      expect(_titleRow, findsOneWidget, reason: 'title @ ${width.toInt()}px');
      final title = t.getRect(_titleRow);
      if (title.left != headerBlock.left + headerInset.left) {
        problems.add(
          'title left @ ${width.toInt()}: ${title.left} != '
          '${headerBlock.left + headerInset.left}',
        );
      }
      if (title.right != headerBlock.right - headerInset.right) {
        problems.add(
          'title right @ ${width.toInt()}: ${title.right} != '
          '${headerBlock.right - headerInset.right}',
        );
      }

      final sectionFinder = _firstBodySection(width);
      expect(
        sectionFinder,
        findsOneWidget,
        reason: 'first body section @ ${width.toInt()}px',
      );
      final section = t.getRect(sectionFinder);
      if (section.left != bodyBlock.left + bodyInset.left) {
        problems.add(
          'section left @ ${width.toInt()}: ${section.left} != '
          '${bodyBlock.left + bodyInset.left}',
        );
      }
      if (section.right != bodyBlock.right - bodyInset.right) {
        problems.add(
          'section right @ ${width.toInt()}: ${section.right} != '
          '${bodyBlock.right - bodyInset.right}',
        );
      }

      // Vertical: the distance from the bottom of the title row to the top of
      // the first body section. Below the table band that is exactly the
      // contract gap the header block carries; from 1024 up the scaffold's own
      // section spacer sits above the table as well. A lead-in spacer put back
      // INSIDE either block changes this number and leaves the seam untouched.
      final expectedGap =
          headerInset.bottom + (width >= 1024 ? AppSpacing.md : 0);
      if (section.top - title.bottom != expectedGap) {
        problems.add(
          'title-to-section gap @ ${width.toInt()}: '
          '${section.top - title.bottom} != $expectedGap',
        );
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
          'the rendered content must start one gutter inside each block and '
          'open one section gap below the title',
    );
  });

  testWidgets('Leave taken — the body meets the header with no seam', (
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
        find.text(_rowName),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px',
      );

      final headerRect = t.getRect(find.byKey(leaveTakenHeaderKey));
      final bodyRect = t.getRect(find.byKey(leaveTakenBodyKey));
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

  testWidgets('Leave taken — dark keeps the same geometry', (t) async {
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
        find.text(_rowName),
        findsOneWidget,
        reason: 'rows had not arrived at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(leaveTakenHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(leaveTakenBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, leaveTakenBodyKey, width);
      expect(
        t.getRect(_titleRow).left,
        t.getRect(find.byKey(leaveTakenHeaderKey)).left + headerInset.left,
        reason: 'title left at ${width.toInt()}px, dark',
      );
      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });
}
