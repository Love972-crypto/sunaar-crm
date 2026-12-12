import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/widgets/stage_age_chip.dart';

/// Day-19 stage-aging chip: label + colour-band thresholds (green <1d, amber
/// 1–3d, red >3d) and clean degrade when `stage_entered_at` is null.
void main() {
  Future<void> pump(WidgetTester t, DateTime? entered) async {
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: StageAgeChip(entered))),
      ),
    );
  }

  Color iconColor(WidgetTester t) => t.widget<Icon>(find.byType(Icon)).color!;

  testWidgets('null enteredAt → renders nothing (degrades cleanly)', (t) async {
    await pump(t, null);
    expect(t.takeException(), isNull);
    expect(find.byType(Icon), findsNothing);
    expect(find.text('Today'), findsNothing);
  });

  testWidgets('< 1 day → "Today", green', (t) async {
    await pump(t, DateTime.now().subtract(const Duration(hours: 6)));
    expect(find.text('Today'), findsOneWidget);
    expect(iconColor(t), const Color(0xFF0E7A6E));
  });

  testWidgets(
    'exactly 3 days → "3d in stage", amber (upper edge of amber band)',
    (t) async {
      await pump(t, DateTime.now().subtract(const Duration(days: 3, hours: 2)));
      expect(find.text('3d in stage'), findsOneWidget);
      expect(iconColor(t), const Color(0xFFB45309));
    },
  );

  testWidgets('> 3 days → "7d in stage", red', (t) async {
    await pump(t, DateTime.now().subtract(const Duration(days: 7, hours: 2)));
    expect(find.text('7d in stage'), findsOneWidget);
    expect(iconColor(t), const Color(0xFFB91C1C));
  });
}
