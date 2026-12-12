import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/org_today_logins_filters.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/hr_overview.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/dashboard_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/empty_state.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/org_today_logins_surface.dart';
import 'package:anvatrix_crm/pages/app/org_overview_page.dart';

// Render tests for the Day-5 HR/Org overview page (org_overview_page.dart) with a
// fake DashboardApi — no network polling; the page only uses a client-side live
// timer for open punch rows and cancels it on dispose. Mounts the page DIRECTLY
// via MultiProvider (no GoRoute — Day 7 owns the route).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeDashboardApi extends DashboardApi {
  _FakeDashboardApi({this.overview, this.error}) : super(_DummyClient());
  final HrOverview? overview;
  final Object? error;

  @override
  Future<HrOverview> hrOverview() async {
    if (error != null) throw error!;
    return overview ?? const HrOverview();
  }
}

AppState _state({String role = 'admin', String? branchId}) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: branchId,
      role: role,
      name: 'Owner',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap({
  HrOverview? overview,
  Object? error,
  String role = 'admin',
  ThemeMode themeMode = ThemeMode.light,
  ValueNotifier<OrgTodayLoginsFilterState>? todayLoginsFilterController,
}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<DashboardApi>.value(
        value: _FakeDashboardApi(overview: overview, error: error),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: OrgOverviewPage(
        todayLoginsFilterController: todayLoginsFilterController,
      ),
    ),
  );
}

