import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/landing/landing_style.dart';
import 'package:anvatrix_crm/pages/landing/sections/pricing_section.dart';

// Locks the public landing pricing to the 4 REAL, transparent plans — NO "Custom",
// NO "Contact sales" — and guards against overflow across widths (the marketing page
// is pre-auth, so a wrong price/CTA here is a customer-facing violation).

Widget _wrap() => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(
    body: DecoratedBox(
      decoration: const BoxDecoration(gradient: LandingStyle.pageGradient),
      child: SingleChildScrollView(child: PricingSection(onGetStarted: () {})),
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

  testWidgets(
    'shows the 4 real transparent plans — no Custom / Contact sales',
    (tester) async {
      _size(tester, 1280, 1200);
      await tester.pumpWidget(_wrap());
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 600),
      ); // let Reveal fire; avoid pumpAndSettle hang

      expect(find.text('Free'), findsOneWidget);
      expect(find.text('Starter'), findsOneWidget);
      expect(find.text('Growth'), findsOneWidget);
      expect(find.text('Enterprise'), findsOneWidget);
      // Prices match the backend catalog exactly.
      expect(find.text('₹0'), findsOneWidget);
      expect(find.text('₹799'), findsOneWidget);
      expect(find.text('₹999'), findsOneWidget);
      expect(find.text('₹1,499'), findsOneWidget);
      // The forbidden pattern must be GONE.
      expect(find.text('Custom'), findsNothing);
      expect(find.text('Contact sales'), findsNothing);
      expect(find.text('₹2,499'), findsNothing); // the old wrong Growth price
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('no overflow at the 2x2 width (700px)', (tester) async {
    _size(tester, 700, 1600);
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump(
      const Duration(milliseconds: 600),
    ); // let Reveal fire; avoid pumpAndSettle hang
    expect(find.text('Enterprise'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no overflow at phone width (390px)', (tester) async {
    _size(tester, 390, 2600);
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump(
      const Duration(milliseconds: 600),
    ); // let Reveal fire; avoid pumpAndSettle hang
    expect(find.text('Enterprise'), findsOneWidget);
    expect(find.text('₹1,499'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
