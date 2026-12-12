import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/hr_report.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/reports/correction_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/reports_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_navigation_visual.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';

import 'support/rendered_gutter.dart';

// W6 — Insight > Corrections (/app/reports/corrections) on the measured body
// contract. Frames: Desktop 508:2343 / DARK 508:2486 (file 00).
//
// Derived from test/working_hours_report_band_test.dart so the two screens that
// share hr_report_scaffold.dart cannot disagree about what the contract is, and
// extended with the content-rectangle assertions that file does not carry.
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
//  2. The BLOCK's rendered rectangle, horizontally. Reading a Padding's own
//     `.padding` proves the getter was called; it cannot see an ancestor adding
//     a second inset. This screen draws inside `AttendanceContent`, whose own
//     default is the old scheme, so it is switched off — and
//     `expectReachesRightEdge` compares both block edges against the rectangle
//     AppShell hands the page, which is what catches the switch being dropped.
//
//  3. The CONTENT's rendered rectangle. Assertions 1 and 2 both measure the
//     keyed `Padding` itself, which is full-bleed 0..width by construction, so
//     everything INSIDE the block is unmeasured and a page could satisfy both
//     and still draw its content somewhere else. So the title row's leading
//     badge — the first pixel of the header the user actually sees — and the
//     totals card — the first card under the toolbar — are pinned to
//     `block.left + gutter`, and the card's right edge to `block.right - gutter`
//     as well. Those two numbers are the inset the user experiences.
//
//  4. The rendered SEAM, vertically. A spacer between the title and the body
//     would be invisible to every assertion above, so the body block's top edge
//     is pinned to the title block's bottom edge. A spacer put back INSIDE
//     either block is invisible to the seam alone, so the rendered gap from the
//     title row's bottom to the body block's top is pinned to the contract gap,
//     and the body's first section is pinned to where the body block opens:
//     the compact toolbar flush at the top (the lead-in must be nothing, the
//     header block already spent that gap), the totals card one section gap
//     below it on the table path.
//
// Non-vacuity is asserted INSIDE the loop from the totals card AND a real row's
// label, neither of which the loading branch can draw. Note that
// `hr-report-compact-list` and `hr-report-desktop-table` are attached
// unconditionally and would be vacuous guards.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeReportsApi extends ReportsApi {
  _FakeReportsApi() : super(_DummyClient());

  @override
  Future<HrReportPage<CorrectionReportRow>> corrections({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async => HrReportPage<CorrectionReportRow>(
    rows: const [
      CorrectionReportRow(
        reasonCategory: 'forgot_punch',
        reasonCategoryLabel: 'Forgot to punch',
        total: 4,
        applied: 2,
        pending: 1,
        rejected: 1,
      ),
    ],
    total: 1,
    page: page,
    limit: limit,
    metadata: const {
      'totals': {'total': 4, 'applied': 2, 'pending': 1, 'rejected': 1},
    },
  );

  @override
  Future<Uint8List> correctionsCsv({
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
      home: const CorrectionReportPage(),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

// Rows had to arrive, or every geometric assertion below would be measuring a
// spinner. Both of these need a returned page: the totals card is built only
// from `summaryBuilder`, and the label is a row cell.
void _expectRowsArrived(WidgetTester t, double width, {String suffix = ''}) {
  expect(
    find.byKey(const ValueKey('hr-report-totals')),
    findsOneWidget,
    reason: 'rows had not arrived at ${width.toInt()}px$suffix',
  );
  expect(
    find.text('Forgot to punch'),
    findsWidgets,
    reason: 'no row was drawn at ${width.toInt()}px$suffix',
  );
}

// (width, header inset, body inset, gutter). The header carries the gutter both
// sides, the body's top pad above the title and the body's section gap below
// it; the body repeats the gutter, opens at zero because the title already
// spent the top pad, and closes on the bottom pad. The fourth field is the
// horizontal number the CONTENT must sit at inside each block.
const List<(double, EdgeInsets, EdgeInsets, double)> _bands =
    <(double, EdgeInsets, EdgeInsets, double)>[
      (
        320,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
      ),
      (
        390,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
      ),
      (
        599,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
      ),
      (
        600,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
      ),
      (
        700,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
      ),
      (
        834,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
      ),
      (
        1000,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
      ),
      (
        1023,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
      ),
      (
        1024,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
      ),
      (
        1280,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
      ),
    ];

void main() {
  testWidgets('Corrections — declared page gutter across ten widths', (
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

    for (final (width, headerInset, bodyInset, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectRowsArrived(t, width);

      final header = t
          .widget<Padding>(find.byKey(correctionsHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t.widget<Padding>(find.byKey(correctionsBodyKey)).padding;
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

  testWidgets('Corrections — the gutter the user sees, block and content', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, gutter) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectRowsArrived(t, width);

      // Both blocks must span the rectangle AppShell gives the page. If the
      // ancestor gutter is switched back on they are inset twice and this is
      // where it shows, at both edges.
      expectReachesRightEdge(t, correctionsHeaderKey, width);
      expectReachesRightEdge(t, correctionsBodyKey, width);

      final headerRect = t.getRect(find.byKey(correctionsHeaderKey));
      final bodyRect = t.getRect(find.byKey(correctionsBodyKey));

      // The block above is full-bleed by construction, so its rectangle says
      // nothing about where the title starts. The badge is the leading pixel of
      // the title row — the number the user reads the page margin from.
      expect(
        t.getRect(find.byType(AppNavIconBadge).first).left,
        headerRect.left + gutter,
        reason:
            'the title starts at '
            '${t.getRect(find.byType(AppNavIconBadge).first).left} where the '
            'header block starts at ${headerRect.left} with a $gutter gutter, '
            'at ${width.toInt()}px',
      );

      // Same for the body: the totals card is stretched, so both of its edges
      // are the body gutter as drawn.
      final totals = t.getRect(find.byKey(const ValueKey('hr-report-totals')));
      expect(
        totals.left,
        bodyRect.left + gutter,
        reason:
            'the totals card starts at ${totals.left} where the body block '
            'starts at ${bodyRect.left} with a $gutter gutter, at '
            '${width.toInt()}px',
      );
      expect(
        totals.right,
        bodyRect.right - gutter,
        reason:
            'the totals card ends at ${totals.right} where the body block ends '
            'at ${bodyRect.right} with a $gutter gutter, at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Corrections — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectRowsArrived(t, width);

      final headerRect = t.getRect(find.byKey(correctionsHeaderKey));
      final bodyRect = t.getRect(find.byKey(correctionsBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // The seam alone cannot see a spacer put back INSIDE either block. This
      // is the gap as rendered: from the bottom of the title row to the top of
      // the body block, which must be exactly the header block's bottom pad.
      final titleRect = t.getRect(find.byType(AttendancePageHeader));
      expect(
        bodyRect.top - titleRect.bottom,
        headerInset.bottom,
        reason:
            'the drawn gap from the title to the body is '
            '${bodyRect.top - titleRect.bottom} where the contract gap is '
            '${headerInset.bottom}, at ${width.toInt()}px',
      );

      if (width < 1024) {
        // Below the table band the body opens with the toolbar. The gap above
        // it belongs to the header block, so the toolbar must start exactly
        // where the body block starts — a lead-in spacer here would double the
        // gap and no other assertion in this file would notice.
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
      } else {
        // On the table path the toolbar rides the table's control band, so the
        // body opens on the totals card, one section gap down.
        expect(
          t.getRect(find.byKey(const ValueKey('hr-report-totals'))).top,
          bodyRect.top + AppSpacing.md,
          reason:
              'the totals card does not open one section gap under the body '
              'block at ${width.toInt()}px',
        );
      }

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Corrections — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset, gutter) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);
      _expectRowsArrived(t, width, suffix: ', dark');

      expect(
        t.widget<Padding>(find.byKey(correctionsHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(correctionsBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, correctionsBodyKey, width);

      final bodyRect = t.getRect(find.byKey(correctionsBodyKey));
      expect(
        t.getRect(find.byKey(const ValueKey('hr-report-totals'))).left,
        bodyRect.left + gutter,
        reason: 'totals card left at ${width.toInt()}px, dark',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });
}
