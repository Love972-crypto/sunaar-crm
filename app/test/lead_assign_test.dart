import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/lead_inbox_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/settings_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/lead_assign_sheet.dart';
import 'package:anvatrix_crm/widgets/lead_routing_rules_sheet.dart';

// Owner request 20-Dec-2026 — "give leads to whichever CRM I choose":
//   • Lead Inbox: an admin ticks leads and hands them to one or several people;
//   • the picker lists EVERY CRM user (a person whose auto-assign is off is labelled, not hidden);
//   • several people share the batch equally (split_evenly);
//   • Lead routing rules: per source, who its new leads go to.
// The Distribute sheet's own rules are untouched and stay covered by lead_distribute_sheet_test.

const _team = LeadAssignmentSummary(
  unassigned: 4,
  agents: [
    LeadAssignmentAgent(id: 'u1', name: 'Riya CRM', leads: 4, onDuty: true),
    LeadAssignmentAgent(id: 'u2', name: 'Karan CRM', leads: 2),
    LeadAssignmentAgent(
      id: 'm1',
      name: 'Manoj Manager',
      role: 'manager',
      receivesLeads: false,
    ),
    LeadAssignmentAgent(
      id: 'o1',
      name: 'Owner Person',
      role: 'super_admin',
      receivesLeads: false,
    ),
  ],
);

class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(super.client, {this.items = const []});

  final List<Customer> items;
  final List<Map<String, Object?>> distributeCalls = [];

  @override
  Future<LeadAssignmentSummary> assignmentSummary() async => _team;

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
    distributeCalls.add({
      'agent_ids': agentIds,
      'customer_ids': customerIds,
      'import_run_id': importRunId,
      'split_evenly': splitEvenly,
    });
    final n = customerIds.isEmpty ? 3 : customerIds.length;
    return LeadDistributionResult(assigned: n, perAgent: {'Karan CRM': n});
  }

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
  }) async =>
      CustomerPage(items: items, page: page, limit: limit, total: items.length);

  @override
  Future<LeadInboxFilterOptions> fetchLeadInboxFilterOptions() async =>
      const LeadInboxFilterOptions();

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
  }) async => const {};
}

class _FakeSettingsApi extends SettingsApi {
  _FakeSettingsApi(super.client);

  Map<String, List<String>>? saved;

  @override
  Future<LeadRoutingRules> getLeadRouting() async => const LeadRoutingRules(
    sources: [
      LeadRoutingSource(key: 'web_form', label: 'Website form'),
      LeadRoutingSource(key: 'fb_lead_ads', label: 'Facebook lead ads'),
    ],
    rules: {
      'web_form': [
        LeadRoutingPerson(id: 'u1', name: 'Riya CRM'),
        LeadRoutingPerson(id: 'x9', name: 'Left Person', usable: false),
      ],
      'fb_lead_ads': [],
    },
  );

  @override
  Future<LeadRoutingRules> saveLeadRouting(
    Map<String, List<String>> rules,
  ) async {
    saved = rules;
    return const LeadRoutingRules();
  }
}

AppState _stateFor(String role) {
  final appState = AppState();
  appState.updateCurrentUser(
    AppUser(id: 'me', tenantId: 't1', name: 'Me', role: role, isCrmUser: true),
  );
  return appState;
}

