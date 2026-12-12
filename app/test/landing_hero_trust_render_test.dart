import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/landing/landing_style.dart';
import 'package:anvatrix_crm/pages/landing/sections/hero_section.dart';

// Locks the public landing hero's TRUST MARKERS to what the product actually grants.
//
// The trial length was wrong here for a week: the hero advertised a "14-day free trial"
// while the backend grants SEVEN days, and only on Starter —
//   backend/src/routes/auth.js:1066  plan_key z.enum(['free','starter'])
//                                    "starter = 7-day trial; there is NO 'trial' plan code"
//   backend/src/mail.js:259          "Your 7-day trial is over"
//   backend/src/services/dunning.js:109
//                                    "When a 7-day trial lapses ... drops to the FREE plan"
// The only 14-day period in the product is the DUNNING GRACE on lapsed paid subscriptions,
// which is a different mechanism for people who already pay (D-045, D-307, D-310).
//
// It survived that long because nothing guarded it, while the signup wizard's equivalent
// copy WAS guarded (signup_wizard_render_test.dart:205,288) and stayed correct — so the app
// told a visitor fourteen days on the landing page and seven two clicks later. This test is
// the missing half, in the same spirit as landing_pricing_render_test: on a pre-auth page a
// wrong commercial claim is a customer-facing violation, not a copy nit.

Widget _wrap() => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(
    body: DecoratedBox(
      decoration: const BoxDecoration(gradient: LandingStyle.pageGradient),
      child: SingleChildScrollView(
        child: HeroSection(onPrimary: () {}, onSecondary: () {}),
      ),
    ),
  ),
);

void _size(WidgetTester tester, double w, double h) {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  setUp(
    () => VisibilityDetectorController.instance.updateInterval = Duration.zero,
  );

  testWidgets('trust markers state the REAL trial — 7 days, Starter only', (
    tester,
  ) async {
    _size(tester, 1280, 1600);
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600)); // let the reveal fire

    expect(find.text('7-day trial on Starter'), findsOneWidget);
    expect(find.text('No credit card'), findsOneWidget);
    expect(find.text('Made for India'), findsOneWidget);

    // The wrong figure must never come back, in any phrasing.
    expect(find.textContaining('14-day'), findsNothing);
    expect(find.textContaining('14 day'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the hero offers exactly two actions, and no demo booking', (
    tester,
  ) async {
    _size(tester, 1280, 1600);
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    // W7 §3: "The hero has exactly two actions: Start for free and Login."
    expect(find.text('Start for free'), findsOneWidget);
    expect(find.text('Login'), findsOneWidget);
    // D-045 removed a "Book a demo" action that exists nowhere in the product and has no route.
    expect(find.textContaining('demo'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('trust markers survive the mobile band without overflow', (
    tester,
  ) async {
    _size(tester, 390, 2200);
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('7-day trial on Starter'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
