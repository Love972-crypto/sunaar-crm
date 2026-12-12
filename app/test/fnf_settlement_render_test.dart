import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/fnf_settlement.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/fnf_settlement_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/fnf_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'support/hrms_visual_golden.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotificationsController extends NotificationsController {
  _FakeNotificationsController(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _FakeFnfApi extends FnfApi {
  _FakeFnfApi({this.items = const []}) : super(_DummyClient());

  final List<FnfSettlement> items;
  final List<
    ({
      int page,
      int limit,
      String? status,
      String? search,
      DateTime? lastWorkingFrom,
      DateTime? lastWorkingTo,
    })
  >
  pageCalls = [];

  List<FnfSettlement> _filtered({
    String? status,
    String? search,
    String? empCode,
    String? name,
    DateTime? lastWorkingFrom,
    DateTime? lastWorkingTo,
  }) {
    final query = search?.trim().toLowerCase() ?? '';
    final codeNeedle = empCode?.trim().toLowerCase() ?? '';
    final nameNeedle = name?.trim().toLowerCase() ?? '';
    return items.where((item) {
      if (status != null && status.isNotEmpty && item.status != status) {
        return false;
      }
      if (query.isNotEmpty &&
          !(item.employeeName ?? '').toLowerCase().contains(query) &&
          !(item.empCode ?? '').toLowerCase().contains(query)) {
        return false;
      }
      // Per-column identity funnels — contains on ONE column each, like the server.
      if (codeNeedle.isNotEmpty &&
          !(item.empCode ?? '').toLowerCase().contains(codeNeedle)) {
        return false;
      }
      if (nameNeedle.isNotEmpty &&
          !(item.employeeName ?? '').toLowerCase().contains(nameNeedle)) {
        return false;
      }
      final lastWorkingDay = DateTime.tryParse(item.lastWorkingDay);
      if (lastWorkingFrom != null &&
          (lastWorkingDay == null ||
              lastWorkingDay.isBefore(lastWorkingFrom))) {
        return false;
      }
      if (lastWorkingTo != null &&
          (lastWorkingDay == null || lastWorkingDay.isAfter(lastWorkingTo))) {
        return false;
      }
      return true;
    }).toList();
  }

  @override
  Future<List<FnfSettlement>> list({
    String? status,
    String? search,
    DateTime? lastWorkingFrom,
    DateTime? lastWorkingTo,
    int page = 1,
    int limit = 100,
  }) async {
    return _filtered(
      status: status,
      search: search,
      lastWorkingFrom: lastWorkingFrom,
      lastWorkingTo: lastWorkingTo,
    );
  }

  @override
  Future<FnfPage> listPaged({
    String? status,
    String? search,
    String? empCode,
    String? name,
    DateTime? lastWorkingFrom,
    DateTime? lastWorkingTo,
    int page = 1,
    int limit = 100,
  }) async {
    pageCalls.add((
      page: page,
      limit: limit,
      status: status,
      search: search,
      lastWorkingFrom: lastWorkingFrom,
      lastWorkingTo: lastWorkingTo,
    ));
    final out = _filtered(
      status: status,
      search: search,
      empCode: empCode,
      name: name,
      lastWorkingFrom: lastWorkingFrom,
      lastWorkingTo: lastWorkingTo,
    );
    final start = (page - 1) * limit;
    final end = (start + limit).clamp(0, out.length);
    return FnfPage(
      data: start >= out.length ? const [] : out.sublist(start, end),
      page: page,
      limit: limit,
      total: out.length,
    );
  }
}

const _paidSettlement = FnfSettlement(
  id: 'fnf-1',
  userId: 'employee-1',
  employeeName: 'Ramesh Kumar',
  empCode: 'EMP-0042',
  lastWorkingDay: '2026-06-30',
  status: 'paid',
  dues: [
    FnfLine(key: 'earned_salary', label: 'Earned salary', amount: 30000),
    FnfLine(key: 'leave_encashment', label: 'Leave encashment', amount: 2500),
  ],
  recoveries: [
    FnfLine(key: 'loan_recovery', label: 'Loan recovery', amount: 4500),
  ],
  netSettled: 28000,
  paidAt: '2026-07-02T10:00:00Z',
);

AppState _adminState() {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'admin-1',
      tenantId: 'tenant-1',
      role: 'admin',
      name: 'Admin',
    ),
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
  );
  return state;
}

