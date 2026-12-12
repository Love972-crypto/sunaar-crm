import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/holiday_calendar_widgets.dart';

const _contentProbeKey = ValueKey<String>('attendance-content-probe');

Widget _host(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  darkTheme: buildDarkTheme(),
  home: HrmsClayScope(child: Scaffold(body: child)),
);

void _useViewport(WidgetTester tester, Size size) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(() {
    tester.view
      ..resetPhysicalSize()
      ..resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('AttendanceContent uses a 16px compact gutter at 320', (
    tester,
  ) async {
    _useViewport(tester, const Size(320, 640));
    await tester.pumpWidget(
      _host(
        const AttendanceContent(
          child: SizedBox(
            key: _contentProbeKey,
            width: double.infinity,
            height: 12,
          ),
        ),
      ),
    );
    await tester.pump();

    final probe = find.byKey(_contentProbeKey);
    expect(tester.getTopLeft(probe).dx, 16);
    expect(tester.getSize(probe).width, 288);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AttendanceContent preserves a 24px desktop gutter', (
    tester,
  ) async {
    _useViewport(tester, const Size(1024, 768));
    await tester.pumpWidget(
      _host(
        const AttendanceContent(
          child: SizedBox(
            key: _contentProbeKey,
            width: double.infinity,
            height: 12,
          ),
        ),
      ),
    );
    await tester.pump();

    final probe = find.byKey(_contentProbeKey);
    expect(tester.getTopLeft(probe).dx, 24);
    expect(tester.getSize(probe).width, 976);
    expect(tester.takeException(), isNull);
  });

  for (final width in [1440.0, 1920.0]) {
    testWidgets(
      'AttendanceContent uses the full operational width at ${width.toInt()}',
      (tester) async {
        _useViewport(tester, Size(width, 900));
        await tester.pumpWidget(
          _host(
            const AttendanceContent(
              child: SizedBox(
                key: _contentProbeKey,
                width: double.infinity,
                height: 12,
              ),
            ),
          ),
        );
        await tester.pump();

        final probe = find.byKey(_contentProbeKey);
        expect(tester.getTopLeft(probe).dx, 24);
        expect(tester.getSize(probe).width, width - 48);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Clay AttendanceStatCard keeps its nested icon well flat', (
    tester,
  ) async {
    _useViewport(tester, const Size(320, 480));
    await tester.pumpWidget(
      _host(
        const Center(
          child: SizedBox(
            width: 220,
            child: AttendanceStatCard(
              label: 'Employees',
              value: '128',
              color: AppColors.primary,
              icon: Icons.groups_rounded,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final card = find.byType(AttendanceStatCard);
    final outer = tester.widget<AnimatedContainer>(
      find.descendant(of: card, matching: find.byType(AnimatedContainer)),
    );
    final outerDecoration = outer.decoration! as BoxDecoration;
    expect(outerDecoration.boxShadow, hasLength(2));

    final iconWellFinder = find.descendant(
      of: card,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.constraints?.minWidth == 32 &&
            widget.constraints?.maxWidth == 32 &&
            widget.constraints?.minHeight == 32 &&
            widget.constraints?.maxHeight == 32,
      ),
    );
    expect(iconWellFinder, findsOneWidget);
    final iconWell = tester.widget<Container>(iconWellFinder);
    final iconDecoration = iconWell.decoration! as BoxDecoration;
    expect(iconDecoration.boxShadow, isNull);
    expect(iconDecoration.border, isNotNull);
    expect(
      iconDecoration.color,
      HrmsClayTokens.light.semanticSurface(AppColors.primary, strong: true),
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.groups_rounded)).color,
      HrmsClayTokens.light.semanticInk(
        AppColors.primary,
        background: HrmsClayTokens.light.semanticSurface(
          AppColors.primary,
          strong: true,
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Holiday month clips content inside its painted Clay shadow', (
    tester,
  ) async {
    _useViewport(tester, const Size(900, 1200));
    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: HolidayYearCalendar(
            year: 2026,
            holidays: const [],
            canEdit: false,
            onEdit: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    final month = find.byKey(const ValueKey('holiday-month-card-1'));
    final monthContainer = tester.widget<Container>(month);
    final monthDecoration = monthContainer.decoration! as BoxDecoration;
    expect(monthDecoration.boxShadow, hasLength(2));
    expect(
      find.ancestor(of: month, matching: find.byType(ClipRRect)),
      findsNothing,
      reason: 'an outer clip would cut the month card shadow',
    );
    expect(
      find.descendant(of: month, matching: find.byType(ClipRRect)),
      findsOneWidget,
      reason: 'month contents should still respect the rounded silhouette',
    );
    expect(tester.takeException(), isNull);
  });
}
