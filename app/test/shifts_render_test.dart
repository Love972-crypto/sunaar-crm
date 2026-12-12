import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/shift.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/shift_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/shift_form_page.dart';
import 'package:anvatrix_crm/pages/app/shifts_page.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

import 'support/app_text_field_finders.dart';

// Render-verifies the Day-29 Shift screens in every mandatory state + RBAC
// affordance + the mandatory-field validator, wide AND narrow. Fakes the API.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const _s1 = Shift(
  id: '11111111-1111-1111-1111-111111111111',
  name: 'General',
  startTime: '09:30',
  endTime: '18:30',
  weeklyOffDays: [0],
  employeeCount: 5,
);
const _s2 = Shift(
  id: '22222222-2222-2222-2222-222222222222',
  name: 'Night',
  startTime: '22:00',
  endTime: '06:00', // overnight
  isActive: false,
);

List<Shift> _manyShifts(int count) => [
  for (var index = 0; index < count; index++)
    Shift(
      id: 's$index',
      name: 'Shift $index',
      startTime: '09:00',
      endTime: '18:00',
      employeeCount: index,
    ),
];

DioException _dioErr() => DioException(
  requestOptions: RequestOptions(path: '/v1/shifts'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/shifts'),
    statusCode: 500,
    data: const {'error': 'internal_error'},
  ),
  type: DioExceptionType.badResponse,
);

class _FakeShiftApi extends ShiftApi {
  _FakeShiftApi({this.items = const [], this.error, this.createError})
    : super(_DummyClient());
  final List<Shift> items;
  final Object? error;
  final Object? createError;
  bool createCalled = false;
  String? createdName;

  @override
  Future<ShiftPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) async {
    if (error != null) throw error!;
    final query = search?.trim().toLowerCase() ?? '';
    final rows = query.isEmpty
        ? items
        : items
              .where((shift) => shift.name.toLowerCase().contains(query))
              .toList();
    final start = (page - 1) * limit;
    return ShiftPage(
      items: start >= rows.length
          ? const []
          : rows.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: rows.length,
    );
  }

  @override
  Future<ShiftPage> listRegistry({
    String? search,
    bool? active,
    bool? overnight,
    String? weeklyOffDay,
    String? staffing,
    int page = 1,
    int limit = 200,
  }) async {
    if (error != null) throw error!;
    final query = search?.trim().toLowerCase() ?? '';
    final rows = items.where((shift) {
      final matchesSearch =
          query.isEmpty || shift.name.toLowerCase().contains(query);
      final matchesActive = active == null || shift.isActive == active;
      final matchesOvernight =
          overnight == null || shift.isOvernight == overnight;
      final matchesWeeklyOff =
          weeklyOffDay == null ||
          (weeklyOffDay == 'none' && shift.weeklyOffDays.isEmpty) ||
          (weeklyOffDay != 'none' &&
              shift.weeklyOffDays.contains(int.tryParse(weeklyOffDay)));
      final assigned = shift.employeeCount > 0;
      final matchesStaffing =
          staffing == null ||
          (staffing == 'assigned' && assigned) ||
          (staffing == 'unassigned' && !assigned);
      return matchesSearch &&
          matchesActive &&
          matchesOvernight &&
          matchesWeeklyOff &&
          matchesStaffing;
    }).toList();
    final start = (page - 1) * limit;
    return ShiftPage(
      items: start >= rows.length
          ? const []
          : rows.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: rows.length,
    );
  }

  @override
  Future<Shift> create({
    required String name,
    required String startTime,
    required String endTime,
    required int breakMinutes,
    required int lateGraceMin,
    required List<FineSlab> lateFineSlabs,
    required int halfDayAfterLateMin,
    required int absentAfterLateMin,
    required List<int> weeklyOffDays,
  }) async {
    createCalled = true;
    createdName = name;
    if (createError != null) throw createError!;
    return Shift(
      id: _s1.id,
      name: name,
      startTime: startTime,
      endTime: endTime,
      breakMinutes: breakMinutes,
      lateGraceMin: lateGraceMin,
      lateFineSlabs: lateFineSlabs,
      halfDayAfterLateMin: halfDayAfterLateMin,
      absentAfterLateMin: absentAfterLateMin,
      weeklyOffDays: weeklyOffDays,
      employeeCount: _s1.employeeCount,
    );
  }
}

AppState _stateWithRole(String role) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: role, name: 'Tester'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrapShell(
  Widget child, {
  required ShiftApi api,
  AppState? appState,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ShiftApi>.value(value: api),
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
      home: child,
    ),
  );
}

