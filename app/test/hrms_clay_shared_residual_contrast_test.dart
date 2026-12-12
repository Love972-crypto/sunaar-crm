import 'package:calendar_date_picker2/calendar_date_picker2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:provider/provider.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/models/hr_overview.dart';
import 'package:anvatrix_crm/models/leave_balance.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/geocoding.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/attendance_history_view.dart';
import 'package:anvatrix_crm/widgets/brand_date_range_picker.dart';
import 'package:anvatrix_crm/widgets/device_sync_setup.dart';
import 'package:anvatrix_crm/widgets/empty_state.dart';
import 'package:anvatrix_crm/widgets/help_drawer.dart';
import 'package:anvatrix_crm/widgets/leave_request_dialog.dart';
import 'package:anvatrix_crm/widgets/location_search_box.dart';
import 'package:anvatrix_crm/widgets/map_controls.dart';
import 'package:anvatrix_crm/widgets/movement_ui.dart';
import 'package:anvatrix_crm/widgets/org_attendance_breakdown_row.dart';
import 'package:anvatrix_crm/widgets/settings_list.dart';

const _deviceStatus = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: false,
  mediaAudioGranted: true,
  manageStorageRequired: false,
  manageStorageGranted: true,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: false,
  oemAutostartRequired: true,
  manufacturer: 'Test device',
  batteryLevelPercent: 72,
  recordingScanGranted: true,
);

const _leaveBalance = LeaveBalance(
  leaveTypeId: 'leave-1',
  key: 'CL',
  name: 'Casual leave',
  accrualPattern: 'annual',
  defaultAnnualQuota: 12,
  accrued: 12,
  used: 0,
  available: 12,
);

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

