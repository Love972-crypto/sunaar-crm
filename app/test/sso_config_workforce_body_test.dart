import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/sso_config_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/sso_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// `/app/settings/sso` — the shared W4/W5 body contract.
//
// PLAIN `//` ON PURPOSE. A `///` block here would bind as the dartdoc of the
// next declaration (`class _DummyClient`), silently documenting a test stub
// with the page's layout contract. Eight files in this programme had to be
// swept for exactly that.
//
// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
// `Responsive` (edge 900). 700 and 1000 are in the width list precisely because
// they are the two widths where the two schemes disagree: the old code took the
// app-wide header inset for the title block and a two-way compact switch (16
// below 900, 24 above) for the scroll view, so a 700px window got a phone's
// inset and a 1000px window a desktop's — both short of the 28 the contract
// asks. The only edge that moves the number now is 599 -> 600.
//
// Figma SAML single sign-on Desktop `509:3035` / DARK `509:3246`. This screen
// has NO tablet and NO mobile frame, so the 320/390/599 row is the house
// convention (16) that every other adopted screen already uses, not a
// frame-backed measurement — the route does render on a phone inside the nav
// shell, so the band is asserted rather than skipped.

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

class _FakeSsoApi extends SsoApi {
  _FakeSsoApi() : super(_DummyClient());

  @override
  Future<SsoConfigResult> getConfig() async => SsoConfigResult(
    config: SsoConfig(
      enabled: false,
      defaultRole: 'user',
      jitCreate: true,
      allowedDomains: const ['acme.com'],
    ),
    sp: const SsoSpUrls(
      loginUrl: 'https://crmapi.anvatrix.org/v1/auth/sso/t1/login',
      acsUrl: 'https://crmapi.anvatrix.org/v1/auth/sso/t1/acs',
      metadataUrl: 'https://crmapi.anvatrix.org/v1/auth/sso/t1/metadata',
      entityId: 'urn:anvatrix:tenant:t1',
    ),
    roles: const ['manager', 'user'],
  );

  @override
  Future<SsoConfig> updateConfig(Map<String, dynamic> patch) async =>
      const SsoConfig(
        enabled: false,
        defaultRole: 'user',
        jitCreate: true,
        allowedDomains: [],
      );
}

Widget _wrap(SsoApi api) {
  final state = AppState()
    ..setSession(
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
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<SsoApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      home: SsoConfigPage(api: api),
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
  // The top is 0 because the header above already spent the top pad and the
  // section gap below itself.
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
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(_FakeSsoApi()));
    // Entrance animations leave pending timers that fail at teardown; NEVER
    // pumpAndSettle here — `BrandLoadingView` carries a repeating animation.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: the loading branch of `_body()` is a bare `BrandLoadingView`
    // and throws nothing, so prove the LOADED page is on screen before measuring
    // any geometry. Neither string can exist on the spinner: the Step 1 section
    // is built only once the SP URLs have resolved, and the ACS field label ships
    // with them.
    expect(
      find.text('Step 1 — give these to your IdP'),
      findsOneWidget,
      reason: 'SP card missing at ${width}px — page not loaded',
    );
    expect(
      find.text('ACS / Reply URL'),
      findsOneWidget,
      reason: 'ACS copy field missing at ${width}px — page not loaded',
    );
  }

  group('SsoConfigPage — workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(ssoConfigHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SsoConfigPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(ssoConfigBodyKey)).padding,
          entry.padding,
          reason: 'SSO body gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The section gap was converted along with the two gutters: it used to be a
  // flat 16 at every width and is now the banded 16/12, which tightens on every
  // phone. Nothing in the repo pinned it, so this group is that assertion — the
  // change is asserted, not reverted, because the contract is what the frame
  // draws. Gap 1 sits between the SP card and the IdP card and only exists while
  // the SP URLs are mounted; the fake always serves them, so all three render.
  group('SsoConfigPage — workforce section gap', () {
    for (final entry in expectedBodyPadding) {
      final double expectedGap = entry.width < 600 ? 12 : 16;
      testWidgets('section gap at ${entry.width}px is $expectedGap', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        for (var i = 0; i < 3; i++) {
          final Finder gap = find.byKey(ssoConfigSectionGapKey(i));
          expect(
            gap,
            findsOneWidget,
            reason: 'section gap $i must render at ${entry.width}px',
          );
          expect(
            tester.widget<SizedBox>(gap).height,
            expectedGap,
            reason: 'section gap $i at ${entry.width}px',
          );
        }

        expect(tester.takeException(), isNull);
      });
    }
  });
}
