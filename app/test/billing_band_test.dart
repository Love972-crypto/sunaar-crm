import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/billing.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/pages/app/billing_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/billing_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_inline_notice.dart';

import 'support/layout_digest.dart';
import 'support/rendered_gutter.dart';

// W6 — Money > Billing & plans (/app/billing) on the measured body contract.
// Frames: Desktop 104:573 / DARK 107:3488, Tablet 107:1225, Mobile 107:2544 /
// DARK 107:4239.
//
// What this file pins, and why each assertion is here rather than implied:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive widths in this wave
//     because the scheme the contract replaces bands on 900; this page is a
//     sharper case still — its scroll view carried ONE flat symmetric inset (24
//     across, 32 down) at every width, so there was no band edge at all and a
//     phone was handed a desktop's gutter. Ten widths therefore catch both the
//     old flat number and any re-banding on 900.
//
//  2. The RENDERED rectangle, horizontally. Reading a Padding's own `.padding`
//     proves the getter was called; it cannot see an ancestor adding a second
//     inset. Below the 1120 content cap both blocks must span the rectangle
//     AppShell hands the page (`expectReachesRightEdge` pins BOTH edges). At
//     1280 the cap binds — the page area is 1208 — so the block cannot reach the
//     edge by construction; there the cap is pinned to be exactly 1120 wide and
//     CENTRED in the page area, which is what a left-only ancestor inset would
//     break. `expectNoAncestorGutter` then runs at every width so an inset
//     applied to one block and not the other is caught on both sides of the cap.
//
//  3. The RENDERED seam, vertically. A spacer between the title and the body
//     would be invisible to every assertion above, so the body block's top edge
//     is pinned to the header block's bottom edge. The body then opens with the
//     Meta-billing notice, and the gap above it belongs to the header block, so
//     the notice's top edge is pinned to the body block's top edge too — that is
//     what catches the lead-in spacer this conversion deleted being put back
//     INSIDE the body, where the seam check cannot see it.
//
//  4. The CONTENT the user actually sees. A full-bleed block is full-bleed by
//     construction, so an assertion on the block alone cannot see the title
//     moving inside it. The title's left and top are pinned against the header
//     block's own rectangle plus the contract's gutter and top pad, and the
//     notice's left against the body block's.
//
//  5. A LAYOUT DIGEST at a phone width and a desktop one — every visible string
//     and every keyed block with its rectangle. Each assertion above pins one
//     number and a screen has hundreds; this pins all of them at once.
//
// Non-vacuity is asserted INSIDE every loop from the Enterprise plan card, which
// only exists once the catalog has come back — the loading, error and empty
// branches cannot draw it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const List<BillingPlan> _plans = <BillingPlan>[
  BillingPlan(
    code: 'free',
    name: 'Free',
    priceMonthly: 0,
    priceYearly: 0,
    limits: {'max_users': 3, 'max_leads': 500},
    features: {},
  ),
  BillingPlan(
    code: 'starter',
    name: 'Starter',
    priceMonthly: 799,
    priceYearly: 7990,
    limits: {'max_users': 10, 'max_leads': 2000},
    features: {'whatsapp': true},
  ),
  BillingPlan(
    code: 'growth',
    name: 'Growth',
    priceMonthly: 999,
    priceYearly: 9990,
    limits: {'max_users': 50, 'max_leads': 20000},
    features: {'whatsapp': true, 'calls': true},
  ),
  BillingPlan(
    code: 'enterprise',
    name: 'Enterprise',
    priceMonthly: 1499,
    priceYearly: 14990,
    limits: {'max_users': null, 'max_leads': null},
    features: {
      'whatsapp': true,
      'calls': true,
      'ai_followups': true,
      'erp': true,
    },
  ),
];

class _FakeBillingApi extends BillingApi {
  _FakeBillingApi() : super(_DummyClient());

  @override
  Future<List<BillingPlan>> getPlans() async => _plans;

  @override
  Future<BillingSubscription?> getSubscription() async => null;
}

Widget _wrap() {
  final AppState appState = AppState();
  // Billing is admin-tier, and the shell's chrome is role-filtered: without a
  // session the bottom nav collapses to "Settings / More" and the digest would
  // bless a screen no admin ever sees.
  appState.setSession(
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
  final ApiClient api = ApiClient(appState);
  final NotificationApi notificationApi = NotificationApi(api);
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
      Provider<BillingApi>.value(value: _FakeBillingApi()),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const BillingPage()),
  );
}

// The catalog resolves on the first microtask drain; the staged entrance runs
// flutter_animate fades of 400ms behind delays of up to 180ms, so the screen is
// only at its final geometry after ~580ms. Pumping short of that would measure
// widgets mid-slide.
Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 700));
  await t.pump(const Duration(milliseconds: 700));
}

// The 1120 content cap, repeated here rather than imported so a change to it in
// the page is a red test and not a silently-tracking constant.
const double _contentMax = 1120;

// (width, header inset, body inset, gutterX, padY). The header carries the
// gutter both sides, the body's top pad above the title and the body's section
// gap below it; the body repeats the gutter, opens at zero because the header
// already spent the top pad, and closes on the bottom pad.
const List<(double, EdgeInsets, EdgeInsets, double, double)> _bands =
    <(double, EdgeInsets, EdgeInsets, double, double)>[
      (
        320,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        16,
      ),
      (
        390,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        16,
      ),
      (
        599,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        16,
      ),
      (
        600,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
      ),
      (
        700,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
      ),
      (
        834,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
      ),
      (
        1000,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
      ),
      (
        1023,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
      ),
      (
        1024,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
      ),
      (
        1280,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
      ),
    ];