Widget _wrapPage(
  Widget child, {
  required ShiftApi api,
  AppState? appState,
  ThemeMode themeMode = ThemeMode.light,
  bool clay = false,
}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ShiftApi>.value(value: api),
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
      home: clay ? HrmsClayScope(child: child) : child,
    ),
  );
}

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

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _size(WidgetTester tester, double width, [double height = 1200]) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  for (final dark in [false, true]) {
    for (final width in [1023.0, 1024.0]) {
      testWidgets(
        'Shifts filters use ${width >= 1024 ? 'headers' : 'one FAB'} at '
        '${width.toInt()} in ${dark ? 'dark' : 'light'} mode',
        (tester) async {
          _size(tester, width);
          await tester.pumpWidget(
            _wrapShell(
              const ShiftsPage(),
              api: _FakeShiftApi(items: [_s1, _s2]),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          if (width >= 1024) {
            final table = tester.widget<AppPagedDataTable<Shift>>(
              find.byType(AppPagedDataTable<Shift>),
            );
            expect(table.columnFilters.keys, [3, 4, 5, 6]);
            expect(table.columnFilters.values.map((filter) => filter.label), [
              'Next day',
              'Weekly offs',
              'Employees',
              'Status',
            ]);
            expect(find.byType(FilterFab), findsNothing);
          } else {
            final fab = tester.widget<FilterFab>(find.byType(FilterFab));
            expect(fab.filters.map((filter) => filter.label), [
              'Next day',
              'Weekly offs',
              'Employees',
              'Status',
            ]);
            expect(find.byType(DataTable), findsNothing);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('Shifts next-day header filter scopes rows before paging', (
    tester,
  ) async {
    _size(tester, 1024);
    await tester.pumpWidget(
      _wrapShell(const ShiftsPage(), api: _FakeShiftApi(items: [_s1, _s2])),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final table = tester.widget<AppPagedDataTable<Shift>>(
      find.byType(AppPagedDataTable<Shift>),
    );
    table.columnFilters[3]!.onChanged('overnight');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Night'), findsOneWidget);
    expect(find.text('General'), findsNothing);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
  });

  testWidgets('ShiftsPage renders the list with time + overnight + offs', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(const ShiftsPage(), api: _FakeShiftApi(items: [_s1, _s2])),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('General'), findsOneWidget);
    // Canonical AM/PM times stay in separate atomic Start/End columns.
    expect(find.text('09:30 AM'), findsOneWidget);
    expect(find.text('06:30 PM'), findsOneWidget);
    expect(find.text('NEXT DAY'), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget); // _s2 overnight
    expect(find.text('Inactive'), findsOneWidget);
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('SHIFT'), findsOneWidget);
    expect(find.text('WEEKLY OFFS'), findsOneWidget);
    expect(find.text('2 shifts'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Add shift'), findsOneWidget);
  });

  testWidgets('ShiftsPage shows the empty state', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(const ShiftsPage(), api: _FakeShiftApi(items: const [])),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('No shifts yet'), findsOneWidget);
  });

  testWidgets('ShiftsPage no-results can clear search', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(const ShiftsPage(), api: _FakeShiftApi(items: [_s1])),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.enterText(find.byType(TextField).last, 'missing');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('No matching shifts'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('General'), findsOneWidget);
  });

  testWidgets('ShiftsPage shows an error + Retry', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(const ShiftsPage(), api: _FakeShiftApi(error: _dioErr())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Could not load shifts'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('ShiftsPage hides Add for a manager', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapShell(
        const ShiftsPage(),
        api: _FakeShiftApi(items: [_s1]),
        appState: _stateWithRole('manager'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('General'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Add shift'), findsNothing);
  });

  testWidgets('ShiftFormPage (add) renders fields + Create', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrapPage(const ShiftFormPage(), api: _FakeShiftApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Add shift'), findsOneWidget);
    expect(find.text('09:00 AM To 06:00 PM'), findsOneWidget);
    expect(find.text('Start time'), findsOneWidget);
    expect(find.text('Weekly offs'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Create shift'), findsOneWidget);
  });

  testWidgets('ShiftFormPage (add) submits the generated timing name', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeShiftApi(createError: _dioErr());
    await tester.pumpWidget(_wrapPage(const ShiftFormPage(), api: api));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final btn = find.widgetWithText(AppButton, 'Create shift');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(api.createCalled, isTrue);
    expect(api.createdName, '09:00 AM To 06:00 PM');
  });

  testWidgets('ShiftsPage card does not overflow at 360px', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const big = Shift(
      id: '44444444-4444-4444-4444-444444444444',
      name: 'A Very Long Shift Name That Could Wrap Awkwardly',
      startTime: '09:00',
      endTime: '18:00',
      weeklyOffDays: [0, 6],
      employeeCount: 1234,
    );
    await tester.pumpWidget(
      _wrapShell(const ShiftsPage(), api: _FakeShiftApi(items: [big])),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('A Very Long Shift Name'), findsOneWidget);
  });

  testWidgets('ShiftFormPage does not overflow at 390px', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapPage(const ShiftFormPage(), api: _FakeShiftApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.widgetWithText(AppButton, 'Create shift'), findsOneWidget);
  });

  testWidgets('ShiftsPage compact registry windows at 50 rows', (tester) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrapShell(
        const ShiftsPage(),
        api: _FakeShiftApi(items: _manyShifts(60)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(DataTable), findsNothing);
    final registry = tester.widget<InMemoryWindowedListView<Shift>>(
      find.byType(InMemoryWindowedListView<Shift>),
    );
    expect(registry.pageSize, 50);
    expect(registry.items, hasLength(60));
  });

  for (final width in const [320.0, 901.0]) {
    testWidgets(
      'Shift form uses responsive outer padding and AA selected-day ink at ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          _wrapPage(
            const ShiftFormPage(),
            api: _FakeShiftApi(),
            themeMode: ThemeMode.dark,
            clay: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // The outer inset is the shared W4/W5 workforce body contract now
        // (`D-401`), banded by `anvBandFor` at 600/1024, and it lives on the
        // page's own keyed block rather than on the scroll view. 901px is a
        // tablet-band width, not a desktop one. The full ten-width sweep and
        // the rendered-rect proof live in
        // `test/shift_form_body_contract_test.dart`; this pair keeps the
        // check beside the dark-mode day-chip contrast it was written with.
        final expected = width < 600
            ? const EdgeInsets.fromLTRB(16, 16, 16, 12)
            : const EdgeInsets.fromLTRB(28, 24, 28, 16);
        expect(
          tester
              .widget<SingleChildScrollView>(find.byKey(shiftFormScrollKey))
              .padding,
          isNull,
        );
        expect(
          tester.widget<Padding>(find.byKey(shiftFormGutterKey)).padding,
          expected,
        );

        final selectedLabel = tester.widget<Text>(find.text('Su'));
        final selectedChip = tester.widget<AnimatedContainer>(
          find.ancestor(
            of: find.text('Su'),
            matching: find.byType(AnimatedContainer),
          ),
        );
        final selectedDecoration = selectedChip.decoration! as BoxDecoration;
        expect(
          selectedDecoration.color,
          HrmsClayTokens.dark.semanticSurface(AppColors.primary, strong: true),
        );
        expect(
          _contrast(selectedLabel.style!.color!, selectedDecoration.color!),
          greaterThanOrEqualTo(4.5),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'fine editor: Single mode by default (flat fine field + preview + toggle)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrapPage(const ShiftFormPage(), api: _FakeShiftApi()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Single fine'), findsOneWidget);
      expect(find.text('Tiered'), findsOneWidget);
      expect(findAppTextField('Flat late fine (₹)'), findsOneWidget);
      expect(find.text('Fine preview'), findsOneWidget);
    },
  );

  testWidgets(
    'fine editor: switching to Tiered reveals Add tier + a tier row',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrapPage(const ShiftFormPage(), api: _FakeShiftApi()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Tiered'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.widgetWithText(AppButton, 'Add tier'), findsOneWidget);
      expect(findAppTextField('Up to (min)'), findsWidgets);
      expect(findAppTextField('Fine (₹)'), findsWidgets);
    },
  );

  testWidgets('tiered mode (2 tiers) does not overflow at 360px or 390px', (
    tester,
  ) async {
    const tieredShift = Shift(
      id: '55555555-5555-5555-5555-555555555555',
      name: 'Tiered',
      startTime: '09:00',
      endTime: '18:00',
      lateGraceMin: 15,
      lateFineSlabs: [
        FineSlab(uptoMin: 30, fine: '29.00'),
        FineSlab(uptoMin: 119, fine: '50.00'),
      ],
      halfDayAfterLateMin: 120,
      absentAfterLateMin: 240,
    );
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    for (final w in [360.0, 390.0]) {
      tester.view.physicalSize = Size(w, 900);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        _wrapPage(
          const ShiftFormPage(initial: tieredShift),
          api: _FakeShiftApi(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.widgetWithText(AppButton, 'Add tier'),
        findsOneWidget,
        reason: 'tiered @${w}px',
      );
      expect(
        tester.takeException(),
        isNull,
        reason: 'no RenderFlex overflow @${w}px',
      );
    }
  });

  testWidgets(
    'hole #4 regression: blanking the grace field gates Save (no silent default)',
    (tester) async {
      _wide(tester);
      final api = _FakeShiftApi();
      await tester.pumpWidget(_wrapPage(const ShiftFormPage(), api: api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // A fresh form is saveable (no-fine default). Clear the REQUIRED grace threshold.
      await tester.enterText(findAppTextField('Late grace (min)'), '');
      await tester.pump();
      // The authoritative gate names the blocking reason and disables Save — it is NOT
      // silently coerced to 15.
      expect(find.text('Enter the grace minutes.'), findsOneWidget);
      final btn = find.widgetWithText(AppButton, 'Create shift');
      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await tester.pump();
      expect(
        api.createCalled,
        isFalse,
        reason: 'a blank required threshold must block submit',
      );
    },
  );
}
