import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/sla_breach_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/sla_breach_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/stat_grid.dart';

import 'support/rendered_gutter.dart';

// W6 body contract (`D-401`) — SLA breach `/app/reports/sla-breach`.
//
// The two page-level blocks carry `context.workforceHeaderPadding` and
// `context.workforceBodyPadding`, banded by `anvBandFor` on the contract's
// 320-599 / 600-1023 / 1024+ edges:
//
//   320, 390, 599                         -> header (16, 16, 16, 12)  body (16, 0, 16, 16)
//   600, 700, 834, 1000, 1023, 1024, 1280 -> header (28, 24, 28, 16)  body (28, 0, 28, 24)
//
// The padding edge that moves is 599 -> 600. 700 and 1000 are the decisive
// pair, because what this replaced banded on `Responsive`'s 900: the header read
// `context.pageHeaderPadding`, so a 700px window took a phone's 16/12/16/8 and a
// 1000px window took a desktop's 24/22/24/12 — two different answers on one
// band, neither of them the contract's. Under the contract both are the wide
// band and both read 28.
//
// Frames: Insight > SLA breach — Desktop `105:650` (DARK twin `107:3789`),
// Tablet `107:1788`, Mobile `107:2883` (DARK twin `107:4437`).
//
// WHY `expectReachesRightEdge` AND NOT `expectNoAncestorGutter`: nothing above
// this page caps its width. `AppShell`'s wide body insets the LEFT edge only
// (the collapsed rail), and the helper compares the block against the rectangle
// the shell gives the page, so both edges are pinned at once. A `.padding` read
// alone proves the getter was called, never what the user sees.
//
// The vertical seam is asserted too. The header block spends the contract's top
// pad and its closing gap; the body block opens at 0, so the two rects must
// MEET. A spacer reintroduced between them — or a top pad on the scroller —
// moves nothing that a `.padding` read can see.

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

class _FakeSlaApi extends SlaBreachApi {
  _FakeSlaApi(this.report) : super(_DummyClient());
  final SlaBreachReport report;

  @override
  Future<SlaBreachReport> fetch() async => report;
}

SlaBreachReport _report() => const SlaBreachReport(
  rows: [
    SlaBreachRow(
      customerId: 'c1',
      name: 'Rahul Verma',
      lifecycleStage: 'lead',
      agentName: 'Asha Rao',
      branchName: 'HQ Bengaluru',
      dwellMinutes: 3000,
      slaMinutes: 1440,
      overMinutes: 1560,
      alerted: true,
    ),
    SlaBreachRow(
      customerId: 'c2',
      name: 'Priya Shah',
      lifecycleStage: 'opportunity',
      agentName: 'Bal Singh',
      branchName: null,
      dwellMinutes: 5000,
      slaMinutes: 4320,
      overMinutes: 680,
      alerted: false,
    ),
  ],
  byStage: [
    SlaGroup(label: 'lead', count: 1, worstOverMinutes: 1560),
    SlaGroup(label: 'opportunity', count: 1, worstOverMinutes: 680),
  ],
  byBranch: [
    SlaGroup(label: 'HQ Bengaluru', count: 1, worstOverMinutes: 0),
    SlaGroup(label: 'No branch', count: 1, worstOverMinutes: 0),
  ],
  byAgent: [
    SlaGroup(label: 'Asha Rao', count: 1, worstOverMinutes: 1560),
    SlaGroup(label: 'Bal Singh', count: 1, worstOverMinutes: 680),
  ],
  total: 2,
  agentsAffected: 2,
  worstOverMinutes: 1560,
  capped: false,
);

AppState _adminState() {
  final s = AppState();
  s.setSession(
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
  return s;
}

Widget _wrap(SlaBreachApi api) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<SlaBreachApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: SlaBreachReportPage(api: api),
    ),
  );
}

// `tester.view` + both resets — never `setSurfaceSize`, which resizes the
// surface without telling the widget tree what width it is laid out at.
void _size(WidgetTester tester, double width, double height) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

// BrandLoadingView animates, so pumpAndSettle would never return.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

const _mobileHeader = EdgeInsets.fromLTRB(16, 16, 16, 12);
const _wideHeader = EdgeInsets.fromLTRB(28, 24, 28, 16);
const _mobileBody = EdgeInsets.fromLTRB(16, 0, 16, 16);
const _wideBody = EdgeInsets.fromLTRB(28, 0, 28, 24);

