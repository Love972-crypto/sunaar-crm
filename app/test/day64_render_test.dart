import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/holiday_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/holiday_calendar_page.dart';

// Day-64 leave/holiday â†’ attendance integration + holiday calendar. Locks the NEW model parse
// paths (leave_spans / holidays / on_leave roster counts) plus the HolidayCalendarPage render.
// Mirrors leave_render_test / attendance_views_render_test 1:1: a _DummyClient extends
// ApiClient(AppState()), fake â€¦Api subclasses, _wrap MultiProvider with setSession, timed
// _settle() pumps at dpr=1.0 â€” NEVER pumpAndSettle (BrandLoadingView carries a repeating anim).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

// A holiday-list endpoint that either returns canned rows or throws (the no_branch path).
class _FakeHolidayApi extends HolidayApi {
  _FakeHolidayApi({this.holidays = const [], this.listError})
    : super(_DummyClient());

  final List<Holiday> holidays;
  final Object? listError;

  @override
  Future<List<Holiday>> list({String? branchId, int? year}) async {
    if (listError != null) throw listError!;
    return holidays;
  }
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(this._branches) : super(_DummyClient());
  final List<Branch> _branches;

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => BranchPage(
    items: _branches,
    page: 1,
    limit: limit,
    total: _branches.length,
  );
}

Holiday _hol({
  String id = 'h1',
  String? branchId,
  String date = '2026-12-25',
  String name = 'Christmas',
  String type = 'gazetted',
  bool isPaid = true,
}) => Holiday(
  id: id,
  branchId: branchId,
  date: date,
  name: name,
  type: type,
  isPaid: isPaid,
);

AppState _state({String role = 'admin', String? branchId}) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: branchId,
      role: role,
      name: 'Boss',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrapHolidayPage({
  required _FakeHolidayApi holidayApi,
  List<Branch> branches = const [],
  String role = 'admin',
  String? branchId,
}) {
  final state = _state(role: role, branchId: branchId);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<HolidayApi>.value(value: holidayApi),
      Provider<BranchApi>.value(value: _FakeBranchApi(branches)),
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
      home: const HolidayCalendarPage(),
    ),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

// Let the async fetch (didChangeDependencies â†’ bootstrap â†’ branch.list / holiday.list) settle.
// Timed pumps â€” NEVER pumpAndSettle (BrandLoadingView carries a repeating animation).
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  await tester.pump(const Duration(milliseconds: 60));
}

