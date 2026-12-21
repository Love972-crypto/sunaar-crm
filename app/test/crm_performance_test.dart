// Team performance (21-Dec-2026, owner request).
//
// The server counts everything; these lock what the app does with it:
//   • owner/admin get two tabs — the month's leaderboard (server order = bills, re-orderable by
//     connected calls / talk time / follow-ups / not connected) and the daily report (totals, one
//     row per person, CSV);
//   • tapping a person opens their dashboard;
//   • a CRM user gets "My performance": only their own dashboard, no tabs, no CSV;
//   • the dashboard leads with the leads NOT connected, and its buttons open exactly those leads;
//   • the day arrows move one day and never past today;
//   • the lead import template has the columns the importer maps on its own.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/crm_performance_page.dart';
import 'package:anvatrix_crm/pages/app/import_wizard_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/crm_performance_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/crm_performance_view.dart';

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

const _today = '2026-12-21';

class _FakeApi extends CrmPerformanceApi {
  _FakeApi() : super(_DummyClient());

  final List<String?> monthsAsked = [];
  final List<String?> daysAsked = [];
  final List<String> dashboardsAsked = [];
  final List<String> csvAsked = [];

  @override
  Future<Leaderboard> leaderboard({String? month}) async {
    monthsAsked.add(month);
    final m = month ?? '2026-12';
    if (m != '2026-12') return Leaderboard(month: m);
    return Leaderboard(
      month: m,
      agents: const [
        LeaderRow(
          agentId: 'karan',
          name: 'Karan CRM',
          rank: 1,
          empCode: 'E-2',
          bills: 6,
          incentiveAmount: 300,
          calls: 40,
          connectedCalls: 12,
          talkSeconds: 900,
          followupsDone: 2,
          openLeads: 20,
          neverCalled: 9,
          notConnected: 3,
        ),
        LeaderRow(
          agentId: 'riya',
          name: 'Riya CRM',
          rank: 2,
          bills: 4,
          incentiveAmount: 200,
          calls: 90,
          connectedCalls: 51,
          talkSeconds: 7200,
          followupsDone: 14,
          openLeads: 30,
        ),
      ],
    );
  }

  @override
  Future<DailyReport> daily({String? date}) async {
    daysAsked.add(date);
    final d = date ?? _today;
    return DailyReport(
      date: d,
      today: _today,
      agents: d != _today
          ? const []
          : const [
              DailyRow(
                agentId: 'karan',
                name: 'Karan CRM',
                empCode: 'E-2',
                newLeads: 8,
                newLeadsCalled: 2,
                newLeadsConnected: 1,
                calls: 10,
                connectedCalls: 4,
                talkSeconds: 300,
                firstCallLeads: 2,
                followupCalls: 3,
                followupsDue: 5,
                followupsDueDone: 1,
                followupsOverdue: 4,
                openLeads: 20,
                neverCalled: 9,
                notConnected: 3,
              ),
              DailyRow(
                agentId: 'riya',
                name: 'Riya CRM',
                newLeads: 5,
                newLeadsCalled: 5,
                calls: 30,
                connectedCalls: 20,
                openLeads: 30,
              ),
            ],
    );
  }

  @override
  Future<Uint8List> dailyCsv({required String date}) async {
    csvAsked.add(date);
    return Uint8List(0);
  }

  @override
  Future<CrmDashboard> dashboard(String userId, {String? date}) async {
    dashboardsAsked.add('$userId@${date ?? 'today'}');
    final d = date ?? _today;
    return CrmDashboard(
      date: d,
      today: _today,
      agentId: 'riya-id',
      name: 'Riya CRM',
      empCode: 'E-1',
      bookCounts: const {
        'leads_total': 9,
        'open_leads': 8,
        'connected_leads': 3,
        'never_called': 3,
        'not_connected': 2,
        'wait_today': 1,
        'wait_1_3': 2,
        'wait_4_7': 0,
        'wait_8_plus': 2,
        'oldest_wait_days': 10,
        'no_follow_up': 7,
        'new_today': 1,
        'new_today_called': 1,
        'new_today_connected': 0,
        'new_yesterday': 2,
        'new_yesterday_called': 1,
        'new_yesterday_connected': 1,
        'stage_lead': 3,
        'stage_opportunity': 5,
        'stage_won': 1,
      },
      dayCounts: d != _today
          ? const {}
          : const {
              'calls': 4,
              'outgoing': 4,
              'connected_calls': 3,
              'talk_seconds': 60,
              'leads_called': 3,
              'first_call_leads': 2,
              'followup_calls': 1,
              'followups_due': 2,
              'followups_due_done': 1,
              'followups_overdue': 1,
            },
      monthCounts: const {
        'month': '2026-12',
        'bills': 4,
        'incentive_amount': 200,
        'calls': 90,
      },
      series: const [
        PerfDay(day: '2026-12-20', calls: 2, connectedCalls: 1),
        PerfDay(day: '2026-12-21', calls: 4, connectedCalls: 3),
      ],
    );
  }
}

