import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_ds/anvatrix_ds.dart';

import 'package:anvatrix_crm/widgets/anv_lead_card.dart';
import 'package:anvatrix_crm/widgets/anv_paged_table.dart';
import 'package:anvatrix_crm/widgets/anv_window_tabs.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/lead_inbox_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_search_field.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';

import 'support/g7_harness.dart';

/// A CustomerApi that returns a fixed list immediately — no network.
class _FakeCustomerApi extends CustomerApi {
  int distributeCalls = 0;
  Map<String, Object?>? lastDistribute;

  @override
  Future<LeadAssignmentSummary> assignmentSummary() async =>
      const LeadAssignmentSummary(
        unassigned: 4,
        agents: [
          LeadAssignmentAgent(
            id: 'u1',
            name: 'Pranav',
            leads: 76,
            leadsToday: 26,
          ),
          LeadAssignmentAgent(
            id: 'u2',
            name: 'Gurjot Kaur',
            leads: 3,
            onDuty: true,
          ),
          LeadAssignmentAgent(
            id: 'u3',
            name: 'Vidya Rani',
            leads: 2,
            onDuty: true,
          ),
        ],
      );

  @override
  Future<LeadDistributionResult> distributeLeads({
    required List<String> agentIds,
    List<String> customerIds = const [],
    String? fromAgentId,
    bool fromUnassigned = false,
    String? importRunId,
    bool splitEvenly = false,
    int limit = 500,
  }) async {
    distributeCalls += 1;
    lastDistribute = {
      'agent_ids': agentIds,
      'customer_ids': customerIds,
      'split_evenly': splitEvenly,
    };
    return const LeadDistributionResult(
      assigned: 76,
      perAgent: {'Gurjot Kaur': 38, 'Vidya Rani': 38},
    );
  }

  _FakeCustomerApi(super.client, {this.items = const []});

  final List<Customer> items;
  static const filterOptions = LeadInboxFilterOptions(
    sources: [
      LeadInboxFilterOption(value: 'fb_lead_ads', label: 'fb_lead_ads'),
    ],
    assignees: [LeadInboxFilterOption(value: 'agent-1', label: 'Asha Agent')],
    cities: [LeadInboxFilterOption(value: 'Jaipur', label: 'Jaipur')],
    hasUnassigned: true,
  );
  String? lastStage;
  String? lastAssignedTo;
  String? lastSearch;
  String? lastCity;
  DateTime? lastCreatedFrom;
  DateTime? lastCreatedTo;
  String? lastSource;
  String? lastSort;
  String? lastCallState;
  String? countsCallState;

  @override
  Future<CustomerPage> listInbox({
    String? stage,
    String? assignedTo,
    String? search,
    String? name,
    String? phone,
    String? email,
    String? callState,
    String? city,
    String? sort,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
    int page = 1,
    int limit = 50,
  }) async {
    lastStage = stage;
    lastAssignedTo = assignedTo;
    lastSearch = search;
    lastCity = city;
    lastCreatedFrom = createdFrom;
    lastCreatedTo = createdTo;
    lastSource = source;
    lastSort = sort;
    lastCallState = callState;
    return CustomerPage(
      items: items,
      page: page,
      limit: limit,
      total: items.length,
    );
  }

  @override
  Future<LeadInboxFilterOptions> fetchLeadInboxFilterOptions() async =>
      filterOptions;

  Map<String, int> stageCounts = const {};
  String? countsSearch;
  String? countsCity;