Future<void> _size(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1300, 900));
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _host(
  AppState appState,
  _FakeCustomerApi api, {
  required Widget home,
  _FakeSettingsApi? settings,
}) => MultiProvider(
  providers: [
    ChangeNotifierProvider<AppState>.value(value: appState),
    Provider<CustomerApi>.value(value: api),
    if (settings != null) Provider<SettingsApi>.value(value: settings),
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
  child: MaterialApp(theme: buildAppTheme(), home: home),
);

Widget _opener(Future<void> Function(BuildContext) open) => Builder(
  builder: (context) => Scaffold(
    body: Center(
      child: TextButton(
        key: const ValueKey('open'),
        onPressed: () => open(context),
        child: const Text('Open'),
      ),
    ),
  ),
);

const _leads = [
  Customer(id: 'c1', name: 'First Lead', phone: '+919999999991'),
  Customer(id: 'c2', name: 'Second Lead', phone: '+919999999992'),
  Customer(id: 'c3', name: 'Third Lead', phone: '+919999999993'),
];

void main() {
  test('the picker label says why auto-assignment would skip a person', () {
    expect(leadAssigneeLabel(_team.agents[0]), 'Riya CRM — 4 now · on duty');
    expect(leadAssigneeLabel(_team.agents[1]), 'Karan CRM — 2 now');
    expect(
      leadAssigneeLabel(_team.agents[2]),
      'Manoj Manager — 0 now · auto-assign off',
    );
    expect(
      leadAssigneeLabel(_team.agents[3]),
      'Owner Person — 0 now · owner · auto-assign off',
    );
  });

  testWidgets('a plain member has no Select button on the Lead Inbox', (
    tester,
  ) async {
    await _size(tester);
    final appState = _stateFor('user');
    final api = _FakeCustomerApi(ApiClient(appState), items: _leads);
    await tester.pumpWidget(_host(appState, api, home: const LeadInboxPage()));
    await _settle(tester);

    expect(find.byKey(const ValueKey('leads-select')), findsNothing);
    expect(find.byKey(const ValueKey('leads-selection-bar')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an admin ticks leads on the Lead Inbox and hands exactly those to the chosen person',
    (tester) async {
      await _size(tester);
      final appState = _stateFor('super_admin');
      final api = _FakeCustomerApi(ApiClient(appState), items: _leads);
      await tester.pumpWidget(
        _host(appState, api, home: const LeadInboxPage()),
      );
      await _settle(tester);

      // Nothing is selectable until the admin asks for it — the page is as it was.
      expect(find.byType(Checkbox), findsNothing);
      expect(find.byKey(const ValueKey('leads-selection-bar')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('leads-select')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('leads-selection-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('lead-select-c1')), findsOneWidget);

      // Nothing ticked yet → nothing to assign.
      final assign = find.byKey(const ValueKey('leads-assign-selected'));
      await tester.tap(assign);
      await _settle(tester);
      expect(find.text('Assign leads'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('lead-select-c1')));
      await tester.tap(find.byKey(const ValueKey('lead-select-c3')));
      await _settle(tester);
      expect(find.text('2 leads selected'), findsOneWidget);

      await tester.tap(assign);
      await _settle(tester);
      expect(find.text('Assign leads'), findsWidgets);
      expect(find.text('Choose who should receive them'), findsOneWidget);

      // Open the picker: every CRM user is offered, including the ones auto-assign skips.
      await tester.tap(find.byKey(const ValueKey('lead-assign-targets')));
      await _settle(tester);
      expect(find.textContaining('Riya CRM — 4 now'), findsWidgets);
      expect(
        find.textContaining('Manoj Manager — 0 now · auto-assign off'),
        findsWidgets,
      );
      expect(find.textContaining('Owner Person'), findsWidgets);

      await tester.tap(find.textContaining('Karan CRM — 2 now').last);
      await _settle(tester);
      await tester.tap(find.text('Apply')); // the picker commits on Apply
      await _settle(tester);
      expect(find.text('2 leads → Karan CRM'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('lead-assign-run')));
      await _settle(tester);

      expect(api.distributeCalls, hasLength(1));
      expect(api.distributeCalls.single['agent_ids'], ['u2']);
      expect((api.distributeCalls.single['customer_ids']! as List).toSet(), {
        'c1',
        'c3',
      });
      expect(api.distributeCalls.single['split_evenly'], isTrue);
      // Done: the sheet closed and the page left selection mode.
      expect(find.byKey(const ValueKey('leads-selection-bar')), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '"Select all shown" ticks every lead on screen, "Clear" unticks',
    (tester) async {
      await _size(tester);
      final appState = _stateFor('admin');
      final api = _FakeCustomerApi(ApiClient(appState), items: _leads);
      await tester.pumpWidget(
        _host(appState, api, home: const LeadInboxPage()),
      );
      await _settle(tester);

      await tester.tap(find.byKey(const ValueKey('leads-select')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('leads-select-all-shown')));
      await _settle(tester);
      expect(find.text('3 leads selected'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('leads-select-clear')));
      await _settle(tester);
      expect(find.text('Tick the leads you want to give to someone'), findsOne);

      // Cancel leaves selection mode and forgets the ticks.
      await tester.tap(find.byKey(const ValueKey('leads-select')));
      await _settle(tester);
      expect(find.byType(Checkbox), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('one lead opens as "Reassign lead" with a single-person picker', (
    tester,
  ) async {
    await _size(tester);
    final appState = _stateFor('super_admin');
    final api = _FakeCustomerApi(ApiClient(appState));
    await tester.pumpWidget(
      _host(
        appState,
        api,
        home: _opener(
          (context) => showLeadAssignSheet(context, customerIds: const ['c9']),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await _settle(tester);

    expect(find.text('Reassign lead'), findsWidgets);
    expect(find.byKey(const ValueKey('lead-assign-target')), findsOneWidget);
    expect(find.byKey(const ValueKey('lead-assign-targets')), findsNothing);
    expect(find.text('Choose who should receive it'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'imported leads are described by their import run, and shared equally',
    (tester) async {
      await _size(tester);
      final appState = _stateFor('admin');
      final api = _FakeCustomerApi(ApiClient(appState));
      await tester.pumpWidget(
        _host(
          appState,
          api,
          home: _opener(
            (context) => showLeadAssignSheet(
              context,
              importRunId: 'run-1',
              leadCount: 120,
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await _settle(tester);

      await tester.tap(find.byKey(const ValueKey('lead-assign-targets')));
      await _settle(tester);
      await tester.tap(find.textContaining('Riya CRM — 4 now').last);
      await tester.tap(find.textContaining('Karan CRM — 2 now').last);
      await _settle(tester);
      await tester.tap(find.text('Apply')); // the picker commits on Apply
      await _settle(tester);
      expect(
        find.text('120 leads → 2 people, shared equally (about 60 each)'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('lead-assign-run')));
      await _settle(tester);
      expect(api.distributeCalls, hasLength(1));
      expect(api.distributeCalls.single['import_run_id'], 'run-1');
      expect(api.distributeCalls.single['customer_ids'], isEmpty);
      expect(api.distributeCalls.single['split_evenly'], isTrue);
      // Karan sorts before Riya — the list order is the order sent.
      expect(api.distributeCalls.single['agent_ids'], ['u2', 'u1']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Lead routing rules: shows each source, drops a person who left, saves the rest',
    (tester) async {
      await _size(tester);
      final appState = _stateFor('super_admin');
      final api = _FakeCustomerApi(ApiClient(appState));
      final settings = _FakeSettingsApi(ApiClient(appState));
      await tester.pumpWidget(
        _host(
          appState,
          api,
          settings: settings,
          home: _opener((context) => showLeadRoutingRulesSheet(context)),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await _settle(tester);

      expect(find.text('Lead routing rules'), findsWidgets);
      expect(find.text('Website form'), findsOneWidget);
      expect(find.text('Facebook lead ads'), findsOneWidget);
      expect(find.text('Every new lead goes to Riya CRM.'), findsOneWidget);
      expect(find.text('Automatic — assigned the normal way.'), findsOneWidget);
      expect(find.textContaining('Left Person can no longer'), findsOneWidget);

      // Facebook → Karan.
      await tester.tap(find.byKey(const ValueKey('lead-routing-fb_lead_ads')));
      await _settle(tester);
      await tester.tap(find.textContaining('Karan CRM — 2 now').last);
      await _settle(tester);
      await tester.tap(find.text('Apply')); // the picker commits on Apply
      await _settle(tester);
      expect(find.text('Every new lead goes to Karan CRM.'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('lead-routing-save')));
      await _settle(tester);
      expect(settings.saved, {
        'web_form': ['u1'],
        'fb_lead_ads': ['u2'],
      });
      expect(tester.takeException(), isNull);
    },
  );
}