void _expectCatalogRendered(WidgetTester t, double width, {String tag = ''}) {
  expect(
    find.text('Enterprise'),
    findsOneWidget,
    reason: 'the plan catalog had not rendered at ${width.toInt()}px$tag',
  );
}

void main() {
  testWidgets('Billing & plans — declared page gutter across ten widths', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on — a first-failure loop
    // would die on 320 and never reach 700 or 1000, the two widths that tell
    // the contract's 600/1024 edges apart from the old 900 one.
    final List<String> problems = <String>[];

    for (final (width, headerInset, bodyInset, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectCatalogRendered(t, width);

      final EdgeInsetsGeometry header = t
          .widget<Padding>(find.byKey(billingHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final EdgeInsetsGeometry body = t
          .widget<Padding>(find.byKey(billingBodyKey))
          .padding;
      if (body != bodyInset) {
        problems.add('body @ ${width.toInt()}: $body != $bodyInset');
      }

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }

    expect(
      problems,
      isEmpty,
      reason:
          'page gutter must be 16/16/16/12 + 16/0/16/16 below 600 and '
          '28/24/28/16 + 28/0/28/24 from 600 up, on all ten widths',
    );
  });

  testWidgets('Billing & plans — the gutter the user sees, both edges', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectCatalogRendered(t, width);

      final Rect area = t.getRect(find.byKey(appShellBodyKey));
      if (area.width <= _contentMax) {
        // No cap in play: both blocks must span the rectangle AppShell gives the
        // page. If a second gutter is added anywhere above them they are inset
        // twice and this is where it shows, at both edges.
        expectReachesRightEdge(t, billingHeaderKey, width);
        expectReachesRightEdge(t, billingBodyKey, width);
      } else {
        // The cap binds (page area 1208 at 1280). Spanning is not expected, so
        // pin the two things that are: the cap's width, and that it is centred —
        // an ancestor inset on one side only would move the block off centre
        // while leaving its width alone.
        for (final Key key in <Key>[billingHeaderKey, billingBodyKey]) {
          final Rect block = t.getRect(find.byKey(key));
          expect(
            block.width,
            _contentMax,
            reason: 'capped block width at ${width.toInt()}px',
          );
          expect(
            block.left - area.left,
            area.right - block.right,
            reason:
                'the capped block is ${block.left - area.left}px from the left '
                'of the page area and ${area.right - block.right}px from the '
                'right at ${width.toInt()}px, so an ancestor is adding a '
                'one-sided inset',
          );
        }
      }

      // Both sides of the cap: the body must start where the header starts. An
      // inset applied to one block and not the other survives every check above
      // at 1280.
      expectNoAncestorGutter(t, billingBodyKey, billingHeaderKey);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Billing & plans — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectCatalogRendered(t, width);

      final Rect headerRect = t.getRect(find.byKey(billingHeaderKey));
      final Rect bodyRect = t.getRect(find.byKey(billingBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // The body opens with the Meta-billing notice. The gap above it belongs to
      // the header block, so the notice must start exactly where the body block
      // starts — a lead-in spacer here would double the gap and nothing else in
      // this file except the digest would notice.
      expect(find.byType(AppInlineNotice), findsOneWidget);
      expect(
        t.getRect(find.byType(AppInlineNotice)).top,
        bodyRect.top,
        reason: 'lead-in spacer above the notice at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Billing & plans — the title and the notice sit on the gutter', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, gutterX, padY) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectCatalogRendered(t, width);

      final Rect headerRect = t.getRect(find.byKey(billingHeaderKey));
      final Rect bodyRect = t.getRect(find.byKey(billingBodyKey));

      // A block is full-bleed by construction, so its own rectangle cannot see
      // the title moving inside it. This can.
      final Rect title = t.getRect(find.text('Billing & plans'));
      expect(
        title.left,
        headerRect.left + gutterX,
        reason:
            'the title starts at x=${title.left} where the header block starts '
            'at x=${headerRect.left} plus a $gutterX gutter, at '
            '${width.toInt()}px',
      );
      expect(
        title.top,
        headerRect.top + padY,
        reason:
            'the title starts at y=${title.top} where the header block opens at '
            'y=${headerRect.top} plus a $padY top pad, at ${width.toInt()}px',
      );

      final Rect notice = t.getRect(find.byType(AppInlineNotice));
      expect(
        notice.left,
        bodyRect.left + gutterX,
        reason:
            'the first body element starts at x=${notice.left} where the body '
            'block starts at x=${bodyRect.left} plus a $gutterX gutter, at '
            '${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  // A TEXT SNAPSHOT OF THE WHOLE SCREEN, at a phone width and a desktop one.
  //
  // Every assertion above pins ONE number, and each exists because a verifier
  // proved the previous set could not see a real change. That race does not end:
  // a screen has hundreds of numbers and an assertion has one. This pins all of
  // them at once — every visible string and every keyed block, with the
  // rectangle it occupies — so a spacer, a top pad, an alignment or a content
  // shift shows up as a readable line in a diff instead of slipping through
  // green.
  //
  // It is deliberately blind to structure: a refactor that rewraps widgets
  // changes nothing here; moving what the user sees by a pixel changes exactly
  // one line.
  for (final double width in const <double>[390, 1280]) {
    testWidgets('Billing & plans — layout digest at ${width.toInt()}px', (
      t,
    ) async {
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);

      // Non-vacuity: the digest of a spinner would be a perfectly stable file.
      _expectCatalogRendered(t, width);

      expectLayoutDigest(t, 'billing-${width.toInt()}');
      expect(t.takeException(), isNull);
    });
  }
}