/// The page under a real router, so a tap that navigates can be followed.
Future<void> _open(
  WidgetTester tester,
  _FakeApi api, {
  String role = 'super_admin',
  String at = '/perf',
}) async {
  await tester.binding.setSurfaceSize(const Size(1300, 3200));
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(tester.view.resetDevicePixelRatio);

  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'u1',
      tenantId: 't1',
      role: role,
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotifs(notificationApi, state);
  addTearDown(notifications.dispose);
  final router = GoRouter(
    initialLocation: at,
    routes: [
      GoRoute(
        path: '/perf',
        builder: (_, _) => CrmPerformancePage(api: api),
      ),
      GoRoute(
        path: '/app/crm-performance',
        builder: (_, _) => CrmPerformancePage(api: api),
      ),
      GoRoute(
        path: '/app/crm-performance/user/:id',
        builder: (_, s) => CrmUserPerformancePage(
          userId: s.pathParameters['id']!,
          date: s.uri.queryParameters['date'],
          api: api,
        ),
      ),
      GoRoute(
        path: '/app',
        builder: (_, s) => Scaffold(body: Text('LEADS ${s.uri.query}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: state),
        ChangeNotifierProvider<LoadingController>(
          create: (_) => LoadingController(),
        ),
        Provider<NotificationApi>.value(value: notificationApi),
        ChangeNotifierProvider<NotificationsController>.value(
          value: notifications,
        ),
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController.initial(),
        ),
        Provider<CrmPerformanceApi>.value(value: api),
      ],
      child: MaterialApp.router(theme: buildLightTheme(), routerConfig: router),
    ),
  );
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await _settle(tester);
}

double _top(WidgetTester tester, String key) =>
    tester.getTopLeft(find.byKey(ValueKey(key))).dy;

void main() {
  group('helpers', () {
    test('day arithmetic crosses month and year ends', () {
      expect(shiftPerfDay('2026-12-01', -1), '2026-11-30');
      expect(shiftPerfDay('2026-12-31', 1), '2027-01-01');
    });

    test('the link to the leads behind a number', () {
      expect(
        perfLeadsLink('never_called', 'abc'),
        '/app?call_state=never_called&assigned_to=abc',
      );
    });

    test('sorting keeps the server rank on a tie', () {
      const rows = [
        LeaderRow(agentId: 'a', name: 'A', rank: 1, connectedCalls: 5),
        LeaderRow(agentId: 'b', name: 'B', rank: 2, connectedCalls: 9),
        LeaderRow(agentId: 'c', name: 'C', rank: 3, connectedCalls: 5),
      ];
      expect(sortLeaderRows(rows, LeaderSort.rank).map((r) => r.agentId), [
        'a',
        'b',
        'c',
      ]);
      expect(sortLeaderRows(rows, LeaderSort.connected).map((r) => r.agentId), [
        'b',
        'a',
        'c',
      ]);
    });

    test(
      'the import template has the columns the importer maps on its own',
      () {
        final lines = leadImportTemplateCsv
            .replaceFirst('\uFEFF', '')
            .split('\r\n');
        expect(
          lines.first,
          'Name,Phone,Email,City,State,Pincode,Source,Notes,Tags',
        );
        expect(lines.where((l) => l.contains('example')).length, 2);
        for (final l in lines.where((l) => l.isNotEmpty)) {
          expect(l.split(',').length, 9, reason: l);
        }
      },
    );
  });

  group('owner / admin — Team performance', () {
    testWidgets('the leaderboard lists the team in the server order', (
      tester,
    ) async {
      final api = _FakeApi();
      await _open(tester, api);
      expect(find.text('Team performance'), findsOneWidget);
      expect(find.text('Leaderboard'), findsOneWidget);
      expect(find.text('Daily report'), findsOneWidget);
      expect(find.text('December 2026'), findsOneWidget);
      expect(find.text('Karan CRM · E-2'), findsOneWidget);
      expect(find.text('6 bills'), findsOneWidget);
      expect(find.text('₹300'), findsOneWidget);
      expect(
        find.text(
          '20 open leads · 12 not connected (9 never called, 3 not picked)',
        ),
        findsOneWidget,
      );
      expect(find.text('30 open leads · all connected'), findsOneWidget);
      expect(
        _top(tester, 'leaderboard-row-karan'),
        lessThan(_top(tester, 'leaderboard-row-riya')),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('“Order by” re-orders it; the arrows change the month', (
      tester,
    ) async {
      final api = _FakeApi();
      await _open(tester, api);
      await _tap(
        tester,
        find.byKey(const ValueKey('leaderboard-sort-connected')),
      );
      expect(
        _top(tester, 'leaderboard-row-riya'),
        lessThan(_top(tester, 'leaderboard-row-karan')),
      );
      await _tap(
        tester,
        find.byKey(const ValueKey('leaderboard-sort-unconnected')),
      );
      expect(
        _top(tester, 'leaderboard-row-karan'),
        lessThan(_top(tester, 'leaderboard-row-riya')),
      );
      await _tap(tester, find.byKey(const ValueKey('leaderboard-prev-month')));
      expect(api.monthsAsked.last, '2026-11');
      expect(find.text('November 2026'), findsOneWidget);
      expect(find.text('No CRM users yet'), findsOneWidget);
    });

    testWidgets('tapping a person opens their dashboard, and back again', (
      tester,
    ) async {
      final api = _FakeApi();
      await _open(tester, api);
      await _tap(tester, find.byKey(const ValueKey('leaderboard-row-riya')));
      expect(find.text('CRM dashboard'), findsOneWidget);
      expect(api.dashboardsAsked.last, 'riya@today');
      expect(find.text('Riya CRM'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('crm-performance-back')));
      expect(find.text('Team performance'), findsOneWidget);
    });

    testWidgets('the daily report: totals, one row per person, CSV', (
      tester,
    ) async {
      final api = _FakeApi();
      await _open(tester, api);
      await _tap(tester, find.text('Daily report'));
      expect(find.text('Today · 21-Dec-2026'), findsOneWidget);
      expect(find.text('13 (7)'), findsOneWidget); // new leads (called)
      expect(find.text('40 (24)'), findsOneWidget); // calls (connected)
      expect(find.text('New leads 8 · called 2 · connected 1'), findsOneWidget);
      expect(
        find.text('Follow-ups due 5 · done 1 · overdue now 4'),
        findsOneWidget,
      );
      expect(
        find.text('20 open leads · never called 9 · not picked 3'),
        findsOneWidget,
      );
      await _tap(tester, find.byKey(const ValueKey('daily-export')));
      expect(api.csvAsked, [_today]);

      // Today is the last day there is: forward is off, back loads yesterday.
      final next = tester.widget<IconButton>(
        find.byKey(const ValueKey('daily-next-day')),
      );
      expect(next.onPressed, isNull);
      await _tap(tester, find.byKey(const ValueKey('daily-prev-day')));
      expect(api.daysAsked.last, '2026-12-20');
      expect(find.text('20-Dec-2026'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a daily row opens that person on that day', (tester) async {
      final api = _FakeApi();
      await _open(tester, api);
      await _tap(tester, find.text('Daily report'));
      await _tap(tester, find.byKey(const ValueKey('daily-row-karan')));
      expect(api.dashboardsAsked.last, 'karan@$_today');
      expect(find.text('CRM dashboard'), findsOneWidget);
    });
  });

  group('a CRM user — My performance', () {
    testWidgets('only their own dashboard: no tabs, no team, no CSV', (
      tester,
    ) async {
      final api = _FakeApi();
      await _open(tester, api, role: 'user');
      expect(find.text('My performance'), findsOneWidget);
      expect(find.text('Team performance'), findsNothing);
      expect(find.byKey(const ValueKey('crm-performance-tabs')), findsNothing);
      expect(find.byKey(const ValueKey('daily-export')), findsNothing);
      expect(api.dashboardsAsked, ['me@today']);
      expect(api.monthsAsked, isEmpty);
      expect(api.daysAsked, isEmpty);
      expect(find.text('Never called'), findsOneWidget);
      expect(find.text('Waiting more than 7 days'), findsOneWidget);
      expect(
        find.text('Oldest has waited 10 days since it arrived.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('new leads, the day\'s calls and follow-ups read as counted', (
      tester,
    ) async {
      await _open(tester, _FakeApi(), role: 'user');
      expect(
        find.text('1 arrived · 1 called · 0 connected · 0 not called'),
        findsOneWidget,
      );
      expect(
        find.text('2 arrived · 1 called · 1 connected · 1 not called'),
        findsOneWidget,
      );
      expect(find.text('4 (4 outgoing)'), findsOneWidget);
      expect(find.text('00:01:00'), findsOneWidget);
      expect(find.text('2 (1 done)'), findsOneWidget);
      expect(find.text('₹200'), findsOneWidget);
      expect(find.text('4 calls · 3 connected'), findsOneWidget);
    });

    testWidgets('“See never called” opens exactly those leads', (tester) async {
      await _open(tester, _FakeApi(), role: 'user');
      await _tap(tester, find.byKey(const ValueKey('perf-never-called-link')));
      expect(
        find.text('LEADS call_state=never_called&assigned_to=riya-id'),
        findsOneWidget,
      );
    });

    testWidgets('“See not picked” opens the dialled-but-unanswered leads', (
      tester,
    ) async {
      await _open(tester, _FakeApi(), role: 'user');
      await _tap(tester, find.byKey(const ValueKey('perf-not-connected-link')));
      expect(
        find.text('LEADS call_state=not_connected&assigned_to=riya-id'),
        findsOneWidget,
      );
    });

    testWidgets('the day arrows move one day and never past today', (
      tester,
    ) async {
      final api = _FakeApi();
      await _open(tester, api, role: 'user');
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('perf-next-day')))
            .onPressed,
        isNull,
      );
      await _tap(tester, find.byKey(const ValueKey('perf-prev-day')));
      expect(api.dashboardsAsked.last, 'me@2026-12-20');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('perf-date'))).data,
        '20-Dec-2026',
      );
      await _tap(tester, find.byKey(const ValueKey('perf-next-day')));
      expect(api.dashboardsAsked.last, 'me@2026-12-21');
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('perf-date'))).data,
        'Today · 21-Dec-2026',
      );
    });
  });
}
