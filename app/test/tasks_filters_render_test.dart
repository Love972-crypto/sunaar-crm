import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/task.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/tasks_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/task_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_crm/widgets/anv_window_tabs.dart';
import 'package:anvatrix_crm/widgets/anv_task_item.dart';
import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_table_header_filter.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';

import 'support/g7_harness.dart';

class _TaskRequest {
  const _TaskRequest({
    required this.due,
    required this.page,
    required this.limit,
    this.query,
    this.type,
    this.dueFrom,
    this.dueTo,
    this.customerId,
  });

  final String? due;
  final int page;
  final int limit;
  final String? query;
  final String? type;
  final DateTime? dueFrom;
  final DateTime? dueTo;
  final String? customerId;
}

class _FakeTaskApi extends TaskApi {
  _FakeTaskApi(this.testState, this.testClient, {this.total = 1})
    : super(testClient);

  final AppState testState;
  final ApiClient testClient;
  final int total;
  final List<_TaskRequest> requests = [];

  Task _taskForPage(int page) => Task(
    id: page == 1 ? 'task-1' : 'task-51',
    title: page == 1 ? 'Call Acme procurement' : 'Review Acme renewal',
    type: 'call',
    dueAt: DateTime.now().add(const Duration(hours: 2)),
    createdAt: DateTime.now().subtract(const Duration(days: 2)),
    customerId: 'lead-1',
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
    requests.add(
      _TaskRequest(
        due: due,
        page: page,
        limit: limit,
        query: query,
        type: type,
        dueFrom: dueFrom,
        dueTo: dueTo,
        customerId: customerId,
      ),
    );
    final task = _taskForPage(page);
    final normalizedQuery = query?.trim().toLowerCase() ?? '';
    final matches =
        (type == null || type == task.type) &&
        (customerId == null || customerId == task.customerId) &&
        (normalizedQuery.isEmpty ||
            task.title.toLowerCase().contains(normalizedQuery) ||
            task.customerName!.toLowerCase().contains(normalizedQuery));
    return TaskPage(
      items: matches ? [task] : const [],
      page: page,
      limit: limit,
      total: matches ? total : 0,
      leadOptions: const [
        TaskLeadOption(id: 'lead-1', name: 'Acme Industries'),
      ],
    );
  }

  @override
  Future<Task> setStatus(String id, String status) async => _taskForPage(1);
}

Widget _host(_FakeTaskApi taskApi, {ThemeMode mode = ThemeMode.light}) {
  final state = taskApi.testState;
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
  final client = taskApi.testClient;
  final notificationApi = NotificationApi(client);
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
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, state),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: mode,
      home: const TasksPage(),
    ),
  );
}