void main() {
  // 1 â”€ model: AttendanceMonth.fromJson parses the NEW leave/holiday overlay payload.
  // A 1.5 leave_days must NOT floor to 1 (it's a double); holiday_days is an int; the
  // leave span covers its inclusive range; holidayByDate indexes by YYYY-MM-DD.
  test('AttendanceMonth.fromJson â€” leave_spans + holidays + summary overlay', () {
    final m = AttendanceMonth.fromJson({
      'month': '2026-06',
      'records': const [],
      'summary': {
        'present_days': 18,
        'late_days': 1,
        'half_days': 0,
        'recorded_days': 19,
        // The backend casts leave_days to ::float (attendance.js ~L397), so node-pg returns a
        // real JS number (NOT a NUMERIC string like late_fine_amount) â†’ JSON emits 1.5. A
        // half-day still counts 0.5, so the field MUST stay a double (never floored to an int).
        'leave_days': 1.5,
        'holiday_days': 2, // COUNT(*)::int â†’ a plain JSON integer
      },
      'leave_spans': [
        {
          'from_date': '2026-06-15',
          'to_date': '2026-06-17',
          'leave_type_key': 'EL',
          'is_half_day': false,
        },
      ],
      'holidays': [
        {'date': '2026-06-26', 'name': 'Test Holiday', 'type': 'gazetted'},
      ],
    });

    expect(m.summary.leaveDays, 1.5);
    expect(m.summary.holidayDays, 2);

    // The span is inclusive â€” a day inside the range is covered, one outside is not.
    expect(m.leaveOn('2026-06-16'), isNotNull);
    expect(m.leaveOn('2026-06-16')!.leaveTypeKey, 'EL');
    expect(m.leaveOn('2026-06-20'), isNull);

    // The holiday is indexed by its date key with the right name.
    expect(m.holidayByDate['2026-06-26'], isNotNull);
    expect(m.holidayByDate['2026-06-26']!.name, 'Test Holiday');
  });

  // 2 â”€ model: BranchRoster.fromJson parses the NEW on_leave / on_holiday counts and the
  // on_leave row status.
  test(
    'BranchRoster.fromJson â€” on_leave / on_holiday counts + row status',
    () {
      final r = BranchRoster.fromJson({
        'branch': {'name': 'HQ'},
        'date': '2026-06-10',
        'counts': {
          'in': 1,
          'not_yet': 1,
          'done': 0,
          'on_leave': 2,
          'on_holiday': 1,
        },
        'roster': [
          {'user_id': 'u1', 'name': 'Asha', 'status': 'on_leave'},
        ],
      });

      expect(r.onLeaveCount, 2);
      expect(r.onHolidayCount, 1);
      expect(r.roster.single.status, 'on_leave');
      expect(r.roster.single.name, 'Asha');
    },
  );

  // 3 â”€ HolidayCalendarPage renders for an admin with exactly ONE branch (auto-selected) and
  // surfaces the single holiday's name (no crash; content not the loader).
  testWidgets('HolidayCalendarPage - admin combined tabs show company holiday', (
    tester,
  ) async {
    _wide(tester);
    final year = DateTime.now().year;
    await tester.pumpWidget(
      _wrapHolidayPage(
        role: 'admin',
        branches: const [Branch(id: 'b1', name: 'HQ Bengaluru')],
        holidayApi: _FakeHolidayApi(
          holidays: [_hol(name: 'Independence Day', date: '$year-08-15')],
        ),
      ),
    );
    await _settle(tester);
    // The page built into content (not stuck on the loader) and shows the holiday name.
    expect(find.text('Independence Day'), findsWidgets);
    expect(find.text('Company holidays - 1'), findsOneWidget);
    expect(
      find.text('Holiday calendar'),
      findsOneWidget,
    ); // content header proves the page rendered inside the branded AppShell
    expect(find.byKey(const ValueKey('holiday-branch-picker')), findsNothing);
    expect(find.byKey(const ValueKey('holiday-scope-company')), findsOneWidget);
    expect(find.byKey(const ValueKey('holiday-scope-branch')), findsOneWidget);
    final statSize = tester.getSize(
      find.byKey(const ValueKey('holiday-stat-company-wide')),
    );
    expect(statSize.width, greaterThan(300));
    final statTop = tester
        .getTopLeft(find.byKey(const ValueKey('holiday-stat-total')))
        .dy;
    final tabsTop = tester
        .getTopLeft(find.byKey(const ValueKey('holiday-scope-company')))
        .dy;
    expect(statTop, lessThan(tabsTop));
    final yearControlSize = tester.getSize(
      find.byKey(const ValueKey('holiday-year-navigator')),
    );
    expect(yearControlSize.width, lessThanOrEqualTo(180));
    expect(yearControlSize.height, lessThanOrEqualTo(42));

    final janHeight = tester
        .getSize(find.byKey(const ValueKey('holiday-month-card-1')))
        .height;
    final marHeight = tester
        .getSize(find.byKey(const ValueKey('holiday-month-card-3')))
        .height;
    final augHeight = tester
        .getSize(find.byKey(const ValueKey('holiday-month-card-8')))
        .height;

    expect(janHeight, closeTo(marHeight, 0.1));
    expect(augHeight, closeTo(janHeight, 0.1));
    // Sanity cap that a month card isn't absurdly tall. The page now renders inside AppShell,
    // whose 72px nav rail narrows the content, so cards are marginally taller than the old
    // full-bleed layout (the equal-height checks above are the real grid-consistency guard).
    expect(janHeight, lessThan(360));
  });

  testWidgets('HolidayCalendarPage â€” empty year stays usable at 390px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final year = DateTime.now().year;
    await tester.pumpWidget(
      _wrapHolidayPage(
        role: 'admin',
        branches: const [Branch(id: 'b1', name: 'Jaipur')],
        holidayApi: _FakeHolidayApi(),
      ),
    );
    await _settle(tester);

    expect(find.text('Holiday calendar'), findsOneWidget);
    expect(find.text('No company holidays for $year'), findsOneWidget);
    expect(find.text('Add holiday'), findsNothing);
    expect(find.byTooltip('Change year $year'), findsOneWidget);
    expect(find.byKey(const ValueKey('holiday-branch-picker')), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byTooltip('Add holiday'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'HolidayCalendarPage - phone hides calendar grid and keeps holiday list',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final year = DateTime.now().year;
      await tester.pumpWidget(
        _wrapHolidayPage(
          role: 'admin',
          branches: const [Branch(id: 'b1', name: 'Jaipur')],
          holidayApi: _FakeHolidayApi(
            holidays: [_hol(name: 'Independence Day', date: '$year-08-15')],
          ),
        ),
      );
      await _settle(tester);

      expect(find.text('Independence Day'), findsWidgets);
      expect(find.byTooltip('Change year $year'), findsOneWidget);
      expect(find.byKey(const ValueKey('holiday-branch-picker')), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byKey(const ValueKey('holiday-month-card-8')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('HolidayCalendarPage - compact tablet hides calendar grid', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(768, 1024);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final year = DateTime.now().year;
    await tester.pumpWidget(
      _wrapHolidayPage(
        role: 'admin',
        branches: const [Branch(id: 'b1', name: 'Jaipur')],
        holidayApi: _FakeHolidayApi(
          holidays: [_hol(name: 'Independence Day', date: '$year-08-15')],
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('Independence Day'), findsWidgets);
    expect(find.byKey(const ValueKey('holiday-month-card-8')), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('HolidayCalendarPage - narrow desktop uses compact year action', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final year = DateTime.now().year;
    await tester.pumpWidget(
      _wrapHolidayPage(
        role: 'admin',
        branches: const [Branch(id: 'b1', name: 'Jaipur')],
        holidayApi: _FakeHolidayApi(
          holidays: [_hol(name: 'Independence Day', date: '$year-08-15')],
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('Holiday calendar'), findsOneWidget);
    expect(find.byTooltip('Change year $year'), findsOneWidget);
    expect(find.text('Add holiday'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 4 â”€ HolidayCalendarPage for a manager whose backend reports no_branch_assigned â†’
  // the "not assigned to a branch yet. Contact your admin." empty/error state.
  testWidgets(
    'HolidayCalendarPage â€” manager no_branch â†’ contact-admin state',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrapHolidayPage(
          role: 'manager',
          branchId: null,
          holidayApi: _FakeHolidayApi(
            listError: DioException(
              requestOptions: RequestOptions(path: '/v1/holidays'),
              response: Response(
                requestOptions: RequestOptions(path: '/v1/holidays'),
                statusCode: 403,
                data: const {'error': 'no_branch_assigned'},
              ),
            ),
          ),
        ),
      );
      await _settle(tester);
      expect(find.textContaining('not assigned to a branch'), findsOneWidget);
      // The no_branch error suppresses the Retry affordance (retry would just 403 again).
      expect(find.text('Retry'), findsNothing);
    },
  );

  // 5 - Admin combined view splits Company and Branch holidays into tabs while keeping admin actions.
  testWidgets(
    'HolidayCalendarPage - combined view uses Company / Branch tabs',
    (tester) async {
      _wide(tester);
      final year = DateTime.now().year;
      await tester.pumpWidget(
        _wrapHolidayPage(
          role: 'admin',
          branches: const [
            Branch(id: 'b1', name: 'HQ Bengaluru'),
            Branch(id: 'b2', name: 'Jaipur'),
          ],
          holidayApi: _FakeHolidayApi(
            holidays: [
              _hol(name: 'Diwali', date: '$year-11-01'),
              _hol(
                id: 'h2',
                name: 'Foundation Day',
                date: '$year-07-01',
                branchId: 'b1',
              ),
            ],
          ),
        ),
      );
      await _settle(tester);

      expect(find.byKey(const ValueKey('holiday-branch-picker')), findsNothing);
      expect(find.text('All branches'), findsNothing);

      expect(find.text('Diwali'), findsWidgets);
      expect(find.text('Foundation Day'), findsNothing);
      expect(find.textContaining('read-only'), findsNothing);
      expect(find.text('Add holiday'), findsOneWidget);
      expect(find.byTooltip('Edit'), findsWidgets);
      expect(find.byTooltip('Delete'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('holiday-scope-branch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.text('Foundation Day'), findsWidgets);
      expect(find.text('Branch holidays - 1'), findsOneWidget);
      expect(find.text('Diwali'), findsNothing);

      await tester.drag(
        find.byKey(const ValueKey('holiday-scope-swipe-area')),
        const Offset(420, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.text('Diwali'), findsWidgets);
      expect(find.text('Company holidays - 1'), findsOneWidget);
      expect(find.text('Foundation Day'), findsNothing);

      await tester.drag(
        find.byKey(const ValueKey('holiday-scope-swipe-area')),
        const Offset(-420, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.text('Foundation Day'), findsWidgets);
      expect(find.text('Branch holidays - 1'), findsOneWidget);
      expect(find.text('Diwali'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
