import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/crm_settings_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';

import 'support/rendered_gutter.dart';

// `/app/crm-settings` — the shared workforce body contract (`D-401`).
//
// Figma: CRM configuration > CRM Settings Desktop `521:3792` / DARK `521:4051`
// (File 00 `bIRI07j8SI8A8AOzCxHGfg`, W5 page `97:2`, as audited 5 Sep 2026).
//
// THIS SCREEN HAS NO TABLET AND NO MOBILE FRAME. `G5-IMPLEMENTATION-MANIFEST`
// surface 55 lists `bandsDrawn` as Desktop 1280 and Desktop 1280 dark, nothing
// else. The tablet band takes the desktop number because the contract's tablet
// and desktop values are equal across this wave (28 / 24 / gap 16), and the
// mobile row — 16 across, 16 down, gap 12 — is the HOUSE CONVENTION every
// adopted screen uses at that band, not a frame measurement. It is asserted
// anyway rather than dropped: the route renders on a phone inside the nav
// shell, so the phone band has to resolve to something and that something has
// to be pinned.
//
// The page-level gutter is banded by `anvBandFor`, whose edges are 600 and
// 1024, NOT by `Responsive`, whose edge is 900. **700 and 1000 are the decisive
// widths**: the hub inherited `AttendanceContent`'s app-wide default, a two-way
// switch on that 900 edge spending 16 or 24, so a 700px window took a phone's
// 16 and a 1000px window a desktop's 24 — the contract asks 28 at both.
//
// A dedicated file on purpose: `test/crm_settings_legal_render_test.dart` is
// this page's behaviour/theming smoke and other agents may be editing it.

const _admin = AppUser(
  id: 'admin-1',
  tenantId: 'tenant-1',
  role: 'admin',
  name: 'Ada Admin',
  email: 'ada@example.com',
  isCrmUser: true,
);

Widget _wrap() {
  final appState = AppState()..updateCurrentUser(_admin);
  final api = ApiClient(appState);
  final notificationApi = NotificationApi(api);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      home: const CrmSettingsPage(),
    ),
  );
}

Finder _actionCard(String title) => find.byWidgetPredicate(
  (widget) => widget is AttendanceActionCard && widget.title == title,
  description: 'AttendanceActionCard titled "$title"',
);

void main() {
  // Tablet and desktop are deliberately IDENTICAL here (28 / 24 / 28 / 16); the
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

  // The gutter on both sides, 0 at the top (the header above already spent the
  // body's top pad) and the body's pad at the bottom.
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

  // One pump per width. Each width is its own test so a regression names every
  // width it breaks, not just the first one a loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Timed pumps — never pumpAndSettle; the shell's entrance transitions and
    // the nav rail's animated container leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity. This hub is stateless and has no fetch, so it cannot sit on
    // a spinner — but the SHELL can fail to hand it a body at all, and a page
    // that never built throws nothing. Prove the real content is mounted before
    // measuring anything: the page title is not enough on its own (the nav rail
    // carries the same words), so assert the hub's own tiles, including the
    // LAST one in the last section, which only exists once the whole column is
    // laid out.
    expect(
      _actionCard('Custom fields'),
      findsOneWidget,
      reason: 'first hub tile missing at ${width}px — page body not built',
    );
    expect(
      _actionCard('Device call sync'),
      findsOneWidget,
      reason: 'last hub tile missing at ${width}px — page body not built',
    );
    expect(
      find.byKey(crmSettingsHeaderKey),
      findsOneWidget,
      reason: 'header block missing at ${width}px',
    );
  }

  group('CrmSettingsPage — workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // `kAttendanceMaxWidth` is `double.infinity`, so nothing caps this page
        // and the keyed block is expected to reach the window's right edge.
        // That is what proves no ANCESTOR is adding a second gutter — without
        // it, dropping `horizontalPadding: 0` from `AttendanceContent` renders
        // 16 + 16 on a phone while the `.padding` assertion below still passes.
        expectReachesRightEdge(tester, crmSettingsHeaderKey, entry.width);
        expect(
          tester.widget<Padding>(find.byKey(crmSettingsHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CrmSettingsPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expectReachesRightEdge(tester, crmSettingsBodyKey, entry.width);

        // NOTHING MAY SIT BETWEEN THE HEADER AND THE BODY. The conversion
        // deleted a 16px spacer because the header's bottom pad is now the
        // section gap — but a verifier put that spacer back and every test here
        // stayed green: `headerTop == viewportTop` pins the TOP of the page and
        // says nothing about the gap BELOW the header. The page would have
        // rendered the gap plus 16 and the suite would not have seen it.
        expect(
          tester.getRect(find.byKey(crmSettingsBodyKey)).top,
          tester.getRect(find.byKey(crmSettingsHeaderKey)).bottom,
          reason:
              'the body must start exactly where the header block ends; a '
              'spacer between them would double the section gap the contract '
              'already spends',
        );
        expect(
          tester.widget<Padding>(find.byKey(crmSettingsBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CrmSettingsPage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body start at the same x at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(crmSettingsHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(crmSettingsBodyKey))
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

  // The conversion moved two values that are NOT inside the keyed gutters, so
  // they are pinned here too rather than left to drift:
  //
  //  * the scroll view used to open with a 12px top pad and close with a 32px
  //    tail. Both are gone — the header block owns the top pad and the body
  //    block owns the bottom one — so the `ListView` must now spend nothing. A
  //    stray inset here would stack on top of the contract's and no padding
  //    assertion above would see it.
  //  * the flat 16px spacer that used to sit between the header and the first
  //    section label is gone; that gap is now the header block's BOTTOM pad,
  //    which is `workforceGap` — 16 from 600px up but 12 on a phone. The header
  //    assertions above already pin the number; this group pins the fact that
  //    no separate spacer survives beside it.
  group('CrmSettingsPage — the scroll view spends nothing of its own', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('scroll padding at ${entry.width}px is zero', (tester) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<ListView>(find.byKey(crmSettingsScrollKey)).padding,
          EdgeInsets.zero,
          reason: 'scroll-view padding at ${entry.width}px',
        );

        // The header block is the FIRST thing in the scroll view, so its top
        // must coincide with the viewport's top. If a top pad ever comes back
        // this separates.
        final viewportTop = tester
            .getRect(find.byKey(crmSettingsScrollKey))
            .top;
        final headerTop = tester.getRect(find.byKey(crmSettingsHeaderKey)).top;
        expect(
          headerTop,
          viewportTop,
          reason:
              'the header block starts ${headerTop - viewportTop}px below the '
              'scroll view at ${entry.width}px, so something above it is '
              'spending vertical space the contract does not allow',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
