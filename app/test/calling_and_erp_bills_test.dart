// Showroom bills + CRM-Lite calling (23-Dec-2026, owner request).
//
// The server decides everything (which bill goes on whom, which calls exist, who holds them);
// these lock what the app does with it:
//   • Calling — a CRM-Lite person gets only the tabs of the calling they hold, each call with
//     the reason it is on the list, a Call button and a Result; no admin controls;
//   • owner/admin get all three tabs, who each call is given to, "Give to" and "Who calls what";
//   • somebody with no calling gets an empty desk, not an error;
//   • Showroom bills — every bill with its state and reason, a filter per state, and the hand
//     decisions (put on a lead with a reason, hand back to the rules);
//   • the calling report reads "bought / called / spoke" per kind and per person;
//   • the rules form validates the new showroom-bill settings, and the bill form refuses a
//     purchase dated on/after the day purchases come from the billing.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/calling_page.dart';
import 'package:anvatrix_crm/pages/app/erp_bills_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/calling_api.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/erp_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/calling_report_view.dart';
import 'package:anvatrix_crm/widgets/incentive_rules_sheet.dart';
import 'package:anvatrix_crm/widgets/lead_conversion_sheet.dart';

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

const _thanks = CallingTask(
  id: 't1',
  kind: 'thank_you',
  dueDate: '2026-12-23',
  customerName: 'Anita Sharma',
  mobile: '9811100001',
  showroomCode: 'CHK',
  detail: {
    'bill_date': '2026-12-22',
    'amount': 85000,
    'bills': [
      {'number': '4411', 'amount': 60000, 'showroom': 'CHK'},
      {'number': '4412', 'amount': 25000, 'showroom': 'CHK'},
    ],
  },
  assignedToUserId: 'lata',
  assignedToName: 'Lata',
);
const _thanksCalled = CallingTask(
  id: 't2',
  kind: 'thank_you',
  customerName: 'Balraj Singh',
  mobile: '9811100002',
  detail: {'bill_date': '2026-12-22', 'amount': 12000},
  assignedToUserId: 'lata',
  assignedToName: 'Lata',
  calls: 2,
  connectedCalls: 1,
  talkSeconds: 75,
);
const _birthday = CallingTask(
  id: 'b1',
  kind: 'birthday',
  customerName: 'Chetan',
  mobile: '9811100003',
  detail: {
    'names': ['Chetan', 'Chetna'],
  },
  assignedToUserId: 'lata',
  assignedToName: 'Lata',
);
const _kitty = CallingTask(
  id: 'k1',
  kind: 'kitty',
  customerName: 'Divya',
  mobile: '9811100004',
  detail: {
    'pending': 3,
    'amount': 9000,
    'accounts': [
      {'scheme': 'YGS 8', 'account': 'A-12', 'pending': 3, 'installment': 3000},
    ],
  },
);

class _FakeCalling extends CallingApi {
  _FakeCalling({this.myDuties = const ['thank_you', 'celebration']})
    : super(_DummyClient());

  final List<String> myDuties;
  final List<Map<String, String?>> asked = [];
  final List<(String, String?, String?)> outcomes = [];
  final List<(List<String>, String?)> assigned = [];
  final List<(String, List<String>)> dutiesSaved = [];
  bool admin = false;

  @override
  Future<CallingSummary> summary() async => CallingSummary(
    today: '2026-12-23',
    mine: !admin,
    myDuties: admin ? const [] : myDuties,
    duties: {
      'thank_you': (
        total: myDuties.contains('thank_you') || admin ? 2 : 0,
        pending: myDuties.contains('thank_you') || admin ? 1 : 0,
        called: 1,
        unassigned: 0,
      ),
      'celebration': (
        total: myDuties.contains('celebration') || admin ? 1 : 0,
        pending: myDuties.contains('celebration') || admin ? 1 : 0,
        called: 0,
        unassigned: 0,
      ),
      'kitty': (total: admin ? 1 : 0, pending: admin ? 1 : 0, called: 0, unassigned: admin ? 1 : 0),
    },
  );

