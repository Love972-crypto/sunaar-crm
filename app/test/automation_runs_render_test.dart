import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/automation_runs_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/automation_runs_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// Day 129 — AutomationRunsPage (ops dashboard) render smoke: KPIs + recent-runs list, the
// blocked-action visibility (the primary goal), and the empty/error states. Timed pump()s
// (BrandLoadingView animates → never pumpAndSettle).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeRunsApi extends AutomationRunsApi {
  _FakeRunsApi({
    this.runs = const [],
    this.summaryData,
    this.fail = false,
    this.nextCursor,
    this.total,
    this.actionDetails = const [],
  }) : super(_DummyClient());
  final List<AutomationRun> runs;
  final RunSummary? summaryData;
  final bool fail;
  final String? nextCursor;
  final int? total;
  final List<RunActionDetail> actionDetails;
  final List<String> eventTypeOptions = const [
    'customer.created',
    'customer.birthday',
    'task.completed',
  ];
  int? requestedPage;
  int? requestedLimit;
  String? requestedEventType;
  String? requestedOutcomeState;
  DateTime? requestedFrom;
  DateTime? requestedTo;
  String? requestedCursor;

  @override
  Future<List<String>> eventTypes() async {
    if (fail) throw StateError('x');
    return eventTypeOptions;
  }

  @override
  Future<RunSummary> summary({int hours = 24}) async {
    if (fail) throw StateError('x');
    return summaryData ??
        const RunSummary(
          windowHours: 24,
          total: 0,
          processed: 0,
          generationCap: 0,
          error: 0,
          actionsDone: 0,
          actionsFailed: 0,
          actionsBlocked: 0,
          actionsSkipped: 0,
        );
  }

  @override
  Future<({List<AutomationRun> runs, String? nextCursor})> list({
    String? eventType,
    String? outcomeState,
    DateTime? from,
    DateTime? to,
    String? outcome,
    bool hasFailures = false,
    String? cursor,
    int limit = 50,
  }) async {
    if (fail) throw StateError('x');
    requestedEventType = eventType;
    requestedOutcomeState = outcomeState;
    requestedFrom = from;
    requestedTo = to;
    requestedCursor = cursor;
    return (runs: runs, nextCursor: nextCursor);
  }

  @override
  Future<PagedResult<AutomationRun>> listPage({
    String? eventType,
    String? outcomeState,
    DateTime? from,
    DateTime? to,
    String? outcome,
    bool hasFailures = false,
    required int page,
    required int limit,
  }) async {
    if (fail) throw StateError('x');
    requestedPage = page;
    requestedLimit = limit;
    requestedEventType = eventType;
    requestedOutcomeState = outcomeState;
    requestedFrom = from;
    requestedTo = to;
    return PagedResult<AutomationRun>(runs, total ?? runs.length);
  }

  @override
  Future<List<RunActionDetail>> actions(String eventId) async => actionDetails;
}

Widget _wrap(_FakeRunsApi api, {ThemeMode themeMode = ThemeMode.light}) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AutomationRunsApi>.value(value: api),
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
      home: const AutomationRunsPage(),
    ),
  );
}

