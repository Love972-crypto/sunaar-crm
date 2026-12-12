import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/agent_productivity_report_page.dart';
import 'package:anvatrix_crm/services/agent_productivity_api.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/report_export_button.dart';

import 'support/rendered_gutter.dart';

// NOTE: this rationale is deliberately written with `//`. A `///` block binds to
// the next declaration, so a file-level explanation would quietly become the
// dartdoc of `_DummyClient` below.
//
// D-401 — Agent productivity (/app/reports/agent-productivity) on the shared
// W4/W5/W6 body contract. Figma: Insight > Agent productivity Desktop 510:2247 /
// DARK 510:2393.
//
// The page-level gutter — the inset the header block and the scrolling body
// SHARE — is `context.workforceHeaderPadding` above and
// `context.workforceBodyPadding` below. Both are banded by `anvBandFor`, whose
// edges are 600 and 1024, so the one padding edge that moves is 599 -> 600:
//
//   320, 390, 599                           -> (16, 16, 16, 12) / (16, 0, 16, 16)
//   600, 700, 834, 1000, 1023, 1024, 1280   -> (28, 24, 28, 16) / (28, 0, 28, 24)
//
// 700 and 1000 are the decisive widths. Before this conversion the header took
// the app-wide compact header inset — a two-way switch on `Responsive`, whose
// only edge is 900 — and the body took a flat constant. So a 700px window was
// handed a phone's numbers and a 1000px window a desktop's, while the contract
// asks for one tablet answer across both. A test that only asserted 390 and 1280
// would have passed against the old code unchanged.
//
// THREE RECTANGLES, NOT ONE. The deepest hole this programme has found is that a
// band test can assert only the KEYED block — which is full-bleed 0..width by
// construction — and never look at where the content inside it actually sits. So
// each width is pinned three ways:
//
//  1. The DECLARED inset, read off the keyed `Padding` / `ListView`.
//  2. The BLOCK's rendered rectangle, via `expectReachesRightEdge`, which
//     compares both edges against the rectangle `AppShell` hands the page. This
//     is what sees an ANCESTOR adding a second gutter.
//  3. The CONTENT's rendered rectangle — the first KPI card, the caption row and
//     the export pill, measured against the block's own edges plus the gutter.
//     That is the number the user experiences, and nothing else in the suite
//     checks it: a block can be correct and still draw its children elsewhere.
//
// And vertically, the seam plus the rendered lead-in: `body.top == header.bottom`
// catches a spacer BETWEEN the blocks, and `firstCard.top == body.top` catches
// one put back INSIDE the body — which the seam alone cannot see.
//
// Non-vacuity is asserted INSIDE the loop from a real row's name and a KPI label.
// The loading branch draws a bare `BrandLoadingView` and the error branch an
// `EmptyState`; neither can produce either string, and on a compact window the
// header block does not exist at all until a report with rows has arrived.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

// The real notifications controller fires a dio poll and a periodic timer that
// would dangle in a backend-less widget test; the bell only needs a count here.
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeAgentProdApi extends AgentProductivityApi {
  _FakeAgentProdApi(this.report) : super(_DummyClient());
  final AgentProductivityReport report;

  @override
  Future<AgentProductivityReport> fetch({
    required String from,
    required String to,
  }) async => report;
}

AgentProductivityReport _report() => const AgentProductivityReport(
  rows: [
    AgentProdRow(
      agentId: 'a1',
      name: 'Asha Rao',
      branchName: 'HQ Bengaluru',
      meetingsBooked: 5,
      meetingsCompleted: 3,
      dealsClosed: 2,
      revenue: 150000,
    ),
    AgentProdRow(
      agentId: 'a2',
      name: 'Bal Singh',
      branchName: null,
      meetingsBooked: 1,
      meetingsCompleted: 0,
      dealsClosed: 0,
      revenue: 0,
    ),
  ],
  totals: AgentProdTotals(
    meetingsBooked: 6,
    meetingsCompleted: 3,
    dealsClosed: 2,
    revenue: 150000,
  ),
  hasDealValues: true,
  from: '2026-06-01',
  to: '2026-06-29',
);

Widget _wrap({bool dark = false}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final api = _FakeAgentProdApi(_report());
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<AgentProductivityApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: AgentProductivityReportPage(api: api),
    ),
  );
}

// Timed pumps, never pumpAndSettle: the shell's entrance transitions and the nav
// rail's animated container leave pending timers.
Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 120));
  }
}

// (width, header inset, body inset). The header carries the gutter both sides,
// the body's top pad above the actions and the body's section gap below them;
// the body repeats the gutter, opens at zero because the header already spent
// the top pad, and closes on the bottom pad.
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

// The horizontal gutter the CONTENT is expected to start at, stated as the
// contract's own number rather than re-read from the getter under test.
double _gutterX(double width) => width < 600 ? 16 : 28;

// The first KPI tile — the first thing the user sees under the header. Anchored
// by its label, not by tree order, so a reordered grid fails loudly instead of
// silently measuring a different card.
Finder get _firstKpiCard => find.ancestor(
  of: find.text('Deals closed'),
  matching: find.byType(AttendanceStatCard),
);