const _cases = <(double, EdgeInsets, EdgeInsets)>[
  (320, _mobileHeader, _mobileBody),
  (390, _mobileHeader, _mobileBody),
  (599, _mobileHeader, _mobileBody),
  (600, _wideHeader, _wideBody),
  (700, _wideHeader, _wideBody),
  (834, _wideHeader, _wideBody),
  (1000, _wideHeader, _wideBody),
  (1023, _wideHeader, _wideBody),
  (1024, _wideHeader, _wideBody),
  (1280, _wideHeader, _wideBody),
];

void main() {
  for (final (width, expectedHeader, expectedBody) in _cases) {
    testWidgets(
      'SLA breach blocks pad $expectedHeader / $expectedBody at ${width}px',
      (tester) async {
        _size(tester, width, 2400);
        await tester.pumpWidget(_wrap(_FakeSlaApi(_report())));
        await _settle(tester);

        // Non-vacuity, checked BEFORE anything is measured. Neither string can
        // come from a loading branch: until `_load` resolves the page body is a
        // bare BrandLoadingView with no KPI tiles, no lead rows and no keyed
        // body block at all.
        expect(
          find.text('Breaching'),
          findsOneWidget,
          reason: 'the KPI strip did not load at ${width}px',
        );
        expect(
          find.text('Rahul Verma'),
          findsOneWidget,
          reason: 'the breaching-leads list did not load at ${width}px',
        );

        // The keys really are on the page's two blocks — not on some other node
        // that happened to inherit them.
        expect(
          find.descendant(
            of: find.byKey(slaBreachHeaderKey),
            matching: find.text('Refresh'),
          ),
          findsOneWidget,
          reason:
              'the header block no longer wraps the action row at ${width}px',
        );
        // Checked before the descendant finder below, whose `.first` would
        // otherwise throw `Bad state: No element` and hide which block is gone.
        expect(
          find.byKey(slaBreachBodyKey),
          findsOneWidget,
          reason: 'the body block is not on screen at ${width}px',
        );
        final Finder scroller = find
            .descendant(
              of: find.byKey(slaBreachBodyKey),
              matching: find.byType(ListView),
            )
            .first;
        expect(
          scroller,
          findsOneWidget,
          reason: 'the body block no longer wraps the scroller at ${width}px',
        );

        // An ancestor gutter is invisible to a `.padding` read, so measure what
        // the blocks RENDER as too. Both must span the rectangle the shell gives
        // the page, left edge and right edge.
        expectReachesRightEdge(tester, slaBreachHeaderKey, width);
        expectReachesRightEdge(tester, slaBreachBodyKey, width);

        expect(
          tester
              .widget<Padding>(find.byKey(slaBreachHeaderKey))
              .padding
              .resolve(TextDirection.ltr),
          expectedHeader,
          reason: 'header block inset at ${width}px',
        );
        expect(
          tester
              .widget<Padding>(find.byKey(slaBreachBodyKey))
              .padding
              .resolve(TextDirection.ltr),
          expectedBody,
          reason: 'body block inset at ${width}px',
        );

        // VERTICAL. The header spends the top pad and the closing gap; the body
        // opens at 0, so the two rects MEET. A spacer put back between them
        // would move the page and pass every `.padding` read above.
        final Rect header = tester.getRect(find.byKey(slaBreachHeaderKey));
        final Rect body = tester.getRect(find.byKey(slaBreachBodyKey));
        expect(
          body.top,
          header.bottom,
          reason:
              'the body must start exactly where the header ends at ${width}px '
              '— nothing may sit in the seam',
        );

        // The block owns the gutter, so nothing INSIDE it may add a second one.
        // The scroller is the reference: the KPI strip must start at the
        // scroller's own left edge and at its top, not a further 24 across and
        // 12 down (the page's old const scroller inset).
        final Rect list = tester.getRect(scroller);
        final Rect stats = tester.getRect(find.byType(StatGrid));
        expect(
          list.top,
          body.top,
          reason:
              'the body block opens at 0, so its scroller starts at the block '
              'top at ${width}px',
        );
        expect(stats.left, list.left, reason: 'KPI strip left at ${width}px');
        expect(
          stats.right,
          list.right,
          reason: 'KPI strip right at ${width}px',
        );
        expect(stats.top, list.top, reason: 'KPI strip top at ${width}px');

        expect(tester.takeException(), isNull, reason: 'width $width');
      },
    );
  }
}
