import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/funnel_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/funnel_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Day 171 — the Funnel report page: KPI cards + a narrowing per-stage funnel (lifecycle ladder
// Lead→Opportunity→Customer→Won) from GET /v1/reports/funnel, with a lost-leakage chip. Render tests
// assert it paints across breakpoints (no overflow), shows the steps + empty state, with a FAKE api.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

/// No-network notifications controller (the real one fires a dio poll + a periodic timer that
/// would dangle in a backend-less widget test). The bell only needs a count (0 here).
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeFunnelApi extends FunnelApi {
  _FakeFunnelApi(this.report) : super(_DummyClient());
  final FunnelReport report;
  int calls = 0;

  @override
  Future<FunnelReport> fetch({required String from, required String to}) async {
    calls += 1;
    return report;
  }
}

FunnelReport _report({bool hasDealValues = true, int total = 100}) =>
    FunnelReport(
      steps: total == 0
          ? const []
          : const [
              FunnelStep(
                name: 'Lead',
                stageType: 'open',
                reached: 100,
                pctOfTop: 100,
                stepConversion: null,
              ),
              FunnelStep(
                name: 'Opportunity',
                stageType: 'open',
                reached: 60,
                pctOfTop: 60,
                stepConversion: 60,
              ),
              FunnelStep(
                name: 'Customer',
                stageType: 'open',
                reached: 30,
                pctOfTop: 30,
                stepConversion: 50,
              ),
              FunnelStep(
                name: 'Won',
                stageType: 'won',
                reached: 18,
                pctOfTop: 18,
                stepConversion: 60,
              ),
            ],
      total: total,
      won: total == 0 ? 0 : 18,
      lost: total == 0 ? 0 : 12,
      conversion: total == 0 ? null : 18,
      wonValue: hasDealValues ? 250000 : 0,
      hasDealValues: hasDealValues,
      from: '2026-04-01',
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

Widget _host(FunnelApi api) {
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
      Provider<FunnelApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: FunnelReportPage(api: api),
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
    'desktop renders KPIs + the lifecycle funnel + lost chip (no overflow)',
    (tester) async {
      _resize(tester, const Size(1400, 2200));
      final api = _FakeFunnelApi(_report());
      await tester.pumpWidget(_host(api));
      await _settle(tester);

      expect(api.calls, greaterThanOrEqualTo(1));
      // KPI cards.
      expect(find.text('Total leads'), findsOneWidget);
      expect(find.text('Won'), findsWidgets); // KPI + the Won step
      expect(find.text('Conversion'), findsOneWidget);
      expect(find.text('Won value'), findsOneWidget); // hasDealValues = true
      // Funnel steps mirror the kanban columns.
      expect(find.text('Lead'), findsOneWidget);
      expect(find.text('Opportunity'), findsOneWidget);
      expect(find.text('Customer'), findsOneWidget);
      // Lost leakage surfaced.
      expect(find.text('12 lost'), findsOneWidget);
      // Export affordance present once data is loaded.
      expect(find.text('Export'), findsOneWidget);
      expect(find.byIcon(Icons.date_range_rounded), findsOneWidget);
      expect(find.byTooltip('Select date range'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('mobile (360px) paints the funnel without overflow', (
    tester,
  ) async {
    _resize(tester, const Size(360, 800));
    final api = _FakeFunnelApi(_report());
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Total leads'), findsOneWidget);
    expect(find.text('Opportunity'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ultra-narrow (320px) exposes a semantic floating date action', (
    tester,
  ) async {
    _resize(tester, const Size(320, 720));
    final api = _FakeFunnelApi(_report());
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Total leads'), findsOneWidget);
    expect(find.byTooltip('Select date range'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty period shows the no-leads empty state', (tester) async {
    _resize(tester, const Size(1400, 2200));
    final api = _FakeFunnelApi(_report(total: 0));
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('No leads in this period'), findsOneWidget);
    expect(find.text('Total leads'), findsNothing); // no KPI grid when empty
    expect(tester.takeException(), isNull);
  });

  testWidgets('won-value KPI hidden when the tenant records no deal values', (
    tester,
  ) async {
    _resize(tester, const Size(1400, 2200));
    final api = _FakeFunnelApi(_report(hasDealValues: false));
    await tester.pumpWidget(_host(api));
    await _settle(tester);

    expect(find.text('Conversion'), findsOneWidget);
    expect(find.text('Won value'), findsNothing); // gated off
    expect(tester.takeException(), isNull);
  });
}
