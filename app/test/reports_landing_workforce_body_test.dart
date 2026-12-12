import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/reports_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';

import 'support/rendered_gutter.dart';

// `/app/reports` — the Insight > Reports landing on the shared W4/W5/W6 body
// contract (`D-401`).
//
// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
// `Responsive` (edge 900). 700 and 1000 are in the width list precisely because
// they are the widths where the two schemes disagree: the landing used to
// inherit `AttendanceContent`'s app-wide compact-vs-wide inset, so a 700px
// window took a phone's number and a 1000px window a desktop's, against a
// contract that asks for 28 at both.
//
// Figma Insight > Reports Desktop `105:234` / DARK `107:3565`, Tablet
// `107:1351`, Mobile `107:2612` / DARK `107:4286`: 28 across and 24 down at gap
// 16 on tablet+desktop, 16/16 at gap 12 on mobile.
//
// Two whole classes of regression have slipped past `.padding`-property reads in
// this programme, so this file pins the RENDERED rectangle on both axes:
//
//  * horizontally, `expectReachesRightEdge` compares each keyed block against
//    the rectangle `AppShell` hands the page, which catches an ancestor gutter
//    (dropping `horizontalPadding: 0` puts the legacy inset back and a
//    `.padding` read stays green);
//  * vertically, the seam `body.top == header.bottom`, the scroll view's own top
//    inset measured against the viewport, the header's rendered top pad and the
//    header-content-to-first-section gap. A spacer re-introduced ANYWHERE between
//    the title and the first section label moves the last of those.
//
// A dedicated file on purpose: `test/hr_reports_render_test.dart` is the shared
// Day-6 reports render suite and other agents may be editing it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

Widget _wrap() {
  final state = AppState()
    ..setSession(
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
      home: const ReportsPage(),
    ),
  );
}

void main() {
  // Tablet and desktop are deliberately IDENTICAL here (28/24/28/16); the band
  // edge that moves is 599 -> 600.
  const expectedHeaderPadding = <({double width, EdgeInsets padding})>[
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

  // gutterX per band, padY at the bottom — the header above already spent the
  // body's top pad, so this block opens at 0.
  const expectedBodyPadding = <({double width, EdgeInsets padding})>[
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

  // The page's own scroll view, found through the block it wraps so a nav
  // rail/bottom-bar scrollable can never be picked up by accident. Its rect IS
  // the viewport, so it is the honest reference for "does the scroll view add a
  // vertical inset of its own".
  Finder pageListView() => find
      .ancestor(of: find.byKey(reportsBodyKey), matching: find.byType(ListView))
      .first;

  Future<void> pumpAt(
    WidgetTester tester,
    double width, [
    double height = 1400,
  ]) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Timed pumps — never pumpAndSettle; the shell's entrance transitions and
    // the connectivity strip leave pending animations.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity. This landing is a StatelessWidget with no loading branch, so
    // the risk is the opposite one: measuring a screen that never built its
    // content. Assert BOTH section labels and the first and last card, which
    // only exist once the full grid laid out.
    expect(
      find.text('Reports'),
      findsWidgets,
      reason: 'page header missing at ${width}px',
    );
    expect(
      find.byType(AttendanceSectionLabel),
      findsNWidgets(2),
      reason: 'section labels missing at ${width}px',
    );
    expect(
      find.text('Attendance register'),
      findsOneWidget,
      reason: 'first report card missing at ${width}px',
    );
    expect(
      find.text('Overtime hours'),
      findsOneWidget,
      reason: 'last report card missing at ${width}px',
    );
  }

  group('ReportsPage — W6 workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // Rendered first: a `.padding` read alone cannot see an ancestor gutter.
        expectReachesRightEdge(tester, reportsHeaderKey, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(reportsHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportsPage — W6 workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // `AttendanceContent` defaults to the app-wide inset banded on 900. If
        // `horizontalPadding: 0` is dropped it layers back on top of the
        // contract's gutter and the `.padding` assertion below stays green.
        expectReachesRightEdge(tester, reportsBodyKey, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(reportsBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportsPage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body start at the same x at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(reportsHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(reportsBodyKey))
            .padding
            .resolve(TextDirection.ltr);

        expect(
          body.left,
          header.left,
          reason: 'left gutter at ${entry.width}px',
        );
        expect(
          body.right,
          header.right,
          reason: 'right gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportsPage — the rendered vertical rhythm', () {
    for (final entry in expectedHeaderPadding) {
      final width = entry.width;
      final padY = width < 600 ? 16.0 : 24.0;
      final gap = width < 600 ? 12.0 : 16.0;

      testWidgets('top pad, seam and section gap at ${width}px', (
        tester,
      ) async {
        await pumpAt(tester, width);

        final viewport = tester.getRect(pageListView());
        final headerBlock = tester.getRect(find.byKey(reportsHeaderKey));
        final bodyBlock = tester.getRect(find.byKey(reportsBodyKey));
        final title = tester.getRect(find.byType(AttendancePageHeader));
        final firstSection = tester.getRect(
          find.byType(AttendanceSectionLabel).first,
        );

        // 1. The scroll view spends no vertical pad of its own — the contract's
        //    top inset is the header block's, and nothing is added above it.
        expect(
          headerBlock.top,
          viewport.top,
          reason:
              'the header block starts ${headerBlock.top - viewport.top}px below '
              'the scroll viewport at ${width}px, so the scroll view is adding a '
              'top inset on top of the contract',
        );

        // 2. …and that block spends exactly the band's padY above the title.
        expect(
          title.top - headerBlock.top,
          padY,
          reason: 'rendered top inset above the page title at ${width}px',
        );

        // 3. The seam: header and body are flush. A spacer between the two
        //    blocks would open a gap here that no `.padding` read can see.
        expect(
          bodyBlock.top,
          headerBlock.bottom,
          reason: 'header/body seam at ${width}px',
        );

        // 4. The header's bottom pad IS the contract gap, and it is the ONLY
        //    thing between the title and the first section label — a spacer put
        //    back inside either block moves this number.
        expect(
          firstSection.top - title.bottom,
          gap,
          reason:
              'rendered gap between the page title and the first section label '
              'at ${width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportsPage — the scroll view spends no bottom pad either', () {
    // A bottom inset on the scroll view is invisible while the content is
    // shorter than the viewport, so force an overflow and scroll to the end:
    // there, the body block's bottom edge must BE the viewport's bottom edge.
    // The wide band lays the six cards out three-across, so it needs a shorter
    // window than the phone band before the content overflows at all.
    for (final entry in const <({double width, double height})>[
      (width: 390, height: 420),
      (width: 1280, height: 240),
    ]) {
      final width = entry.width;
      testWidgets('body ends at the viewport bottom at ${width}px', (
        tester,
      ) async {
        await pumpAt(tester, width, entry.height);

        final position = tester
            .state<ScrollableState>(
              find
                  .ancestor(
                    of: find.byKey(reportsBodyKey),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        expect(
          position.maxScrollExtent,
          greaterThan(0),
          reason:
              'the content must overflow at ${width}x${entry.height} or this '
              'test proves nothing about the scroll view\'s bottom inset',
        );
        position.jumpTo(position.maxScrollExtent);
        await tester.pump();

        expect(
          tester.getRect(find.byKey(reportsBodyKey)).bottom,
          tester.getRect(pageListView()).bottom,
          reason:
              'scrolled to the end, the body block stops short of the viewport '
              'bottom at ${width}px — the scroll view is carrying a bottom pad '
              'on top of the contract\'s',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
