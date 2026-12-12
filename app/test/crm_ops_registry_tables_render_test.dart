import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/call_log_entry.dart';
import 'package:anvatrix_crm/models/call_report_summary.dart';
import 'package:anvatrix_crm/models/task.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/coaching_queue_page.dart' as coaching_ui;
import 'package:anvatrix_crm/pages/app/sync_health_page.dart';
import 'package:anvatrix_crm/pages/app/tasks_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/call_log_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/sync_health_api.dart';
import 'package:anvatrix_crm/services/task_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/empty_state.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

class _FakeTaskApi extends TaskApi {
  _FakeTaskApi(super.client);

  final Task task = Task(
    id: 'task-1',
    title: 'Call Acme procurement',
    type: 'call',
    dueAt: DateTime(2026, 7, 11, 16),
    createdAt: DateTime(2026, 7, 10, 9),
    customerId: 'customer-1',
    customerName: 'Acme Industries',
  );

  @override
  Future<TaskPage> list({
    String? assignedTo,
    String? status,
    String? due,
    String? query,
    String? type,
    DateTime? dueFrom,
    DateTime? dueTo,
    String? customerId,
    int page = 1,
    int limit = 50,
  }) async {
    return TaskPage(
      items: [task],
      page: 1,
      limit: limit,
      total: 1,
      leadOptions: const [
        TaskLeadOption(id: 'customer-1', name: 'Acme Industries'),
      ],
    );
  }

  @override
  Future<Task> setStatus(String id, String status) async => task;
}

class _FakeCallLogApi extends CallLogApi {
  _FakeCallLogApi(super.client);

  String? lastCallType;
  String? lastFlaggedById;
  String? lastFeedbackState;

  @override
  Future<CoachingQueueFilterOptions> fetchCoachingQueueFilterOptions() async {
    return const CoachingQueueFilterOptions(
      branches: [
        CoachingQueueFilterOption(id: 'branch-1', name: 'Head Office'),
      ],
      agents: [
        CoachingQueueFilterOption(
          id: 'agent-1',
          name: 'Asha Agent',
          empCode: 'EMP-1001',
          branchId: 'branch-1',
          branchName: 'Head Office',
        ),
      ],
      flaggers: [
        CoachingQueueFilterOption(
          id: 'manager-1',
          name: 'Mira Manager',
          empCode: 'EMP-2001',
          branchId: 'branch-1',
          branchName: 'Head Office',
        ),
      ],
    );
  }

  @override
  Future<PagedResult<CoachingQueueEntry>> fetchCoachingQueuePage({
    required int page,
    required int limit,
    String? branchId,
    String? agentId,
    String? callType,
    String? flaggedById,
    String? feedbackState,
    String? from,
    String? to,
    String? q,
  }) async {
    lastCallType = callType;
    lastFlaggedById = flaggedById;
    lastFeedbackState = feedbackState;
    if (branchId != null ||
        agentId != null ||
        callType != null ||
        flaggedById != null ||
        feedbackState != null ||
        from != null ||
        to != null ||
        (q?.trim().isNotEmpty ?? false)) {
      return const PagedResult<CoachingQueueEntry>([], 0);
    }
    return PagedResult<CoachingQueueEntry>([
      _coachingEntry('call-1', customer: 'Acme Industries'),
    ], 1);
  }

  @override
  Future<CoachingQueuePage> fetchCoachingQueue({
    String? branchId,
    String? agentId,
    String? callType,
    String? flaggedById,
    String? feedbackState,
    String? from,
    String? to,
    String? q,
    String? before,
    String? beforeId,
  }) async {
    lastCallType = callType;
    lastFlaggedById = flaggedById;
    lastFeedbackState = feedbackState;
    if (branchId != null ||
        agentId != null ||
        callType != null ||
        flaggedById != null ||
        feedbackState != null ||
        from != null ||
        to != null ||
        (q?.trim().isNotEmpty ?? false)) {
      return const CoachingQueuePage(entries: [], hasMore: false);
    }
    return CoachingQueuePage(
      entries: [
        CoachingQueueEntry(
          id: 'call-1',
          callType: CallType.outgoing,
          occurredAt: DateTime(2026, 7, 11, 11, 30),
          durationSeconds: 185,
          agentName: 'Asha Agent',
          agentEmpCode: 'EMP-1001',
          agentBranchName: 'Head Office',
          customerName: 'Acme Industries',
          flaggedByName: 'Mira Manager',
          noteCount: 2,
          feedbackCount: 1,
        ),
      ],
      hasMore: false,
    );
  }

