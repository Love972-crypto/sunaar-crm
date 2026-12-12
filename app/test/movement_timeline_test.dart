import 'package:anvatrix_crm/core/date_format.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/widgets/movement_timeline.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 7, 11, 8, 50);
  final end = start.add(const Duration(minutes: 21));
  final events = <MovementActivityEvent>[
    MovementActivityEvent(
      type: 'move',
      activity: 'walk',
      at: start,
      endAt: end,
      durationS: 1260,
      distanceM: 6600,
      label: 'On foot',
    ),
    MovementActivityEvent(
      type: 'gap',
      at: end,
      endAt: end.add(const Duration(minutes: 8)),
      durationS: 480,
      label: 'Signal lost',
      detail: 'GPS off, app killed, or no network.',
    ),
  ];

  for (final width in <double>[320, 390]) {
    for (final mode in <ThemeMode>[ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'timeline is factual, interval-aware, and overflow-safe at $width ${mode.name}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 700);
          addTearDown(() {
            tester.view.resetDevicePixelRatio();
            tester.view.resetPhysicalSize();
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(),
              darkTheme: buildDarkTheme(),
              themeMode: mode,
              home: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: MovementTimeline(events: events),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 300));

          expect(find.text('Slow movement'), findsOneWidget);
          expect(find.text('On foot'), findsNothing);
          expect(
            find.text('${formatTime(start)} – ${formatTime(end)}'),
            findsOneWidget,
          );
          expect(find.text('No location updates'), findsOneWidget);
          expect(
            find.text(
              'No GPS fixes were recorded for this interval; the path is unknown.',
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
