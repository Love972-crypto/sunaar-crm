import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/data_export_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/dpdp_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// `/app/settings/data-export` — the shared W4/W5 body contract.
//
// PLAIN `//` ON PURPOSE. A `///` block here would bind as the dartdoc of the
// next declaration (`class _DummyClient`), silently documenting a test stub
// with the page's layout contract. Files in this programme have had to be swept
// for exactly that.
//
// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
// `Responsive` (edge 900). 700 and 1000 are in the width list precisely because
// they are the two widths where the two schemes disagree: the header used to
// take the app-wide header inset and the scrolling body a two-way narrow/wide
// switch (16 below 900, 24 above), so a 700px window got a phone's inset and a
// 1000px window a desktop's — both short of the 28 the contract asks. The only
// edge that moves the number now is 599 -> 600.
//
// Figma Data export Desktop `509:3457` / DARK `509:3615`. There is no tablet or
// mobile frame for this route (`frame-bands.json` lists only `d1280` and its
// dark twin), so the mobile row asserted below is the house convention — 16,
// what every other adopted screen spends there — and not a frame measurement.
// The widths are asserted anyway: the app really does render this route on a
// phone inside the nav shell.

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

class _FakeDpdpApi extends DpdpApi {
  _FakeDpdpApi() : super(_DummyClient());

  @override
  Future<List<TenantExport>> listExports() async => [
    TenantExport(
      id: 'export-1',
      status: 'completed',
      expired: false,
      requestedBy: 'admin-1',
      downloadUrl: 'https://example.test/export.zip',
      sizeBytes: 2 * 1024 * 1024,
      createdAt: DateTime(2026, 7, 17, 10, 30),
    ),
  ];
}

Widget _wrap() {
  final state = AppState()
    ..setSession(
      user: const AppUser(
        id: 'admin-1',
        tenantId: 'tenant-1',
        role: 'admin',
        name: 'Admin',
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
      Provider<DpdpApi>.value(value: _FakeDpdpApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: const DataExportPage(),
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
  // section gap below itself. The bottom is part of the same conversion: the
  // scroll view used to close on a flat 32 everywhere and now closes on the
  // contract's 24 / 16, which is why it is asserted here rather than assumed.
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

    await tester.pumpWidget(_wrap());
    // Entrance animations leave pending timers that fail at teardown; NEVER
    // pumpAndSettle here — `BrandLoadingView` carries a repeating animation.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: the loading branch of the page is a bare `BrandLoadingView`
    // and throws nothing, so prove the LOADED body is on screen before
    // measuring any geometry. Neither string can exist on the spinner — the
    // history card's title only exists in the loaded body, and the size label
    // is computed from the resolved export row.
    //
    // NOT the "Request export" button: `AppButton` collapses icon+label actions
    // to icon-only below 600px, so its label is a tooltip there and a text
    // finder would report "page not loaded" on all three phone widths.
    expect(
      find.text('Export history'),
      findsOneWidget,
      reason: 'history card missing at ${width}px — page not loaded',
    );
    expect(
      find.text('2.0 MB'),
      findsOneWidget,
      reason: 'export row missing at ${width}px — page not loaded',
    );
  }

  group('DataExportPage — workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(dataExportHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('DataExportPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(dataExportBodyKey)).padding,
          entry.padding,
          reason: 'export body gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The section gap between the request card and the history card was converted
  // along with the two gutters. On a phone it tightens 16 -> 12, a real
  // rendered change, and nothing else pins it — so it is asserted at every
  // width rather than reverted, because the contract is what the frame draws.
  group('DataExportPage — workforce section gap', () {
    for (final entry in expectedBodyPadding) {
      final double expectedGap = entry.width < 600 ? 12 : 16;
      testWidgets('section gap at ${entry.width}px is $expectedGap', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final Finder gap = find.byKey(dataExportSectionGapKey);
        expect(
          gap,
          findsOneWidget,
          reason: 'section gap must render at ${entry.width}px',
        );
        expect(
          tester.widget<SizedBox>(gap).height,
          expectedGap,
          reason: 'section gap at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