void _size(WidgetTester t, double w, double h) {
  t.view.devicePixelRatio = 1.0;
  t.view.physicalSize = Size(w, h);
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

AutomationRun _run({
  String event = 'customer.created',
  String outcome = 'processed',
  int done = 1,
  int blocked = 0,
  int failed = 0,
  int matched = 1,
  String? err,
}) {
  return AutomationRun(
    id: 'r-$event-$outcome-$blocked',
    eventId: 'e-$event-$blocked',
    eventType: event,
    outcome: outcome,
    matchedRuleCount: matched,
    actionsDone: done,
    actionsFailed: failed,
    actionsBlocked: blocked,
    actionsSkipped: 0,
    lastError: err,
    occurredAt: DateTime(2026, 6, 26, 9, 30),
    latencyMs: 42,
  );
}

void main() {
  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [1023.0, 1024.0]) {
      testWidgets(
        'automation activity uses ${width >= 1024 ? 'an exact paged table' : 'cards'} '
        'at ${width.toInt()} in ${mode.name} mode',
        (tester) async {
          _size(tester, width, 1400);
          final api = _FakeRunsApi(runs: [_run()], nextCursor: 'cursor-1');
          await tester.pumpWidget(_wrap(api, themeMode: mode));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          expect(
            find.byType(DataTable),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          if (width >= 1024) {
            expect(
              find.byType(AppPagedDataTable<AutomationRun>),
              findsOneWidget,
            );
            expect(find.byType(AppTablePaginationFooter), findsOneWidget);
            expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
            expect(find.text('Page 1'), findsOneWidget);
            expect(find.text('1 loaded'), findsNothing);
            expect(find.text('Load next 50'), findsNothing);
            expect(api.requestedPage, 1);
            expect(api.requestedLimit, 50);
            expect(find.text('ACTION'), findsOneWidget);
            expect(find.byTooltip('View run details'), findsOneWidget);
          } else {
            expect(find.byType(AppTablePaginationFooter), findsNothing);
            expect(api.requestedPage, isNull);
          }
          expect(find.text('customer.created'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('renders KPI cards + a processed run with no overflow at 380px', (
    t,
  ) async {
    _size(t, 380, 1600);
    final summary = const RunSummary(
      windowHours: 24,
      total: 3,
      processed: 3,
      generationCap: 0,
      error: 0,
      actionsDone: 5,
      actionsFailed: 0,
      actionsBlocked: 0,
      actionsSkipped: 0,
    );
    await t.pumpWidget(
      _wrap(_FakeRunsApi(summaryData: summary, runs: [_run()])),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Runs (24h)'), findsOneWidget);
    expect(find.text('Errors'), findsOneWidget);
    expect(find.text('customer.created'), findsOneWidget); // the run row
    expect(t.takeException(), isNull, reason: 'no overflow at 380px');
  });

  testWidgets('a blocked send is VISIBLE in the run list (the Day-129 goal)', (
    t,
  ) async {
    _size(t, 380, 1600);
    final summary = const RunSummary(
      windowHours: 24,
      total: 1,
      processed: 1,
      generationCap: 0,
      error: 0,
      actionsDone: 0,
      actionsFailed: 0,
      actionsBlocked: 1,
      actionsSkipped: 0,
    );
    await t.pumpWidget(
      _wrap(
        _FakeRunsApi(
          summaryData: summary,
          runs: [
            _run(
              event: 'customer.birthday',
              blocked: 1,
              done: 0,
              err: 'template_not_approved',
            ),
          ],
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('customer.birthday'), findsOneWidget);
    expect(
      find.textContaining('blocked'),
      findsWidgets,
    ); // subtitle "… · 1 blocked"
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'desktop outcome chips use Failed, Blocked, Guard, Processed precedence',
    (t) async {
      _size(t, 1440, 1000);
      await t.pumpWidget(
        _wrap(
          _FakeRunsApi(
            runs: [
              _run(event: 'customer.created'),
              _run(event: 'customer.birthday', blocked: 1),
              _run(event: 'customer.stage_changed', outcome: 'generation_cap'),
              _run(event: 'task.completed', blocked: 1, failed: 1),
            ],
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      final chips = t.widgetList<AppChip>(find.byType(AppChip));
      expect(
        chips.map((chip) => chip.label),
        containsAll(['Processed', 'Blocked', 'Guard stopped', 'Failed']),
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'desktop run drill opens a bounded shared side sheet with action outcomes',
    (t) async {
      _size(t, 1440, 800);
      final details = List<RunActionDetail>.generate(
        80,
        (index) => RunActionDetail(
          automationId: 'automation-$index',
          actionIndex: index,
          actionType: 'send_template_$index',
          status: index == 0 ? 'blocked' : 'done',
          lastError: index == 0 ? 'template_not_approved' : null,
        ),
      );
      await t.pumpWidget(
        _wrap(_FakeRunsApi(runs: [_run(blocked: 1)], actionDetails: details)),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      await t.tap(find.byTooltip('View run details'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      final sheet = find.byKey(const ValueKey('app-side-sheet-host'));
      final actionList = find.byKey(
        const ValueKey('automation-run-action-list'),
      );
      expect(sheet, findsOneWidget);
      expect(t.getSize(sheet).width, 560);
      expect(actionList, findsOneWidget);
      expect(t.getSize(actionList).height, lessThan(800));
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('blocked'), findsOneWidget);
      expect(find.text('template_not_approved'), findsOneWidget);
      expect(t.takeException(), isNull);

      await t.tap(find.byTooltip('Close'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(sheet, findsNothing);
    },
  );

  testWidgets('compact run drill is full-width and overflow-safe', (t) async {
    _size(t, 390, 800);
    const detail = RunActionDetail(
      automationId: 'automation-1',
      actionIndex: 0,
      actionType: 'send_template_with_a_long_operational_action_name',
      status: 'failed',
      lastError:
          'The approved template could not be sent because the contact does not have valid consent.',
    );
    await t.pumpWidget(
      _wrap(_FakeRunsApi(runs: [_run(failed: 1)], actionDetails: [detail])),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    final runTitle = find.text('customer.created');
    await t.ensureVisible(runTitle);
    await t.tap(runTitle);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    final sheet = find.byKey(const ValueKey('app-side-sheet-host'));
    expect(t.getSize(sheet).width, 390);
    expect(
      find.byKey(const ValueKey('automation-run-action-list')),
      findsOneWidget,
    );
    expect(find.text('failed'), findsOneWidget);
    expect(find.textContaining('valid consent'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Event, Outcome and Occurred have exact 1023/1024 filter parity',
    (t) async {
      _size(t, 320, 900);
      await t.pumpWidget(_wrap(_FakeRunsApi(runs: [_run()])));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      for (final width in [320.0, 360.0, 390.0]) {
        t.view.physicalSize = Size(width, 900);
        t.binding.handleMetricsChanged();
        await t.pump();
        await t.pump();
        expect(find.byType(FilterFab), findsOneWidget);
        expect(find.byType(FloatingActionButton), findsOneWidget);
        expect(find.byType(AppSearchableSelect<String?>), findsNothing);
        final filters = t.widget<FilterFab>(find.byType(FilterFab)).filters;
        expect(filters.map((filter) => filter.label), [
          'Event',
          'Outcome',
          'Occurred',
        ]);
        expect(filters[1].options.map((option) => option.label), [
          'Processed',
          'Blocked',
          'Failed',
          'Guard stopped',
        ]);
        expect(t.takeException(), isNull);
      }

      t.view.physicalSize = const Size(1024, 900);
      t.binding.handleMetricsChanged();
      await t.pump();
      t.element(find.byType(AutomationRunsPage)).markNeedsBuild();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(
        MediaQuery.sizeOf(t.element(find.byType(AutomationRunsPage))).width,
        1024,
      );
      expect(find.byType(FilterFab), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byType(AppSearchableSelect<String?>), findsNWidgets(3));
      final selects = t
          .widgetList<AppSearchableSelect<String?>>(
            find.byType(AppSearchableSelect<String?>),
          )
          .toList();
      expect(selects.map((select) => select.label), [
        'Event',
        'Outcome',
        'Occurred',
      ]);
      expect(selects.every((select) => select.tableHeaderTrigger), isTrue);
      expect(find.text('EVENT'), findsOneWidget);
      expect(find.text('OUTCOME'), findsOneWidget);
      expect(find.text('OCCURRED'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'compact filters forward the same event, outcome and date scope',
    (t) async {
      _size(t, 1023, 1100);
      final api = _FakeRunsApi(runs: [_run()]);
      await t.pumpWidget(_wrap(api));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      var filters = t.widget<FilterFab>(find.byType(FilterFab)).filters;
      filters[0].onChanged('customer.birthday');
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(api.requestedEventType, 'customer.birthday');

      filters = t.widget<FilterFab>(find.byType(FilterFab)).filters;
      filters[1].onChanged('blocked');
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(api.requestedEventType, 'customer.birthday');
      expect(api.requestedOutcomeState, 'blocked');

      filters = t.widget<FilterFab>(find.byType(FilterFab)).filters;
      filters[2].onChanged('last_7_days');
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(api.requestedEventType, 'customer.birthday');
      expect(api.requestedOutcomeState, 'blocked');
      expect(api.requestedFrom, isNotNull);
      expect(api.requestedTo, isNotNull);
      expect(api.requestedFrom!.isBefore(api.requestedTo!), isTrue);
      expect(api.requestedTo!.hour, 23);
      expect(api.requestedTo!.minute, 59);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('shows the empty state when there is no activity', (t) async {
    _size(t, 400, 900);
    await t.pumpWidget(_wrap(_FakeRunsApi(runs: const [])));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No automation activity'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('desktop empty automation table keeps the exact zero footer', (
    t,
  ) async {
    _size(t, 1024, 900);
    final api = _FakeRunsApi(runs: const [], total: 0);
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byType(AppPagedDataTable<AutomationRun>), findsOneWidget);
    expect(find.textContaining('No automation activity'), findsOneWidget);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(api.requestedPage, 1);
    expect(api.requestedLimit, 50);
    expect(t.takeException(), isNull);
  });

  testWidgets('shows an error + Retry when the API fails', (t) async {
    _size(t, 400, 900);
    await t.pumpWidget(_wrap(_FakeRunsApi(fail: true)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Could not load'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
