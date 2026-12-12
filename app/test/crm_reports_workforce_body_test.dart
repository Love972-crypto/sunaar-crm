import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/pages/app/crm_reports_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';

import 'support/rendered_gutter.dart';

// `/app/reports/crm` — CrmReportsPage on the shared workforce body contract
// (`D-401`).
//
// Figma: Insight > Sales reports — Desktop `506:1657` / DARK `506:1800`. There
// is no tablet or mobile frame for this hub, so the phone row (16 / 16 / 12) is
// the house convention every other adopted body in the wave already uses rather
// than a frame-backed number. The route renders on a phone inside the nav shell,
// so the phone widths are asserted here, not skipped.
//
// Tablet and desktop carry the SAME numbers in this wave — 28 across, 24 down,
// gap 16 — so the padding edge that moves is 599 -> 600, and **700 and 1000 are
// the decisive widths**: the hub inherited `AttendanceContent`'s app-wide
// two-way switch, whose edge is `Responsive`'s 900, so a 700px window took a
// phone's inset and a 1000px window a desktop's where the contract asks 28 at
// both. `anvBandFor`'s edges are 600 and 1024. A test that skipped 700 and 1000
// could not tell the two schemes apart at all.
//
// Four things here are deliberately NOT `.padding` reads, because reading a
// `Padding`'s own `.padding` only proves the getter was called:
//
//  * `expectReachesRightEdge` pins BOTH horizontal edges of each block against
//    the rectangle `AppShell` hands the page. Dropping `horizontalPadding: 0`
//    from `AttendanceContent` would render 16 + 16 on a phone with every
//    `.padding` assertion still green — that has happened before.
//  * the CONTENT rectangle: the title block's and the first tile's rendered left
//    edge, measured both from the keyed block and from the shell's own page
//    rectangle. Everything INSIDE a keyed block is unmeasured by the two checks
//    above, so a page can satisfy them and still draw its content elsewhere.
//  * the seam, `body.top == header.bottom`, plus the rendered gap from the page
//    title down to the "Sales reports" eyebrow. A spacer put back INSIDE either
//    block is invisible to the seam alone.
//  * the scroll view's own inset, which must be zero. The list used to open with
//    a top pad and close with a tail; either would stack on the contract's and
//    no padding read above would notice.
//
// A dedicated file on purpose — other agents may be editing this page's
// behaviour smokes, and two tests that should agree drift when written twice.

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

Widget _wrap({bool dark = false}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Ada Admin',
      isCrmUser: true,
    ),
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
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: const CrmReportsPage(),
    ),
  );
}

