import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/payroll_run.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/payroll_overview_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_run_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_navigation_visual.dart';

import 'support/layout_digest.dart';
import 'support/rendered_gutter.dart';

// W4 — Money > Payroll runs (/app/payroll, Hub Overview workspace) on the shared
// workforce body contract. Frames: Desktop 104:3 / DARK 107:3111, Tablet
// 107:583, Mobile 107:2213 / DARK 107:4009.
//
// What this file pins, and why each assertion is here rather than implied. Each
// one exists because a verifier proved the previous set could not see a real
// change:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive ones: this page used to
//     inherit AttendanceContent's own inset, a two-way switch banded on 900, so
//     a 700px window took a phone's 16 where the frame asks for 28 and a 1000px
//     window took 24 for the same 28. Only a width between 600-900 and a width
//     between 901-1023 can tell the two schemes apart.
//
//  2. The RENDERED rectangle, horizontally. Reading a Padding's own `.padding`
//     proves the getter was called; it cannot see an ancestor adding a second
//     inset. This page draws inside `AttendanceContent`, whose default is the
//     old scheme, so it is switched off - and `expectReachesRightEdge` compares
//     BOTH block edges against the rectangle AppShell hands the page, which is
//     what catches the switch being dropped.
//
//  3. The RENDERED seam, vertically. A spacer between the header and the body
//     would be invisible to everything above, so the body block's top edge is
//     pinned to the header block's bottom edge; the header block's own top edge
//     is pinned to the scroll viewport's, because the body's top pad belongs to
//     the header block now and a scroll-view top pad would double it; and the
//     workspace tabs - the body's first row - are pinned to the body block's top
//     edge, because a lead-in spacer put back inside the body would satisfy the
//     seam and still move every card down.
//
//  4. The CONTENT's rendered position. A block is full-bleed by construction, so
//     an assertion on the block alone cannot see content that has moved inside
//     it. The header's icon badge and the This-month card are measured against
//     their own block's edges plus the band's gutter.
//
//  5. A LAYOUT DIGEST at a phone width and a desktop one - every visible string
//     and every keyed block with the rectangle it occupies - because an
//     assertion pins one number and a screen has hundreds.
//
// Non-vacuity is asserted INSIDE the loop from the This-month card's key, which
// only exists once the run list has come back; the loading branch draws a
// BrandLoadingView and cannot produce it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

