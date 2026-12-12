import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/pages/landing/sections/pricing_section.dart';

// D209 — the pricing-page ROI calculator: honest break-even math, no promised uplift.
// Default state = 10 seats × ₹999 = ₹9,990/mo; at a ₹15,000 avg deal that's 1 deal to
// break even. Then drive a slider and confirm the outputs recompute.

Widget _host() => const MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: RoiCalculator())),
);

void main() {
  testWidgets('renders with the honest default break-even', (t) async {
    t.view.physicalSize = const Size(760, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });

    await t.pumpWidget(_host());
    await t.pump();

    expect(find.text('Will it pay for itself?'), findsOneWidget);
    expect(find.text('10 users'), findsOneWidget); // default seats
    expect(find.text('₹9,990/mo'), findsOneWidget); // 10 × 999, Indian grouping
    // 9990 / 15000 → ceil = 1 deal
    expect(find.text('1 more deal/mo'), findsOneWidget);
    // the honesty disclaimer is present
    expect(find.textContaining('no revenue is promised'), findsOneWidget);
  });

  testWidgets('recomputes when team size changes', (t) async {
    t.view.physicalSize = const Size(760, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });

    await t.pumpWidget(_host());
    await t.pump();

    // Drag the FIRST slider (team size) fully right → 100 users → ₹99,900/mo.
    final firstSlider = find.byType(Slider).first;
    await t.drag(firstSlider, const Offset(600, 0));
    await t.pump();

    expect(find.text('100 users'), findsOneWidget);
    expect(
      find.text('₹99,900/mo'),
      findsOneWidget,
    ); // 100 × 999, Indian grouping
  });
}