  @override
  Future<CallReportSummary> fetchSummary({
    String? from,
    String? to,
    String? agentId,
    String? branchId,
  }) async {
    return CallReportSummary(
      from: DateTime(2026, 7, 1),
      to: DateTime(2026, 7, 11),
      recordingsReady: true,
      totals: CallStats.zero,
      byBranch: const [
        BranchCallSummary(
          branchId: 'branch-1',
          branchName: 'Head Office',
          stats: CallStats.zero,
        ),
      ],
      byAgent: const [
        AgentCallSummary(
          agentId: 'agent-1',
          agentName: 'Asha Agent',
          agentEmpCode: 'EMP-1001',
          branchId: 'branch-1',
          branchName: 'Head Office',
          stats: CallStats.zero,
        ),
      ],
      byDay: const [],
      topCustomers: const [],
    );
  }
}

class _PagedCallLogApi extends _FakeCallLogApi {
  _PagedCallLogApi(super.client);

  @override
  Future<PagedResult<CoachingQueueEntry>> fetchCoachingQueuePage({
    required int page,
    required int limit,
    String? branchId,
    String? agentId,
    String? callType,
    String? flaggedById,
    String? feedbackState,
    String? from,
    String? to,
    String? q,
  }) async {
    final entry = page == 1
        ? _coachingEntry('call-1', customer: 'Acme Industries')
        : _coachingEntry('call-51', customer: 'Beta Traders');
    return PagedResult<CoachingQueueEntry>([entry], 51);
  }
}

CoachingQueueEntry _coachingEntry(String id, {required String customer}) =>
    CoachingQueueEntry(
      id: id,
      callType: CallType.outgoing,
      occurredAt: DateTime(2026, 7, 11, 11, 30),
      durationSeconds: 185,
      agentName: 'Asha Agent',
      agentEmpCode: 'EMP-1001',
      agentBranchName: 'Head Office',
      customerName: customer,
      flaggedByName: 'Mira Manager',
      noteCount: 2,
      feedbackCount: 1,
    );

class _FakeSyncHealthApi extends SyncHealthApi {
  _FakeSyncHealthApi(super.client);

  @override
  Future<SyncHealthResult> fetch({String? branchId}) async {
    return SyncHealthResult(
      staleHours: 24,
      summary: const SyncHealthSummary(total: 1, ok: 0, stale: 1, never: 0),
      agents: [
        SyncHealthAgent(
          userId: 'agent-1',
          name: 'Asha Agent',
          empCode: 'EMP-1001',
          syncState: 'stale',
          mobile: '9000000001',
          branchId: 'branch-1',
          branchName: 'Head Office',
          appVersion: '1.4.0',
          platform: 'Android',
          lastSeenAt: DateTime.now().subtract(const Duration(hours: 30)),
        ),
      ],
    );
  }
}

