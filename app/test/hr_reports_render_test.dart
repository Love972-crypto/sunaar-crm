import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/hr_report.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/reports_page.dart';
import 'package:anvatrix_crm/pages/app/reports/correction_report_page.dart';
import 'package:anvatrix_crm/pages/app/reports/daily_punch_report_page.dart';
import 'package:anvatrix_crm/pages/app/reports/leave_taken_report_page.dart';
import 'package:anvatrix_crm/pages/app/reports/overtime_report_page.dart';
import 'package:anvatrix_crm/pages/app/reports/working_hours_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/reports_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_table_header_filter.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

// HRMS Phase-4 Day-6 — render smoke for the Reports landing + the five report pages, mounted
// DIRECTLY via MultiProvider (no GoRoute) with a fake ReportsApi/BranchApi. The pages have no
// timer, so takeException() must be null after settle at desktop + mobile. We assert: the
// landing lists every report card; each report renders its rows + the Download action; the OT
// report shows the gated-cost note; an empty/error/range_too_large response is handled inline.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeReportsApi extends ReportsApi {
  _FakeReportsApi({this.error}) : super(_DummyClient());
  final Object? error;

  Never _maybeThrow() => throw error!;

  static final _bytes = Uint8List.fromList([1, 2, 3]);

  @override
  Future<HrReportPage<DailyPunchRow>> dailyPunch({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async {
    if (error != null) _maybeThrow();
    return HrReportPage<DailyPunchRow>(
      rows: const [
        DailyPunchRow(
          userId: 'u1',
          employeeCode: 'E001',
          employeeName: 'Asha Rao',
          branch: 'HQ',
          date: '2026-06-01',
          status: 'present',
          punchInAt: '2026-06-01T03:30:00.000Z',
          punchOutAt: '2026-06-01T12:30:00.000Z',
          workedHours: 9,
          overtimeHours: 1,
          lateMinutes: 0,
        ),
      ],
      total: 1,
      page: page,
      limit: limit,
    );
  }

  @override
  Future<Uint8List> dailyPunchCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async => _bytes;

  @override
  Future<HrReportPage<WorkingHoursRow>> workingHours({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async {
    if (error != null) _maybeThrow();
    return HrReportPage<WorkingHoursRow>(
      rows: const [
        WorkingHoursRow(
          userId: 'u1',
          employeeCode: 'E001',
          employeeName: 'Asha Rao',
          branch: 'HQ',
          daysPresent: 20,
          workedHours: 160,
          overtimeHours: 5,
        ),
      ],
      total: 1,
      page: page,
      limit: limit,
      metadata: const {
        'totals': {
          'days_present': 20,
          'worked_hours': 160,
          'overtime_hours': 5,
        },
      },
    );
  }

  @override
  Future<Uint8List> workingHoursCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async => _bytes;

  @override
  Future<HrReportPage<LeaveTakenRow>> leaveTaken({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async {
    if (error != null) _maybeThrow();
    return HrReportPage<LeaveTakenRow>(
      rows: const [
        LeaveTakenRow(
          userId: 'u1',
          employeeCode: 'E001',
          employeeName: 'Asha Rao',
          branch: 'HQ',
          leaveType: 'Casual Leave',
          isPaid: true,
          totalDays: 2,
          requestCount: 1,
        ),
      ],
      total: 1,
      page: page,
      limit: limit,
    );
  }

  @override
  Future<List<String>> leaveTakenTypes({
    required String from,
    required String to,
    String? branchId,
  }) async => const ['Casual Leave'];

  @override
  Future<Uint8List> leaveTakenCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async => _bytes;

  @override
  Future<HrReportPage<CorrectionReportRow>> corrections({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async {
    if (error != null) _maybeThrow();
    return HrReportPage<CorrectionReportRow>(
      rows: const [
        CorrectionReportRow(
          reasonCategory: 'forgot_punch',
          reasonCategoryLabel: 'Forgot to punch',
          total: 4,
          applied: 2,
          pending: 1,
          rejected: 1,
        ),
      ],
      total: 1,
      page: page,
      limit: limit,
      metadata: const {
        'totals': {'total': 4, 'applied': 2, 'pending': 1, 'rejected': 1},
      },
    );
  }

  @override
  Future<Uint8List> correctionsCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async => _bytes;

  @override
  Future<HrReportPage<OvertimeRow>> overtime({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    int page = 1,
    int limit = 50,
    Map<String, String?> filters = const {},
  }) async {
    if (error != null) _maybeThrow();
    return HrReportPage<OvertimeRow>(
      rows: const [
        OvertimeRow(
          userId: 'u1',
          employeeCode: 'E001',
          employeeName: 'Asha Rao',
          branch: 'HQ',
          overtimeHours: 8,
          daysWithOvertime: 3,
          cost: null,
        ),
      ],
      total: 1,
      page: page,
      limit: limit,
      metadata: const {
        'totals': {'overtime_hours': 8, 'cost': null},
        'cost_available': false,
      },
    );
  }

  @override
  Future<Uint8List> overtimeCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
    String? search,
    Map<String, String?> filters = const {},
  }) async => _bytes;
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());
  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async =>
      const BranchPage(items: <Branch>[], page: 1, limit: 100, total: 0);
}

AppState _state() {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: null,
      role: 'admin',
      name: 'Owner',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(Widget page, {Object? error, bool dark = false}) {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<ReportsApi>.value(value: _FakeReportsApi(error: error)),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: page,
    ),
  );
}

void _size(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

DioException _dio(String code) => DioException(
  requestOptions: RequestOptions(path: '/v1/reports/hr/daily-punch'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/reports/hr/daily-punch'),
    statusCode: 400,
    data: {'error': code},
  ),
);

void main() {
  testWidgets('Reports landing lists every report card', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(const ReportsPage()));
    await _settle(t);
    expect(find.text('Attendance register'), findsOneWidget);
    expect(find.text('Daily punch'), findsOneWidget);
    expect(find.text('Working hours'), findsOneWidget);
    expect(find.text('Leave taken'), findsOneWidget);
    expect(find.text('Corrections'), findsOneWidget);
    expect(find.text('Overtime hours'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Daily punch report renders rows + Download', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(const DailyPunchReportPage()));
    await _settle(t);
    expect(find.text('Asha Rao'), findsWidgets);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.text('EMP CODE'), findsOneWidget);
    expect(find.text('NAME'), findsOneWidget);
    final headerFilters = t.widgetList<AppTableHeaderFilter>(
      find.byType(AppTableHeaderFilter),
    );
    expect(
      headerFilters.map((filter) => filter.headerLabel),
      containsAllInOrder(['BRANCH', 'DATE', 'STATUS']),
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('Daily punch compact layout owns Branch + Date + Status FAB', (
    t,
  ) async {
    _size(t, const Size(360, 800));
    await t.pumpWidget(_wrap(const DailyPunchReportPage()));
    await _settle(t);

    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.textContaining('Filters'), findsNothing);
    expect(find.byType(DataTable), findsNothing);
    expect(find.byKey(const ValueKey('hr-report-card-0')), findsOneWidget);
    final fab = t.widget<FilterFab>(find.byType(FilterFab));
    expect(fab.filters.map((filter) => filter.label), [
      'Branch',
      'Date range',
      'Status',
    ]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'all HR report desktop headers and compact FABs keep filter parity',
    (t) async {
      final cases = <(Widget, List<String>, List<String>)>[
        (
          const DailyPunchReportPage(),
          ['Branch', 'Date range', 'Status'],
          ['BRANCH', 'DATE', 'STATUS'],
        ),
        (const WorkingHoursReportPage(), ['Branch', 'Date range'], ['BRANCH']),
        (
          const LeaveTakenReportPage(),
          ['Branch', 'Leave type', 'Paid', 'Date range'],
          ['BRANCH', 'LEAVE TYPE', 'PAID'],
        ),
        (
          const CorrectionReportPage(),
          ['Reason category', 'Branch', 'Date range'],
          ['REASON CATEGORY'],
        ),
        (const OvertimeReportPage(), ['Branch', 'Date range'], ['BRANCH']),
      ];

      for (final (page, compactLabels, desktopHeaders) in cases) {
        _size(t, const Size(360, 900));
        await t.pumpWidget(_wrap(page));
        await _settle(t);
        final fab = t.widget<FilterFab>(find.byType(FilterFab));
        expect(fab.filters.map((filter) => filter.label), compactLabels);
        expect(t.takeException(), isNull);

        _size(t, const Size(1440, 1000));
        await t.pumpWidget(_wrap(page));
        await _settle(t);
        final headers = t
            .widgetList<AppTableHeaderFilter>(find.byType(AppTableHeaderFilter))
            .map((filter) => filter.headerLabel)
            .toList();
        expect(headers, desktopHeaders);
        expect(t.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'all HR reports use cards below 1024 and tables from 1024 in light + dark',
    (t) async {
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      t.view.devicePixelRatio = 1.0;

      final pages = <Widget Function()>[
        () => const DailyPunchReportPage(),
        () => const WorkingHoursReportPage(),
        () => const LeaveTakenReportPage(),
        () => const CorrectionReportPage(),
        () => const OvertimeReportPage(),
      ];
      const widths = <double>[320, 360, 390, 768, 900, 901, 1023, 1024, 1440];

      for (final dark in <bool>[false, true]) {
        for (final page in pages) {
          for (final width in widths) {
            t.view.physicalSize = Size(width, 1000);
            await t.pumpWidget(_wrap(page(), dark: dark));
            await _settle(t);

            final usesTable = width >= 1024;
            expect(
              find.byType(DataTable),
              usesTable ? findsOneWidget : findsNothing,
              reason: 'table ownership at ${width.toInt()}px, dark=$dark',
            );
            expect(
              find.byKey(const ValueKey('hr-report-card-0')),
              usesTable ? findsNothing : findsOneWidget,
              reason: 'card ownership at ${width.toInt()}px, dark=$dark',
            );
            expect(
              find.byType(FloatingActionButton),
              usesTable ? findsNothing : findsOneWidget,
              reason: 'filter ownership at ${width.toInt()}px, dark=$dark',
            );
            expect(
              t.takeException(),
              isNull,
              reason: 'paint/overflow at ${width.toInt()}px, dark=$dark',
            );
          }
        }
      }
    },
  );

  testWidgets(
    'compact report cards preserve totals where the report has them',
    (t) async {
      _size(t, const Size(768, 1000));
      for (final page in const <Widget>[
        WorkingHoursReportPage(),
        CorrectionReportPage(),
        OvertimeReportPage(),
      ]) {
        await t.pumpWidget(_wrap(page));
        await _settle(t);
        expect(find.byKey(const ValueKey('hr-report-totals')), findsOneWidget);
        expect(find.byType(DataTable), findsNothing);
        expect(t.takeException(), isNull);
      }
    },
  );

  testWidgets('Working hours report renders full-scope totals', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(const WorkingHoursReportPage()));
    await _settle(t);
    expect(find.text('Asha Rao'), findsWidgets);
    expect(find.text('Totals'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Leave taken report renders the leave type + paid chip', (
    t,
  ) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(const LeaveTakenReportPage()));
    await _settle(t);
    expect(find.text('Casual Leave'), findsOneWidget);
    expect(find.text('Paid'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets('Correction report groups by reason category', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(const CorrectionReportPage()));
    await _settle(t);
    expect(find.text('Forgot to punch'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'OT report shows the gated-cost note (cost unavailable until Day 9)',
    (t) async {
      _size(t, const Size(1560, 1000));
      await t.pumpWidget(_wrap(const OvertimeReportPage()));
      await _settle(t);
      expect(find.textContaining('available once OT payout'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'report — range_too_large shows an inline hint, not a retry view',
    (t) async {
      _size(t, const Size(1560, 1000));
      await t.pumpWidget(
        _wrap(const DailyPunchReportPage(), error: _dio('range_too_large')),
      );
      await _settle(t);
      expect(find.text('Retry'), findsNothing);
      expect(find.textContaining('shorter range'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('report — a connection error shows the retry view', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(
      _wrap(
        const DailyPunchReportPage(),
        error: DioException(
          requestOptions: RequestOptions(path: '/v1/reports/hr/daily-punch'),
          type: DioExceptionType.connectionError,
        ),
      ),
    );
    await _settle(t);
    expect(find.text('Retry'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('reports — clean (takeException null) at 1560 / 360', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;
    for (final page in <Widget>[
      const ReportsPage(),
      const DailyPunchReportPage(),
      const WorkingHoursReportPage(),
      const LeaveTakenReportPage(),
      const CorrectionReportPage(),
      const OvertimeReportPage(),
    ]) {
      for (final s in const <Size>[Size(1560, 1000), Size(360, 800)]) {
        t.view.physicalSize = s;
        await t.pumpWidget(_wrap(page));
        await _settle(t);
        expect(
          t.takeException(),
          isNull,
          reason: 'paint/overflow at ${s.width.toInt()}x${s.height.toInt()}',
        );
      }
    }
  });
}
