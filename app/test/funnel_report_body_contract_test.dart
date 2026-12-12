import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/funnel_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/funnel_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// NOTE: this rationale is deliberately written with `//`. A `///` block binds to
// the next declaration, so a file-level explanation would quietly become the
// dartdoc of `_DummyClient` below.
//
// D-401 — Funnel report (/app/reports/funnel) on the shared W4/W5/W6 body
// contract. Figma: Insight > Funnel Desktop 105:564 / DARK 107:3736, Tablet
// 107:1702, Mobile 107:2826 / DARK 107:4395.
//
// The page-level gutter — the inset the header block and the scrolling body
// SHARE — is `context.workforceHeaderPadding` above and
// `context.workforceBodyPadding` below. Both are banded by `anvBandFor`, whose
// edges are 600 and 1024, so the one padding edge that moves is 599 -> 600:
//
//   320, 390, 599                           -> (16, 16, 16, 12)
//   600, 700, 834, 1000, 1023, 1024, 1280   -> (28, 24, 28, 16)
//
// 700 and 1000 are the decisive widths. Before this conversion the header took
// the app-wide compact header inset — a two-way switch on `Responsive`, whose
// only edge is 900 — and the body took a flat constant. So a 700px window was
// handed a phone's numbers and a 1000px window a desktop's, while the contract
// asks for one tablet answer across both. A test that only asserted 390 and
// 1280 would have passed against the old code unchanged.
//
// A dedicated file on purpose: `test/funnel_report_render_test.dart` is this
// page's behaviour smoke (KPIs, steps, empty state, the compact date FAB) and
// is left to carry that.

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

class _FakeFunnelApi extends FunnelApi {
  _FakeFunnelApi(this.report) : super(_DummyClient());
  final FunnelReport report;

  @override
  Future<FunnelReport> fetch({
    required String from,
    required String to,
  }) async => report;
}

FunnelReport _report() => const FunnelReport(
  steps: [
    FunnelStep(
      name: 'Lead',
      stageType: 'open',
      reached: 100,
      pctOfTop: 100,
      stepConversion: null,
    ),
    FunnelStep(
      name: 'Opportunity',
      stageType: 'open',
      reached: 60,
      pctOfTop: 60,
      stepConversion: 60,
    ),
    FunnelStep(
      name: 'Customer',
      stageType: 'open',
      reached: 30,
      pctOfTop: 30,
      stepConversion: 50,
    ),
    FunnelStep(
      name: 'Won',
      stageType: 'won',
      reached: 18,
      pctOfTop: 18,
      stepConversion: 60,
    ),
  ],
  total: 100,
  won: 18,
  lost: 12,
  conversion: 18,
  wonValue: 250000,
  hasDealValues: true,
  from: '2026-04-01',
  to: '2026-06-29',
);

Widget _wrap() {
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
  final api = _FakeFunnelApi(_report());
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<FunnelApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: FunnelReportPage(api: api),
    ),
  );
}

// The contract's own numbers, spelled out rather than recomputed from the
// getters under test — a test that asks the code what it does can never fail.
const double _mobileGutterX = 16;
const double _mobilePadY = 16;
const double _mobileGap = 12;
const double _wideGutterX = 28;
const double _widePadY = 24;
const double _wideGap = 16;

