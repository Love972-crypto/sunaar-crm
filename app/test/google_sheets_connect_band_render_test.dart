import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/google_sheets_connect_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/google_sheets_connect_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// `D-401` — GoogleSheetsConnectPage (`/app/social/google-sheets-connect`) adopts
// the shared workforce body: 28 across and 24 down on BOTH wide bands, 16/16 on
// a phone, with the header block's bottom carrying the body's section gap
// (16 / 12).
//
// Frames: Connections › Google Sheets — Desktop `524:4842` / DARK `524:5034`.
// There is NO tablet and NO mobile frame for this screen. The 600–1023 row
// therefore follows the desktop number the contract already bands for this
// wave, and the 320–599 row is the house convention every adopted screen uses
// rather than a number invented here — the route does render on a phone inside
// the nav shell, so that row cannot be dropped.
//
// The widths below are not decorative. Both of this page's states used to
// compute their gutter from `context.isCompact` — 16 or 24, banded on
// `Responsive`, whose edge is 900. The contract's edges are 600 and 1024, so
// **700 and 1000 are the decisive pair**: at 700 the old code handed a phone's
// inset and at 1000 a desktop's, where the contract asks 28 at both. Drop 700
// and 1000 and this test can no longer tell a 900-boundary regression from the
// real thing.
//
// Reading the keyed `Padding`'s own `.padding` is NOT enough on its own — it
// proves the contract getter was called, not that the page renders at that
// inset, because an ancestor can add a second gutter no such assertion can see.
// Neither keyed block sits inside a max-width cap here (`AppShell` insets the
// page on the LEFT only, by the collapsed rail), so `expectReachesRightEdge` is
// the applicable helper at every width and it runs beside every `.padding`
// assertion below.
//
// This file is page-dedicated ON PURPOSE.
// `test/google_sheets_connect_render_test.dart` is the screen's functional
// smoke (cards, search, editor dialog) and is shared ground in a wave where six
// agents are editing at once; the band group lives here so neither file has to
// be merged by two owners.
//
// THE 320w FIXTURE IS NOT THE DEFAULT SHEET, ON PURPOSE. A sheet card that
// carries BOTH the "Default" pill and its status pill overflows its title row
// by 55.5px at 320w: the row gets 146px, the flexible title collapses to 0 and
// the two dense pills measure 92.8px EACH. That 92.8 is a measuring artifact of
// the widget-test font, whose every glyph is a square of the font size — both
// labels are seven characters, so both measure 7 x 11 + padding + border
// regardless of their letters; a real proportional face draws them near 57px
// and the same row fits. It is ALSO not this adoption's doing: the mobile band
// spends 16px here before and after, so the card is exactly as wide as it was.
// The fixture drops the second pill so the 320w row measures what the page
// actually pads, and the Default pill keeps its coverage at 390w and 1280w in
// the functional file. Fixing the row itself (a flexible pill, or wrapping the
// cluster) moves where a long title ellipsizes on the desktop frame, so it
// wants a framed decision rather than a drive-by here.
class _FakeGsApi extends GoogleSheetsConnectApi {
  _FakeGsApi(super.client, {required this.connection});

  final GsConnection connection;

  @override
  Future<GsConnection> get() async => connection;
}

const AppUser _superAdmin = AppUser(
  id: 'u1',
  tenantId: 't1',
  role: 'super_admin',
  name: 'Owner',
  isCrmUser: true,
);

const GsConnection _notConnected = GsConnection(
  connected: false,
  status: null,
  accountEmail: null,
  googleConfigured: true,
  notMigrated: false,
  pollIntervalSeconds: 300,
  bindings: [],
);

GsConnection _connected() => GsConnection(
  connected: true,
  status: 'active',
  accountEmail: 'admin@anvatrix.org',
  googleConfigured: true,
  notMigrated: false,
  pollIntervalSeconds: 300,
  outboundAvailable: true,
  bindings: [
    GsBinding(
      id: 'b1',
      spreadsheetId: 'sid_b1',
      spreadsheetUrl: 'https://docs.google.com/spreadsheets/d/sid_b1/edit',
      spreadsheetTitle: 'Leads',
      // NOT the default sheet, and that is deliberate — see the note at the
      // bottom of this file's header block about the 320w card title row.
      isDefault: false,
      columnCount: 5,
      sheetTitle: 'Sheet1',
      headerRow: 1,
      columnMap: const {'Name': 'name', 'Phone': 'phone'},
      status: 'active',
      lastRowsRead: 248,
      lastSyncedAt: DateTime.now().subtract(const Duration(minutes: 4)),
    ),
  ],
);

Widget _host(GsConnection connection) {
  final AppState appState = AppState()..updateCurrentUser(_superAdmin);
  final ApiClient api = ApiClient(appState);
  final NotificationApi notificationApi = NotificationApi(api);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      Provider<GoogleSheetsConnectApi>(
        create: (_) => _FakeGsApi(api, connection: connection),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: const GoogleSheetsConnectPage(),
    ),
  );
}

typedef _Band = ({double width, EdgeInsets expected});

