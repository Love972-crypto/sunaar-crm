import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/payroll_run.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/finalized_payroll_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_run_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_inline_notice.dart';
import 'package:anvatrix_crm/widgets/app_navigation_visual.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';

import 'support/layout_digest.dart';
import 'support/rendered_gutter.dart';

// W6 — Money > Payroll history (/app/payroll/finalized) on the shared body
// contract. Frames: Desktop 526:2081 / DARK 526:2224 (file 00). There is no
// tablet and no mobile frame for this screen.
//
// FRAME DIVERGENCE, recorded not levelled: 526:2081's `Content` pads 24
// horizontally, where eighteen other W6 frames pad 28. It is one of four in the
// 526:* range that do; their neighbours at 506:*, 508:* and 510:* all pad 28.
// The code adopts the contract's 28 like every other adopted screen, so what is
// pinned below is 28 — the 24 is a finding against the frame.
//
// What this file pins, and why each assertion is here rather than implied:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive ones: this page used to
//     inherit `AttendanceContent`'s own 16/24, banded on `Responsive`'s 900
//     edge, so a 700px window got a phone's inset and a 1000px window a
//     desktop's. Only a width in 600-900 and a width in 901-1023 can tell that
//     scheme apart from the contract's 600/1024 edges.
//
//  2. The RENDERED rectangle, horizontally. Reading a `Padding`'s own `.padding`
//     proves the getter was called; it cannot see an ancestor adding a second
//     inset. This page draws inside `AttendanceContent`, whose default IS the
//     old scheme, so it is switched off with `horizontalPadding: 0` — and
//     `expectReachesRightEdge` compares both block edges against the rectangle
//     AppShell hands the page, which is what catches that switch being dropped.
//
//  3. The RENDERED seam, vertically. A spacer between the title and the body
//     would be invisible to every assertion above, so the body block's top edge
//     is pinned to the title block's bottom edge. And a spacer put back INSIDE
//     the body would be invisible to the seam, so the notice — the body's first
//     child, under a zero top pad — is pinned to the body block's top too.
//
//  4. The CONTENT the user actually sees. A block that spans the page area is
//     full-bleed by construction, so an assertion on the block alone cannot see
//     content that moved inside it. The notice card's own rectangle is pinned to
//     both inner edges, the header's icon badge to the left inner edge, and the
//     title text to the badge.
//
//  5. A LAYOUT DIGEST at a phone width and a desktop one — every visible string
//     and every keyed block with its rectangle, so a change no single assertion
//     names still shows up as a readable line in a diff.
//
// Non-vacuity is asserted INSIDE every loop from the frozen finalized amount,
// which only exists once a page of runs has come back: the loading, empty and
// error branches cannot draw it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _FakePayrollRunApi extends PayrollRunApi {
  _FakePayrollRunApi({this.finalized = const [], this.paid = const []})
    : super(_DummyClient());

  final List<PayrollRun> finalized;
  final List<PayrollRun> paid;

  List<PayrollRun> _source(String? status) => status == 'paid'
      ? paid
      : status == 'finalized'
      ? finalized
      : [...finalized, ...paid];

  @override
  Future<List<PayrollRun>> list({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async => _source(status);

  @override
  Future<({List<PayrollRun> data, int page, int limit, int total})> listPaged({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async {
    final rows = _source(status);
    final start = (page - 1) * limit;
    final data = start >= rows.length
        ? const <PayrollRun>[]
        : rows.sublist(
            start,
            start + limit < rows.length ? start + limit : rows.length,
          );
    return (data: data, page: page, limit: limit, total: rows.length);
  }

  @override
  Future<PayrollRunDetail> get(String id) async => PayrollRunDetail(
    run: [
      ...finalized,
      ...paid,
    ].firstWhere((r) => r.id == id, orElse: () => const PayrollRun()),
    lines: const [],
  );

  @override
  Future<Uint8List> payoutCsv(String id) async => Uint8List(0);

  // Never exercised here — this file is about geometry, not the lifecycle. Kept
  // inert so no test can reach the network through it.
  @override
  Future<PayrollRunDetail> definalize(String id) async => throw DioException(
    requestOptions: RequestOptions(path: '/v1/payroll-runs'),
  );
}

PayrollRun _finalizedRun() => const PayrollRun(
  id: 'run-fin',
  periodStart: '2026-05-01',
  periodEnd: '2026-05-31',
  type: 'Monthly payroll',
  status: 'finalized',
  finalizedBy: 'admin-001',
  finalizedAt: '2026-06-02T10:00:00Z',
  totals: RunTotals(employeeCount: 12, netPayable: 845000),
);

PayrollRun _paidRun() => const PayrollRun(
  id: 'run-paid',
  periodStart: '2026-04-01',
  periodEnd: '2026-04-30',
  type: 'Monthly payroll',
  status: 'paid',
  finalizedBy: 'admin-001',
  finalizedAt: '2026-05-02T10:00:00Z',
  paidBy: 'admin-001',
  paidAt: '2026-05-05T09:00:00Z',
  totals: RunTotals(employeeCount: 12, netPayable: 845000),
);

Widget _wrap({bool dark = false}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Owner'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<PayrollRunApi>.value(
        value: _FakePayrollRunApi(
          finalized: [_finalizedRun()],
          paid: [_paidRun()],
        ),
      ),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: const HrmsClayScope(child: FinalizedPayrollPage()),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump(); // kick off the compact _load() / the table's first fetch
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

/// The frozen finalized amount. Rendered by the card list below 1024 and by the
/// table from 1024 up, and by nothing in the loading / empty / error branches —
/// so a band that has not loaded cannot satisfy the assertions that follow.
void _expectRunsArrived(WidgetTester t, double width) {
  expect(
    find.textContaining('8,45,000'),
    findsWidgets,
    reason: 'runs had not arrived at ${width.toInt()}px',
  );
}

// (width, header inset, body inset, gutter). The header carries the gutter on
// both sides, the body's top pad above the title and the body's section gap
// below it; the body repeats the gutter, opens at zero because the header
// already spent the top pad, and closes on the bottom pad.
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
  testWidgets('Payroll history — declared page gutter across ten widths', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetViewInsets();
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on. A first-failure loop would
    // die on 600 and never reach 700 or 1000 — the two widths that tell the
    // contract's 600/1024 edges apart from the old 900 one.
    final problems = <String>[];

    for (final (width, headerInset, bodyInset, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectRunsArrived(t, width);

      final header = t
          .widget<Padding>(find.byKey(finalizedPayrollHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t
          .widget<Padding>(find.byKey(finalizedPayrollBodyKey))
          .padding;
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

  testWidgets('Payroll history — the gutter the user sees, both edges', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetViewInsets();
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectRunsArrived(t, width);

      // Both blocks must span the rectangle AppShell gives the page. If the
      // shared frame's own inset is switched back on they are inset twice, and
      // this is where it shows — at both edges.
      expectReachesRightEdge(t, finalizedPayrollHeaderKey, width);
      expectReachesRightEdge(t, finalizedPayrollBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll history — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetViewInsets();
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectRunsArrived(t, width);

      final headerRect = t.getRect(find.byKey(finalizedPayrollHeaderKey));
      final bodyRect = t.getRect(find.byKey(finalizedPayrollBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // The body opens with the reopen notice under a zero top pad — the gap
      // above it belongs to the header block. A lead-in spacer put back INSIDE
      // the body would double that gap and the seam check alone would not see
      // it, because both blocks would still meet.
      final notice = t.getRect(
        find.descendant(
          of: find.byKey(finalizedPayrollBodyKey),
          matching: find.byType(AppInlineNotice),
        ),
      );
      expect(
        notice.top,
        bodyRect.top,
        reason: 'lead-in spacer above the notice at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll history — where the content actually lands', (t) async {
    addTearDown(() {
      t.view.resetViewInsets();
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, gutter) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectRunsArrived(t, width);

      final headerRect = t.getRect(find.byKey(finalizedPayrollHeaderKey));
      final bodyRect = t.getRect(find.byKey(finalizedPayrollBodyKey));

      // The notice card is full-width inside the body block, so it pins the
      // gutter on BOTH inner edges — a block that is full-bleed by construction
      // cannot tell you where its contents sit.
      final notice = t.getRect(
        find.descendant(
          of: find.byKey(finalizedPayrollBodyKey),
          matching: find.byType(AppInlineNotice),
        ),
      );
      expect(
        notice.left,
        bodyRect.left + gutter,
        reason: 'notice left at ${width.toInt()}px',
      );
      expect(
        notice.right,
        bodyRect.right - gutter,
        reason: 'notice right at ${width.toInt()}px',
      );

      // The header's icon badge is the leftmost thing the user sees in the
      // title block, and the title text sits one shared gap to its right.
      final badge = t.getRect(
        find.descendant(
          of: find.byKey(finalizedPayrollHeaderKey),
          matching: find.byType(AppNavIconBadge),
        ),
      );
      expect(
        badge.left,
        headerRect.left + gutter,
        reason: 'header icon badge left at ${width.toInt()}px',
      );
      final title = t.getRect(find.text('Payroll history'));
      expect(
        title.left,
        badge.right + AppSpacing.sm,
        reason: 'page title left at ${width.toInt()}px',
      );

      // The data surface itself — the exact-paged table from 1024 up, the first
      // run card below it. This is the assertion the screen most needed: the
      // table used to be a sibling OUTSIDE the page frame, so it took no side
      // inset at all while the title took 16 or 24, and the column headings
      // started at a different x from the page heading on every single band.
      final Finder dataSurface = width >= 1024
          ? find.byType(AppPagedDataTable<PayrollRun>)
          : find
                .descendant(
                  of: find.byKey(finalizedPayrollBodyKey),
                  matching: find.byType(HrmsClaySurface),
                )
                .first;
      expect(
        t.getRect(dataSurface).left,
        bodyRect.left + gutter,
        reason: 'data surface left at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll history — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetViewInsets();
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);
      _expectRunsArrived(t, width);

      expect(
        t.widget<Padding>(find.byKey(finalizedPayrollHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(finalizedPayrollBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, finalizedPayrollBodyKey, width);
      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });

  // A TEXT SNAPSHOT OF THE WHOLE SCREEN, at a phone width and a desktop one.
  //
  // Every assertion above pins ONE number, and each exists because a verifier
  // proved the previous set could not see a real change. That race does not end:
  // a screen has hundreds of numbers and an assertion has one. This pins all of
  // them at once — every visible string and every keyed block with the rectangle
  // it occupies — so a spacer, a top pad, an alignment or a content shift shows
  // up as a readable line in a diff instead of slipping through green.
  for (final double width in const <double>[390, 1280]) {
    testWidgets('Payroll history — layout digest at ${width.toInt()}px', (
      t,
    ) async {
      addTearDown(() {
        t.view.resetViewInsets();
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      // Non-vacuity: the digest of a spinner would be a perfectly stable file.
      _expectRunsArrived(t, width);

      expectLayoutDigest(t, 'payroll-history-${width.toInt()}');
      expect(t.takeException(), isNull);
    });
  }
}