// AppShell's bell needs a controller, but a layout test must never start the
// real polling timer or touch the network.
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeRunApi extends PayrollRunApi {
  _FakeRunApi(this.runs) : super(_DummyClient());
  final List<PayrollRun> runs;
  @override
  Future<List<PayrollRun>> list({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async => runs;
}

// A frozen clock, so the "This month" heading and both period ranges are the
// same strings on every machine and in every month. The digest records text.
final DateTime _clock = DateTime(2026, 7, 15);

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

List<PayrollRun> _runs() => [
  PayrollRun(
    id: 'r-cur',
    periodStart: _ymd(DateTime(_clock.year, _clock.month, 1)),
    periodEnd: _ymd(DateTime(_clock.year, _clock.month + 1, 0)),
    type: 'Monthly Payroll',
    status: 'draft',
    totals: const RunTotals(employeeCount: 12, netPayable: 512000),
  ),
  PayrollRun(
    id: 'r-prev',
    periodStart: _ymd(DateTime(_clock.year, _clock.month - 1, 1)),
    periodEnd: _ymd(DateTime(_clock.year, _clock.month, 0)),
    type: 'Monthly Payroll',
    status: 'paid',
    totals: const RunTotals(employeeCount: 12, netPayable: 498000),
  ),
];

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
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<PayrollRunApi>.value(value: _FakeRunApi(_runs())),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: HrmsClayScope(child: PayrollOverviewPage(now: _clock)),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump(); // fires the post-frame fetch
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

// (width, gutter, header inset, body inset). The header carries the gutter both
// sides, the body's top pad above the title and the body's section gap below it;
// the body repeats the gutter, opens at zero because the header already spent
// the top pad, and closes on the bottom pad.
const List<(double, double, EdgeInsets, EdgeInsets)> _bands =
    <(double, double, EdgeInsets, EdgeInsets)>[
      (
        320,
        16,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        390,
        16,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        599,
        16,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        600,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        700,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        834,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1000,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1023,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1024,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1280,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
    ];

void _pinView(WidgetTester t) {
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  t.view.devicePixelRatio = 1.0;
}

// The This-month card is drawn only by the loaded overview branch.
void _expectLoaded(WidgetTester t, double width, {String note = ''}) {
  expect(
    find.byKey(payrollOverviewThisMonthKey),
    findsOneWidget,
    reason: 'runs had not arrived at ${width.toInt()}px$note',
  );
}

void main() {
  testWidgets('Payroll overview — declared page gutter across ten widths', (
    t,
  ) async {
    _pinView(t);

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on — a first-failure loop
    // would die on 600 and never reach 700 or 1000, the two widths that tell
    // the contract's 600/1024 edges apart from the old 900 one.
    final problems = <String>[];

    for (final (width, _, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      final header = t
          .widget<Padding>(find.byKey(payrollOverviewHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t
          .widget<Padding>(find.byKey(payrollOverviewBodyKey))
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

  testWidgets('Payroll overview — the gutter the user sees, both edges', (
    t,
  ) async {
    _pinView(t);

    for (final (width, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      // Both blocks must span the rectangle AppShell gives the page. If the
      // ancestor inset is switched back on they are inset twice and this is
      // where it shows, at both edges.
      expectReachesRightEdge(t, payrollOverviewHeaderKey, width);
      expectReachesRightEdge(t, payrollOverviewBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll overview — no seam, no top pad, no lead-in spacer', (
    t,
  ) async {
    _pinView(t);

    for (final (width, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      final headerRect = t.getRect(find.byKey(payrollOverviewHeaderKey));
      final bodyRect = t.getRect(find.byKey(payrollOverviewBodyKey));

      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // The header block carries the body's top pad now, so the scroll view
      // must open flush: a pad of its own would double it, and no inset
      // assertion in this file could see that.
      final scroller = find.ancestor(
        of: find.byKey(payrollOverviewHeaderKey),
        matching: find.byType(ListView),
      );
      expect(scroller, findsOneWidget);
      expect(
        headerRect.top,
        t.getRect(scroller).top,
        reason:
            'the header starts below the top of its own scroll view at '
            '${width.toInt()}px, so the scroll view is padding the top a '
            'second time',
      );

      // The workspace tabs are the body's first row. The gap above them belongs
      // to the header block, so they must start exactly where the body block
      // starts — a lead-in spacer here would satisfy the seam check above and
      // still push every card down.
      final tabs = find
          .descendant(
            of: find.byKey(payrollOverviewBodyKey),
            matching: find.byType(AppButton),
          )
          .first;
      expect(
        t.getRect(tabs).top,
        bodyRect.top,
        reason: 'lead-in spacer above the workspace tabs at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll overview — the content sits at the gutter, not the block', (
    t,
  ) async {
    _pinView(t);

    for (final (width, gutter, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      final headerRect = t.getRect(find.byKey(payrollOverviewHeaderKey));
      final bodyRect = t.getRect(find.byKey(payrollOverviewBodyKey));

      // The badge is the leftmost thing the user sees in the header.
      final badge = find.descendant(
        of: find.byKey(payrollOverviewHeaderKey),
        matching: find.byType(AppNavIconBadge),
      );
      expect(badge, findsOneWidget);
      expect(
        t.getRect(badge).left,
        headerRect.left + gutter,
        reason: 'the page title block is not at the gutter @ ${width.toInt()}px',
      );

      // The first card under the tabs, both edges — a left-only check would
      // miss a right inset and vice versa.
      final card = t.getRect(find.byKey(payrollOverviewThisMonthKey));
      expect(
        card.left,
        bodyRect.left + gutter,
        reason: 'This-month card left @ ${width.toInt()}px',
      );
      expect(
        card.right,
        bodyRect.right - gutter,
        reason: 'This-month card right @ ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll overview — dark keeps the same geometry', (t) async {
    _pinView(t);

    for (final (width, _, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);
      _expectLoaded(t, width, note: ', dark');

      expect(
        t.widget<Padding>(find.byKey(payrollOverviewHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(payrollOverviewBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, payrollOverviewBodyKey, width);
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
  // them at once — every visible string and every keyed block, with the
  // rectangle it occupies — so a spacer, a top pad, an alignment or a content
  // shift shows up as a readable line in a diff instead of slipping through
  // green.
  //
  // It is deliberately blind to structure: a refactor that rewraps widgets
  // changes nothing here; moving what the user sees by a pixel changes exactly
  // one line.
  for (final double width in const <double>[390, 1280]) {
    testWidgets('Payroll overview — layout digest at ${width.toInt()}px', (
      t,
    ) async {
      _pinView(t);
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      // Non-vacuity: the digest of a spinner would be a perfectly stable file.
      _expectLoaded(t, width);

      expectLayoutDigest(t, 'payroll-overview-${width.toInt()}');
      expect(t.takeException(), isNull);
    });
  }
}