const List<_Band> _bands = <_Band>[
  (width: 320, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 390, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 599, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 600, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 700, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 834, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1000, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1023, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1024, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1280, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('D-401 Google Sheets connect pads the workforce body', () {
    for (final _Band band in _bands) {
      final double width = band.width;
      final EdgeInsets expected = band.expected;
      // The body opens at 0 — the header above it already spent the top pad —
      // and closes with the body's own bottom pad, which is the header's TOP
      // value, not its bottom (that one is the section gap).
      final EdgeInsets expectedBody = EdgeInsets.fromLTRB(
        expected.left,
        0,
        expected.right,
        expected.top,
      );

      testWidgets('connected: header + sheet panel pad $expected at '
          '${width.toInt()}w', (tester) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host(_connected()));
        // The page opens on BrandLoadingView, which animates forever, so
        // pumpAndSettle would never return; the fake `get()` needs a few frames
        // to land and lay out.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner carries NEITHER keyed
        // Padding, and `find.byKey` on nothing would make every geometry
        // expectation below vacuous. The loading branch renders only a
        // BrandLoadingView reading "Loading your Google Sheets connection...",
        // so neither the page title nor a sheet card can exist on it.
        expect(
          find.descendant(
            of: find.byKey(googleSheetsConnectHeaderKey),
            matching: find.text('Connect Google Sheets'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        expect(
          find.descendant(
            of: find.byKey(googleSheetsConnectBodyKey),
            matching: find.text('Leads — Sheet1'),
          ),
          findsOneWidget,
          reason: 'no connected-sheet card rendered at ${width.toInt()}w',
        );

        // Rendered inset first: prove no ancestor is adding a second gutter,
        // which is the one thing a `.padding` read cannot see.
        expectReachesRightEdge(tester, googleSheetsConnectHeaderKey, width);
        expectReachesRightEdge(tester, googleSheetsConnectBodyKey, width);

        expect(
          tester
              .widget<Padding>(find.byKey(googleSheetsConnectHeaderKey))
              .padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the two-way switch this replaced turns over at 900, not at '
              '600/1024 — so it shows up at 700 and 1000 first.',
        );
        expect(
          tester
              .widget<Padding>(find.byKey(googleSheetsConnectBodyKey))
              .padding,
          expectedBody,
          reason:
              'the connected-sheets panel must share the header gutter at '
              '${width.toInt()}w',
        );

        // The contract's promise is that the two blocks start at the SAME x
        // and that the space between them is the header's bottom pad alone —
        // no leftover spacer, no second gutter.
        final Rect header = tester.getRect(
          find.byKey(googleSheetsConnectHeaderKey),
        );
        final Rect body = tester.getRect(
          find.byKey(googleSheetsConnectBodyKey),
        );
        expect(
          body.left,
          header.left,
          reason:
              'the sheet panel starts ${body.left - header.left}px off the '
              'header x at ${width.toInt()}w',
        );
        expect(
          body.top,
          header.bottom,
          reason:
              'a ${body.top - header.bottom}px spacer survives between the '
              'header block and the sheet panel at ${width.toInt()}w; the gap '
              'belongs to workforceHeaderPadding.bottom',
        );

        expect(tester.takeException(), isNull);
      });

      testWidgets('not connected: header + connect canvas pad $expected at '
          '${width.toInt()}w', (tester) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host(_notConnected));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity, same reasoning: the status banner copy lives inside the
        // Connect panel and cannot render while the spinner is up.
        expect(
          find.descendant(
            of: find.byKey(googleSheetsConnectHeaderKey),
            matching: find.text('Connect Google Sheets'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        expect(
          find.descendant(
            of: find.byKey(googleSheetsConnectBodyKey),
            matching: find.textContaining('Not connected yet'),
          ),
          findsOneWidget,
          reason: 'the Connect panel did not render at ${width.toInt()}w',
        );

        expectReachesRightEdge(tester, googleSheetsConnectHeaderKey, width);
        expectReachesRightEdge(tester, googleSheetsConnectBodyKey, width);

        expect(
          tester
              .widget<Padding>(find.byKey(googleSheetsConnectHeaderKey))
              .padding,
          expected,
          reason:
              'the not-connected canvas must band on 600/1024 too at '
              '${width.toInt()}w, not on 900',
        );
        expect(
          tester
              .widget<Padding>(find.byKey(googleSheetsConnectBodyKey))
              .padding,
          expectedBody,
          reason:
              'the Connect / How-it-works canvas must share the header gutter '
              'at ${width.toInt()}w',
        );

        final Rect header = tester.getRect(
          find.byKey(googleSheetsConnectHeaderKey),
        );
        final Rect body = tester.getRect(
          find.byKey(googleSheetsConnectBodyKey),
        );
        expect(
          body.left,
          header.left,
          reason:
              'the connect canvas starts ${body.left - header.left}px off the '
              'header x at ${width.toInt()}w',
        );
        // This one is load-bearing beyond the gutters: adopting the contract
        // DELETED the hand-placed 16px spacer that used to sit between the page
        // header and the panels. If it ever comes back the two blocks stop
        // touching and the real gap becomes 16 + the header's own bottom pad.
        expect(
          body.top,
          header.bottom,
          reason:
              'a ${body.top - header.bottom}px spacer survives between the '
              'header block and the connect canvas at ${width.toInt()}w; the '
              'gap belongs to workforceHeaderPadding.bottom',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