  @override
  Future<CallingTasks> tasks({
    required String duty,
    String? status,
    String? userId,
    String? q,
    int page = 1,
  }) async {
    asked.add({'duty': duty, 'status': status, 'user': userId, 'q': q});
    final all = switch (duty) {
      'thank_you' => const [_thanks, _thanksCalled],
      'celebration' => const [_birthday],
      _ => const [_kitty],
    };
    final shown = [
      for (final t in all)
        if (status == 'pending'
            ? !t.called
            : status == 'done'
            ? t.called
            : true)
          t,
    ];
    return CallingTasks(
      duty: duty,
      date: '2026-12-23',
      mine: !admin,
      total: all.length,
      pending: all.where((t) => !t.called).length,
      called: all.where((t) => t.called).length,
      spoke: all.where((t) => t.spoke).length,
      tasks: shown,
    );
  }

  @override
  Future<CallingTask> setOutcome(
    String id, {
    required String? outcome,
    String? note,
  }) async {
    outcomes.add((id, outcome, note));
    return CallingTask(id: id, kind: 'thank_you', outcome: outcome, note: note);
  }

  @override
  Future<int> assign({
    required List<String> taskIds,
    required String? userId,
  }) async {
    assigned.add((taskIds, userId));
    return taskIds.length;
  }

  @override
  Future<List<CallingDutyUser>> duties() async => const [
    CallingDutyUser(
      id: 'lata',
      name: 'Lata',
      empCode: 'L-1',
      designation: 'CRM-Lite',
      duties: ['celebration', 'thank_you'],
      pending: 2,
    ),
    CallingDutyUser(
      id: 'mohan',
      name: 'Mohan',
      designation: 'CRM-Lite',
      duties: ['thank_you'],
      pending: 5,
    ),
    CallingDutyUser(id: 'riya', name: 'Riya', designation: 'CRM'),
  ];

  @override
  Future<void> setDuties(String userId, List<String> duties) async {
    dutiesSaved.add((userId, duties));
  }

  @override
  Future<CallingReport> report({String? from, String? to}) async =>
      const CallingReport(
        from: '2026-12-23',
        to: '2026-12-23',
        kittyMonth: '2026-12',
        kinds: [
          CallingReportKind(
            kind: 'thank_you',
            listed: 14,
            called: 9,
            spoke: 6,
            pending: 5,
            talkSeconds: 600,
            amount: 450000,
            people: [
              CallingReportPerson(
                userId: 'lata',
                name: 'Lata',
                listed: 7,
                called: 5,
                spoke: 4,
                pending: 2,
                talkSeconds: 400,
              ),
            ],
          ),
          CallingReportKind(kind: 'birthday', listed: 1, called: 1, spoke: 1),
          CallingReportKind(kind: 'anniversary'),
          CallingReportKind(kind: 'kitty', listed: 3, pending: 3, unassigned: 3),
        ],
      );

  @override
  Future<Uint8List> reportCsv({String? from, String? to}) async =>
      Uint8List.fromList('x'.codeUnits);
}

const _credited = ErpBill(
  key: '2026/CHK/4411',
  status: 'credited',
  showroomCode: 'CHK',
  invoiceNo: '4411',
  billDate: '2026-12-22',
  customerName: 'Anita Sharma',
  customerMobile: '9811100001',
  netAmount: 85000,
  leadId: 'lead-1',
  leadName: 'Anita lead',
  agentId: 'riya',
  agentName: 'Riya CRM',
);
const _noCall = ErpBill(
  key: '2026/CHK/4420',
  status: 'no_call',
  showroomCode: 'CHK',
  invoiceNo: '4420',
  billDate: '2026-12-21',
  customerName: 'Jeevan',
  customerMobile: '9811100010',
  netAmount: 91000,
);
const _lockedOff = ErpBill(
  key: '2026/CHK/4430',
  status: 'removed',
  showroomCode: 'CHK',
  invoiceNo: '4430',
  billDate: '2026-12-20',
  customerName: 'Balraj',
  customerMobile: '9811100002',
  netAmount: 800000,
  locked: true,
  lockedByName: 'Admin',
  lockReason: 'Exchange, not a new sale',
);