  @override
  Future<Map<String, int>> leadStageCounts({
    String? assignedTo,
    String? search,
    String? city,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
    String? name,
    String? phone,
    String? email,
    String? callState,
  }) async {
    countsSearch = search;
    countsCity = city;
    countsCallState = callState;
    return stageCounts;
  }
}

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      'Lead Inbox uses cards through 1023 and a table from 1024 (${dark ? 'dark' : 'light'})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        for (final width in const [1023.0, 1024.0, 1440.0]) {
          tester.view.physicalSize = Size(width, 900);
          final appState = AppState();
          final api = _FakeCustomerApi(
            ApiClient(appState),
            items: [
              Customer(
                id: 'lead-$width',
                name: 'Acme Buyer',
                phone: '+919999999999',
                email: 'buyer@acme.test',
                city: 'Jaipur',
                assignedAgentName: 'Asha Agent',
                score: 84,
                createdAt: DateTime(2026, 7, 11),
              ),
            ],
          );
          final notificationApi = NotificationApi(ApiClient(appState));
          await tester.pumpWidget(
            MultiProvider(
              providers: [
                ChangeNotifierProvider<AppState>.value(value: appState),
                Provider<CustomerApi>.value(value: api),
                Provider<NotificationApi>.value(value: notificationApi),
                ChangeNotifierProvider<NotificationsController>(
                  create: (_) =>
                      NotificationsController(notificationApi, appState),
                ),
                ChangeNotifierProvider<ThemeController>(
                  create: (_) => ThemeController.initial(),
                ),
              ],
              child: MaterialApp(
                theme: buildAppTheme(),
                darkTheme: buildDarkTheme(),
                themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                home: const LeadInboxPage(),
              ),
            ),
          );
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }

          if (width < 1024) {
            expect(find.byType(AnvPagedTable<Customer>), findsNothing);
            expect(find.text('1 lead · page 1 of 1'), findsNothing);
            expect(find.byType(FilterFab), findsOneWidget);
            await tester.tap(find.byType(FloatingActionButton));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
            final compactLabels = tester
                .widgetList<AppSearchableSelect<String?>>(
                  find.byType(AppSearchableSelect<String?>),
                )
                .map((select) => select.label)
                .toList();
            // Stage is deliberately absent: the stage tabs above the list own it, and one
            // filter must never exist in two places.
            expect(compactLabels, ['City', 'Source', 'Assigned to', 'Created']);
            await tester.ensureVisible(find.text('Done'));
            await tester.tap(find.text('Done'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
          } else {
            expect(find.byType(AnvPagedTable<Customer>), findsOneWidget);
            // `51:140`'s footer shape, with this screen's own noun.
            expect(find.text('1 lead · page 1 of 1'), findsOneWidget);
            expect(find.text('PHONE'), findsOneWidget);
            expect(find.text('EMAIL'), findsOneWidget);
            expect(find.text('CITY'), findsOneWidget);
            // The adopted table carries its filters ON the column set; the
            // legacy header-trigger Selects are gone (`D-389`).
            final desktopTable = tester.widget<AnvPagedTable<Customer>>(
              find.byType(AnvPagedTable<Customer>),
            );
            expect(
              <String>[
                for (final c in desktopTable.columns)
                  if (c.filter != null &&
                      !const {'NAME', 'PHONE', 'EMAIL'}.contains(c.label))
                    c.filter!.label,
              ],
              ['City', 'Source', 'Assigned to', 'Created'],
            );
            // `tableHeaderTrigger` was the legacy flag that made a Select look
            // like a header funnel. The adopted table has no such flag to get
            // wrong: a column either carries a filter or it does not, and the
            // funnel is drawn by the header itself (`281:12823`).
            expect(desktopTable.columns.length, 10);
          }
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  testWidgets('LeadInboxPage renders header + empty state (not blank)', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    tester.view.devicePixelRatio =
        1.0; // pin dpr → deterministic geometry across machines
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    final api = _FakeCustomerApi(ApiClient(appState));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          // The AppShell topbar bell reads these; unauthenticated AppState → the
          // controller's poll timer never starts (no pending-timer leak).
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const LeadInboxPage()),
      ),
    );

    // First frame: the header (content) must already be present.
    await tester.pump();
    expect(
      find.text('Add lead'),
      findsOneWidget,
      reason: 'header did not render',
    );

    // Let the fetch resolve to the empty state.
    // The desktop table now settles its exact zero-result page and footer in
    // its own async fetch cycle. Pump a few bounded frames (not pumpAndSettle:
    // the page intentionally owns a periodic auto-refresh timer).
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(
      find.text('No leads yet'),
      findsOneWidget,
      reason: 'body/empty-state did not render',
    );
  });

  testWidgets('LeadInboxPage renders a lead card (OpenContainer path) cleanly', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    tester.view.devicePixelRatio =
        1.0; // pin dpr → deterministic geometry across machines
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    final api = _FakeCustomerApi(
      ApiClient(appState),
      items: const [
        Customer(
          id: 'c1',
          name: 'Test Lead',
          phone: '+919999999999',
          score: 88,
        ),
      ],
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          // The AppShell topbar bell reads these; unauthenticated AppState → the
          // controller's poll timer never starts (no pending-timer leak).
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const LeadInboxPage()),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.text('Test Lead'),
      findsOneWidget,
      reason: 'lead card did not render through OpenContainer',
    );
    expect(
      find.byTooltip('Open WhatsApp conversation'),
      findsOneWidget,
      reason: 'lead card did not expose the WhatsApp conversation shortcut',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('search and filters switch cleanly at compact/table breakpoints', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final appState = AppState();
    final api = _FakeCustomerApi(ApiClient(appState));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          // The AppShell topbar bell reads these; unauthenticated AppState → the
          // controller's poll timer never starts (no pending-timer leak).
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const LeadInboxPage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    for (final width in [320.0, 360.0, 390.0, 768.0, 1023.0]) {
      tester.view.physicalSize = Size(width, 844);
      tester.binding.handleMetricsChanged();
      await tester.pump();
      await tester.pump();
      expect(find.byType(AppSearchField), findsOneWidget);
      expect(find.byType(FilterFab), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.byType(FilterToolbar), findsNothing);
      expect(
        tester.takeException(),
        isNull,
        reason: 'compact lead toolbar overflowed at ${width.toInt()}px',
      );
    }

    tester.view.physicalSize = const Size(1024, 900);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    tester.element(find.byType(LeadInboxPage)).markNeedsBuild();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AppSearchField), findsOneWidget);
    expect(find.byType(FilterToolbar), findsNothing);
    expect(find.byType(FilterFab), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    // The adopted table carries its filters ON the column, not as separate
    // header-trigger Selects, so they are read from the column set (`D-389`).
    final adopted = tester.widget<AnvPagedTable<Customer>>(
      find.byType(AnvPagedTable<Customer>),
    );
    final valueSetFilters = <String>[
      for (final c in adopted.columns)
        if (c.filter != null &&
            !const {'NAME', 'PHONE', 'EMAIL'}.contains(c.label))
          c.filter!.label,
    ];
    expect(valueSetFilters, ['City', 'Source', 'Assigned to', 'Created']);
    expect(find.text('STAGE'), findsOneWidget);
    // Data tables expose no user-facing sorting (16-Jul-2026 owner order).
    // `AnvPagedTable` has no sort surface at all — there is nothing to switch
    // off, which is a stronger guarantee than the old `sortColumnIndex: null`.
    final table = tester.widget<AnvPagedTable<Customer>>(
      find.byType(AnvPagedTable<Customer>),
    );
    expect(table.columns.map((c) => c.label), [
      'NAME',
      'PHONE',
      'EMAIL',
      'CITY',
      'STAGE',
      'SOURCE',
      'ASSIGNED TO',
      'SCORE',
      'CREATED',
      'ACTION',
    ]);
    // `281:12835` draws no funnel on STAGE — the tabs above the table own it.
    expect(
      <String>[
        for (final c in table.columns)
          if (c.filter != null) c.label,
      ],
      ['NAME', 'PHONE', 'EMAIL', 'CITY', 'SOURCE', 'ASSIGNED TO', 'CREATED'],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop header filters forward one complete exact server scope', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final appState = AppState();
    final api = _FakeCustomerApi(
      ApiClient(appState),
      items: [
        Customer(
          id: 'lead-filtered',
          name: 'Filtered Buyer',
          city: 'Jaipur',
          source: 'fb_lead_ads',
          assignedAgentName: 'Asha Agent',
          createdAt: DateTime.now(),
        ),
      ],
    );
    final notificationApi = NotificationApi(ApiClient(appState));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          Provider<NotificationApi>.value(value: notificationApi),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(notificationApi, appState),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const LeadInboxPage()),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    // Driven through the column set — the adopted table owns its funnels, so
    // there is no separate header-trigger Select to find (`D-389`).
    AnvColumnFilter filter(String label) => tester
        .widget<AnvPagedTable<Customer>>(find.byType(AnvPagedTable<Customer>))
        .columns
        .map((c) => c.filter)
        .whereType<AnvColumnFilter>()
        .singleWhere((f) => f.label == label);

    filter('City').onChanged('Jaipur');
    await tester.pump();
    filter('Source').onChanged('fb_lead_ads');
    await tester.pump();
    filter('Assigned to').onChanged('agent-1');
    await tester.pump();
    filter('Created').onChanged('last_7_days');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(api.lastCity, 'Jaipur');
    // The page opens on the Lead tab, so that is the stage the server is asked for until the
    // user taps another tab (covered by its own test below).
    expect(api.lastStage, 'lead');
    expect(api.lastSource, 'fb_lead_ads');
    expect(api.lastAssignedTo, 'agent-1');
    expect(api.lastCreatedFrom, isNotNull);
    expect(api.lastCreatedTo, isNotNull);
    expect(api.lastCreatedTo!.difference(api.lastCreatedFrom!).inDays, 6);
    expect(api.lastSort, 'recent');
    expect(tester.takeException(), isNull);
  });

  testWidgets('admin can distribute a lopsided lead book from the Leads header', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1300, 900));
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    appState.updateCurrentUser(
      AppUser(
        id: 'admin-1',
        tenantId: 't1',
        name: 'Owner',
        role: 'admin',
        isCrmUser: true,
      ),
    );
    final api = _FakeCustomerApi(ApiClient(appState));

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const LeadInboxPage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final distribute = find.byKey(const ValueKey('leads-distribute'));
    expect(distribute, findsOneWidget, reason: 'admins can re-own leads');

    await tester.tap(distribute);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // The sheet leads with the problem it exists to fix, and never offers the owner as a target.
    expect(find.text('Distribute leads'), findsWidgets);
    expect(find.textContaining('76 leads'), findsOneWidget);
    expect(find.byKey(const ValueKey('lead-distribute-run')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ── Stage tabs (27-Aug-2026, owner request) ───────────────────────────────
  // The book used to arrive as one list, so an untouched lead sat between one being worked and one
  // already lost. These cover the contract: the page opens on the untouched bucket, the tabs are
  // the ONLY stage control, and picking one narrows the server query.
  Future<void> pumpInbox(
    WidgetTester tester,
    _FakeCustomerApi api,
    AppState appState, {
    double textScale = 1.0,
    LeadInboxPage page = const LeadInboxPage(),
  }) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<CustomerApi>.value(value: api),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          // The scale rides a MediaQuery INSIDE the app, so the window metrics
          // the page reads for its band (`MediaQuery.sizeOf(context).width`)
          // stay exactly what `tester.view.physicalSize` was set to. Default
          // 1.0 leaves every existing caller's geometry untouched.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: page,
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
  }

  // 21-Dec-2026 (owner request): a CRM dashboard's "never called" / "not picked" number links
  // here. The page must show exactly those leads — every stage, that person's — say so, and
  // let the owner drop the filter.
  for (final size in const [Size(1300, 900), Size(390, 844)]) {
    testWidgets(
      'a dashboard link opens the never-called leads of one person @ ${size.width.toInt()}px',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = AppState();
        final api = _FakeCustomerApi(ApiClient(appState));
        await pumpInbox(
          tester,
          api,
          appState,
          page: const LeadInboxPage(
            initialCallState: 'never_called',
            initialAssignedTo: 'agent-7',
          ),
        );

        expect(api.lastCallState, 'never_called');
        expect(api.lastAssignedTo, 'agent-7');
        expect(
          api.lastStage,
          isNull,
          reason: 'these leads span Lead and Opportunity',
        );
        expect(api.countsCallState, 'never_called');
        final chip = find.byKey(const ValueKey('lead-call-state-chip'));
        expect(chip, findsOneWidget);
        expect(find.textContaining('Never called'), findsOneWidget);

        // ✕ on the chip goes back to the plain list.
        await tester.tap(
          find.descendant(of: chip, matching: find.byTooltip('Show all leads')),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(
          find.byKey(const ValueKey('lead-call-state-chip')),
          findsNothing,
        );
        expect(api.lastCallState, isNull);
        expect(api.countsCallState, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('an unknown call_state in the address is ignored', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1300, 900));
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetDevicePixelRatio);
    final appState = AppState();
    final api = _FakeCustomerApi(ApiClient(appState));
    await pumpInbox(
      tester,
      api,
      appState,
      page: const LeadInboxPage(
        initialCallState: 'whatever',
        initialAssignedTo: 'x',
      ),
    );
    expect(api.lastCallState, isNull);
    expect(api.lastStage, 'lead');
    expect(api.lastAssignedTo, isNull);
    expect(find.byKey(const ValueKey('lead-call-state-chip')), findsNothing);
  });

  testWidgets('opens on the untouched bucket and shows every stage with its count', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1300, 900));
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    final api = _FakeCustomerApi(ApiClient(appState))
      ..stageCounts = const {
        'lead': 164,
        'opportunity': 7,
        'customer': 2,
        'won': 3,
        'lost': 0,
      };

    await pumpInbox(tester, api, appState);

    // Every stage is present, including the empty one: a tab that appears and disappears as the
    // numbers change is the UI jumping the constitution forbids.
    for (final label in [
      'All',
      'Lead',
      'Opportunity',
      'Customer',
      'Won',
      'Lost',
    ]) {
      expect(find.text(label), findsWidgets, reason: '$label tab missing');
    }

    // The page opens on Lead - untouched leads are what the owner asked to see first - and the
    // server is asked for exactly that slice, not for everything.
    expect(api.lastStage, 'lead');

    // The All count is the SUM of the buckets, so it can never contradict them.
    expect(find.text('164'), findsOneWidget);
    expect(find.text('176'), findsOneWidget);
    expect(
      find.text('0'),
      findsOneWidget,
      reason: 'an empty stage still shows its zero',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the stage tabs are the ONLY stage control on the page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1300, 900));
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    final api = _FakeCustomerApi(ApiClient(appState));
    await pumpInbox(tester, api, appState);

    // No Stage funnel anywhere: one filter must never exist in two places.
    final labels = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .map((select) => select.label)
        .toList();
    expect(labels, isNot(contains('Stage')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('picking a stage tab narrows the server query to that stage', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1300, 900));
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    final api = _FakeCustomerApi(ApiClient(appState))
      ..stageCounts = const {'lead': 4, 'opportunity': 2, 'won': 1};
    await pumpInbox(tester, api, appState);
    expect(api.lastStage, 'lead');

    await tester.tap(find.text('Won').first);
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    expect(
      api.lastStage,
      'won',
      reason: 'the tab drives the server stage filter',
    );

    // Back to All means NO stage predicate at all - not a stage named "all".
    await tester.tap(find.text('All').first);
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(api.lastStage, isNull);
    expect(tester.takeException(), isNull);
  });

  // ── the screen pinned to its frames (`D-389`) ─────────────────────────────
  //
  // These are deliberately about the SCREEN, not the components: the widget
  // suites already prove a lead card is 16-radius and a tab strip is 42 tall.
  // What is left to prove is that this page hands them the band the frame
  // drew, and puts them where the frame put them.

  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 20, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets(
      'the body gutter is ${band.gutter} on ${band.name}, and the header, the '
      'tabs and the list all start at it',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(band.width, 900);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = AppState();
        final api = _FakeCustomerApi(
          ApiClient(appState),
          items: const [
            Customer(id: 'c1', name: 'Acme Buyer', phone: '+919999999999'),
          ],
        );
        await pumpInbox(tester, api, appState);

        // Measured against the page body, not the window: the desktop nav rail
        // shifts every absolute x on this screen.
        final double bodyLeft = tester
            .getRect(find.byKey(leadInboxBodyKey))
            .left;
        double gutterOf(Finder f) => tester.getRect(f).left - bodyLeft;

        expect(
          gutterOf(find.byKey(const ValueKey('lead-stage-tabs'))),
          band.gutter,
          reason: 'the stage tabs sit at the body gutter',
        );

        // `51:79` (desktop) and `300:13939` / `302:2333` (compact) are children
        // of the body at the SAME inset as the header above them. The table
        // used to be flush at 0 while the header sat at 24, so the column
        // titles and the page title did not line up on any band.
        final Finder shell = band.width >= 1024
            ? find.byType(AnvPagedTable<Customer>)
            : find.byType(AnvLeadCard);
        expect(shell, findsWidgets, reason: 'no list/table to measure');
        expect(
          gutterOf(shell.first),
          band.gutter,
          reason: 'the list shell sits at the body gutter',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'the card list keeps the frame 12px separator, not the body gap',
    (tester) async {
      // `300:13939` and `302:2333` are both named "ListView.separated · 12px
      // gaps". The body's own gap between sections is 20 on tablet; using that
      // for the separator too would have been the easy wrong answer.
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(834, 1000);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final appState = AppState();
      final api = _FakeCustomerApi(
        ApiClient(appState),
        items: const [
          Customer(id: 'c1', name: 'First Lead', phone: '+919999999991'),
          Customer(id: 'c2', name: 'Second Lead', phone: '+919999999992'),
        ],
      );
      await pumpInbox(tester, api, appState);

      final cards = find.byType(AnvLeadCard);
      expect(cards, findsNWidgets(2));
      expect(
        tester.getRect(cards.at(1)).top - tester.getRect(cards.at(0)).bottom,
        12,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the card takes the compact flag from the band, not the shell', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // 834 is tablet and 390 is mobile; the two differ in exactly two numbers
    // (pad 14/16 against a uniform 16, rail gap 6 against 4), which is why one
    // widget carries a flag rather than two widgets existing.
    for (final (double width, bool compact) in const <(double, bool)>[
      (834, false),
      (390, true),
    ]) {
      tester.view.physicalSize = Size(width, 900);
      final appState = AppState();
      final api = _FakeCustomerApi(
        ApiClient(appState),
        items: const [
          Customer(id: 'c1', name: 'Acme Buyer', phone: '+919999999999'),
        ],
      );
      await pumpInbox(tester, api, appState);

      final card = tester.widget<AnvLeadCard>(find.byType(AnvLeadCard).first);
      expect(
        card.compact,
        compact,
        reason:
            'at ${width.toInt()} the card should '
            '${compact ? '' : 'not '}be compact',
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'every stage tab carries its own server count, and All sums them',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1300, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final appState = AppState();
      final api = _FakeCustomerApi(ApiClient(appState))
        ..stageCounts = const {
          'lead': 164,
          'opportunity': 7,
          'customer': 2,
          'won': 3,
          'lost': 0,
        };
      await pumpInbox(tester, api, appState);

      // `280:1937` hands the strip one count per tab. A screen that passed a
      // short list, or null for the empty bucket, would still LOOK right in a
      // screenshot — the tab would simply carry no badge — so the list itself is
      // what this pins.
      final tabs = tester.widget<AnvWindowTabs>(
        find.byKey(const ValueKey('lead-stage-tabs')),
      );
      expect(tabs.tabs, [
        'All',
        'Lead',
        'Opportunity',
        'Customer',
        'Won',
        'Lost',
      ]);
      expect(tabs.counts, [176, 164, 7, 2, 3, 0]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a stage with no server count shows no badge rather than a zero', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1300, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    // The counts call has not answered yet (or failed). A zero here would be a
    // claim the server never made — "no leads in Lost" reads very differently
    // from "not counted yet".
    final api = _FakeCustomerApi(ApiClient(appState));
    await pumpInbox(tester, api, appState);

    final tabs = tester.widget<AnvWindowTabs>(
      find.byKey(const ValueKey('lead-stage-tabs')),
    );
    expect(tabs.counts, isNull);
    expect(find.text('0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the total is drawn once, in the footer', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1300, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final appState = AppState();
    final api = _FakeCustomerApi(
      ApiClient(appState),
      items: const [
        Customer(id: 'c1', name: 'Acme Buyer', phone: '+919999999999'),
      ],
    );
    await pumpInbox(tester, api, appState);

    // `51:90` drew the count in the control band AND `51:140` drew it in the
    // footer. The band's copy is hidden in the frame now, and the rule
    // `D-385` set — one count per screen, in the footer — is what the code
    // follows.
    expect(find.text('1 lead · page 1 of 1'), findsOneWidget);
    expect(find.textContaining('1 lead'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ── G7 reflow — SC 1.4.10 / SC 1.4.4 ──────────────────────────────────────
  //
  // Every supported width in `G7.widths`, including the deliberately straddled
  // band edges (599/600, 1023/1024), at two text scales. A RenderFlex overflow
  // surfaces as a thrown exception in a widget test, so `takeException()` after
  // a settled pump is the whole check — collected in a `G7Report` so one run
  // names every failing combination instead of stopping at the first.
  //
  // SCALE 2.0 IS DELIBERATELY NOT COVERED HERE. SC 1.4.4 asks for 200% and the
  // harness offers it (`G7.textScales`), but this pass is scoped to 1.0 and
  // 1.3; 200% is a separate, larger piece of work on this screen. The omission
  // is stated rather than silent so nobody reads a green run as a 200% pass.
  const List<double> g7ScalesThisPass = <double>[1.0, 1.3];

  // Height is held constant at every width: reflow is a WIDTH property, and
  // varying both axes would make a failure ambiguous about which caused it.
  const double g7Height = 900;

  List<Customer> g7Leads() => <Customer>[
    Customer(
      id: 'g7-1',
      name: 'Ramanathan Krishnamurthy',
      phone: '+919876543210',
      email: 'ramanathan.krishnamurthy@example.co.in',
      city: 'Thiruvananthapuram',
      source: 'fb_lead_ads',
      assignedAgentName: 'Gurjot Kaur',
      score: 84,
      createdAt: DateTime(2026, 7, 11),
    ),
    Customer(
      id: 'g7-2',
      name: 'Asha',
      phone: '+919000000002',
      city: 'Jaipur',
      createdAt: DateTime(2026, 8, 2),
    ),
  ];

  for (final double width in G7.widths) {
    testWidgets('G7 reflow: lead inbox holds at ${width.toInt()}px', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, g7Height);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final report = G7Report();

      for (final double scale in g7ScalesThisPass) {
        final appState = AppState();
        final api = _FakeCustomerApi(ApiClient(appState), items: g7Leads())
          ..stageCounts = const {
            'lead': 164,
            'opportunity': 7,
            'customer': 2,
            'won': 3,
            'lost': 0,
          };

        await pumpInbox(tester, api, appState, textScale: scale);
        // The table's own fetch cycle and the card list's entrance both settle
        // inside this window; without it a pending Timer fails at teardown.
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        final Object? boom = tester.takeException();
        report.check(
          boom == null,
          'lead-inbox: overflow at ${width.toInt()}px, textScale $scale — $boom',
        );

        // A blank page cannot overflow, so prove the screen actually drew: the
        // body, plus the list shell the band is supposed to pick.
        report.check(
          find.byKey(leadInboxBodyKey).evaluate().length == 1,
          'lead-inbox: body did not render at ${width.toInt()}px, textScale $scale',
        );
        final Finder shell = width >= 1024
            ? find.byType(AnvPagedTable<Customer>)
            : find.byType(AnvLeadCard);
        report.check(
          shell.evaluate().isNotEmpty,
          'lead-inbox: no ${width >= 1024 ? 'table' : 'card'} rendered at '
          '${width.toInt()}px, textScale $scale',
        );

        // Tear the tree right down between scales. Re-pumping the same widget
        // types reuses the element tree, which would hand the second scale a
        // page that has already finished its first fetch — not a fresh screen.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }

      expect(report.passed, isTrue, reason: report.toString());
    });
  }
}