HrOverview _sampleOverview() => HrOverview(
  headcount: 42,
  present: 30,
  absent: 5,
  onLeave: 4,
  notYet: 3,
  pendingBiometrics: null,
  branches: [
    const BranchToday(
      branchId: 'b1',
      name: 'HQ Bengaluru',
      headcount: 25,
      present: 18,
      absent: 3,
      onLeave: 2,
      notYet: 2,
      late: 2,
    ),
    const BranchToday(
      branchId: 'b2',
      name: 'Pune Office',
      headcount: 17,
      present: 12,
      absent: 2,
      onLeave: 2,
      notYet: 1,
      late: 1,
    ),
  ],
  shifts: [
    const ShiftToday(
      shiftId: 's1',
      name: 'General',
      headcount: 30,
      present: 22,
      absent: 4,
      onLeave: 2,
      notYet: 2,
      late: 3,
    ),
    const ShiftToday(
      shiftId: 's2',
      name: 'Morning',
      headcount: 12,
      present: 8,
      absent: 1,
      onLeave: 2,
      notYet: 1,
      late: 0,
    ),
  ],
  todayLogins: [
    HrTodayLogin(
      userId: 'u1',
      employeeCode: 'EMP001',
      employeeName: 'Riya Sharma',
      designationName: 'Sales Executive',
      shiftName: 'General',
      branchName: 'HQ Bengaluru',
      status: 'punched_in',
      attendanceStatus: 'late_fined',
      lateMinutes: 18,
      lateFineAmount: '25.00',
      punchInAt: DateTime.now().subtract(const Duration(hours: 2)),
    ),
    HrTodayLogin(
      userId: 'u2',
      employeeCode: 'EMP002',
      employeeName: 'Amit Verma',
      designationName: 'Support',
      shiftName: 'Morning',
      branchName: 'Pune Office',
      status: 'punched_out',
      attendanceStatus: 'present',
      punchInAt: DateTime.now().subtract(const Duration(hours: 8)),
      punchOutAt: DateTime.now().subtract(const Duration(hours: 1)),
    ),
  ],
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets('OrgOverviewPage — KPI cards + today login table render', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(_wrap(overview: _sampleOverview()));
    await _settle(tester);

    // KPI cards (StatGrid of AttendanceStatCard).
    expect(
      find.widgetWithText(AttendanceStatCard, 'Employees'),
      findsOneWidget,
    );
    expect(find.widgetWithText(AttendanceStatCard, 'Present'), findsOneWidget);
    expect(find.widgetWithText(AttendanceStatCard, 'Absent'), findsNothing);
    expect(find.widgetWithText(AttendanceStatCard, 'On leave'), findsOneWidget);
    expect(
      find.widgetWithText(AttendanceStatCard, 'Not yet in'),
      findsOneWidget,
    );
    expect(find.text('42'), findsOneWidget); // headcount value
    expect(
      find.text('8'),
      findsWidgets,
    ); // absent + not_yet fold into live Not yet in

    final firstKpiTop = tester
        .getTopLeft(find.widgetWithText(AttendanceStatCard, 'Employees'))
        .dy;
    final lastKpiTop = tester
        .getTopLeft(find.widgetWithText(AttendanceStatCard, 'Not yet in'))
        .dy;
    expect(
      lastKpiTop,
      firstKpiTop,
      reason: 'desktop Organisation KPI strip should fit all four cards',
    );
    expect(find.text('Download'), findsOneWidget);
    expect(find.byIcon(Icons.download_rounded), findsOneWidget);

    expect(find.text('TODAY LOGINS'), findsOneWidget);
    for (final header in const [
      'EMP CODE',
      'EMP NAME',
      'DESIGNATION',
      'BRANCH',
      'FINE',
      'PUNCH OUT',
      'TIMER',
    ]) {
      expect(find.text(header), findsOneWidget);
    }
    expect(find.text('SHIFT NAME'), findsWidgets);
    expect(find.text('PUNCH IN'), findsWidgets);
    expect(find.text('LATE'), findsWidgets);
    expect(find.text('All designations'), findsNothing);
    expect(find.text('All branches'), findsNothing);
    expect(find.text('All shifts'), findsNothing);
    expect(find.text('All late'), findsNothing);
    expect(find.byIcon(Icons.filter_list_rounded), findsNWidgets(6));
    expect(find.byIcon(Icons.unfold_more_rounded), findsNothing);

    await tester.tap(find.text('DESIGNATION'));
    await tester.pumpAndSettle();
    expect(find.text('Search'), findsOneWidget);
    expect(find.text('Select All'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Clear'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Apply'), findsOneWidget);
    await tester.tapAt(const Offset(12, 12));
    await tester.pumpAndSettle();

    final designationDx = tester.getTopLeft(find.text('DESIGNATION')).dx;
    final branchDx = tester.getTopLeft(find.text('BRANCH')).dx;
    final shiftDx = tester.getTopLeft(find.text('SHIFT NAME').first).dx;
    expect(
      branchDx,
      greaterThan(designationDx),
      reason: 'Branch column should come immediately after Designation',
    );
    expect(
      branchDx,
      lessThan(shiftDx),
      reason: 'Branch must appear before Shift name',
    );

    expect(find.text('EMP001'), findsOneWidget);
    expect(find.text('Riya Sharma'), findsOneWidget);
    expect(find.text('Sales Executive'), findsOneWidget);
    expect(find.text('General'), findsWidgets);
    expect(find.text('Rs. 25.00'), findsOneWidget);
    final timerLabels = tester
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data ?? '')
        .where((s) => RegExp(r'^\d{2}:\d{2}:\d{2}$').hasMatch(s))
        .toList();
    expect(
      timerLabels.length >= 2,
      isTrue,
      reason: 'timer rows should show plain HH:MM:SS durations',
    );
    expect(
      tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data ?? '')
          .where((s) => s.startsWith('Running '))
          .toList(),
      isEmpty,
      reason: 'timer chip should not prefix the duration with Running',
    );
    expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);

    // Branch values now appear in today_logins and the Branch wise panel.
    expect(find.text('HQ Bengaluru'), findsWidgets);
    expect(find.text('Pune Office'), findsWidgets);

    expect(find.text('Shift wise'), findsOneWidget);
    expect(find.text('Branch wise'), findsOneWidget);
    expect(find.text('BRANCH NAME'), findsOneWidget);
    // Total-employee (headcount) column in BOTH breakdown panels.
    expect(find.text('TOTAL EMP'), findsNWidgets(2));
    expect(find.text('25'), findsOneWidget); // HQ Bengaluru headcount
    expect(find.text('17'), findsOneWidget); // Pune Office headcount
    expect(find.text('NOT YET IN'), findsWidgets);
    expect(find.text('22'), findsOneWidget);
    expect(find.text('6'), findsOneWidget);
    expect(find.text('3'), findsWidgets);
    expect(find.text('18'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);

    // Removed org overview shortcut cards stay removed.
    expect(
      find.widgetWithText(AttendanceActionCard, 'Attendance Register'),
      findsNothing,
    );
    expect(
      find.widgetWithText(AttendanceActionCard, 'Branch today'),
      findsNothing,
    );
    expect(
      find.widgetWithText(AttendanceActionCard, 'Employees'),
      findsNothing,
    );
    expect(find.widgetWithText(AttendanceActionCard, 'Leave'), findsNothing);

    // pending_biometrics → a dimmed "Coming soon" tile, never a fake number.
    expect(find.text('Pending biometrics'), findsNothing);
    expect(find.text('Coming soon'), findsNothing);
    expect(find.text('Org health'), findsNothing);
  });

  testWidgets('OrgOverviewPage — 1024px data-table boundary uses table mode', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1024, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(_wrap(overview: _sampleOverview()));
    await _settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('TODAY LOGINS'), findsOneWidget);
    expect(find.text('EMP CODE'), findsOneWidget);
    expect(find.text('EMP NAME'), findsOneWidget);
    expect(find.text('DESIGNATION'), findsOneWidget);
    expect(find.text('BRANCH'), findsOneWidget);
    expect(find.text('SHIFT NAME'), findsWidgets);
    expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('Search emp code, name, punch in'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(OrgTodayLoginsSurface),
        matching: find.byIcon(Icons.tune_rounded),
      ),
      findsNothing,
    );
    expect(find.text('Shift wise'), findsOneWidget);
    expect(find.text('Branch wise'), findsOneWidget);
  });

  testWidgets(
    'Today logins keeps its compact filter sheet at 320/390 and none at 1024 in light/dark',
    (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1;

      for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final width in const [320.0, 390.0, 1024.0]) {
          tester.view.physicalSize = Size(width, 1200);
          await tester.pumpWidget(
            _wrap(overview: _sampleOverview(), themeMode: themeMode),
          );
          await _settle(tester);

          final sharedFab = find.descendant(
            of: find.byType(OrgTodayLoginsSurface),
            matching: find.byType(FilterFab),
          );
          expect(sharedFab, width < 1024 ? findsOneWidget : findsNothing);
          if (width < 1024) {
            await tester.tap(sharedFab);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.byType(BottomSheet), findsOneWidget);
            final title = find.text('Filters');
            expect(title, findsOneWidget);
            expect(
              tester.widget<Text>(title).style?.fontSize,
              lessThanOrEqualTo(16),
            );
            expect(find.text('Shift name'), findsOneWidget);
            expect(find.text('Shift'), findsNothing);
            expect(find.text('Done').hitTestable(), findsOneWidget);
            await tester.tap(find.text('Done'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
          } else {
            expect(find.byType(BottomSheet), findsNothing);
          }
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'Today logins shared search + filter predicate is identical at 1024 and 390',
    (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 1200);
      final filters = ValueNotifier<OrgTodayLoginsFilterState>(
        const OrgTodayLoginsFilterState(
          search: 'Riya',
          branches: {'hq bengaluru'},
        ),
      );
      addTearDown(filters.dispose);

      await tester.pumpWidget(
        _wrap(
          overview: _sampleOverview(),
          todayLoginsFilterController: filters,
        ),
      );
      await _settle(tester);

      expect(find.text('Riya Sharma'), findsOneWidget);
      expect(find.text('Amit Verma'), findsNothing);
      expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(390, 1200);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Riya Sharma'), findsOneWidget);
      expect(find.text('Amit Verma'), findsNothing);
      expect(find.byTooltip('Filters (1)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'OrgOverviewPage — clean (no overflow) at desktop + mobile widths',
    (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      const sizes = <Size>[
        Size(1560, 1200), // desktop
        Size(900, 1200), // tablet / breakpoint
        Size(360, 800), // mobile
      ];
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = sizes.first;
      await tester.pumpWidget(_wrap(overview: _sampleOverview()));
      await _settle(tester);
      for (final s in sizes) {
        tester.view.physicalSize = s;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(
          tester.takeException(),
          isNull,
          reason:
              'overflow/paint error at ${s.width.toInt()}x${s.height.toInt()}',
        );
      }
      // Still rendered after the resize loop.
      expect(
        find.widgetWithText(AttendanceStatCard, 'Employees'),
        findsOneWidget,
      );
      expect(find.text('HQ Bengaluru'), findsNothing);
      expect(find.text('Shift wise'), findsNothing);
      expect(find.text('Branch wise'), findsNothing);
      expect(find.text('Search emp code, name, punch in'), findsOneWidget);
      expect(find.byIcon(Icons.tune_rounded), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
      expect(find.text('50 per load'), findsNothing);
      expect(find.text('Emp code'), findsWidgets);
      expect(find.text('Name'), findsWidgets);
      expect(find.text('Punch in'), findsWidgets);
      expect(find.text('Punch out'), findsWidgets);
      expect(find.text('Status'), findsWidgets);
      expect(find.text('Designation'), findsNothing);
      expect(find.text('Branch'), findsNothing);
      expect(find.text('Shift name'), findsNothing);
      expect(find.text('Fine'), findsNothing);
      expect(find.text('Timer'), findsNothing);
    },
  );

  testWidgets('OrgOverviewPage — empty org → EmptyState (no wall of zeros)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrap(overview: const HrOverview()));
    await _settle(tester);
    expect(find.byType(EmptyState), findsOneWidget);
    expect(find.text('No employees yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'OrgOverviewPage — no logins yet shows the animated no-data state',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Org HAS employees (so the page renders the Today-logins table, not the
      // page-level EmptyState) but nobody has punched in → the table body shows
      // the bundled "no data" Lottie + label instead of a row of dashes.
      final overview = HrOverview(
        headcount: 42,
        present: 0,
        absent: 0,
        onLeave: 0,
        notYet: 42,
        branches: const [],
        shifts: const [],
        todayLogins: const [],
      );
      await tester.pumpWidget(_wrap(overview: overview));
      // Bounded pumps ONLY — the no-data Lottie repeats forever, so
      // pumpAndSettle would never return.
      await _settle(tester);

      expect(find.text('No employee login yet'), findsOneWidget);
      expect(find.byType(LottieBuilder), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('OrgOverviewPage — load failure → error view with Retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrap(error: Exception('boom')));
    await _settle(tester);
    expect(find.textContaining('Could not load'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
