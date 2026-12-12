import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/whatsapp_connect_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/whatsapp_connect_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/form_section.dart';

import 'support/rendered_gutter.dart';

// `/app/settings/whatsapp-connect` — the shared W4/W5 body contract.
//
// PLAIN `//` ON PURPOSE. A `///` block here would bind as the dartdoc of the
// next declaration (`class _DummyClient`), silently documenting a throwaway test
// stub with the page's layout contract.
//
// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
// `Responsive` (edge 900) and not by the page's own 980 comparison. 700 and 1000
// are in the width list precisely because they are where the schemes disagree:
// the page used to spend ONE flat inset on all four edges of its scroll view,
// picked by comparing the SHELL'S content width against 980 — so a 700px window
// took the narrow number (12) and a 1000px window took it too (content 928
// behind the 72px rail), where the contract asks for 28. The only edge that
// moves the gutter now is 599 -> 600.
//
// Figma Connections › WhatsApp Cloud API Desktop `524:4106` / DARK `524:4290`.
// There is NO tablet or mobile frame for this route — `frame-bands.json` lists
// only `d1280` and its dark twin — so the mobile row asserted below is the house
// convention (16, what every other adopted screen spends there), not a frame
// measurement. The phone widths are asserted anyway: the app really does render
// this route on a phone inside the nav shell.
//
// WHY `expectReachesRightEdge` AND NOT `expectNoAncestorGutter`: the page does
// carry a reading-width cap, but the conversion deliberately moved that cap
// INSIDE each keyed block. The keyed `Padding` is therefore the outermost box of
// the page body and must still touch the window's right edge at every width; the
// cap only narrows what sits within it. Reading the `Padding.padding` property
// alone would not notice an ancestor adding a second gutter, so both assertions
// run at every width.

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

class _FakeWaApi extends WhatsAppConnectApi {
  _FakeWaApi() : super(_DummyClient());

  @override
  Future<WaConnection> get() async => _notConnected;

  @override
  Future<WaConnectionHealth> health() async =>
      const WaConnectionHealth(ok: false, error: 'whatsapp_not_connected');
}

// Not connected on purpose: the disconnected page draws all three sections and
// asks Meta for nothing, so no width in the list races a live health check.
const _notConnected = WaConnection(
  connected: false,
  phoneNumberId: null,
  wabaId: null,
  accessTokenSet: false,
  webhookConfigured: false,
  webhookVerifyTokenSet: false,
  appSecretSet: false,
  webhookUrl: 'https://crmapi.test/v1/webhooks/whatsapp/cloud/t1',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: '1020276163723511',
  embeddedSignupConfigId: '1717802672672363',
  graphApiVersion: 'v26.0',
);

Widget _wrap() {
  final state = AppState()
    ..setSession(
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
      Provider<WhatsAppConnectApi>.value(value: _FakeWaApi()),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: const WhatsAppConnectPage(),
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

  // gutterX per band, padY at the bottom — fromLTRB(gutterX, 0, gutterX, padY).
  // The top is 0 because the header above already spent the body's top pad and
  // the section gap below itself. The BOTTOM is part of the same conversion: the
  // scroll view used to close on the same flat 12/24 it opened with, and now
  // closes on the contract's 16 / 24, which is why it is asserted here rather
  // than assumed.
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

  // One pump per width, with the loaded-page assertions every band shares. Each
  // width is its OWN test so a regression names every width it breaks, not just
  // the first one the loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Entrance animations leave pending timers that fail at teardown; NEVER
    // pumpAndSettle here — the loading branch is a `BrandLoadingView` and it
    // carries a repeating animation.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: the loading branch of this page is a bare `BrandLoadingView`
    // with the message 'Loading your WhatsApp connection...' and NO sections at
    // all, so prove the LOADED body is on screen before measuring any geometry.
    // Both strings are `FormSection` titles that cannot exist on the spinner.
    //
    // NOT a button label: `AppButton` collapses icon+label actions to icon-only
    // below 600px, so a text finder for 'Connect WhatsApp' would report "page
    // not loaded" on all three phone widths.
    expect(
      find.text('Self-serve setup'),
      findsOneWidget,
      reason: 'setup section missing at ${width}px — page not loaded',
    );
    expect(
      find.text('Readiness'),
      findsOneWidget,
      reason: 'readiness section missing at ${width}px — page not loaded',
    );
  }

  group('WhatsAppConnectPage — workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // What it RENDERS as first: no ancestor may add a second gutter.
        expectReachesRightEdge(
          tester,
          whatsappConnectHeaderKey,
          entry.width,
          reason:
              'the header block must span to the window edge at ${entry.width}px '
              '— the 1080 reading cap lives inside it, not above it',
        );
        expect(
          tester.widget<Padding>(find.byKey(whatsappConnectHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('WhatsAppConnectPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expectReachesRightEdge(
          tester,
          whatsappConnectBodyKey,
          entry.width,
          reason:
              'the body block must span to the window edge at ${entry.width}px '
              '— the 1080 reading cap lives inside it, not above it',
        );
        expect(
          tester.widget<Padding>(find.byKey(whatsappConnectBodyKey)).padding,
          entry.padding,
          reason: 'body gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The header-to-body gap was converted along with the two gutters: a flat
  // `SizedBox(height: 24)` between the title and the first section is gone and
  // the header's bottom pad owns it now — 16 from 600px up, 12 on a phone. That
  // is a real rendered change at EVERY width, so it is measured end to end
  // (title box bottom -> first section top) rather than inferred from the
  // padding property, which would not notice a spacer sneaking back in.
  group('WhatsAppConnectPage — header to first section gap', () {
    for (final entry in expectedHeaderPadding) {
      final double expectedGap = entry.width < 600 ? 12 : 16;
      testWidgets('header-to-section gap at ${entry.width}px is $expectedGap', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final Finder headerContent = find.byKey(
          whatsappConnectHeaderContentKey,
        );
        expect(
          headerContent,
          findsOneWidget,
          reason: 'header content box must render at ${entry.width}px',
        );
        final Finder firstSection = find.byType(FormSection).first;

        // THE HEADER CONTENT MUST START AT THE CONTENT COLUMN, not centre
        // itself. `width: double.infinity` on that box is load-bearing — the
        // page's own comment says so — yet deleting it left all forty tests
        // green while the title shrink-wrapped and centred in the middle of the
        // window (136..1216 collapsing to 525..827 at 1280). This group
        // measured the key vertically only, so nothing saw it.
        //
        // Only the LEFT edge is asserted, and that is deliberate rather than
        // lazy. Two richer invariants were tried and both are wrong here: the
        // sections lay out in a GRID above the desktop edge, so the first one is
        // half the column and its right edge says nothing; and the content box
        // sits inside a further inner cap, so it does not fill its padded block
        // either. The left edge is the one thing that must hold at every width —
        // and it is exactly what a shrink-wrapped, centred title breaks.
        expect(
          tester.getRect(headerContent).left,
          tester.getRect(firstSection).left,
          reason:
              'the title must start at the same x as the content below it; a '
              'shrink-wrapped title centres itself and stops sharing the gutter',
        );
        final double gap =
            tester.getRect(firstSection).top -
            tester.getRect(headerContent).bottom;
        expect(
          gap,
          expectedGap,
          reason:
              'rendered gap between the page title and the first section at '
              '${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