Widget _wrap({
  required List<FnfSettlement> items,
  required ThemeMode themeMode,
  _FakeFnfApi? api,
}) {
  final state = _adminState();
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotificationsController(notificationApi, state);
  addTearDown(notifications.dispose);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<FnfApi>.value(value: api ?? _FakeFnfApi(items: items)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: const HrmsClayScope(child: FnfSettlementPage()),
    ),
  );
}

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void _expectClayBodyAndFrozenChrome(WidgetTester tester) {
  final scopes = tester
      .widgetList<HrmsClayScope>(find.byType(HrmsClayScope))
      .toList();
  expect(scopes.where((scope) => scope.enabled), isNotEmpty);
  expect(scopes.where((scope) => !scope.enabled), isNotEmpty);
}

void main() {
  setUpAll(loadHrmsVisualFonts);

  testWidgets(
    '360px light renders the empty Full & Final state without overflow',
    (tester) async {
      _setViewport(tester, const Size(360, 800));
      await tester.pumpWidget(
        _wrap(items: const [], themeMode: ThemeMode.light),
      );
      await _settle(tester);

      _expectClayBodyAndFrozenChrome(tester);
      expect(find.text('Full & Final'), findsWidgets);
      expect(find.text('No settlements yet'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.textContaining('Filters'), findsNothing);
      expect(
        tester.takeException(),
        isNull,
        reason:
            'The 360px light layout must not overflow or throw while painting.',
      );
    },
  );

  testWidgets('1024px dark renders a paid settlement without overflow', (
    tester,
  ) async {
    _setViewport(tester, const Size(1024, 900));
    await tester.pumpWidget(
      _wrap(items: const [_paidSettlement], themeMode: ThemeMode.dark),
    );
    await _settle(tester);

    _expectClayBodyAndFrozenChrome(tester);
    expect(find.text('Full & Final'), findsWidgets);
    expect(find.text('Ramesh Kumar'), findsOneWidget);
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('NET SETTLED'), findsOneWidget);
    expect(find.text('Paid'), findsOneWidget);
    expect(
      Theme.of(tester.element(find.text('Ramesh Kumar'))).brightness,
      Brightness.dark,
    );
    expect(
      tester.takeException(),
      isNull,
      reason:
          'The 1024px dark layout must not overflow or throw while painting.',
    );
  });

  for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
    final modeLabel = themeMode == ThemeMode.dark ? 'dark' : 'light';
    testWidgets('1023 cards and 1024 atomic table render in $modeLabel mode', (
      tester,
    ) async {
      _setViewport(tester, const Size(1023, 1000));
      await tester.pumpWidget(
        _wrap(items: const [_paidSettlement], themeMode: themeMode),
      );
      await _settle(tester);

      expect(find.byType(DataTable), findsNothing);
      expect(find.text('Net settled'), findsOneWidget);
      expect(find.byType(AppTablePaginationFooter), findsNothing);
      expect(find.byType(FilterFab), findsOneWidget);
      final compactFab = tester.widget<FilterFab>(find.byType(FilterFab));
      expect(
        compactFab.filters.map((filter) => filter.label),
        orderedEquals(const ['Last working day', 'Status']),
      );
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(1024, 1000);
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byType(DataTable), findsOneWidget);
      final registryFinder = find.byType(AppPagedDataTable<FnfSettlement>);
      final registry = tester.widget<AppPagedDataTable<FnfSettlement>>(
        registryFinder,
      );
      expect(registry.pageSize, 50);
      expect(registry.naturalHeight, isTrue);
      expect(registry.columnFilters.keys, orderedEquals(const [2, 6]));
      expect(
        registry.columnFilters.values.map((filter) => filter.label),
        orderedEquals(const ['Last working day', 'Status']),
      );
      expect(find.byType(FilterFab), findsNothing);
      expect(tester.getSize(registryFinder).height, lessThan(600));
      expect(find.text('EMP CODE'), findsOneWidget);
      expect(find.text('NET SETTLED'), findsOneWidget);
      expect(find.byType(AppTablePaginationFooter), findsOneWidget);
      expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('compact FnF appends one 50-row server page at a time', (
    tester,
  ) async {
    _setViewport(tester, const Size(900, 1200));
    final settlements = [
      for (var i = 1; i <= 51; i++)
        FnfSettlement(
          id: 'fnf-$i',
          userId: 'user-$i',
          employeeName: i == 51 ? 'Window 51 employee' : 'Employee $i',
          empCode: 'EMP-${i.toString().padLeft(4, '0')}',
          lastWorkingDay: '2026-06-30',
          status: 'draft',
        ),
    ];
    final api = _FakeFnfApi(items: settlements);
    await tester.pumpWidget(
      _wrap(items: settlements, themeMode: ThemeMode.light, api: api),
    );
    await _settle(tester);

    expect(find.text('Window 51 employee'), findsNothing);
    expect(api.pageCalls.first.limit, 50);
    final loadMore = find.widgetWithText(AppButton, 'Load 50 more');
    await tester.ensureVisible(loadMore);
    await tester.pumpAndSettle();
    await tester.tap(loadMore);
    await _settle(tester);
    expect(find.text('Window 51 employee'), findsOneWidget);
    expect(
      api.pageCalls.any((call) => call.page == 2 && call.limit == 50),
      isTrue,
    );
  });

  testWidgets(
    'compact status filter resets paging and filtered empty can clear all',
    (tester) async {
      _setViewport(tester, const Size(900, 1200));
      final settlements = [
        for (var i = 1; i <= 51; i++)
          FnfSettlement(
            id: 'fnf-$i',
            userId: 'user-$i',
            employeeName: 'Draft employee $i',
            empCode: 'EMP-${i.toString().padLeft(4, '0')}',
            lastWorkingDay: '2026-06-30',
            status: 'draft',
          ),
      ];
      final api = _FakeFnfApi(items: settlements);
      await tester.pumpWidget(
        _wrap(items: settlements, themeMode: ThemeMode.light, api: api),
      );
      await _settle(tester);

      final loadMore = find.widgetWithText(AppButton, 'Load 50 more');
      await tester.ensureVisible(loadMore);
      await tester.pumpAndSettle();
      await tester.tap(loadMore);
      await _settle(tester);
      expect(api.pageCalls.last.page, 2);

      final fab = tester.widget<FilterFab>(find.byType(FilterFab));
      fab.filters[1].onChanged('paid');
      await _settle(tester);

      expect(api.pageCalls.last.page, 1);
      expect(api.pageCalls.last.limit, 50);
      expect(api.pageCalls.last.status, 'paid');
      expect(find.text('No matching settlements'), findsOneWidget);
      expect(find.text('Clear filters & search'), findsOneWidget);

      await tester.tap(find.text('Clear filters & search'));
      await _settle(tester);
      expect(api.pageCalls.last.page, 1);
      expect(api.pageCalls.last.status, isNull);
      expect(api.pageCalls.last.lastWorkingFrom, isNull);
      expect(api.pageCalls.last.lastWorkingTo, isNull);
      expect(find.text('Draft employee 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('desktop date and status filters reach the exact page request', (
    tester,
  ) async {
    _setViewport(tester, const Size(1024, 900));
    final api = _FakeFnfApi(items: const [_paidSettlement]);
    await tester.pumpWidget(
      _wrap(
        items: const [_paidSettlement],
        themeMode: ThemeMode.light,
        api: api,
      ),
    );
    await _settle(tester);

    final registry = tester.widget<AppPagedDataTable<FnfSettlement>>(
      find.byType(AppPagedDataTable<FnfSettlement>),
    );
    registry.columnFilters[2]!.onChanged('last_30_days');
    registry.columnFilters[6]!.onChanged('paid');
    await _settle(tester);

    final call = api.pageCalls.last;
    expect(call.page, 1);
    expect(call.limit, 50);
    expect(call.status, 'paid');
    expect(call.lastWorkingFrom, isNotNull);
    expect(call.lastWorkingTo, isNotNull);
    expect(call.search, '');
    expect(tester.takeException(), isNull);
  });

  testWidgets('visual capture — paid settlement at 1024 dark', (tester) async {
    await runHrmsVisualTest(tester, const Size(1024, 900), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _wrap(items: const [_paidSettlement], themeMode: ThemeMode.dark),
        ),
      );
      await _settle(tester);

      expect(find.text('Ramesh Kumar'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/fnf-1024-dark-paid.png'),
      );
    });
  });
}
