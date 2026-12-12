import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/facebook_connect_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/facebook_connect_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/meta_connection_widgets.dart';
import 'package:anvatrix_crm/widgets/page_header.dart';

import 'support/rendered_gutter.dart';

// NOTE: file-level rationale, deliberately written with `//` and not `///`.
// A `///` block binds to the NEXT declaration, so this explanation would
// silently become the dartdoc of `_DummyClient` below.
//
// Connect Facebook (/app/social/facebook-connect) and its Instagram twin
// (/app/social/instagram-connect) on the shared W4/W5 body contract. One page
// builds both routes, so both are swept here. The header block and the body
// under it share ONE page gutter, banded by `anvBandFor` at the contract's 600
// and 1024 edges:
//
//   320 / 390 / 599              -> gutter 16 across, 16 down, section gap 12
//   600 / 700 / 834 / 1000 /
//   1023 / 1024 / 1280           -> gutter 28 across, 24 down, section gap 16
//
// The padding edge that moves is 599 -> 600. 700 and 1000 are the decisive
// pair: the page used to pick its one page inset off a two-way switch on
// `Responsive`, whose boundary is 900 — so a 700px window got a phone's 12 and
// a 1000px window a desktop's 24, both wrong against edges of 600 and 1024.
// Those two widths are why this file sweeps ten widths instead of one phone and
// one desktop.
//
// WHAT ELSE MOVED. Two values changed beyond the keyed gutters, and both are
// asserted below rather than left to look after themselves:
//
//   1. The spacer that used to sit between the page header and the connection
//      identity card is gone — the header block's own bottom inset is now the
//      body's section gap. The last assertion in each case measures the
//      RENDERED distance between the header row and the identity card against
//      `_gap`, so a re-introduced spacer (or a dropped one) fails.
//   2. The bottom-nav clearance is deliberately NOT banded on the contract.
//      The bar is present under `useMobileNav` (<=900) and 900 is not a
//      contract edge, so the body's bottom inset is the contract's own bottom
//      pad plus 88 at 320-900 and plus 16 above it. At 700px that is 24 + 88
//      and at 1000px it is 24 + 16 — the pair that proves the gutter switch and
//      the chrome switch are computed independently.
//
// WHY BOTH HELPERS. Reading the keyed `Padding`'s `.padding` proves the
// contract getter was called; it cannot see an ancestor adding a second gutter.
// This page's shell insets only the LEFT edge (the 72px desktop rail) and
// applies no max-width cap, so `expectReachesRightEdge` is the applicable
// helper: if the keyed block still ends at the window's right edge, nothing
// above it is contributing a horizontal inset.
//
// Figma Connections > Connect Facebook — Desktop `524:4474` / DARK `524:4658`.
// This screen has a desktop frame and a dark twin but NO tablet or mobile
// frame, so the mobile row (16 / 16 / 12) is the house convention every other
// adopted body already uses rather than a frame-backed measurement. It is
// asserted, not skipped: the app genuinely renders both routes on a phone
// inside the nav shell.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

/// No-network notifications controller (the real one fires a dio poll + timer).
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeFbApi extends FacebookConnectApi {
  _FakeFbApi() : super(_DummyClient());

  static const _notConnected = FbConnection(
    connected: false,
    status: null,
    pageId: null,
    pageTokenSet: false,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    businessLoginConfigured: true,
    instagramBusinessLoginConfigured: true,
    instagram: FbInstagramConnection(
      connected: false,
      businessLoginConfigured: true,
      instagramBusinessLoginConfigured: true,
      facebookPageLoginConfigured: true,
    ),
  );

  @override
  Future<FbConnection> get() async => _notConnected;

  @override
  Future<FbConnection> getInstagram() => get();
}

Widget _wrap(Widget child) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'me',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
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
      Provider<FacebookConnectApi>.value(value: _FakeFbApi()),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );
}

// The contract's own numbers, spelled out rather than recomputed from the
// getters under test — a test that asks the code what it does can never fail.
bool _isMobileBand(double width) => width < 600;

double _gutterX(double width) => _isMobileBand(width) ? 16 : 28;
double _padY(double width) => _isMobileBand(width) ? 16 : 24;
double _gap(double width) => _isMobileBand(width) ? 12 : 16;

// Chrome, not contract: the bottom nav bar exists at/below 900, so the scroll
// body reserves room for it there. Mirrored from the page, banded on 900 and
// NOT on 600/1024, deliberately.
double _navClearance(double width) => width <= 900 ? 88 : 16;

EdgeInsets _expectedHeader(double width) => EdgeInsets.fromLTRB(
  _gutterX(width),
  _padY(width),
  _gutterX(width),
  _gap(width),
);

EdgeInsets _expectedBody(double width) => EdgeInsets.fromLTRB(
  _gutterX(width),
  0,
  _gutterX(width),
  _padY(width) + _navClearance(width),
);

const _widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];

void main() {
  for (final target in MetaConnectionTarget.values) {
    final channel = target == MetaConnectionTarget.instagram
        ? 'Instagram'
        : 'Facebook';
    // Copy that only exists once the connection status has loaded. The loading
    // branch of this page is a single centred BrandLoadingView captioned
    // "Loading connection..." and nothing else, so neither of these strings can
    // render on the spinner.
    final loadedMarker = target == MetaConnectionTarget.instagram
        ? 'Instagram Business Login'
        : 'Connect Facebook';

    for (final width in _widths) {
      testWidgets(
        'Connect $channel header and body share the contract gutter at '
        '${width.toInt()}px',
        (tester) async {
          tester.view.physicalSize = Size(width, 1600);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(_wrap(FacebookConnectPage(target: target)));

          var loaded = false;
          for (var i = 0; i < 8; i++) {
            await tester.pump(const Duration(milliseconds: 120));
            if (find.text(loadedMarker).evaluate().isNotEmpty) loaded = true;
          }
          expect(
            loaded,
            isTrue,
            reason:
                'Connect $channel never left its loading state at '
                '${width}px',
          );

          // Nothing above these blocks may add a horizontal inset — the shell
          // shifts only the left edge with its rail and caps no width here.
          expectReachesRightEdge(tester, facebookConnectHeaderKey, width);
          expectReachesRightEdge(tester, facebookConnectBodyKey, width);

          expect(
            tester
                .widget<Padding>(find.byKey(facebookConnectHeaderKey))
                .padding,
            _expectedHeader(width),
            reason: 'header gutter at ${width}px',
          );
          expect(
            tester.widget<Padding>(find.byKey(facebookConnectBodyKey)).padding,
            _expectedBody(width),
            reason: 'body gutter (plus bottom-nav clearance) at ${width}px',
          );

          // The removed spacer: the header block's bottom inset is now the only
          // thing between the header row and the first body section.
          final headerBottom = tester
              .getRect(find.byType(PageHeaderRow))
              .bottom;
          final identityTop = tester
              .getRect(find.byType(MetaConnectionIdentity))
              .top;
          expect(
            identityTop - headerBottom,
            _gap(width),
            reason: 'section gap under the header at ${width}px',
          );

          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