// The metric-definitions caption — a full-content-width row, so it pins the
// right-hand content edge as well as the left.
Finder get _captionRow => find
    .ancestor(
      of: find.textContaining('Booked = meetings set up in this period'),
      matching: find.byType(Row),
    )
    .first;

void _expectLoaded(WidgetTester t, double width, {String suffix = ''}) {
  expect(
    find.text('Asha Rao'),
    findsOneWidget,
    reason: 'rows had not arrived at ${width.toInt()}px$suffix',
  );
  expect(
    find.text('Deals closed'),
    findsOneWidget,
    reason: 'KPI grid not laid out at ${width.toInt()}px$suffix',
  );
}

void main() {
  testWidgets('Agent productivity — declared page gutter across ten widths', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on — a first-failure loop
    // would die on 600 and never reach 700 or 1000, the two widths that tell the
    // contract's 600/1024 edges apart from the old 900 one.
    final problems = <String>[];

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      final header = t
          .widget<Padding>(find.byKey(agentProductivityHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t
          .widget<ListView>(find.byKey(agentProductivityBodyKey))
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

  testWidgets('Agent productivity — the block spans the page area, both edges', (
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
      _expectLoaded(t, width);

      // Reading `.padding` proves the getter was CALLED, not that the user sees
      // that inset: an ancestor can add a second gutter no such assertion can
      // see. Nothing caps this page's width, so both blocks are expected to span
      // the rectangle AppShell hands the page exactly.
      expectReachesRightEdge(t, agentProductivityHeaderKey, width);
      expectReachesRightEdge(t, agentProductivityBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Agent productivity — the gutter the content actually sits at', (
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
      _expectLoaded(t, width);

      final gutter = _gutterX(width);
      final headerRect = t.getRect(find.byKey(agentProductivityHeaderKey));
      final bodyRect = t.getRect(find.byKey(agentProductivityBodyKey));

      // BODY CONTENT. Everything above measures blocks that are full-bleed by
      // construction; these two measure pixels the user can point at.
      expect(
        t.getRect(_firstKpiCard).left,
        bodyRect.left + gutter,
        reason:
            'the first KPI card starts at '
            '${t.getRect(_firstKpiCard).left} where the contract puts it at '
            '${bodyRect.left + gutter} at ${width.toInt()}px — the block is '
            'correct and the content inside it is not',
      );
      final caption = t.getRect(_captionRow);
      expect(
        caption.left,
        bodyRect.left + gutter,
        reason: 'caption left edge at ${width.toInt()}px',
      );
      expect(
        caption.right,
        bodyRect.right - gutter,
        reason:
            'the caption ends ${bodyRect.right - gutter - caption.right}px '
            'short of the content edge at ${width.toInt()}px',
      );

      // HEADER CONTENT. The header's action cluster is left-aligned in the Wrap
      // the page uses on a compact window and right-aligned in `PageHeaderRow`
      // above it — that switch is the page's own chrome branch (Responsive's
      // 900), independent of the gutter band, so the edge that must land on the
      // gutter differs with it. Either way it is the export pill's outer edge.
      final export = t.getRect(find.byType(ReportExportButton));
      if (width <= 900) {
        expect(
          export.left,
          headerRect.left + gutter,
          reason: 'compact export pill left edge at ${width.toInt()}px',
        );
      } else {
        expect(
          export.right,
          headerRect.right - gutter,
          reason: 'wide export pill right edge at ${width.toInt()}px',
        );
      }

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Agent productivity — the body meets the header with no seam', (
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
      _expectLoaded(t, width);

      final headerRect = t.getRect(find.byKey(agentProductivityHeaderKey));
      final bodyRect = t.getRect(find.byKey(agentProductivityBodyKey));

      // NOTHING MAY SIT BETWEEN THE HEADER AND THE BODY. The header block's
      // bottom pad IS the section gap the contract spends; a spacer between the
      // two would double it, and no `.padding` read anywhere in this file could
      // see that.
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header block at ${width.toInt()}px, so something in the seam is '
            'spending vertical space the contract does not allow',
      );

      // And a spacer put back INSIDE the body is invisible to the seam — a
      // verifier proved that by doing exactly this. The first KPI card must open
      // flush with the body block, because the body's top pad is zero.
      expect(
        t.getRect(_firstKpiCard).top,
        bodyRect.top,
        reason:
            'the first KPI card starts '
            '${t.getRect(_firstKpiCard).top - bodyRect.top}px below the body '
            'block at ${width.toInt()}px — a lead-in spacer, or a top pad the '
            'header already spent',
      );

      expect(
        headerRect.left,
        bodyRect.left,
        reason: 'header and body must share one left edge',
      );
      expect(
        headerRect.right,
        bodyRect.right,
        reason: 'header and body must share one right edge',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Agent productivity — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);
      _expectLoaded(t, width, suffix: ', dark');

      expect(
        t.widget<Padding>(find.byKey(agentProductivityHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<ListView>(find.byKey(agentProductivityBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, agentProductivityBodyKey, width);
      expect(
        t.getRect(_firstKpiCard).left,
        t.getRect(find.byKey(agentProductivityBodyKey)).left + _gutterX(width),
        reason: 'first KPI card left edge at ${width.toInt()}px, dark',
      );
      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });
}
