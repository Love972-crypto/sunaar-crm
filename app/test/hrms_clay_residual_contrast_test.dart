import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/report_export.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_time_picker_field.dart';
import 'package:anvatrix_crm/widgets/correction_request_dialog.dart';
import 'package:anvatrix_crm/widgets/holiday_calendar_widgets.dart';
import 'package:anvatrix_crm/widgets/leave_request_dialog.dart';
import 'package:anvatrix_crm/widgets/leave_type_form_dialog.dart';
import 'package:anvatrix_crm/widgets/report_export_button.dart';

double _contrast(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance
      ? foregroundLuminance
      : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance
      ? backgroundLuminance
      : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}

void _useViewport(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1100, 1000);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Widget _darkHost(Widget child, {bool clay = true}) {
  final page = Scaffold(
    body: Center(child: SizedBox(width: 680, child: child)),
  );
  return MaterialApp(
    theme: buildAppTheme(),
    darkTheme: buildDarkTheme(),
    themeMode: ThemeMode.dark,
    home: clay ? HrmsClayScope(child: page) : page,
  );
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  bool clay = true,
}) async {
  await tester.pumpWidget(_darkHost(child, clay: clay));
  await tester.pump();
}

void _expectAa(Color? foreground, Color background) {
  expect(foreground, isNotNull);
  expect(_contrast(foreground!, background), greaterThanOrEqualTo(4.5));
}

void _expectOpaqueDialogWell(
  WidgetTester tester,
  Finder iconFinder,
  Color expectedSurface,
) {
  final matchingWells = tester
      .widgetList<Container>(
        find.ancestor(of: iconFinder, matching: find.byType(Container)),
      )
      .where((container) {
        final decoration = container.decoration;
        return decoration is BoxDecoration &&
            decoration.color == expectedSurface &&
            decoration.color!.a == 1;
      });
  expect(matchingWells, hasLength(1));
}

ReportTable _table() => const ReportTable(
  title: 'Attendance',
  headers: ['Employee code'],
  rows: [
    ['EMP-001'],
  ],
);

void _ignoreTime(TimeOfDay? _) {}
void _noop() {}

void main() {
  testWidgets('dark Clay residual primary foregrounds clear AA', (
    tester,
  ) async {
    _useViewport(tester);
    const clay = HrmsClayTokens.dark;

    await _pump(
      tester,
      const AppTimePickerField(value: null, onChanged: _ignoreTime),
    );
    final timeIcon = tester.widget<Icon>(find.byIcon(Icons.schedule_rounded));
    _expectAa(timeIcon.color, clay.recessed);

    await _pump(
      tester,
      const HolidayYearNavButton(
        tooltip: 'Previous year',
        icon: Icons.chevron_left_rounded,
        onPressed: _noop,
      ),
    );
    final navButton = tester.widget<IconButton>(find.byType(IconButton));
    _expectAa(
      navButton.style?.foregroundColor?.resolve({}),
      clay.semanticSurface(AppColors.primary),
    );

    await _pump(
      tester,
      const HolidayScopeCard(
        label: 'Scope',
        value: 'All branches',
        icon: Icons.apartment_outlined,
      ),
    );
    final scopeIcon = tester.widget<Icon>(
      find.byIcon(Icons.apartment_outlined),
    );
    _expectAa(scopeIcon.color, clay.lilac);

    await _pump(
      tester,
      ReportExportButton(buildTable: _table, filenameBase: 'attendance'),
    );
    final exportIcon = tester.widget<Icon>(find.byIcon(Icons.download_rounded));
    _expectAa(exportIcon.color, AppPalette.dark.surface);

    await _pump(
      tester,
      const HolidayYearIconButton(
        year: 2026,
        isCurrentYear: true,
        onPrevious: _noop,
        onNext: _noop,
      ),
    );
    await tester.tap(find.byType(AppButton));
    await tester.pumpAndSettle();
    final sheetIcons = tester.widgetList<Icon>(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byIcon(Icons.calendar_month_outlined),
      ),
    );
    final sheetHeaderIcon = sheetIcons.singleWhere((icon) => icon.size == 20);
    _expectAa(sheetHeaderIcon.color, clay.porcelain);
  });

  testWidgets('dark Clay dialog icon wells are opaque and clear AA', (
    tester,
  ) async {
    _useViewport(tester);
    const clay = HrmsClayTokens.dark;
    final iconSurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.12),
      clay.porcelain,
    );

    await _pump(
      tester,
      const CorrectionRequestDialog(
        record: AttendanceRecord(
          id: '1',
          date: '2026-07-09',
          status: 'present',
        ),
      ),
    );
    var iconFinder = find.byIcon(Icons.edit_calendar_rounded);
    var icon = tester.widget<Icon>(iconFinder);
    _expectAa(icon.color, iconSurface);
    _expectOpaqueDialogWell(tester, iconFinder, iconSurface);

    await _pump(tester, const LeaveRequestDialog(balances: []));
    iconFinder = find.byIcon(Icons.event_available_rounded);
    icon = tester.widget<Icon>(iconFinder);
    _expectAa(icon.color, iconSurface);
    _expectOpaqueDialogWell(tester, iconFinder, iconSurface);

    await _pump(tester, const LeaveTypeFormDialog());
    iconFinder = find.byIcon(Icons.event_note_rounded);
    icon = tester.widget<Icon>(iconFinder);
    _expectAa(icon.color, iconSurface);
    _expectOpaqueDialogWell(tester, iconFinder, iconSurface);
  });

  testWidgets('non-Clay residual foreground rendering stays brand-primary', (
    tester,
  ) async {
    _useViewport(tester);

    await _pump(
      tester,
      const AppTimePickerField(value: null, onChanged: _ignoreTime),
      clay: false,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.schedule_rounded)).color,
      AppColors.primary,
    );

    await _pump(
      tester,
      const HolidayYearNavButton(
        tooltip: 'Previous year',
        icon: Icons.chevron_left_rounded,
        onPressed: _noop,
      ),
      clay: false,
    );
    final navButton = tester.widget<IconButton>(find.byType(IconButton));
    expect(navButton.style?.foregroundColor?.resolve({}), AppColors.primary);

    await _pump(
      tester,
      const HolidayScopeCard(label: 'Scope', value: 'All branches'),
      clay: false,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.apartment_outlined)).color,
      AppColors.primary,
    );

    await _pump(
      tester,
      ReportExportButton(buildTable: _table, filenameBase: 'attendance'),
      clay: false,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.download_rounded)).color,
      AppColors.primary,
    );

    await _pump(
      tester,
      const CorrectionRequestDialog(
        record: AttendanceRecord(
          id: '1',
          date: '2026-07-09',
          status: 'present',
        ),
      ),
      clay: false,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.edit_calendar_rounded)).color,
      AppColors.primary,
    );

    await _pump(tester, const LeaveRequestDialog(balances: []), clay: false);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.event_available_rounded)).color,
      AppColors.primary,
    );

    await _pump(tester, const LeaveTypeFormDialog(), clay: false);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.event_note_rounded)).color,
      AppColors.primary,
    );
  });
}