const _headerInsets = <({double width, EdgeInsets padding})>[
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

// Same gutter left/right, nothing at the top (the header block above already
// spent the body's top pad), the body's own pad at the bottom.
const _bodyInsets = <({double width, EdgeInsets padding})>[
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

// The literals above, re-derived from the named constants, so a typo in one of
// the ten rows cannot quietly agree with itself.
EdgeInsets _expectedHeader(double width) => width < 600
    ? const EdgeInsets.fromLTRB(
        _mobileGutterX,
        _mobilePadY,
        _mobileGutterX,
        _mobileGap,
      )
    : const EdgeInsets.fromLTRB(
        _wideGutterX,
        _widePadY,
        _wideGutterX,
        _wideGap,
      );

EdgeInsets _expectedBody(double width) => width < 600
    ? const EdgeInsets.fromLTRB(_mobileGutterX, 0, _mobileGutterX, _mobilePadY)
    : const EdgeInsets.fromLTRB(_wideGutterX, 0, _wideGutterX, _widePadY);

void main() {
  // One pump per width, each width its own test, so a regression names every
  // width it breaks rather than only the first one a loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 1600);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Timed pumps, never pumpAndSettle: the shell's entrance transitions and the
    // nav rail's animated container leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity, before any geometry is read. The loading branch draws a bare
    // `BrandLoadingView` and the error branch an `EmptyState`; neither can
    // produce a KPI label or the Export pill, and the header block does not even
    // exist until a report with leads has arrived. So these three prove the page
    // is in the state whose gutters are being measured.
    expect(
      find.text('Total leads'),
      findsOneWidget,
      reason: 'page never left its loading state at ${width.toInt()}px',
    );
    expect(
      find.text('Conversion'),
      findsOneWidget,
      reason: 'KPI grid not laid out at ${width.toInt()}px',
    );
    expect(
      find.text('Export'),
      findsOneWidget,
      reason: 'header block not in its loaded form at ${width.toInt()}px',
    );
  }

  group('FunnelReportPage — header gutter', () {
    for (final entry in _headerInsets) {
      testWidgets('header inset at ${entry.width.toInt()}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // Reading `.padding` alone proves the getter was CALLED, not that the
        // user sees that inset: an ancestor can add a second gutter no such
        // assertion can see. This pins the block against the rectangle the shell
        // hands the page, both edges at once. Nothing caps this page's width, so
        // the block is expected to span that rectangle exactly.
        expectReachesRightEdge(tester, funnelReportHeaderKey, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(funnelReportHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width.toInt()}px',
        );
        expect(
          entry.padding,
          _expectedHeader(entry.width),
          reason: 'the expected row itself at ${entry.width.toInt()}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('FunnelReportPage — body gutter', () {
    for (final entry in _bodyInsets) {
      testWidgets(
        'body inset at ${entry.width.toInt()}px is ${entry.padding}',
        (tester) async {
          await pumpAt(tester, entry.width);

          expectReachesRightEdge(tester, funnelReportBodyKey, entry.width);

          expect(
            tester.widget<ListView>(find.byKey(funnelReportBodyKey)).padding,
            entry.padding,
            reason: 'body padding at ${entry.width.toInt()}px',
          );
          expect(
            entry.padding,
            _expectedBody(entry.width),
            reason: 'the expected row itself at ${entry.width.toInt()}px',
          );

          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('FunnelReportPage — the header/body seam', () {
    for (final entry in _headerInsets) {
      testWidgets('body starts where the header ends at ${entry.width.toInt()}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // NOTHING MAY SIT BETWEEN THE HEADER AND THE BODY. The header block's
        // bottom pad IS the section gap the contract spends; a spacer added
        // between the two would double it, and no `.padding` read anywhere in
        // this file could see that. A vertical regression of exactly this shape
        // survived a 40-test suite elsewhere in this programme.
        final header = tester.getRect(find.byKey(funnelReportHeaderKey));
        final body = tester.getRect(find.byKey(funnelReportBodyKey));
        expect(
          body.top,
          header.bottom,
          reason:
              'the body starts ${body.top - header.bottom}px below the header '
              'block at ${entry.width.toInt()}px, so something between them is '
              'spending vertical space the contract does not allow',
        );

        // And the header is the FIRST thing in the page area — no strip above it
        // beyond the shell chrome the shell itself owns.
        expect(
          header.left,
          body.left,
          reason: 'header and body must share one left edge',
        );
        expect(
          header.right,
          body.right,
          reason: 'header and body must share one right edge',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
