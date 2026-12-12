import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/brand_date_range_picker.dart';

/// Day-19 date picker (Vipin: "alag component + center me open + world-best UI"):
/// it must open as a COMPACT CENTERED Dialog (not Material's full-screen range
/// picker), and Apply stays disabled until a full from–to range is chosen.
void main() {
  testWidgets(
    'showBrandDateRange opens a centered Dialog; Apply disabled until a range',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () => showBrandDateRange(
                    ctx,
                    firstDate: DateTime(2020, 1, 1),
                    lastDate: DateTime(2026, 12, 31),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // A centered Material Dialog (NOT a full-screen route).
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Select date range'), findsOneWidget);
      // Apply is present but disabled until both ends of the range are picked.
      // (Buttons are now the shared AppButton — assert via it, not the inner widget.)
      final apply = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Apply'),
      );
      expect(
        apply.onPressed,
        isNull,
        reason: 'Apply must be disabled with no range',
      );
      // Cancel just closes (returns null).
      expect(find.widgetWithText(AppButton, 'Cancel'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('opens without overflow on a NARROW (mobile) width', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.binding.setSurfaceSize(const Size(380, 800)); // a phone
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showBrandDateRange(
                  ctx,
                  firstDate: DateTime(2020, 1, 1),
                  lastDate: DateTime(2026, 12, 31),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // The calendar's month/year mode-toggle must NOT overflow on a phone width
    // (the full "September 2026" did; abbreviated "Sep 2026" fits).
    expect(find.byType(Dialog), findsOneWidget);
    expect(
      tester.takeException(),
      isNull,
      reason: 'date picker must not overflow at a narrow phone width',
    );
  });
}
