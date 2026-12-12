import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/payroll_run.dart';
import 'package:anvatrix_crm/models/payroll_run_line.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/finalized_payroll_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_run_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

// Day 7 — FinalizedPayrollPage (run-history) render smoke. A fake PayrollRunApi (no network)
// feeds the finalized/paid history list; the page mounts DIRECTLY via MultiProvider (no GoRoute).
// Asserts: the lifecycle columns + a status chip render, the read-only detail sheet opens (frozen
// reads), and every state (loading / empty / error / success) is clean (takeException null) across
// 1560 / 900 / 360.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

/// A fake run API: returns the seeded finalized/paid runs from [list] and a fixed detail from
/// [get]. `error == true` makes every call throw so the error/retry state renders.
class _FakePayrollRunApi extends PayrollRunApi {
  _FakePayrollRunApi({
    this.finalized = const [],
    this.paid = const [],
    this.error = false,
    this.moduleDelays = const {},
  }) : super(_DummyClient());

  final List<PayrollRun> finalized;
  final List<PayrollRun> paid;
  final bool error;
  final Map<String, Duration> moduleDelays;
  final List<
    ({
      String? status,
      DateTime? periodStartFrom,
      DateTime? periodStartTo,
      String? module,
      String? groupScope,
      int page,
      int limit,
    })
  >
  pageCalls = [];

  List<PayrollRun> _filtered(
    List<PayrollRun> source, {
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
  }) {
    return source.where((run) {
      final periodStart = DateTime.tryParse(run.periodStart);
      if (periodStartFrom != null &&
          (periodStart == null || periodStart.isBefore(periodStartFrom))) {
        return false;
      }
      if (periodStartTo != null &&
          (periodStart == null || periodStart.isAfter(periodStartTo))) {
        return false;
      }
      if (module != null && payrollRunModuleLabel(run) != module) {
        return false;
      }
      if (groupScope != null && payrollRunGroupScopeKey(run) != groupScope) {
        return false;
      }
      return true;
    }).toList();
  }

