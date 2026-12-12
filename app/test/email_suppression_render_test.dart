import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/email_suppression_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/email_suppression_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// Day 106 (T5) — admin "Bounced emails" page: lists the tenant's own bounced/complained addresses
// with a plain-language state chip, and restores one through a confirm dialog.
//
// Second half of this file: `/app/settings/email-suppression` on the shared W4/W5
// body contract (`D-401`). The page-level gutter is banded by `anvBandFor` (edges
// 600 and 1024), NOT by `Responsive` (edge 900). 700 and 1000 are in the width
// list precisely because that is where the two schemes disagree: the header used
// to take the app-wide header inset, which turns over at 900, so a 700px window
// was handed a phone's inset and a 1000px window a desktop's — neither of them
// the contract's number.
//
// Figma CRM configuration › Bounced emails Desktop `521:4578` / DARK `521:4712`.
// There is no tablet or mobile frame for this route (`frame-bands.json` lists
// only `d1280` and its dark twin), so the mobile row below is the house
// convention rather than frame-backed: the route does render on a phone inside
// the nav shell and every adopted screen spends 16 there.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeSuppressionApi extends EmailSuppressionApi {
  _FakeSuppressionApi(this._items) : super(_DummyClient());
  List<EmailSuppression> _items;
  final removed = <String>[];

  @override
  Future<List<EmailSuppression>> list() async => _items;

  @override
  Future<void> remove(String email) async {
    removed.add(email);
    _items = _items.where((e) => e.email != email).toList();
  }
}

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(EmailSuppressionApi api) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<EmailSuppressionApi>.value(value: api),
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
      home: EmailSuppressionPage(api: api),
    ),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
}