void _expectAa(Color? actual, Color expected, Color background) {
  expect(actual, expected);
  expect(_contrast(actual!, background), greaterThanOrEqualTo(4.5));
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
  final page = Scaffold(body: child);
  return MaterialApp(
    key: UniqueKey(),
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

Widget _pickerLauncher({required bool range}) {
  return Builder(
    builder: (context) => Center(
      child: TextButton(
        onPressed: () {
          if (range) {
            showBrandDateRange(
              context,
              firstDate: DateTime(2020),
              lastDate: DateTime(2030, 12, 31),
            );
          } else {
            showBrandDatePicker(
              context,
              firstDate: DateTime(2020),
              lastDate: DateTime(2030, 12, 31),
            );
          }
        },
        child: Text(range ? 'Open range' : 'Open date'),
      ),
    ),
  );
}

Widget _mapControls() => Stack(
  children: [
    MapControls(mapType: MapType.normal, onMapTypeChanged: _ignoreMapType),
  ],
);

Future<List<GeoPlace>> _searchPlaces(String _) async => const [
  GeoPlace(label: 'Connaught Place, New Delhi', lat: 28.63, lon: 77.22),
];

Future<void> _showLocationResult(
  WidgetTester tester, {
  required bool clay,
}) async {
  await _pump(
    tester,
    Padding(
      padding: const EdgeInsets.all(24),
      child: LocationSearchBox(search: _searchPlaces, onPicked: _ignorePlace),
    ),
    clay: clay,
  );
  await tester.enterText(find.byType(TextFormField), 'Delhi');
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
  expect(find.text('Connaught Place, New Delhi'), findsOneWidget);
}

Future<void> _selectSingleLeaveDate(WidgetTester tester) async {
  final dateField = find.byIcon(Icons.date_range_rounded);
  expect(dateField, findsOneWidget);
  await tester.ensureVisible(dateField);
  await tester.tap(dateField);
  await tester.pumpAndSettle();

  Finder today() => find
      .descendant(
        of: find.byType(CalendarDatePicker2),
        matching: find.text('${DateTime.now().day}'),
      )
      .hitTestable()
      .first;

  await tester.tap(today());
  await tester.pump();
  await tester.tap(today());
  await tester.pump();

  final applyFinder = find.widgetWithText(AppButton, 'Apply');
  expect(tester.widget<AppButton>(applyFinder).onPressed, isNotNull);
  await tester.tap(applyFinder);
  await tester.pumpAndSettle();

  expect(find.byType(Switch), findsOneWidget);
  await tester.tap(find.byType(Switch));
  await tester.pump();
}

void _ignoreDate(DateTime? _) {}
void _ignoreMapType(MapType _) {}
void _ignorePlace(double _, double _, String _) {}

void main() {
  setUp(() {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });
  tearDown(() {
    VisibilityDetectorController.instance.updateInterval = const Duration(
      milliseconds: 500,
    );
  });

  testWidgets('dark Clay shared body foregrounds use their opaque surfaces', (
    tester,
  ) async {
    _useViewport(tester);
    const clay = HrmsClayTokens.dark;

    await _pump(
      tester,
      const EmptyState(
        title: 'Nothing here',
        icon: Icons.inbox_outlined,
        embedded: true,
      ),
    );
    final emptySurface = clay.semanticSurface(AppColors.primary, strong: true);
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.inbox_outlined)).color,
      clay.semanticInk(AppColors.primary, background: emptySurface),
      emptySurface,
    );

    await _pump(
      tester,
      const SingleChildScrollView(
        child: DeviceSyncSetup(status: _deviceStatus),
      ),
    );
    final deviceIconSurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.10),
      AppPalette.dark.surfaceElevated,
    );
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.call_outlined)).color,
      clay.semanticInk(AppColors.primary, background: deviceIconSurface),
      deviceIconSurface,
    );
    final advisorySurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.11),
      AppPalette.dark.surfaceElevated,
    );
    final advisoryInk = clay.semanticInk(
      AppColors.primary,
      background: advisorySurface,
    );
    // Unified badge vocabulary (owner redesign 23-Jul-2026): the advisory badge now reads
    // 'Recommended' — 'Optional' no longer exists on any setup surface.
    final advisoryLabels = tester.widgetList<Text>(find.text('Recommended'));
    expect(advisoryLabels, isNotEmpty);
    for (final label in advisoryLabels) {
      _expectAa(label.style?.color, advisoryInk, advisorySurface);
    }
    final safeAdvisoryIcons = tester
        .widgetList<Icon>(find.byIcon(Icons.info_outline_rounded))
        .where((icon) => icon.color == advisoryInk);
    expect(safeAdvisoryIcons.length, greaterThanOrEqualTo(2));

    await _pump(
      tester,
      const Padding(
        padding: EdgeInsets.all(24),
        child: MovementDateTimeField(
          label: 'Planned departure',
          value: null,
          onChanged: _ignoreDate,
        ),
      ),
    );
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.calendar_month_outlined)).color,
      clay.semanticInk(AppColors.primary, background: AppPalette.dark.surface),
      AppPalette.dark.surface,
    );

    await _pump(tester, const HelpDrawer(articleKey: 'general'));
    final helpTitle = tester.widget<Text>(
      find.descendant(of: find.byType(AppBar), matching: find.text('Help')),
    );
    _expectAa(
      helpTitle.style?.color,
      AppPalette.dark.textPrimary,
      clay.porcelain,
    );
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('dark Clay picker, search, and map overlay ink clears AA', (
    tester,
  ) async {
    _useViewport(tester);
    const clay = HrmsClayTokens.dark;
    final recessedInk = clay.semanticInk(
      AppColors.primary,
      background: clay.recessed,
    );

    await _pump(tester, _pickerLauncher(range: true));
    await tester.tap(find.text('Open range'));
    await tester.pumpAndSettle();
    var calendar = tester.widget<CalendarDatePicker2>(
      find.byType(CalendarDatePicker2),
    );
    _expectAa(
      calendar.config.todayTextStyle?.color,
      recessedInk,
      clay.recessed,
    );

    await _pump(tester, _pickerLauncher(range: false));
    await tester.tap(find.text('Open date'));
    await tester.pumpAndSettle();
    calendar = tester.widget<CalendarDatePicker2>(
      find.byType(CalendarDatePicker2),
    );
    _expectAa(
      calendar.config.todayTextStyle?.color,
      recessedInk,
      clay.recessed,
    );

    await _showLocationResult(tester, clay: true);
    final surfaceInk = clay.semanticInk(
      AppColors.primary,
      background: AppPalette.dark.surface,
    );
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.place_outlined)).color,
      surfaceInk,
      AppPalette.dark.surface,
    );

    await _pump(tester, _mapControls());
    await tester.tap(find.byTooltip('Map type'));
    await tester.pumpAndSettle();
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.map_outlined)).color,
      surfaceInk,
      AppPalette.dark.surface,
    );
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.check_rounded)).color,
      surfaceInk,
      AppPalette.dark.surface,
    );
  });

  testWidgets('dark Clay leave date and half-day ink clear AA', (tester) async {
    _useViewport(tester);
    const clay = HrmsClayTokens.dark;
    await _pump(tester, const LeaveRequestDialog(balances: [_leaveBalance]));
    await _selectSingleLeaveDate(tester);

    final fieldInk = clay.semanticInk(
      AppColors.primary,
      background: AppPalette.dark.fieldFill,
    );
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.date_range_rounded)).color,
      fieldInk,
      AppPalette.dark.fieldFill,
    );

    final selectedSurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.14),
      clay.porcelain,
    );
    final selectedInk = clay.semanticInk(
      AppColors.primary,
      background: selectedSurface,
    );
    _expectAa(
      tester.widget<Text>(find.text('AM')).style?.color,
      selectedInk,
      selectedSurface,
    );
    final selectedWells = tester
        .widgetList<Container>(
          find.ancestor(of: find.text('AM'), matching: find.byType(Container)),
        )
        .where((container) {
          final decoration = container.decoration;
          return decoration is BoxDecoration &&
              decoration.color == selectedSurface &&
              decoration.color!.a == 1;
        });
    expect(selectedWells, hasLength(1));
  });

  testWidgets('dark Clay final HRMS residual foregrounds clear AA', (
    tester,
  ) async {
    _useViewport(tester);
    const clay = HrmsClayTokens.dark;

    final now = DateTime.now();
    final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final day = '$month-03';
    await _pump(
      tester,
      AttendanceHistoryView(
        showSelfActions: false,
        fetchMonth: (_) async => AttendanceMonth(
          month: month,
          records: [AttendanceRecord(date: day, status: 'half_day')],
          summary: const AttendanceSummary(halfDays: 7, recordedDays: 1),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final dayText = tester
        .widgetList<Text>(find.text('3'))
        .singleWhere((text) => text.style?.fontSize == 13);
    final daySurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.16),
      clay.porcelain,
    );
    _expectAa(
      dayText.style?.color,
      clay.semanticInk(AppColors.primary, background: daySurface),
      daySurface,
    );
    final halfDayValue = tester
        .widgetList<Text>(find.text('7'))
        .singleWhere((text) => text.style?.fontSize == 16);
    final statSurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.10),
      clay.mint,
    );
    _expectAa(
      halfDayValue.style?.color,
      clay.semanticInk(AppColors.primary, background: statSurface),
      statSurface,
    );

    await _pump(
      tester,
      const SettingsListSection(
        title: 'Attendance settings',
        icon: Icons.tune_rounded,
        children: [
          SettingsListInfoRow(
            icon: Icons.badge_outlined,
            title: 'Policy',
            subtitle: 'Standard',
          ),
        ],
      ),
    );
    final settingsSurface = clay.semanticSurface(AppColors.primary);
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.badge_outlined)).color,
      clay.semanticInk(AppColors.primary, background: settingsSurface),
      settingsSurface,
    );

    await _pump(tester, const MovementWorkflowStrip(currentStep: 0));
    final stepSurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.20),
      clay.semanticSurface(AppColors.primary),
    );
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.edit_note_rounded)).color,
      clay.semanticInk(AppColors.primary, background: stepSurface),
      stepSurface,
    );

    final state = AppState()
      ..updateCurrentUser(
        const AppUser(
          id: 'admin',
          tenantId: 'tenant',
          role: 'admin',
          name: 'Admin',
        ),
      );
    await _pump(
      tester,
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const MovementWorkspaceNav(active: 'movement-my'),
      ),
    );
    _expectAa(
      tester.widget<Icon>(find.byIcon(Icons.directions_walk_outlined)).color,
      clay.semanticInk(AppColors.primary, background: settingsSurface),
      settingsSurface,
    );

    await _pump(
      tester,
      const OrgAttendanceBreakdownRow(
        shifts: [ShiftToday(name: 'Day shift', headcount: 12)],
        branches: [BranchToday(name: 'Delhi', headcount: 20)],
      ),
    );
    final rowSurface = Color.alphaBlend(
      AppPalette.dark.surface,
      clay.porcelain,
    );
    final countSurface = Color.alphaBlend(
      AppColors.primary.withValues(alpha: 0.18),
      rowSurface,
    );
    _expectAa(
      tester.widget<Text>(find.text('12')).style?.color,
      clay.semanticInk(AppColors.primary, background: countSurface),
      countSurface,
    );
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('non-Clay shared residual foregrounds remain brand-primary', (
    tester,
  ) async {
    _useViewport(tester);

    await _pump(
      tester,
      const EmptyState(title: 'Nothing here', icon: Icons.inbox_outlined),
      clay: false,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.inbox_outlined)).color,
      AppColors.primary,
    );

    await _pump(
      tester,
      const SingleChildScrollView(
        child: DeviceSyncSetup(status: _deviceStatus),
      ),
      clay: false,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.call_outlined)).color,
      AppColors.primary,
    );
    for (final label in tester.widgetList<Text>(find.text('Recommended'))) {
      expect(label.style?.color, AppColors.primary);
    }

    await _pump(
      tester,
      const MovementDateTimeField(
        label: 'Planned departure',
        value: null,
        onChanged: _ignoreDate,
      ),
      clay: false,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.calendar_month_outlined)).color,
      AppColors.primary,
    );

    await _pump(tester, _pickerLauncher(range: true), clay: false);
    await tester.tap(find.text('Open range'));
    await tester.pumpAndSettle();
    var calendar = tester.widget<CalendarDatePicker2>(
      find.byType(CalendarDatePicker2),
    );
    expect(calendar.config.todayTextStyle?.color, AppColors.primary);

    await _pump(tester, _pickerLauncher(range: false), clay: false);
    await tester.tap(find.text('Open date'));
    await tester.pumpAndSettle();
    calendar = tester.widget<CalendarDatePicker2>(
      find.byType(CalendarDatePicker2),
    );
    expect(calendar.config.todayTextStyle?.color, AppColors.primary);

    await _showLocationResult(tester, clay: false);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.place_outlined)).color,
      AppColors.primary,
    );

    await _pump(tester, _mapControls(), clay: false);
    await tester.tap(find.byTooltip('Map type'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Icon>(find.byIcon(Icons.map_outlined)).color,
      AppColors.primary,
    );
    expect(
      tester.widget<Icon>(find.byIcon(Icons.check_rounded)).color,
      AppColors.primary,
    );

    await _pump(
      tester,
      const LeaveRequestDialog(balances: [_leaveBalance]),
      clay: false,
    );
    await _selectSingleLeaveDate(tester);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.date_range_rounded)).color,
      AppColors.primary,
    );
    expect(
      tester.widget<Text>(find.text('AM')).style?.color,
      AppColors.primary,
    );
  });
}
