import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/widgets/brand_logo.dart';

/// Regression guard for the "logo looks blurry" fix: the in-app brand mark must
/// render from the VECTOR svg (SvgPicture), never the 1024px raster PNG that went
/// soft when downscaled to the small topbar/landing tile. If anyone reverts
/// BrandLogo to Image.asset(...png), `find.byType(SvgPicture)` goes to zero → RED.
void main() {
  testWidgets('BrandLogo renders the vector mark (SvgPicture), not a raster', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: BrandLogo(size: 36, radius: 9))),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull, reason: 'logo must build cleanly');
    expect(
      find.byType(SvgPicture),
      findsOneWidget,
      reason: 'in-app logo must be the crisp vector, not the downscaled PNG',
    );
    // No raster Image in the logo path (the PNG is favicon/launcher-only now).
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('BrandLogo honours its size at multiple tile sizes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final s in [28.0, 36.0, 72.0]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(child: BrandLogo(size: s)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'size $s must not throw');
      final box = tester.getSize(find.byType(BrandLogo));
      expect(box.width, s, reason: 'width honoured at $s');
      expect(box.height, s, reason: 'height honoured at $s');
    }
  });
}