class _FakeErp extends ErpApi {
  _FakeErp() : super(_DummyClient());

  final List<String?> statusesAsked = [];
  final List<(String, String, String?, String)> credits = [];
  final List<String> handedBack = [];

  @override
  Future<ErpStatus> status() async => ErpStatus(
    connected: true,
    creditFrom: '2026-12-01',
    billsSyncedAt: DateTime(2026, 12, 23, 10, 30),
  );

  @override
  Future<ErpBillList> bills({
    String? status,
    String? from,
    String? to,
    String? q,
    int page = 1,
  }) async {
    statusesAsked.add(status);
    const all = [_credited, _noCall, _lockedOff];
    return ErpBillList(
      from: from ?? '2026-12-01',
      to: to ?? '2026-12-23',
      connected: true,
      creditFrom: '2026-12-01',
      counts: const {'credited': 1, 'no_call': 1, 'removed': 1},
      bills: [
        for (final b in all)
          if (status == null || status == 'all' || b.status == status) b,
      ],
    );
  }

  @override
  Future<ErpBill> credit({
    required String billKey,
    required String leadId,
    String? agentId,
    required String reason,
  }) async {
    credits.add((billKey, leadId, agentId, reason));
    return ErpBill(
      key: billKey,
      status: 'credited',
      invoiceNo: '4420',
      customerMobile: '9811100010',
      netAmount: 91000,
      leadId: leadId,
      leadName: 'Jeevan lead',
      agentName: 'Riya CRM',
      locked: true,
      lockReason: reason,
    );
  }

  @override
  Future<ErpBill> backToAuto({required String billKey}) async {
    handedBack.add(billKey);
    return ErpBill(
      key: billKey,
      status: 'credited',
      invoiceNo: '4430',
      customerMobile: '9811100002',
      netAmount: 800000,
    );
  }
}

class _FakeCustomers extends CustomerApi {
  _FakeCustomers() : super(_DummyClient());

  final List<String?> searches = [];

  @override
  Future<CustomerPage> list({
    String? stage,
    String? assignedTo,
    String? search,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
    String? sort,
    int page = 1,
    int limit = 25,
  }) async {
    searches.add(search);
    return CustomerPage(
      items: [
        Customer.fromJson(const {
          'id': 'lead-9',
          'name': 'Jeevan lead',
          'phone_e164': '+919811100010',
          'lifecycle_stage': 'opportunity',
          'assigned_agent_name': 'Riya CRM',
        }),
      ],
      page: 1,
      limit: limit,
      total: 1,
    );
  }

  @override
  Future<LeadAssignmentSummary> assignmentSummary() async =>
      const LeadAssignmentSummary(
        agents: [LeadAssignmentAgent(id: 'karan', name: 'Karan CRM')],
      );
}