_FakeTaskApi _api({int total = 1}) {
  final state = AppState();
  final client = ApiClient(state);
  return _FakeTaskApi(state, client, total: total);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'tasks switches at 1024 with identical Type Due Lead filter ownership',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1023, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _api();

      await tester.pumpWidget(_host(api));
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byType(DataTable), findsNothing);
      expect(find.byType(FilterFab), findsOneWidget);
      final compactFab = tester.widget<FilterFab>(find.byType(FilterFab));
      expect(compactFab.filters.map((filter) => filter.label), [
        'Type',
        'Due',
        'Lead',
      ]);
      expect(compactFab.filters[1].options.map((option) => option.label), [
        'Today',
        'Choose date range...',
      ]);
      expect(find.text('Lead: Acme Industries'), findsOneWidget);
      expect(find.byType(FilterToolbar), findsOneWidget);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(1024, 900);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byType(FilterFab), findsNothing);
      // The table is the adopted one now (`D-388`), and `288:14470` draws the
      // funnel on TYPE, LEAD and DUE — the same three, at the same indices.
      final tables = tester.widgetList<AnvPagedTable<Task>>(
        find.byType(AnvPagedTable<Task>),
      );
      expect(tables, isNotEmpty);
      for (final table in tables) {
        expect(table.columns.map((c) => c.label), [
          'TASK',
          'TYPE',
          'LEAD',
          'DUE',
          'CREATED',
          'STATUS',
          'ACTION',
        ]);
        final withFunnels = <String>[
          for (final c in table.columns)
            if (c.filter != null) c.label,
        ];
        expect(withFunnels, ['TYPE', 'LEAD', 'DUE']);
        expect(table.columns[1].filter!.label, 'Type');
        expect(table.columns[2].filter!.label, 'Lead');
        expect(table.columns[3].filter!.label, 'Due');
        // CREATED keeps its place — the frame drops it from the DRAWING only,
        // and says so: "reached by scrolling right" (`288:15818`).
        expect(table.minTableWidth, 1224);
      }
      expect(find.byType(FilterToolbar), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  // ── the adoption (`D-388`) ────────────────────────────────────────────────

  testWidgets('Tasks takes the frame gutter of each of its three bands', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Future<EdgeInsets> gutterAt(double width) async {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpWidget(_host(_api()));
      await tester.pump(const Duration(milliseconds: 600));
      // Read the box, not its position: the desktop nav rail shifts the body
      // sideways, so an absolute left measures the rail, not the gutter.
      return tester.widget<Padding>(find.byKey(tasksBodyKey)).padding
          as EdgeInsets;
    }

    // 55:231 pads 24/28, 66:1180 pads 24/20, 65:1064 pads 14/16 — three bands,
    // three gutters, which is what the frames draw rather than one averaged
    // number.
    expect(await gutterAt(1280), const EdgeInsets.fromLTRB(28, 24, 28, 24));
    expect(await gutterAt(834), const EdgeInsets.fromLTRB(20, 24, 20, 24));
    expect(await gutterAt(390), const EdgeInsets.fromLTRB(16, 14, 16, 14));
  });

  testWidgets('the page title is in the body above 600 and in the bar below', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpWidget(_host(_api()));
    await tester.pump(const Duration(milliseconds: 600));
    // 55:232 — 24/Bold, in the body. Drawn once, never twice.
    expect(find.text('My tasks'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('My tasks')).style!.fontSize,
      AnvType.headingLg.fontSize,
    );

    tester.view.physicalSize = const Size(390, 900);
    await tester.pumpWidget(_host(_api()));
    await tester.pump(const Duration(milliseconds: 600));
    // 65:1060's body draws no title; its Top bar 4070-style carries it instead.
    // Still exactly one on the screen — the AppShell's, not the body's.
    expect(find.text('My tasks'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('My tasks')).style?.fontSize,
      isNot(AnvType.headingLg.fontSize),
    );
  });

  testWidgets('the window tabs are drawn in every band, the table in one', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    for (final double width in <double>[1280, 834, 390]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpWidget(_host(_api()));
      await tester.pump(const Duration(milliseconds: 600));
      // 288:14456 / 289:13581 / 289:14822 — the same strip at every width.
      expect(find.byType(AnvWindowTabs), findsOneWidget, reason: '$width');
      expect(tester.getSize(find.byType(AnvWindowTabs)).height, 42);
      // …and the table only where useDataTable is true.
      expect(
        find.byType(AnvPagedTable<Task>),
        width >= 1024 ? findsWidgets : findsNothing,
        reason: '$width',
      );
    }
  });

  testWidgets('below the table band the search leaves the card', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    tester.view.physicalSize = const Size(1280, 900);
    await tester.pumpWidget(_host(_api()));
    await tester.pump(const Duration(milliseconds: 600));
    // 288:14463 — at 1024+ the search is the table's own control band.
    expect(
      find.descendant(
        of: find.byType(AnvPagedTable<Task>),
        matching: find.byType(FilterToolbar),
      ),
      findsWidgets,
    );

    tester.view.physicalSize = const Size(834, 900);
    await tester.pumpWidget(_host(_api()));
    await tester.pump(const Duration(milliseconds: 600));
    // 289:13588 — below it, the search is its own row between the tabs and the
    // list, and it sits BELOW the tabs, not above them.
    expect(find.byType(FilterToolbar), findsWidgets);
    final Rect tabs = tester.getRect(find.byType(AnvWindowTabs));
    final Rect search = tester.getRect(find.byType(FilterToolbar).first);
    expect(search.top, greaterThan(tabs.bottom));
  });

  testWidgets('tablet stacks ruled rows in one shell; mobile draws cards', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    tester.view.physicalSize = const Size(834, 900);
    await tester.pumpWidget(_host(_api()));
    await tester.pump(const Duration(milliseconds: 600));
    // 66:1186 — the card is the SHELL and the rows are bare.
    expect(find.byType(AnvTaskShell), findsWidgets);
    expect(
      tester.widget<AnvTaskItem>(find.byType(AnvTaskItem).first).boxed,
      isFalse,
    );
    expect(
      tester.widget<AnvTaskItem>(find.byType(AnvTaskItem).first).ruled,
      isTrue,
    );

    tester.view.physicalSize = const Size(390, 900);
    await tester.pumpWidget(_host(_api()));
    await tester.pump(const Duration(milliseconds: 600));
    // 65:1067 — each item is its own card, and there is no shell around them.
    expect(find.byType(AnvTaskShell), findsNothing);
    expect(
      tester.widget<AnvTaskItem>(find.byType(AnvTaskItem).first).boxed,
      isTrue,
    );
  });

  testWidgets('a task card carries the frame\'s three lines', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_host(_api()));
    await tester.pump(const Duration(milliseconds: 600));

    final AnvTaskItem item = tester.widget<AnvTaskItem>(
      find.byType(AnvTaskItem).first,
    );
    expect(item.title, 'Call Acme procurement');
    // 289:14841 — the lead line is prefixed, not bare.
    expect(item.subtitle, 'Lead: Acme Industries');
    // 65:1103 — type · due · created, and the card bands SPELL CREATED OUT
    // because the desktop table reaches it by scrolling right instead.
    expect(item.meta, contains('Call'));
    expect(item.meta, contains('Created '));
    expect(item.meta, contains(' · '));
  });

  testWidgets('tasks Due presets adapt to the active workflow tab', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _api();

    await tester.pumpWidget(_host(api));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('Overdue'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    final overdueFab = tester.widget<FilterFab>(find.byType(FilterFab));
    expect(overdueFab.filters[1].options.map((option) => option.label), [
      'Last 7 days',
      'Last 30 days',
      'This month',
      'Choose date range...',
    ]);
    overdueFab.filters[1].onChanged('last_7_days');
    await tester.pump();
    expect(
      tester.widget<FilterFab>(find.byType(FilterFab)).filters[1].value,
      'last_7_days',
    );

    await tester.tap(find.text('Upcoming'));
    await tester.pump(const Duration(milliseconds: 600));
    final upcomingFab = tester.widget<FilterFab>(find.byType(FilterFab));
    expect(upcomingFab.filters[1].value, isNull);
    expect(upcomingFab.filters[1].options.map((option) => option.label), [
      'Next 7 days',
      'Next 30 days',
      'This month',
      'Choose date range...',
    ]);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    // FlutterAnimate may enqueue a zero-duration restart while the final task
    // card is being disposed. Advance fake time once so the test leaves no
    // orphaned timer behind.
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('tasks compact filters and search reach the exact server scope', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _api();

    await tester.pumpWidget(_host(api));
    await tester.pump(const Duration(milliseconds: 600));

    final filters = tester.widget<FilterFab>(find.byType(FilterFab)).filters;
    filters[0].onChanged('call');
    filters[1].onChanged('today');
    filters[2].onChanged('lead-1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final search = find.descendant(
      of: find.byType(FilterToolbar),
      matching: find.byType(TextField),
    );
    await tester.enterText(search, '  Acme  ');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 300));

    final scoped = api.requests.where(
      (request) =>
          request.query == 'Acme' &&
          request.type == 'call' &&
          request.customerId == 'lead-1' &&
          request.dueFrom != null &&
          request.dueTo != null &&
          request.page == 1 &&
          request.limit == 50,
    );
    expect(scoped, isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tasks desktop keeps exact total while moving to page 2', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _api(total: 51);

    await tester.pumpWidget(_host(api));
    await tester.pump(const Duration(milliseconds: 600));

    // `600:20428`'s footer shape, with this screen's own noun.
    expect(find.text('51 tasks · page 1 of 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Next page'));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Review Acme renewal'), findsOneWidget);
    expect(find.text('51 tasks · page 2 of 2'), findsOneWidget);
    expect(api.requests.any((request) => request.page == 2), isTrue);
    expect(tester.takeException(), isNull);
  });

  // ── G7 reflow (SC 1.4.10) ─────────────────────────────────────────────────

  testWidgets('tasks reflows at every supported width', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // 1.0 and 1.3 ONLY. SC 1.4.4 asks for 200%, and `G7.textScales` carries
    // 2.0 for exactly that reason — this pass deliberately does not run it, so
    // a green result here is NOT a 200% claim. Stated rather than silently
    // omitted; 2.0 is a separate pass.
    const List<double> scales = <double>[1.0, 1.3];

    final G7Report report = G7Report();
    for (final double width in G7.widths) {
      for (final double scale in scales) {
        tester.view.physicalSize = Size(width, 900);
        await tester.pumpWidget(
          // The key is load-bearing, not decoration. `RenderFlex` latches
          // `_overflowReportNeeded` false the first time it reports, and only
          // `reassemble()` (hot reload) clears it — so a REUSED element tree
          // reports one overflow and then swallows every later width in
          // silence. Verified: with a deliberate 5000px Row in the body, the
          // keyless version reported 2 of 22 combinations and this one 22.
          KeyedSubtree(
            key: ValueKey<String>('g7-$width-$scale'),
            // The enclosing View already installs a MediaQuery from the view,
            // so the scale has to be layered ON that data. A bare
            // `MediaQueryData(textScaler: …)` here would blank the size and
            // every band would silently render at 0px.
            child: Builder(
              builder: (BuildContext context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: _host(_api()),
              ),
            ),
          ),
        );
        // The fetch resolves on a microtask and the list entrance animation
        // runs on a real timer; without both frames the binding fails teardown
        // with "A Timer is still pending".
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump(const Duration(milliseconds: 600));

        final String at = 'tasks: ${width.toInt()}px, textScale $scale';
        // Guard against a pass-by-drawing-nothing: the tabs strip is in every
        // band (`288:14456`), so if it is absent the pump did not render the
        // screen and a null exception would mean nothing.
        final List<Element> tabs = find
            .byType(AnvWindowTabs)
            .evaluate()
            .toList();
        report.check(
          tabs.length == 1,
          '$at — did not render (AnvWindowTabs found ${tabs.length} times)',
        );
        if (tabs.length == 1) {
          // Prove the screen actually SEES this width and this scale. Without
          // it a mis-layered MediaQuery would run 22 identical pumps at one
          // size and report a clean sweep it never performed.
          final MediaQueryData mq = MediaQuery.of(tabs.single);
          report.check(
            mq.size.width == width && mq.textScaler.scale(10) == 10 * scale,
            '$at — the screen saw ${mq.size.width}px at '
            'x${mq.textScaler.scale(10) / 10} instead',
          );
        }
        final Object? boom = tester.takeException();
        report.check(boom == null, '$at — $boom');
      }
    }

    await tester.pumpWidget(const SizedBox.shrink());
    // FlutterAnimate may enqueue a zero-duration restart while the final task
    // card is being disposed. Advance fake time once so the test leaves no
    // orphaned timer behind.
    await tester.pump(const Duration(milliseconds: 1));

    expect(report.passed, isTrue, reason: report.toString());
  });
}
