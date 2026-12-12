import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/sla_breach_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/sla_breach_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Day 174 — the SLA breach report: KPIs + by-stage/branch/agent breakdowns + the breaching-leads list
// from GET /v1/reports/sla-breach. Render tests assert it paints across breakpoints (no overflow),
// shows the breakdowns + the "all caught up" empty state + the capped banner, with a FAKE api.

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

class _FakeSlaApi extends SlaBreachApi {
  _FakeSlaApi(this.report, {this.failFrom = 1 << 30}) : super(_DummyClient());
  final SlaBreachReport report;
  final int
  failFrom; // throw on the failFrom-th call onward (1-indexed) — to test a refresh blip
  int calls = 0;

  @override
  Future<SlaBreachReport> fetch() async {
    calls += 1;
    if (calls >= failFrom)
      throw DioException(
        requestOptions: RequestOptions(path: '/v1/reports/sla-breach'),
      );
    return report;
  }
}

SlaBreachReport _report({bool empty = false, bool capped = false}) =>
    SlaBreachReport(
      rows: empty
          ? const []
          : const [
              SlaBreachRow(
                customerId: 'c1',
                name: 'Rahul Verma',
                lifecycleStage: 'lead',
                agentName: 'Asha Rao',
                branchName: 'HQ Bengaluru',
                dwellMinutes: 3000,
                slaMinutes: 1440,
                overMinutes: 1560,
                alerted: true,
              ),
              SlaBreachRow(
                customerId: 'c2',
                name: 'Priya Shah',
                lifecycleStage: 'opportunity',
                agentName: 'Bal Singh',
                branchName: null,
                dwellMinutes: 5000,
                slaMinutes: 4320,
                overMinutes: 680,
                alerted: false,
              ),
            ],
      byStage: empty
          ? const []
          : const [
              SlaGroup(label: 'lead', count: 1, worstOverMinutes: 1560),
              SlaGroup(label: 'opportunity', count: 1, worstOverMinutes: 680),
            ],
      byBranch: empty
          ? const []
          : const [
              SlaGroup(label: 'HQ Bengaluru', count: 1, worstOverMinutes: 0),
              SlaGroup(label: 'No branch', count: 1, worstOverMinutes: 0),
            ],
      byAgent: empty
          ? const []
          : const [
              SlaGroup(label: 'Asha Rao', count: 1, worstOverMinutes: 1560),
              SlaGroup(label: 'Bal Singh', count: 1, worstOverMinutes: 680),
            ],
      total: empty ? 0 : 2,
      agentsAffected: empty ? 0 : 2,
      worstOverMinutes: empty ? 0 : 1560,
      capped: capped,
    );

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(SlaBreachApi api) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<SlaBreachApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: SlaBreachReportPage(api: api),
    ),
  );
}

void _resize(WidgetTester tester, Size logical) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = logical;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets(
    'desktop renders KPIs + breakdowns + breaching list (no overflow)',
    (tester) async {
      _resize(tester, const Size(1400, 2200));
      final api = _FakeSlaApi(_report());
      await tester.pumpWidget(_host(api));
      await _settle(tester);

      expect(api.calls, greaterThanOrEqualTo(1));
      expect(find.text('Breaching'), findsOneWidget);
      expect(find.text('Agents affected'), findsOneWidget);
      expect(find.text('Worst overdue'), findsOneWidget);
      // Breakdown cards (by stage / by branch / who missed).
      expect(find.text('By stage'), findsOneWidget);
      expect(find.text('By branch'), findsOneWidget);
      expect(find.text('Who missed'), findsOneWidget);
      // The detail list.
      expect(find.text('Breaching leads'), findsOneWidget);
      expect(find.text('Rahul Verma'), findsOneWidget);
      expect(find.text('Priya Shah'), findsOneWidget);
      expect(
        find.text('Export'),
        findsOneWidget,
      ); // export affordance once data is loaded
      expect(tester.takeException(), isNull);
    },
  );

  // Tall viewport so the WHOLE page (KPIs + stacked breakdowns + the leads list) is laid out at this
  // width — a short viewport would leave the list below the ListView's lazy-build fold, untested.
  testWidgets('mobile (360px) paints the full page without overflow', (
    tester,
  ) async {
    _resize(tester, const Size(360, 1800));
    final api = _FakeSlaApi(_report());
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Breaching'), findsOneWidget);
    expect(find.text('Rahul Verma'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ultra-narrow (320px) paints the full page without overflow', (
    tester,
  ) async {
    _resize(tester, const Size(320, 1800));
    final api = _FakeSlaApi(_report());
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Breaching'), findsOneWidget);
    expect(find.text('Rahul Verma'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no breaches shows the all-caught-up state', (tester) async {
    _resize(tester, const Size(1400, 2200));
    final api = _FakeSlaApi(_report(empty: true));
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('All caught up'), findsOneWidget);
    expect(find.text('Breaching'), findsNothing); // no KPI grid when empty
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a failed manual refresh keeps the last snapshot painted (no full-page error)',
    (tester) async {
      _resize(tester, const Size(1400, 2200));
      final api = _FakeSlaApi(
        _report(),
        failFrom: 2,
      ); // first load OK; the refresh throws
      await tester.pumpWidget(_host(api));
      await _settle(tester);
      expect(find.text('Rahul Verma'), findsOneWidget);

      await tester.tap(find.text('Refresh'));
      await _settle(tester);

      expect(
        find.text('Rahul Verma'),
        findsOneWidget,
      ); // snapshot stays — not blanked
      expect(
        find.text('Couldn’t load the report'),
        findsNothing,
      ); // no full-page error view
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('capped result shows the worst-500 banner', (tester) async {
    _resize(tester, const Size(1400, 2200));
    final api = _FakeSlaApi(_report(capped: true));
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.textContaining('500 most overdue'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