Future<AppState> _open(
  WidgetTester tester, {
  required Widget page,
  String role = 'user',
  CallingApi? calling,
  ErpApi? erp,
  CustomerApi? customers,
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
    initialLocation: '/page',
    routes: [
      GoRoute(path: '/page', builder: (_, _) => page),
      GoRoute(
        path: '/app/leads/:id',
        builder: (_, s) => Scaffold(body: Text('LEAD ${s.pathParameters['id']}')),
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
        if (calling != null) Provider<CallingApi>.value(value: calling),
        if (erp != null) Provider<ErpApi>.value(value: erp),
        if (customers != null) Provider<CustomerApi>.value(value: customers),
      ],
      child: MaterialApp.router(theme: buildLightTheme(), routerConfig: router),
    ),
  );
  await _settle(tester);
  return state;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await _settle(tester);
}

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  group('helpers', () {
    test('the reason line says why the customer is on the list', () {
      expect(
        callingReason(_thanks),
        'Bought for ₹85,000 on 22-Dec-2026 · bill 4411 + 4412',
      );
      expect(callingReason(_birthday), 'Birthday today — Chetan, Chetna');
      expect(
        callingReason(_kitty),
        '3 instalments pending · ₹9,000 · YGS 8 A-12 (3)',
      );
      expect(
        callingReason(
          const CallingTask(id: 'a', kind: 'anniversary', detail: {'names': ['X']}),
        ),
        'Anniversary today',
      );
    });

    test('the state chip: the recorded result wins, else the call log', () {
      expect(callingState(_thanks), ('To call', AppChipVariant.info));
      expect(callingState(_thanksCalled), ('Spoke', AppChipVariant.success));
      expect(
        callingState(const CallingTask(id: 'x', kind: 'kitty', calls: 3)),
        ('Called, not picked', AppChipVariant.warning),
      );
      expect(
        callingState(
          const CallingTask(id: 'x', kind: 'kitty', calls: 1, outcome: 'will_pay'),
        ),
        ('Will pay', AppChipVariant.success),
      );
      expect(
        callingState(const CallingTask(id: 'x', kind: 'kitty', outcome: 'wrong_number')),
        ('Wrong number', AppChipVariant.warning),
      );
    });

    test('each kind of call offers the results that make sense for it', () {
      List<String> keys(String k) => [for (final o in callingOutcomes(k)) o.key];
      expect(keys('thank_you'), ['spoke', 'no_answer', 'call_back', 'wrong_number']);
      expect(keys('birthday'), ['wished', 'no_answer', 'call_back', 'wrong_number']);
      expect(keys('kitty'), [
        'will_pay',
        'paid',
        'no_answer',
        'call_back',
        'wrong_number',
        'not_interested',
      ]);
    });

    test('the report headline reads as the owner asked it', () {
      expect(
        callingReportHeadline(
          const CallingReportKind(kind: 'thank_you', listed: 14, called: 9, spoke: 6),
        ),
        '14 customers bought · 9 called · 6 spoke',
      );
      expect(
        callingReportHeadline(
          const CallingReportKind(kind: 'birthday', listed: 1, called: 1, spoke: 1),
        ),
        '1 birthday · 1 called · 1 wished',
      );
      expect(
        callingReportHeadline(const CallingReportKind(kind: 'anniversary', listed: 2)),
        '2 anniversaries · 0 called · 0 wished',
      );
      expect(
        callingReportHeadline(const CallingReportKind(kind: 'kitty', listed: 3)),
        '3 with an instalment pending · 0 called · 0 spoke',
      );
    });

    test('a bill\'s state has a colour and a reason', () {
      expect(erpBillChipVariant('credited'), AppChipVariant.success);
      expect(erpBillChipVariant('no_call'), AppChipVariant.warning);
      expect(erpBillChipVariant('removed'), AppChipVariant.danger);
      expect(erpBillChipVariant('no_lead'), AppChipVariant.neutral);
      for (final s in kErpBillStatuses) {
        expect(s.why, isNotEmpty, reason: s.key);
      }
      expect(_noCall.canCredit, isTrue);
      expect(
        const ErpBill(key: 'k', status: 'not_a_sale', isSale: false, netAmount: 5).canCredit,
        isFalse,
      );
      expect(
        const ErpBill(key: 'k', status: 'no_customer', netAmount: 5).canCredit,
        isFalse,
        reason: 'no mobile on the bill',
      );
    });

    test('the rules form checks the showroom-bill settings', () {
      const tiers = [(amount: '1500000', bills: '2')];
      const rates = ['50', '75'];
      expect(incentiveRulesProblem(tiers: tiers, rates: rates), isNull);
      expect(
        incentiveRulesProblem(tiers: tiers, rates: rates, callDays: '30', minBill: '500'),
        isNull,
      );
      expect(
        incentiveRulesProblem(tiers: tiers, rates: rates, callDays: '9999'),
        contains('0 to 3650'),
      );
      expect(
        incentiveRulesProblem(tiers: tiers, rates: rates, minBill: 'abc'),
        contains('smallest bill'),
      );
      expect(ruleMonthLabel('2027-01'), 'January 2027');
      expect(shiftRuleMonth('2026-12', 1), '2027-01');
      expect(shiftRuleMonth('2027-01', -1), '2026-12');
    });

    test('the bill form refuses a purchase dated from the day billing takes over', () {
      List<String> missing(DateTime bill, {DateTime? closed, String type = 'purchase'}) =>
          conversionFormMissing(
            type: type,
            storeCustomerId: '77',
            mobile: '9811100001',
            showroomId: 'b1',
            kitty: const [(groupNo: 'G', accountNo: 'A', amount: '100')],
            kittyDate: DateTime(2027, 1, 5),
            invoices: const [(number: 'INV-1', amount: '1000')],
            billDate: bill,
            billUrl: '',
            purchaseClosedFrom: closed,
          );
      final start = DateTime(2027, 1, 1);
      expect(missing(DateTime(2027, 1, 1)), isEmpty, reason: 'link off: nothing changes');
      expect(missing(DateTime(2026, 12, 31), closed: start), isEmpty, reason: 'an older bill');
      expect(missing(DateTime(2027, 1, 1), closed: start), [
        'A bill date before 01-Jan-2027',
      ]);
      expect(
        missing(DateTime(2027, 1, 9), closed: start, type: 'kitty'),
        isEmpty,
        reason: 'a kitty is still typed in',
      );
    });
  });

  group('Calling — a CRM-Lite person', () {
    testWidgets('gets only the calling they hold, each call with its reason', (
      tester,
    ) async {
      final api = _FakeCalling();
      final dialled = <String>[];
      final state = await _open(
        tester,
        page: CallingPage(api: api, dial: (m) async => dialled.add(m)),
      );
      expect(find.text('My calling'), findsOneWidget);
      expect(find.text('Thank you'), findsOneWidget);
      expect(find.text('Birthday / anniversary'), findsOneWidget);
      expect(find.text('Kitty instalment'), findsNothing, reason: 'not her calling');
      // Opens on what is still to call.
      expect(api.asked.last, {'duty': 'thank_you', 'status': 'pending', 'user': null, 'q': ''});
      expect(find.text('Anita Sharma'), findsOneWidget);
      expect(find.text('Balraj Singh'), findsNothing, reason: 'already called');
      expect(
        find.text('Bought for ₹85,000 on 22-Dec-2026 · bill 4411 + 4412'),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(_key('calling-counts')).data,
        '2 on the list · 1 to call · 1 called · 1 spoke',
      );
      // No admin controls.
      expect(_key('calling-open-duties'), findsNothing);
      expect(_key('calling-give-t1'), findsNothing);
      expect(find.textContaining('Given to'), findsNothing);
      expect(state.hasCallingDuty, isTrue, reason: 'the menu now shows Calling');

      await _tap(tester, _key('calling-call-t1'));
      expect(dialled, ['9811100001']);
    });

    testWidgets('records how the call went', (tester) async {
      final api = _FakeCalling();
      await _open(tester, page: CallingPage(api: api, dial: (_) async {}));
      await _tap(tester, _key('calling-result-t1'));
      expect(find.text('How did the call go?'), findsOneWidget);
      expect(_key('calling-outcome-spoke'), findsOneWidget);
      expect(_key('calling-outcome-will_pay'), findsNothing, reason: 'a kitty result');
      await _tap(tester, _key('calling-outcome-no_answer'));
      await tester.enterText(
        find.descendant(of: _key('calling-note'), matching: find.byType(EditableText)),
        'Rang twice',
      );
      await _tap(tester, _key('calling-result-save'));
      expect(api.outcomes, [('t1', 'no_answer', 'Rang twice')]);
      expect(find.text('How did the call go?'), findsNothing);
    });

    testWidgets('“Called” shows what the phone\'s call log saw', (tester) async {
      final api = _FakeCalling();
      await _open(tester, page: CallingPage(api: api, dial: (_) async {}));
      await _tap(tester, _key('calling-status-done'));
      expect(api.asked.last['status'], 'done');
      expect(find.text('Balraj Singh'), findsOneWidget);
      expect(find.textContaining('Called 2× · talked'), findsOneWidget);
      expect(find.text('Spoke'), findsOneWidget);
    });

    testWidgets('the second tab is the birthday list', (tester) async {
      final api = _FakeCalling();
      await _open(tester, page: CallingPage(api: api, dial: (_) async {}));
      await _tap(tester, find.text('Birthday / anniversary'));
      expect(api.asked.last['duty'], 'celebration');
      expect(find.text('Chetan'), findsOneWidget);
      expect(find.text('Birthday today — Chetan, Chetna'), findsOneWidget);
    });

    testWidgets('with no calling given: an empty desk, not an error', (
      tester,
    ) async {
      final api = _FakeCalling(myDuties: const []);
      final state = await _open(
        tester,
        page: CallingPage(api: api, dial: (_) async {}),
      );
      expect(_key('calling-no-duty'), findsOneWidget);
      expect(api.asked, isEmpty);
      expect(state.hasCallingDuty, isFalse);
    });
  });

  group('Calling — owner / admin', () {
    testWidgets('all three lists, who holds each call, and “Give to”', (
      tester,
    ) async {
      final api = _FakeCalling()..admin = true;
      await _open(
        tester,
        role: 'admin',
        page: CallingPage(api: api, dial: (_) async {}),
      );
      expect(find.text('Calling'), findsWidgets);
      expect(find.text('Kitty instalment'), findsOneWidget);
      expect(find.text('Given to Lata'), findsOneWidget);
      await _tap(tester, _key('calling-give-t1'));
      expect(find.text('Give this call to'), findsOneWidget);
      // Only the people ticked for thank-you calling are offered.
      expect(_key('calling-give-to-mohan'), findsOneWidget);
      expect(_key('calling-give-to-riya'), findsNothing);
      await _tap(tester, _key('calling-give-to-mohan'));
      expect(api.assigned.length, 1);
      expect(api.assigned.single.$1, ['t1']);
      expect(api.assigned.single.$2, 'mohan');
    });

    testWidgets('a call nobody holds is flagged', (tester) async {
      final api = _FakeCalling()..admin = true;
      await _open(
        tester,
        role: 'super_admin',
        page: CallingPage(api: api, dial: (_) async {}),
      );
      await _tap(tester, find.text('Kitty instalment'));
      expect(find.text('Divya'), findsOneWidget);
      expect(find.text('Not given to anybody'), findsOneWidget);
    });

    testWidgets('“Who calls what”: a tick saves at once', (tester) async {
      final api = _FakeCalling()..admin = true;
      await _open(
        tester,
        role: 'admin',
        page: CallingPage(api: api, dial: (_) async {}),
      );
      await _tap(tester, _key('calling-open-duties'));
      expect(find.text('Who calls what'), findsWidgets);
      expect(find.text('Lata · L-1'), findsOneWidget);
      expect(find.text('CRM-Lite · 5 calls waiting'), findsOneWidget);
      await _tap(tester, _key('calling-duty-mohan-kitty'));
      expect(api.dutiesSaved.single.$1, 'mohan');
      expect(api.dutiesSaved.single.$2, ['kitty', 'thank_you']);
      await _tap(tester, _key('calling-duty-lata-thank_you'));
      expect(api.dutiesSaved.last.$1, 'lata');
      expect(api.dutiesSaved.last.$2, ['celebration']);
    });
  });

  group('Calling report', () {
    testWidgets('bought / called / spoke, per kind and per person', (
      tester,
    ) async {
      final api = _FakeCalling();
      await _open(
        tester,
        role: 'admin',
        page: Scaffold(body: CallingReportView(api: api)),
      );
      expect(find.text('14 customers bought · 9 called · 6 spoke'), findsOneWidget);
      expect(find.text('5 not called'), findsOneWidget);
      expect(find.text('Lata'), findsOneWidget);
      expect(find.textContaining('given 7 · called 5 · spoke 4 · left 2'), findsOneWidget);
      expect(find.text('1 birthday · 1 called · 1 wished'), findsOneWidget);
      expect(find.text('All called'), findsOneWidget);
      expect(find.textContaining('3 not given to anybody'), findsOneWidget);
      expect(_key('calling-report-export'), findsOneWidget);
    });
  });

  group('Showroom bills', () {
    testWidgets('every bill with its state and the reason', (tester) async {
      final api = _FakeErp();
      await _open(tester, role: 'admin', page: ErpBillsPage(api: api));
      expect(find.text('Showroom bills'), findsWidgets);
      expect(find.text('CHK · 4411'), findsOneWidget);
      expect(find.text('Riya CRM · lead Anita lead'), findsOneWidget);
      expect(find.text('CHK · 4420'), findsOneWidget);
      expect(find.textContaining('had no connected call before the bill'), findsOneWidget);
      expect(find.text('All · 3'), findsOneWidget);
      expect(find.text('No call before bill · 1'), findsOneWidget);
      expect(
        find.textContaining('Bills dated 01-Dec-2026 or later are put on the CRM person'),
        findsOneWidget,
      );
      expect(_key('erp-bills-sync'), findsOneWidget);
    });

    testWidgets('a state filter asks the server for just those bills', (
      tester,
    ) async {
      final api = _FakeErp();
      await _open(tester, role: 'admin', page: ErpBillsPage(api: api));
      await _tap(tester, _key('erp-bills-filter-no_call'));
      expect(api.statusesAsked.last, 'no_call');
      expect(find.text('CHK · 4420'), findsOneWidget);
      expect(find.text('CHK · 4411'), findsNothing);
    });

    testWidgets('put a bill on a lead by hand — a lead and a reason are needed', (
      tester,
    ) async {
      final api = _FakeErp();
      final customers = _FakeCustomers();
      await _open(
        tester,
        role: 'admin',
        page: ErpBillsPage(api: api),
        customers: customers,
      );
      await _tap(tester, _key('erp-bill-2026/CHK/4420'));
      expect(find.text('Bill 4420'), findsOneWidget);
      await _tap(tester, _key('erp-bill-credit'));
      // The search starts on the bill's own mobile; the one lead found is chosen already.
      expect(customers.searches.last, '9811100010');
      expect(_key('erp-bill-lead-lead-9'), findsOneWidget);
      final save = find.descendant(
        of: _key('erp-bill-credit-save'),
        matching: find.byType(InkWell),
      );
      expect(save, findsWidgets);
      await _tap(tester, _key('erp-bill-credit-save'));
      expect(api.credits, isEmpty, reason: 'no reason written yet');
      await tester.enterText(
        find.descendant(of: _key('erp-bill-reason'), matching: find.byType(EditableText)),
        'Spoke on WhatsApp call',
      );
      await _settle(tester);
      await _tap(tester, _key('erp-bill-credit-save'));
      expect(api.credits.single, (
        '2026/CHK/4420',
        'lead-9',
        null,
        'Spoke on WhatsApp call',
      ));
      expect(find.text('Credited'), findsWidgets);
    });

    testWidgets('a hand-decided bill can be handed back to the rules', (
      tester,
    ) async {
      final api = _FakeErp();
      await _open(tester, role: 'super_admin', page: ErpBillsPage(api: api));
      await _tap(tester, _key('erp-bill-2026/CHK/4430'));
      expect(find.textContaining('Admin — Exchange, not a new sale'), findsOneWidget);
      expect(_key('erp-bill-remove'), findsNothing, reason: 'already taken off');
      await _tap(tester, _key('erp-bill-auto'));
      expect(api.handedBack, ['2026/CHK/4430']);
    });
  });
}