void main() {
  // (width, header inset, body inset). Tablet and desktop are deliberately
  // IDENTICAL; the edge that moves is 599 -> 600.
  const bands = <({double width, EdgeInsets header, EdgeInsets body})>[
    (
      width: 320,
      header: EdgeInsets.fromLTRB(16, 16, 16, 12),
      body: EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    (
      width: 390,
      header: EdgeInsets.fromLTRB(16, 16, 16, 12),
      body: EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    (
      width: 599,
      header: EdgeInsets.fromLTRB(16, 16, 16, 12),
      body: EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    (
      width: 600,
      header: EdgeInsets.fromLTRB(28, 24, 28, 16),
      body: EdgeInsets.fromLTRB(28, 0, 28, 24),
    ),
    (
      width: 700,
      header: EdgeInsets.fromLTRB(28, 24, 28, 16),
      body: EdgeInsets.fromLTRB(28, 0, 28, 24),
    ),
    (
      width: 834,
      header: EdgeInsets.fromLTRB(28, 24, 28, 16),
      body: EdgeInsets.fromLTRB(28, 0, 28, 24),
    ),
    (
      width: 1000,
      header: EdgeInsets.fromLTRB(28, 24, 28, 16),
      body: EdgeInsets.fromLTRB(28, 0, 28, 24),
    ),
    (
      width: 1023,
      header: EdgeInsets.fromLTRB(28, 24, 28, 16),
      body: EdgeInsets.fromLTRB(28, 0, 28, 24),
    ),
    (
      width: 1024,
      header: EdgeInsets.fromLTRB(28, 24, 28, 16),
      body: EdgeInsets.fromLTRB(28, 0, 28, 24),
    ),
    (
      width: 1280,
      header: EdgeInsets.fromLTRB(28, 24, 28, 16),
      body: EdgeInsets.fromLTRB(28, 0, 28, 24),
    ),
  ];

  // One pump per width, always a fresh `pumpWidget` on a fresh tester: a second
  // `pumpWidget` in the same test would leave the first route on the navigator.
  Future<void> pumpAt(
    WidgetTester tester,
    double width, {
    bool dark = false,
  }) async {
    tester.view.physicalSize = Size(width, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(dark: dark));
    // Timed pumps — never pumpAndSettle; the shell's entrance transitions and
    // the nav rail's animated container leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity, from content the EMPTY branch cannot produce. This hub is
    // role-filtered: a session whose role matches no tile renders the eyebrow
    // and nothing else, and every geometry assertion below would then be
    // measuring a blank column. The keyed blocks themselves are attached
    // unconditionally and are therefore vacuous guards; a tile's own title is
    // not, and neither is the tile count.
    expect(
      find.text('Funnel'),
      findsOneWidget,
      reason: 'the first tile is missing at ${width}px — no cards rendered',
    );
    // Deliberately NOT 'Call report' or 'Source performance': both are also nav
    // labels, so a hit could come from the shell rather than from a tile.
    expect(
      find.text('Embed dashboards'),
      findsOneWidget,
      reason: 'a later tile is missing at ${width}px — the grid is truncated',
    );
    expect(
      find.byType(AttendanceActionCard),
      findsNWidgets(8),
      reason:
          'an admin sees all eight tiles; got a different count at ${width}px',
    );
  }

  group('CrmReportsPage — declared page gutter', () {
    for (final band in bands) {
      testWidgets('header inset at ${band.width}px is ${band.header}', (
        tester,
      ) async {
        await pumpAt(tester, band.width);
        expect(
          tester.widget<Padding>(find.byKey(crmReportsHeaderKey)).padding,
          band.header,
          reason: 'header padding at ${band.width}px',
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('body inset at ${band.width}px is ${band.body}', (
        tester,
      ) async {
        await pumpAt(tester, band.width);
        expect(
          tester.widget<Padding>(find.byKey(crmReportsBodyKey)).padding,
          band.body,
          reason: 'body padding at ${band.width}px',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CrmReportsPage — the block rectangle, both edges', () {
    for (final band in bands) {
      testWidgets('both blocks span the page rectangle at ${band.width}px', (
        tester,
      ) async {
        await pumpAt(tester, band.width);

        // `kAttendanceMaxWidth` is `double.infinity`, so nothing caps this hub
        // and each keyed block is expected to span the rectangle the shell
        // hands the page. That is what proves no ANCESTOR adds a second gutter
        // — on either side.
        expectReachesRightEdge(tester, crmReportsHeaderKey, band.width);
        expectReachesRightEdge(tester, crmReportsBodyKey, band.width);

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CrmReportsPage — the content rectangle the user actually sees', () {
    for (final band in bands) {
      testWidgets('rendered gutter at the title and the first tile, ${band.width}px', (
        tester,
      ) async {
        await pumpAt(tester, band.width);

        final page = tester.getRect(find.byKey(appShellBodyKey));
        final header = tester.getRect(find.byKey(crmReportsHeaderKey));
        final body = tester.getRect(find.byKey(crmReportsBodyKey));
        final title = tester.getRect(find.byKey(crmReportsTitleKey));
        final label = tester.getRect(find.byKey(crmReportsSectionLabelKey));
        final tile = tester.getRect(find.byType(AttendanceActionCard).first);
        final gutterX = band.header.left;

        // Against the keyed block: this is the assertion the programme was
        // missing. Everything above measures a full-bleed block or a declared
        // property; nothing measured where the content sits inside it.
        expect(
          title.left,
          header.left + gutterX,
          reason:
              'the page title renders at x=${title.left} where the header block '
              'starts at ${header.left} and the contract spends $gutterX at '
              '${band.width}px',
        );
        expect(
          label.left,
          body.left + gutterX,
          reason:
              'the "Sales reports" eyebrow renders at x=${label.left} where the '
              'body block starts at ${body.left} and the contract spends '
              '$gutterX at ${band.width}px',
        );
        expect(
          tile.left,
          body.left + gutterX,
          reason:
              'the first tile renders at x=${tile.left} where the body block '
              'starts at ${body.left} and the contract spends $gutterX at '
              '${band.width}px',
        );

        // And against the shell's own page rectangle, which folds the ancestor
        // check into the same number: this is the inset on screen.
        expect(
          title.left - page.left,
          gutterX,
          reason: 'rendered left gutter at the title, ${band.width}px',
        );
        expect(
          page.right - title.right,
          gutterX,
          reason: 'rendered right gutter at the title, ${band.width}px',
        );
        expect(
          tile.left - page.left,
          gutterX,
          reason: 'rendered left gutter at the first tile, ${band.width}px',
        );
        // The grid is a run of three from 720px of block width up, so the first
        // tile only reaches the right gutter while the run is a single column.
        if (tester.getRect(find.byType(AttendanceResponsiveRow).first).width <
            720) {
          expect(
            page.right - tile.right,
            gutterX,
            reason: 'rendered right gutter at the first tile, ${band.width}px',
          );
        }

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CrmReportsPage — the vertical contract', () {
    for (final band in bands) {
      testWidgets('seam, top pad and title-to-section gap at ${band.width}px', (
        tester,
      ) async {
        await pumpAt(tester, band.width);

        final viewport = tester.getRect(find.byKey(crmReportsScrollKey));
        final header = tester.getRect(find.byKey(crmReportsHeaderKey));
        final body = tester.getRect(find.byKey(crmReportsBodyKey));
        final title = tester.getRect(find.byKey(crmReportsTitleKey));
        final label = tester.getRect(find.byKey(crmReportsSectionLabelKey));
        final padTop = band.header.top;
        final gap = band.header.bottom;

        // NOTHING MAY SIT BETWEEN THE TWO BLOCKS. The conversion deleted the
        // flat spacer that used to separate the title from the eyebrow, because
        // the header block's bottom pad IS the section gap now. A padding read
        // cannot see that spacer come back; this can.
        expect(
          body.top,
          header.bottom,
          reason:
              'the body starts ${body.top - header.bottom}px below the header '
              'at ${band.width}px, so something sits in the seam that the '
              'declared insets cannot see',
        );

        // The contract's top pad, measured from the page's OWN viewport to the
        // title — so a scroll-view top inset stacking on the block's shows up.
        expect(
          header.top,
          viewport.top,
          reason:
              'the header block starts ${header.top - viewport.top}px below the '
              'scroll view at ${band.width}px',
        );
        expect(
          title.top - viewport.top,
          padTop,
          reason:
              'the title sits ${title.top - viewport.top}px below the page body '
              'at ${band.width}px where the contract spends $padTop',
        );

        // The RENDERED gap from the title to the first section. The header
        // block's bottom pad is the whole of it and the body opens flush, so a
        // spacer restored INSIDE either block doubles this while the seam above
        // stays green — which is exactly the hole a verifier proved.
        expect(
          label.top - title.bottom,
          gap,
          reason:
              'the gap from the page title to the "Sales reports" eyebrow '
              'renders as ${label.top - title.bottom} at ${band.width}px where '
              'the contract spends $gap',
        );
        expect(
          label.top,
          body.top,
          reason:
              'the body block opens flush, so the eyebrow must start at its top '
              'edge at ${band.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CrmReportsPage — the scroll view spends nothing of its own', () {
    for (final band in bands) {
      testWidgets('scroll padding at ${band.width}px is zero', (tester) async {
        await pumpAt(tester, band.width);

        expect(
          tester.widget<ListView>(find.byKey(crmReportsScrollKey)).padding,
          EdgeInsets.zero,
          reason: 'scroll-view padding at ${band.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The gap between the eyebrow and the first tile row, and between the tile
  // rows, is section-internal — not the page gutter — but the conversion made
  // both load-bearing by deleting the trailing run gap that used to follow the
  // LAST row. That trailing gap would now stack on the body block's bottom pad,
  // which nothing else here would see.
  group('CrmReportsPage — the grid inside the body block', () {
    for (final band in const <({double width, double bottomPad})>[
      (width: 390, bottomPad: 16),
      (width: 1024, bottomPad: 24),
    ]) {
      testWidgets('no trailing run gap under the last row at ${band.width}px', (
        tester,
      ) async {
        await pumpAt(tester, band.width);

        final body = tester.getRect(find.byKey(crmReportsBodyKey));
        final label = tester.getRect(find.byKey(crmReportsSectionLabelKey));
        final rows = find.byType(AttendanceResponsiveRow);
        final firstRow = tester.getRect(rows.first);
        final lastRow = tester.getRect(rows.last);

        expect(
          firstRow.top - label.bottom,
          8,
          reason:
              'the eyebrow-to-grid gap renders as '
              '${firstRow.top - label.bottom} at ${band.width}px',
        );
        expect(
          body.bottom - lastRow.bottom,
          band.bottomPad,
          reason:
              'the space under the last tile row renders as '
              '${body.bottom - lastRow.bottom} at ${band.width}px where the '
              'body block spends ${band.bottomPad}; a trailing run gap would '
              'stack on the contract bottom pad',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CrmReportsPage — dark keeps the same geometry', () {
    for (final band in bands) {
      testWidgets('dark insets and edges at ${band.width}px', (tester) async {
        await pumpAt(tester, band.width, dark: true);

        expect(
          tester.widget<Padding>(find.byKey(crmReportsHeaderKey)).padding,
          band.header,
          reason: 'header inset at ${band.width}px, dark',
        );
        expect(
          tester.widget<Padding>(find.byKey(crmReportsBodyKey)).padding,
          band.body,
          reason: 'body inset at ${band.width}px, dark',
        );
        expectReachesRightEdge(tester, crmReportsHeaderKey, band.width);
        expectReachesRightEdge(tester, crmReportsBodyKey, band.width);
        expect(
          tester.getRect(find.byKey(crmReportsBodyKey)).top,
          tester.getRect(find.byKey(crmReportsHeaderKey)).bottom,
          reason: 'seam at ${band.width}px, dark',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