void main() {
  testWidgets('renders the suppressed addresses with kind-specific state chips', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeSuppressionApi([
      EmailSuppression(
        email: 'dead@example.com',
        kind: 'hard_bounce',
        lastEventAt: DateTime(2026, 6, 20),
      ),
      EmailSuppression(
        email: 'spammed@example.com',
        kind: 'complaint',
        lastEventAt: DateTime(2026, 6, 20),
      ),
    ]);
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    expect(find.text('dead@example.com'), findsOneWidget);
    expect(find.text('spammed@example.com'), findsOneWidget);
    // hard_bounce → ALL mail paused; complaint → marketing only. The chip copy distinguishes them.
    expect(find.text('All email paused'), findsOneWidget);
    expect(find.text('Marketing paused'), findsOneWidget);
  });

  testWidgets('shows the empty state when no addresses are suppressed', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_host(_FakeSuppressionApi([])));
    await tester.pumpAndSettle();
    expect(find.text('No bounced emails'), findsOneWidget);
  });

  testWidgets('Restore confirms, calls the API, and drops the row', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeSuppressionApi([
      EmailSuppression(
        email: 'dead@example.com',
        kind: 'hard_bounce',
        lastEventAt: DateTime(2026, 6, 20),
      ),
    ]);
    await tester.pumpWidget(_host(api));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    // Confirm dialog appears; confirm it.
    expect(find.text('Resume emails to this address?'), findsOneWidget);
    await tester.tap(find.text('Resume emails'));
    await tester.pumpAndSettle();

    expect(api.removed, ['dead@example.com']);
    expect(find.text('dead@example.com'), findsNothing);
    expect(find.text('No bounced emails'), findsOneWidget);
  });

  // ── W5 body contract (`D-401`) ────────────────────────────────────────────
  //
  // Tablet and desktop are deliberately IDENTICAL (28/24/28/16); the band edge
  // that moves the number is 599 -> 600.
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
  // body's top pad, so this block opens at 0. The bottom inset used to be a flat
  // 24 at every width; it is banded now, which is why it is asserted here.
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
  // width is its OWN test so a regression names every width it breaks rather
  // than only the first one a loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _host(
        _FakeSuppressionApi([
          EmailSuppression(
            email: 'dead@example.com',
            kind: 'hard_bounce',
            lastEventAt: DateTime(2026, 6, 20),
          ),
          EmailSuppression(
            email: 'spammed@example.com',
            kind: 'complaint',
            lastEventAt: DateTime(2026, 6, 20),
          ),
        ]),
      ),
    );
    // Timed pumps, never pumpAndSettle: BrandLoadingView carries a repeating
    // animation and the entrance transitions leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity INSIDE the pump helper: the loading branch renders
    // BrandLoadingView('Loading bounced emails…') and nothing else, so a page
    // still on its spinner throws no exception and would measure nothing. The
    // title is not enough — it is drawn on the spinner branch too. Assert rows
    // that can only exist once the fetch resolved.
    expect(
      find.text('dead@example.com'),
      findsOneWidget,
      reason: 'suppressed row missing at ${width}px — page not loaded',
    );
    expect(
      find.text('All email paused'),
      findsOneWidget,
      reason: 'hard-bounce chip missing at ${width}px — page not loaded',
    );
  }

  group('EmailSuppressionPage — W5 header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // Reading `.padding` alone proves only that the contract getter was
        // CALLED. An ancestor can add a second gutter that no such assertion
        // can see, so measure the rendered right edge first. This page has no
        // max-width cap above the header (AppShell's only horizontal inset is
        // the 72px desktop rail on the LEFT), so the block must reach the
        // window's right edge.
        expectReachesRightEdge(tester, emailSuppressionHeaderKey, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(emailSuppressionHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('EmailSuppressionPage — W5 body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expectReachesRightEdge(tester, emailSuppressionBodyKey, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(emailSuppressionBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        // The gutter moved OFF the scroll view and onto the keyed block, so the
        // ListView must contribute nothing. expectReachesRightEdge would catch
        // a horizontal inset reappearing here; this pins the vertical one too.
        expect(
          tester.widget<ListView>(find.byType(ListView)).padding,
          EdgeInsets.zero,
          reason: 'the scroll view owns no inset at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('EmailSuppressionPage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body start at the same x at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(emailSuppressionHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(emailSuppressionBodyKey))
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

  // The gutter conversion is not the only thing this change touched, so the
  // rest of it is asserted here rather than left to drift.
  //
  // Adding the widths above surfaced a PRE-EXISTING overflow inside the
  // suppressed-address card: the state chip is inflexible, so on a narrow card
  // the row is wider than the card and paints the stripe. It predates the
  // conversion and was worse before it (the body used to spend 24 a side rather
  // than 16, leaving the card 16px LESS room on a phone). The card now measures
  // its own width and gives the chip its own line below `Responsive.compact`,
  // which is a no-op at every width the desktop frame covers. These four cases
  // pin the guard on both sides of that edge: the card's inner width is the
  // window minus the nav rail, the page gutter, the card padding and its border,
  // so 600 -> 510 (stacked) and 700 -> 610 (inline).
  const stackedCardWidths = <double>[320, 600];
  const inlineCardWidths = <double>[700, 1280];

  group(
    'EmailSuppressionPage — the state chip can never overflow its card',
    () {
      for (final width in stackedCardWidths) {
        testWidgets('chip takes its own line on a narrow card at ${width}px', (
          tester,
        ) async {
          await pumpAt(tester, width);

          final address = tester.getRect(find.text('dead@example.com'));
          final chip = tester.getRect(find.text('All email paused'));

          expect(
            chip.top,
            greaterThanOrEqualTo(address.bottom),
            reason: 'the chip should sit BELOW the address at ${width}px',
          );
          expect(tester.takeException(), isNull);
        });
      }

      for (final width in inlineCardWidths) {
        testWidgets('chip stays beside the address at ${width}px', (
          tester,
        ) async {
          await pumpAt(tester, width);

          final address = tester.getRect(find.text('dead@example.com'));
          final chip = tester.getRect(find.text('All email paused'));

          expect(
            chip.left,
            greaterThan(address.right),
            reason:
                'the chip should sit to the RIGHT of the address at ${width}px',
          );
          expect(
            chip.top,
            lessThan(address.bottom),
            reason: 'the chip should share the address row at ${width}px',
          );
          expect(tester.takeException(), isNull);
        });
      }
    },
  );
}