Widget _host(
  String pageName,
  ThemeMode mode, {
  bool coachingMultiplePages = false,
  CallLogApi? coachingApi,
}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'admin-1',
      tenantId: 'tenant-1',
      role: 'admin',
      name: 'Ada Admin',
      isCrmUser: true,
    ),
    accessToken: 'access',
    refreshToken: 'refresh',
  );
  final client = ApiClient(state);
  final taskApi = _FakeTaskApi(client);
  final CallLogApi callApi =
      coachingApi ??
      (coachingMultiplePages
          ? _PagedCallLogApi(client)
          : _FakeCallLogApi(client));
  final syncApi = _FakeSyncHealthApi(client);
  final notificationApi = NotificationApi(client);
  final page = switch (pageName) {
    'tasks' => const TasksPage(),
    'coaching' => coaching_ui.CoachingQueuePage(api: callApi),
    _ => SyncHealthPage(api: syncApi),
  };

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<ApiClient>.value(value: client),
      Provider<AuthApi>.value(value: AuthApi(client)),
      Provider<TaskApi>.value(value: taskApi),
      Provider<CallLogApi>.value(value: callApi),
      Provider<SyncHealthApi>.value(value: syncApi),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, state),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: mode,
      home: page,
    ),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final pageName in const ['tasks', 'coaching', 'sync']) {
    for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        '$pageName uses compact cards through 1023 and an atomic table from 1024 (${mode.name})',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          for (final width in const [320.0, 360.0, 390.0, 768.0, 1023.0]) {
            tester.view.physicalSize = Size(width, 900);
            await tester.pumpWidget(_host(pageName, mode));
            await tester.pump(const Duration(milliseconds: 120));
            // Tasks moved onto the adopted table in `D-388`; its siblings here
            // have not, so each is asserted against the table it actually uses.
            if (pageName == 'tasks') {
              expect(find.byType(AnvPagedTable<Task>), findsNothing);
              expect(find.text('1 task · page 1 of 1'), findsNothing);
            } else {
              expect(find.byType(DataTable), findsNothing);
              expect(find.text('Total pages: 1 | Records: 1'), findsNothing);
            }
            if (pageName == 'coaching') {
              expect(find.byType(FilterFab), findsOneWidget);
              expect(find.byType(FloatingActionButton), findsOneWidget);
            }
            expect(tester.takeException(), isNull);
          }

          for (final width in const [1024.0, 1440.0]) {
            tester.view.physicalSize = Size(width, 900);
            await tester.pumpWidget(_host(pageName, mode));
            await tester.pump(const Duration(milliseconds: 120));
            await tester.pump(const Duration(milliseconds: 400));
            if (pageName == 'tasks') {
              expect(find.byType(AnvPagedTable<Task>), findsOneWidget);
            } else {
              expect(find.byType(DataTable), findsOneWidget);
            }
            if (pageName == 'coaching') {
              expect(find.byType(FilterFab), findsNothing);
              expect(find.byType(FloatingActionButton), findsNothing);
              expect(
                find.byType(AppPagedDataTable<CoachingQueueEntry>),
                findsOneWidget,
              );
              expect(find.text('1 loaded'), findsNothing);
              expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
            } else if (pageName == 'tasks') {
              // `600:20428`'s footer shape, with this screen's own noun.
              expect(find.text('1 task · page 1 of 1'), findsOneWidget);
            } else {
              expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
            }
            if (pageName != 'tasks') {
              expect(find.text('EMP CODE'), findsOneWidget);
            }
            expect(tester.takeException(), isNull);
          }
        },
      );
    }
  }

  testWidgets('coaching compact FilterFab owns the exact six-filter set', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(_host('coaching', ThemeMode.light));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(FilterFab), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    final fab = tester.widget<FilterFab>(find.byType(FilterFab));
    expect(fab.filters.map((filter) => filter.label).toList(), [
      'Agent',
      'Branch',
      'Call type',
      'Occurred',
      'Flagged by',
      'Feedback',
    ]);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Branch'), findsWidgets);
    expect(find.text('Agent'), findsWidgets);
    expect(find.text('Call type'), findsWidgets);
    expect(find.text('All dates'), findsOneWidget);
    expect(find.text('Flagged by'), findsWidgets);
    expect(find.text('Feedback'), findsWidgets);
    expect(find.text('Done'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'coaching 1023 FAB and 1024 headers keep identical filter order',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      tester.view.physicalSize = const Size(1023, 900);
      await tester.pumpWidget(_host('coaching', ThemeMode.dark));
      await tester.pump(const Duration(milliseconds: 500));
      final compactLabels = tester
          .widget<FilterFab>(find.byType(FilterFab))
          .filters
          .map((filter) => filter.label)
          .toList();
      expect(compactLabels, [
        'Agent',
        'Branch',
        'Call type',
        'Occurred',
        'Flagged by',
        'Feedback',
      ]);

      tester.view.physicalSize = const Size(1024, 900);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final table = tester.widget<AppPagedDataTable<CoachingQueueEntry>>(
        find.byType(AppPagedDataTable<CoachingQueueEntry>),
      );
      expect(table.columnFilters.keys.toList(), [1, 2, 4, 5, 7, 9]);
      expect(
        table.columnFilters.values.map((filter) => filter.label).toList(),
        compactLabels,
      );
      expect(find.byType(FilterFab), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'coaching new filters forward together and filtered-empty clear resets them',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final state = AppState();
      final api = _FakeCallLogApi(ApiClient(state));

      await tester.pumpWidget(
        _host('coaching', ThemeMode.light, coachingApi: api),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final filters = tester.widget<FilterFab>(find.byType(FilterFab)).filters;
      filters
          .singleWhere((filter) => filter.label == 'Call type')
          .onChanged('outgoing');
      await tester.pump(const Duration(milliseconds: 100));
      filters
          .singleWhere((filter) => filter.label == 'Flagged by')
          .onChanged('manager-1');
      await tester.pump(const Duration(milliseconds: 100));
      filters
          .singleWhere((filter) => filter.label == 'Feedback')
          .onChanged('awaiting_feedback');
      await tester.pump(const Duration(milliseconds: 500));

      expect(api.lastCallType, 'outgoing');
      expect(api.lastFlaggedById, 'manager-1');
      expect(api.lastFeedbackState, 'awaiting_feedback');
      expect(find.text('No coaching calls match'), findsOneWidget);

      await tester.tap(find.text('Clear filters & search'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(api.lastCallType, isNull);
      expect(api.lastFlaggedById, isNull);
      expect(api.lastFeedbackState, isNull);
      expect(find.text('Acme Industries'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'coaching filtered zero at 390 clears branch and reloads the queue',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_host('coaching', ThemeMode.light));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.byType(AppSearchableSelect<String?>).at(1));
      await tester.pump();
      await tester.tap(find.text('Head Office').last);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Done'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('No coaching calls match'), findsOneWidget);
      final empty = find.byType(EmptyState);
      final clear = find.descendant(
        of: empty,
        matching: find.text('Clear filters & search'),
      );
      expect(clear, findsOneWidget);

      await tester.tap(clear);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Acme Industries'), findsOneWidget);
      expect(find.text('No coaching calls match'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'coaching filtered zero at 1024 clears query and reloads the table',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_host('coaching', ThemeMode.light));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 300));

      final search = find.descendant(
        of: find.byType(FilterToolbar),
        matching: find.byType(TextField),
      );
      expect(search, findsOneWidget);
      await tester.enterText(search, 'not-a-loaded-call');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('No coaching calls match'), findsOneWidget);
      expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
      final clear = find.descendant(
        of: find.byType(EmptyState),
        matching: find.text('Clear filters & search'),
      );
      expect(clear, findsOneWidget);
      await tester.tap(clear);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Acme Industries'), findsOneWidget);
      final restoredSearch = find.descendant(
        of: find.byType(FilterToolbar),
        matching: find.byType(TextField),
      );
      expect(
        tester.widget<TextField>(restoredSearch).controller?.text,
        isEmpty,
      );
      expect(find.text('No coaching calls match'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('coaching desktop uses exact totals and pages the next 50', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      _host('coaching', ThemeMode.light, coachingMultiplePages: true),
    );
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.byType(AppPagedDataTable<CoachingQueueEntry>), findsOneWidget);
    expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(find.text('1 loaded'), findsNothing);
    expect(find.text('Load next 50'), findsNothing);

    await tester.tap(find.byTooltip('Next page'));
    await tester.pump(const Duration(milliseconds: 120));

    expect(find.text('Beta Traders'), findsOneWidget);
    expect(find.text('Page 2'), findsOneWidget);
    expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