  @override
  Future<List<PayrollRun>> list({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async {
    if (error) {
      throw DioException(
        requestOptions: RequestOptions(path: '/v1/payroll-runs'),
      );
    }
    final source = status == 'paid'
        ? paid
        : status == 'finalized'
        ? finalized
        : [...finalized, ...paid];
    return _filtered(
      source,
      periodStartFrom: periodStartFrom,
      periodStartTo: periodStartTo,
      module: module,
      groupScope: groupScope,
    );
  }

  @override
  Future<({List<PayrollRun> data, int page, int limit, int total})> listPaged({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async {
    if (error) {
      throw DioException(
        requestOptions: RequestOptions(path: '/v1/payroll-runs'),
      );
    }
    pageCalls.add((
      status: status,
      periodStartFrom: periodStartFrom,
      periodStartTo: periodStartTo,
      module: module,
      groupScope: groupScope,
      page: page,
      limit: limit,
    ));
    final delay = moduleDelays[module];
    if (delay != null) await Future<void>.delayed(delay);
    final source = status == 'paid'
        ? paid
        : status == 'finalized'
        ? finalized
        : [...finalized, ...paid];
    final filtered = _filtered(
      source,
      periodStartFrom: periodStartFrom,
      periodStartTo: periodStartTo,
      module: module,
      groupScope: groupScope,
    );
    final start = (page - 1) * limit;
    final data = start >= filtered.length
        ? const <PayrollRun>[]
        : filtered.sublist(
            start,
            start + limit < filtered.length ? start + limit : filtered.length,
          );
    return (data: data, page: page, limit: limit, total: filtered.length);
  }

  @override
  Future<PayrollRunDetail> get(String id) async {
    final run = [
      ...finalized,
      ...paid,
    ].firstWhere((r) => r.id == id, orElse: () => const PayrollRun());
    return PayrollRunDetail(
      run: run,
      lines: const [
        PayrollRunLine(
          id: 'l1',
          userId: 'u1',
          paidDays: 28,
          unpaidDays: 2,
          grossEarnings: 28000,
          epf: 1800,
          netPayable: 26200,
          snapshot: {
            'employee': {'name': 'Ramesh Kumar'},
          },
        ),
      ],
    );
  }

  // payoutCsv is unused by the page but part of the surface — keep it inert in the fake.
  @override
  Future<Uint8List> payoutCsv(String id) async => Uint8List(0);
}

PayrollRun _finalizedRun() => const PayrollRun(
  id: 'run-fin',
  periodStart: '2026-05-01',
  periodEnd: '2026-05-31',
  type: 'Monthly payroll',
  status: 'finalized',
  finalizedBy: 'admin-001',
  finalizedAt: '2026-06-02T10:00:00Z',
  totals: RunTotals(employeeCount: 12, netPayable: 845000),
);

PayrollRun _paidRun() => const PayrollRun(
  id: 'run-paid',
  periodStart: '2026-04-01',
  periodEnd: '2026-04-30',
  type: 'Monthly payroll',
  status: 'paid',
  finalizedBy: 'admin-001',
  finalizedAt: '2026-05-02T10:00:00Z',
  paidBy: 'admin-001',
  paidAt: '2026-05-05T09:00:00Z',
  totals: RunTotals(employeeCount: 12, netPayable: 845000),
);

PayrollRun _withoutComplianceRun() => const PayrollRun(
  id: 'run-without-compliance',
  periodStart: '2026-06-01',
  periodEnd: '2026-06-30',
  type: 'Monthly Payroll (without Compliance)',
  status: 'finalized',
  branchId: 'branch-1',
  finalizedBy: 'admin-001',
  finalizedAt: '2026-07-02T10:00:00Z',
  totals: RunTotals(employeeCount: 7, netPayable: 425000),
);

List<PayrollRun> _manyFinalizedRuns(int count) => List.generate(
  count,
  (index) => PayrollRun(
    id: 'run-fin-$index',
    periodStart: '2026-05-01',
    periodEnd: '2026-05-31',
    type: 'Monthly payroll',
    status: 'finalized',
    finalizedBy: 'admin-001',
    finalizedAt:
        '2026-06-02T10:00:${(count - index - 1).toString().padLeft(2, '0')}Z',
    totals: const RunTotals(employeeCount: 12, netPayable: 845000),
  ),
);

AppState _adminState() {
  final state = AppState();
  state.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Owner'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return state;
}

Widget _wrap(_FakePayrollRunApi api, {ThemeMode themeMode = ThemeMode.light}) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<PayrollRunApi>.value(value: api),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: const HrmsClayScope(child: FinalizedPayrollPage()),
    ),
  );
}

void _size(WidgetTester t, Size size) {
  t.view.devicePixelRatio = 1.0;
  t.view.physicalSize = size;
  addTearDown(() {
    t.view.resetViewInsets();
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester t) async {
  await t.pump(); // kick off _load()
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

Future<void> _openRunDetail(WidgetTester t) async {
  final openBtn = find.byTooltip('Open (read-only)');
  if (openBtn.evaluate().isNotEmpty) {
    final openIcon = find.ancestor(
      of: openBtn.first,
      matching: find.byType(IconButton),
    );
    t.widget<IconButton>(openIcon).onPressed!();
  } else {
    final open = find.byWidgetPredicate(
      (widget) => widget is AppButton && widget.label == 'Open',
    );
    expect(open, findsWidgets);
    t.widget<AppButton>(open.first).onPressed!();
  }
  await _settle(t);
}

void main() {
  testWidgets(
    'desktop — lists finalized + paid runs with lifecycle columns + status chips',
    (t) async {
      _size(t, const Size(1560, 1000));
      await t.pumpWidget(
        _wrap(
          _FakePayrollRunApi(finalized: [_finalizedRun()], paid: [_paidRun()]),
        ),
      );
      await _settle(t);

      expect(
        find.text('Payroll history'),
        findsOneWidget,
      ); // standard in-body page header
      // §2.7 column headers (plain captions render UPPERCASE canonically).
      expect(find.text('FINALIZED AMOUNT'), findsOneWidget);
      expect(find.text('PAID AMOUNT'), findsOneWidget);
      expect(find.text('PAYROLL GROUP'), findsOneWidget);
      // Both lifecycle states show a chip.
      expect(find.text('Finalized'), findsWidgets);
      expect(find.text('Paid'), findsWidgets);
      // A frozen finalized amount renders (Indian-grouped).
      expect(find.textContaining('8,45,000'), findsWidgets);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('opening a row → read-only run detail (frozen line)', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(_FakePayrollRunApi(finalized: [_finalizedRun()])));
    await _settle(t);

    await _openRunDetail(t);

    // The shared read-only detail side-sheet + a frozen employee line.
    expect(find.text('Run detail (read-only)'), findsOneWidget);
    expect(find.byKey(const ValueKey('app-side-sheet-host')), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Ramesh Kumar'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('empty — no finalized runs → EmptyState', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(_FakePayrollRunApi()));
    await _settle(t);
    expect(find.text('No finalized payroll runs yet'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('error — failed load → Retry', (t) async {
    _size(t, const Size(1560, 1000));
    await t.pumpWidget(_wrap(_FakePayrollRunApi(error: true)));
    await _settle(t);
    expect(find.text('Retry'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      'clean with compact FAB and desktop header filters in ${mode.name}',
      (t) async {
        addTearDown(() {
          t.view.resetPhysicalSize();
          t.view.resetDevicePixelRatio();
        });
        t.view.devicePixelRatio = 1.0;
        t.view.physicalSize = const Size(1560, 1000);
        await t.pumpWidget(
          _wrap(
            _FakePayrollRunApi(
              finalized: [_finalizedRun()],
              paid: [_paidRun()],
            ),
            themeMode: mode,
          ),
        );
        await _settle(t);

        const sizes = <Size>[
          Size(1560, 1000),
          Size(1440, 1000),
          Size(1024, 1000),
          Size(901, 1000),
          Size(900, 1000),
          Size(768, 1000),
          Size(390, 900),
          Size(360, 800),
          Size(320, 844),
        ];
        for (final s in sizes) {
          t.view.physicalSize = s;
          t.binding.handleMetricsChanged();
          await t.pump();
          t.element(find.byType(FinalizedPayrollPage)).markNeedsBuild();
          await t.pump();
          await t.pump(const Duration(milliseconds: 300));
          await t.pump(const Duration(milliseconds: 40));
          if (s.width < 1024) {
            expect(find.byType(FilterFab), findsOneWidget);
            expect(find.byType(FloatingActionButton), findsOneWidget);
            expect(find.byType(AppSearchableSelect<String?>), findsNothing);
            final fab = t.widget<FilterFab>(find.byType(FilterFab));
            expect(
              fab.filters.map((filter) => filter.label),
              orderedEquals(const [
                'From',
                'Payroll module',
                'Payroll group',
                'Status',
              ]),
            );
            expect(
              fab.filters[1].options.map((option) => option.label),
              orderedEquals(kPayrollRunModuleLabels),
            );
            expect(
              fab.filters[2].options.map((option) => option.label),
              orderedEquals(kPayrollRunGroupScopeLabels.values),
            );
          } else {
            expect(find.byType(FilterFab), findsNothing);
            expect(find.byType(FloatingActionButton), findsNothing);
            expect(find.byType(AppSearchableSelect<String?>), findsNWidgets(4));
            final registry = t.widget<AppPagedDataTable<PayrollRun>>(
              find.byType(AppPagedDataTable<PayrollRun>),
            );
            expect(
              registry.columnFilters.keys,
              orderedEquals(const [0, 6, 7, 8]),
            );
            expect(
              registry.columnFilters.values.map((filter) => filter.label),
              orderedEquals(const [
                'From',
                'Payroll module',
                'Payroll group',
                'Status',
              ]),
            );
          }
          expect(
            t.takeException(),
            isNull,
            reason:
                'paint/overflow error at ${s.width.toInt()}x${s.height.toInt()}',
          );
        }
      },
    );
  }

  testWidgets('desktop header filters forward one exact server scope', (
    t,
  ) async {
    _size(t, const Size(1024, 1000));
    final api = _FakePayrollRunApi(
      finalized: [_finalizedRun(), _withoutComplianceRun()],
      paid: [_paidRun()],
    );
    await t.pumpWidget(_wrap(api));
    await _settle(t);

    final registry = t.widget<AppPagedDataTable<PayrollRun>>(
      find.byType(AppPagedDataTable<PayrollRun>),
    );
    registry.columnFilters[0]!.onChanged('last_30_days');
    registry.columnFilters[6]!.onChanged('Monthly Payroll');
    registry.columnFilters[7]!.onChanged('group_scoped');
    registry.columnFilters[8]!.onChanged('finalized');
    await _settle(t);

    final call = api.pageCalls.last;
    expect(call.status, 'finalized');
    expect(call.module, 'Monthly Payroll');
    expect(call.groupScope, 'group_scoped');
    expect(call.periodStartFrom, isNotNull);
    expect(call.periodStartTo, isNotNull);
    expect(call.periodStartTo!.difference(call.periodStartFrom!).inDays, 29);
    expect(call.page, 1);
    expect(call.limit, 50);
    expect(t.takeException(), isNull);
  });

  testWidgets('compact filtered empty state clears the complete filter scope', (
    t,
  ) async {
    _size(t, const Size(900, 1000));
    final api = _FakePayrollRunApi(finalized: [_finalizedRun()]);
    await t.pumpWidget(_wrap(api));
    await _settle(t);

    final fab = t.widget<FilterFab>(find.byType(FilterFab));
    fab.filters[1].onChanged('Monthly Payroll (without Compliance)');
    await _settle(t);

    expect(find.text('No matching runs'), findsOneWidget);
    expect(find.text('Clear filters'), findsOneWidget);
    final filteredLockedCalls = api.pageCalls.reversed.take(2).toList();
    expect(filteredLockedCalls.map((call) => call.status).toSet(), {
      'finalized',
      'paid',
    });
    for (final call in filteredLockedCalls) {
      expect(call.module, 'Monthly Payroll (without Compliance)');
      expect(call.page, 1);
      expect(call.limit, 50);
    }
    await t.tap(find.text('Clear filters'));
    await _settle(t);

    expect(find.text('No matching runs'), findsNothing);
    expect(find.text('Monthly Payroll'), findsOneWidget);
    expect(find.byType(FilterFab), findsOneWidget);
    final latestLockedCalls = api.pageCalls.reversed.take(2).toList();
    expect(latestLockedCalls.map((call) => call.status).toSet(), {
      'finalized',
      'paid',
    });
    for (final call in latestLockedCalls) {
      expect(call.periodStartFrom, isNull);
      expect(call.periodStartTo, isNull);
      expect(call.module, isNull);
      expect(call.groupScope, isNull);
      expect(call.page, 1);
      expect(call.limit, 50);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('compact filter race cannot let a stale response replace rows', (
    t,
  ) async {
    _size(t, const Size(900, 1000));
    final api = _FakePayrollRunApi(
      finalized: [_finalizedRun(), _withoutComplianceRun()],
      moduleDelays: const {
        'Monthly Payroll (without Compliance)': Duration(milliseconds: 150),
        'Monthly Payroll': Duration(milliseconds: 5),
      },
    );
    await t.pumpWidget(_wrap(api));
    await _settle(t);

    final fab = t.widget<FilterFab>(find.byType(FilterFab));
    fab.filters[1].onChanged('Monthly Payroll (without Compliance)');
    fab.filters[1].onChanged('Monthly Payroll');
    await t.pump(const Duration(milliseconds: 30));

    expect(find.text('Monthly Payroll'), findsOneWidget);
    expect(find.text('Monthly Payroll (without Compliance)'), findsNothing);
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Monthly Payroll'), findsOneWidget);
    expect(find.text('Monthly Payroll (without Compliance)'), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 1024.0]) {
      testWidgets(
        'run detail side sheet is bounded at ${width.toInt()} in ${mode.name}',
        (t) async {
          _size(t, Size(width, 720));
          await t.pumpWidget(
            _wrap(
              _FakePayrollRunApi(finalized: [_finalizedRun()]),
              themeMode: mode,
            ),
          );
          await _settle(t);
          await _openRunDetail(t);

          final host = find.byKey(const ValueKey('app-side-sheet-host'));
          expect(host, findsOneWidget);
          expect(find.byType(Dialog), findsNothing);
          expect(find.text('Run detail (read-only)'), findsOneWidget);
          expect(find.text('Ramesh Kumar'), findsOneWidget);
          expect(find.byType(ListView), findsWidgets);
          final hostWidth = t.getSize(host).width;
          if (width == 320) {
            expect(hostWidth, 320);
          } else {
            expect(hostWidth, inInclusiveRange(480, 560));
          }
          final title = t.widget<Text>(find.text('Run detail (read-only)'));
          expect(title.style?.fontSize, lessThanOrEqualTo(16));
          expect(t.takeException(), isNull);

          expect(
            find.descendant(of: host, matching: find.byTooltip('Close')),
            findsOneWidget,
          );
          final closeIcon = find.descendant(
            of: host,
            matching: find.byIcon(Icons.close_rounded),
          );
          expect(closeIcon, findsOneWidget);
          await t.tap(closeIcon);
          await t.pumpAndSettle();
          expect(host, findsNothing);
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('mobile — runs shown as cards (no horizontal page scroll)', (
    t,
  ) async {
    _size(t, const Size(360, 900));
    await t.pumpWidget(
      _wrap(
        _FakePayrollRunApi(finalized: [_finalizedRun()], paid: [_paidRun()]),
      ),
    );
    await _settle(t);
    // Card layout still surfaces the key fields + a chip per run.
    expect(find.text('Finalized amount'), findsWidgets);
    expect(find.text('Paid'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    '1023 keeps 50-window cards; 1024 uses exact 50/page table footer',
    (t) async {
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = const Size(1023, 1000);
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      final api = _FakePayrollRunApi(finalized: _manyFinalizedRuns(51));
      await t.pumpWidget(_wrap(api));
      await _settle(t);

      expect(find.byType(DataTable), findsNothing);
      expect(find.text('Load next 50'), findsOneWidget);
      expect(find.textContaining('Total pages:'), findsNothing);

      final loadNext = find.ancestor(
        of: find.text('Load next 50'),
        matching: find.byType(AppButton),
      );
      t.widget<AppButton>(loadNext).onPressed!();
      await _settle(t);
      expect(find.text('Load next 50'), findsNothing);
      expect(t.takeException(), isNull);

      t.view.physicalSize = const Size(1024, 1000);
      t.binding.handleMetricsChanged();
      await t.pump();
      t.element(find.byType(FinalizedPayrollPage)).markNeedsBuild();
      await t.pump();
      await _settle(t);

      expect(find.byType(AppPagedDataTable<PayrollRun>), findsOneWidget);
      expect(find.byType(DataTable), findsOneWidget);
      expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);
      expect(find.text('Load next 50'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
