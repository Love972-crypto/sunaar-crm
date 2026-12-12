import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/agent_productivity_report_page.dart';
import 'package:anvatrix_crm/services/agent_productivity_api.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Day 172 — the Agent productivity scorecard: KPI cards + a per-agent list (meetings booked/done,
// deals closed, revenue) from GET /v1/reports/agent-productivity. Render tests assert it paints across
// breakpoints (no overflow), shows the rows + empty state + the ₹ gate, with a FAKE api.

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

class _FakeAgentProdApi extends AgentProductivityApi {
  _FakeAgentProdApi(this.report) : super(_DummyClient());
  final AgentProductivityReport report;
  int calls = 0;

  @override
  Future<AgentProductivityReport> fetch({
    required String from,
    required String to,
  }) async {
    calls += 1;
    return report;
  }
}

AgentProductivityReport _report({
  bool hasDealValues = true,
  bool empty = false,
}) => AgentProductivityReport(
  rows: empty
      ? const []
      : const [
          AgentProdRow(
            agentId: 'a1',
            name: 'Asha Rao',
            branchName: 'HQ Bengaluru',
            meetingsBooked: 5,
            meetingsCompleted: 3,
            dealsClosed: 2,
            revenue: 150000,
          ),
          AgentProdRow(
            agentId: 'a2',
            name: 'Bal Singh',
            branchName: null,
            meetingsBooked: 1,
            meetingsCompleted: 0,
            dealsClosed: 0,
            revenue: 0,
          ),
        ],
  totals: AgentProdTotals(
    meetingsBooked: empty ? 0 : 6,
    meetingsCompleted: empty ? 0 : 3,
    dealsClosed: empty ? 0 : 2,
    revenue: (hasDealValues && !empty) ? 150000 : 0,
  ),
  hasDealValues: hasDealValues && !empty,
  from: '2026-06-01',
  to: '2026-06-29',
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

Widget _host(AgentProductivityApi api) {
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
      Provider<AgentProductivityApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: AgentProductivityReportPage(api: api),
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
  testWidgets('desktop renders KPIs + per-agent scorecard (no overflow)', (
    tester,
  ) async {
    _resize(tester, const Size(1400, 2200));
    final api = _FakeAgentProdApi(_report());
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(api.calls, greaterThanOrEqualTo(1));
    expect(find.text('Deals closed'), findsOneWidget);
    expect(find.text('Revenue'), findsWidgets); // KPI + per-agent metric
    expect(find.text('Meetings booked'), findsOneWidget);
    expect(find.text('Meetings done'), findsOneWidget);
    // Agent rows.
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(find.text('HQ Bengaluru'), findsOneWidget);
    expect(find.text('Bal Singh'), findsOneWidget);
    expect(
      find.text('Export'),
      findsOneWidget,
    ); // export affordance once data is loaded
    expect(find.byIcon(Icons.date_range_rounded), findsOneWidget);
    expect(find.byTooltip('Select date range'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile (360px) paints the scorecard without overflow', (
    tester,
  ) async {
    _resize(tester, const Size(360, 800));
    final api = _FakeAgentProdApi(_report());
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Deals closed'), findsOneWidget);
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ultra-narrow (320px) exposes a semantic floating date action', (
    tester,
  ) async {
    _resize(tester, const Size(320, 720));
    final api = _FakeAgentProdApi(_report());
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Deals closed'), findsOneWidget);
    expect(find.byTooltip('Select date range'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty scope shows the no-agents state', (tester) async {
    _resize(tester, const Size(1400, 2200));
    final api = _FakeAgentProdApi(_report(empty: true));
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('No sales agents in view'), findsOneWidget);
    expect(find.text('Deals closed'), findsNothing); // no KPI grid when empty
    expect(tester.takeException(), isNull);
  });

  testWidgets('revenue KPI + metric hidden when no deal values recorded', (
    tester,
  ) async {
    _resize(tester, const Size(1400, 2200));
    final api = _FakeAgentProdApi(_report(hasDealValues: false));
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Deals closed'), findsOneWidget);
    expect(find.text('Revenue'), findsNothing); // gated off everywhere
    expect(tester.takeException(), isNull);
  });
}
