import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/pages/landing/landing_style.dart';
import 'package:anvatrix_crm/widgets/login_hero_view.dart';

// Constellation login hero — renders + animates with no overflow/exception at
// wide and narrow sizes, on the real page gradient. Timed pump()s (never
// pumpAndSettle — the field ticks forever, like the app's other animations).

Widget _wrap() => MaterialApp(
      home: Scaffold(
        backgroundColor: LandingStyle.bgBottom,
        body: DecoratedBox(
          decoration: const BoxDecoration(gradient: LandingStyle.pageGradient),
          child: SizedBox.expand(child: loginHeroView()),
        ),
      ),
    );

void _useSize(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('renders + animates without error (wide then narrow)', (t) async {
    _useSize(t, 1280, 720);
    await t.pumpWidget(_wrap());
    await t.pump(); // first frame
    await t.pump(const Duration(milliseconds: 600)); // advance the ticker

    expect(find.byType(LoginHeroView), findsOneWidget);
    expect(t.takeException(), isNull);

    // The field is normalised, so a resize must never throw.
    _useSize(t, 480, 800);
    await t.pump(const Duration(milliseconds: 300));
    expect(t.takeException(), isNull);
  });
}
