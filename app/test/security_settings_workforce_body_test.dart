import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/security_settings_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/security_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// `/app/settings/security` — the shared W4/W5 body contract.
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
// inset and a 1000px window a desktop's — both short of the 28 the frames ask.
// The only edge that moves the number now is 599 -> 600.
//
// Figma Security & governance Desktop `3906:12274` / DARK `103:2392`,
// Tablet `101:1448`, Mobile `102:1973` / DARK `103:3381`.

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

class _FakeSecurityApi extends SecurityApi {
  _FakeSecurityApi() : super(_DummyClient());

  @override
  Future<SecurityConfig> getConfig() async => const SecurityConfig(
    ipAllowlist: ['203.0.113.0/24'],
    sessionTimeoutMinutes: 60,
    currentIp: '203.0.113.9',
  );

  @override
  Future<SecurityConfig> updateConfig({
    required List<String> ipAllowlist,
    required int? sessionTimeoutMinutes,
  }) async => SecurityConfig(
    ipAllowlist: ipAllowlist,
    sessionTimeoutMinutes: sessionTimeoutMinutes,
    currentIp: '203.0.113.9',
  );
}

Widget _wrap(SecurityApi api) {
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
      Provider<SecurityApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: SecuritySettingsPage(api: api),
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

    await tester.pumpWidget(_wrap(_FakeSecurityApi()));
    // Entrance animations leave pending timers that fail at teardown; NEVER
    // pumpAndSettle here — `BrandLoadingView` carries a repeating animation.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: the loading branch of `_body()` is a bare `BrandLoadingView`
    // and throws nothing, so prove the LOADED page is on screen before
    // measuring any geometry. Neither string can exist on the spinner: the
    // section title and the allowlist chip are both built from resolved config.
    expect(
      find.text('IP allowlist'),
      findsOneWidget,
      reason: 'allowlist card missing at ${width}px — page not loaded',
    );
    expect(
      find.text('203.0.113.0/24'),
      findsOneWidget,
      reason: 'allowlist entry chip missing at ${width}px — page not loaded',
    );
  }

  group('SecuritySettingsPage — workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(securitySettingsHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SecuritySettingsPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(securitySettingsBodyKey)).padding,
          entry.padding,
          reason: 'settings body gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The section gap was converted along with the two gutters, and a verifier
  // noted that nothing pinned it — on a phone it tightens 16 -> 12, a real
  // rendered change with no assertion behind it. This group is that assertion.
  group('SecuritySettingsPage — workforce section gap', () {
    for (final entry in expectedBodyPadding) {
      final double expectedGap = entry.width < 600 ? 12 : 16;
      testWidgets('section gap at ${entry.width}px is $expectedGap', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        for (var i = 0; i < 2; i++) {
          final Finder gap = find.byKey(securitySettingsSectionGapKey(i));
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
