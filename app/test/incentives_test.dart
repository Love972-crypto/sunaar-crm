// Incentives page (20-Dec-2026, owner request).
//
// The server works the incentive out; these lock what the page does with it:
//   • each CRM user's bills × rate = amount, and the month's totals;
//   • every entry says why it counted (× 2 / × 3 for a big bill) or was left out
//     (duplicate customer, split bill) — the owner checks the sum instead of trusting it;
//   • tapping a person shows only their entries; the arrows change the month;
//   • only the owner sees "Rules"; the editor refuses a rule set that makes no sense and sends
//     the rest (default ₹15,00,000 → 2 bills, ₹25,00,000 → 3 bills);
//   • the Conversion CSV button is there for owner and admin;
//   • a CRM user (21-Dec-2026) gets "My incentive": only what the server sent for them, with
//     no Rules, no CSV and nobody to tap.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/incentives_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/incentive_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/incentive_rules_sheet.dart';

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

/// What the server sends a CRM user: their own row and entries only (`scope: mine`).
class _MineIncentiveApi extends _FakeIncentiveApi {
  _MineIncentiveApi() : super(canEdit: false);

  @override
  Future<IncentiveMonth> getMonth({String? month}) async {
    asked.add(month);
    final m = month ?? '2026-01';
    if (m != '2026-01') {
      return IncentiveMonth(month: m, rules: rules, mine: true);
    }
    return IncentiveMonth(
      month: m,
      rules: rules,
      mine: true,
      totalEntries: 2,
      totalBills: 3,
      totalRemoved: 0,
      totalAmount: 150,
      agents: const [
        IncentiveAgent(
          agentId: 'riya',
          name: 'Riya CRM',
          entries: 2,
          customers: 2,
          bigBills: 1,
          removed: 0,
          bills: 3,
          rate: 50,
          amount: 150,
        ),
      ],
      entries: const [
        IncentiveEntry(
          id: 'm1',
          status: 'counted',
          leadName: 'Anita Sharma',
          agentId: 'riya',
          agentName: 'Riya CRM',
          uniqueId: 'CHK-001',
          billDate: '2026-01-12',
          purchaseAmount: 50000,
          countedBills: 1,
          countedValue: 50000,
        ),
        IncentiveEntry(
          id: 'm2',
          status: 'counted',
          leadName: 'Bhavna Gill',
          agentId: 'riya',
          agentName: 'Riya CRM',
          uniqueId: 'CHK-002',
          billDate: '2026-01-12',
          purchaseAmount: 1600000,
          countedBills: 2,
          countedValue: 1600000,
        ),
      ],
    );
  }
}

/// A server that cannot answer (for example one still on the old, admin-only code).
class _FailingIncentiveApi extends _FakeIncentiveApi {
  _FailingIncentiveApi() : super(canEdit: false);

  @override
  Future<IncentiveMonth> getMonth({String? month}) async {
    throw Exception('forbidden');
  }
}

const _defaultRules = IncentiveRules(
  slabs: [
    IncentiveSlab(from: 0, rate: 50),
    IncentiveSlab(from: 25, rate: 75),
    IncentiveSlab(from: 50, rate: 100),
    IncentiveSlab(from: 100, rate: 125),
  ],
  bigBillTiers: [
    BigBillTier(amount: 1500000, bills: 2),
    BigBillTier(amount: 2500000, bills: 3),
  ],
);

class _FakeIncentiveApi extends IncentiveApi {
  _FakeIncentiveApi({this.canEdit = true}) : super(_DummyClient());

  final bool canEdit;
  IncentiveRules rules = _defaultRules;
  final List<String?> asked = [];
  final List<IncentiveRules> saved = [];

  @override
  Future<IncentiveMonth> getMonth({String? month}) async {
    asked.add(month);
    final m = month ?? '2026-01';
    if (m != '2026-01') {
      return IncentiveMonth(month: m, rules: rules, canEditRules: canEdit);
    }
    return IncentiveMonth(
      month: m,
      rules: rules,
      canEditRules: canEdit,
      agents: const [
        IncentiveAgent(
          agentId: 'karan',
          name: 'Karan CRM',
          empCode: 'E-2',
          entries: 3,
          customers: 2,
          bigBills: 1,
          removed: 1,
          bills: 4,
          rate: 50,
          amount: 200,
        ),
        IncentiveAgent(
          agentId: 'riya',
          name: 'Riya CRM',
          entries: 3,
          customers: 2,
          bigBills: 1,
          removed: 1,
          bills: 3,
          rate: 50,
          amount: 150,
        ),
      ],
      entries: const [
        IncentiveEntry(
          id: 'e1',
          status: 'counted',
          leadName: 'Anita Sharma',
          agentId: 'riya',
          agentName: 'Riya CRM',
          uniqueId: 'CHK-001',
          billDate: '2026-01-12',
          purchaseAmount: 50000,
          countedBills: 1,
          countedValue: 50000,
        ),
        IncentiveEntry(
          id: 'e2',
          status: 'counted',
          leadName: 'Bhavna Gill',
          agentId: 'riya',
          agentName: 'Riya CRM',
          uniqueId: 'CHK-002',
          billDate: '2026-01-12',
          purchaseAmount: 900000,
          countedBills: 2,
          countedValue: 1600000,
        ),
        IncentiveEntry(
          id: 'e3',
          status: 'split',
          leadName: 'Bhavna Gill',
          agentId: 'riya',
          agentName: 'Riya CRM',
          uniqueId: 'CHK-002',
          billDate: '2026-01-13',
          purchaseAmount: 700000,
          countedBillDate: '2026-01-12',
          countedAgentName: 'Riya CRM',
        ),
        IncentiveEntry(
          id: 'e4',
          status: 'counted',
          leadName: 'Charu Mehta',
          agentId: 'karan',
          agentName: 'Karan CRM',
          uniqueId: 'CHK-003',
          billDate: '2026-01-12',
          purchaseAmount: 2500000,
          countedBills: 3,
          countedValue: 2500000,
        ),
        IncentiveEntry(
          id: 'e5',
          status: 'duplicate',
          leadName: 'Anita S',
          agentId: 'karan',
          agentName: 'Karan CRM',
          uniqueId: 'CHK-001',
          billDate: '2026-01-25',
          purchaseAmount: 40000,
          countedBillDate: '2026-01-12',
          countedAgentName: 'Riya CRM',
        ),
      ],
      totalEntries: 6,
      totalBills: 7,
      totalRemoved: 2,
      totalAmount: 350,
    );
  }

  @override
  Future<IncentiveRules> saveRules(IncentiveRules next) async {
    saved.add(next);
    rules = IncentiveRules(
      slabs: next.slabs,
      bigBillTiers: next.bigBillTiers,
      isDefault: false,
    );
    return rules;
  }

  @override
  Future<Uint8List> exportConversionsCsv({String? from, String? to}) async =>
      Uint8List(0);
}

Widget _wrap(_FakeIncentiveApi api, {String role = 'super_admin'}) {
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
  return MultiProvider(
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
      Provider<IncentiveApi>.value(value: api),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: IncentivesPage(api: api),
    ),
  );
}

Future<void> _open(
  WidgetTester tester,
  _FakeIncentiveApi api, {
  String role = 'super_admin',
}) async {
  await tester.binding.setSurfaceSize(const Size(1300, 2600));
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_wrap(api, role: role));
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await _settle(tester);
}

Future<void> _type(WidgetTester tester, String key, String text) async {
  final field = find.descendant(
    of: find.byKey(ValueKey(key)),
    matching: find.byType(EditableText),
  );
  await tester.ensureVisible(field);
  await tester.enterText(field, text);
  await tester.pump();
}

void main() {
  group('month helpers', () {
    test('label', () {
      expect(incentiveMonthLabel('2026-01'), 'January 2026');
      expect(incentiveMonthLabel('2026-12'), 'December 2026');
    });
    test('previous / next month cross the year', () {
      expect(shiftIncentiveMonth('2026-01', -1), '2025-12');
      expect(shiftIncentiveMonth('2026-12', 1), '2027-01');
      expect(shiftIncentiveMonth('2026-06', 1), '2026-07');
    });
  });

  group('rules', () {
    test('slab ranges read 0–24 · 25–49 · 50–99 · 100+', () {
      expect(
        [for (var i = 0; i < 4; i++) _defaultRules.slabRange(i)],
        ['0–24', '25–49', '50–99', '100+'],
      );
    });

    test('what is sent when saving', () {
      expect(_defaultRules.toJson(), {
        'slabs': [
          {'from': 0, 'rate': 50.0},
          {'from': 25, 'rate': 75.0},
          {'from': 50, 'rate': 100.0},
          {'from': 100, 'rate': 125.0},
        ],
        'big_bill_tiers': [
          {'amount': 1500000.0, 'bills': 2},
          {'amount': 2500000.0, 'bills': 3},
        ],
        'split_window_days': 2,
        // The showroom-bill settings (23-Dec-2026) always travel with the rest.
        'month_rule_from': null,
        'call_rule': {'enabled': true, 'max_days': 0},
        'min_bill_amount': 0.0,
      });
      expect(
        IncentiveRules.fromJson(const {
          'slabs': [],
          'big_bill_tiers': [],
          'month_rule_from': '2027-01',
          'call_rule': {'enabled': false, 'max_days': 30},
          'min_bill_amount': 500,
        }).toJson(),
        {
          'slabs': [],
          'big_bill_tiers': [],
          'split_window_days': 2,
          'month_rule_from': '2027-01',
          'call_rule': {'enabled': false, 'max_days': 30},
          'min_bill_amount': 500.0,
        },
      );
    });

    test('the editor refuses a rule set that makes no sense', () {
      String? p(
        List<({String amount, String bills})> tiers, [
        List<String> rates = const ['50', '75'],
      ]) => incentiveRulesProblem(tiers: tiers, rates: rates);
      expect(p(const [(amount: '1500000', bills: '2')]), isNull);
      expect(p(const []), isNull, reason: 'no big-bill level is allowed');
      expect(p(const [(amount: '', bills: '2')]), isNotNull);
      expect(p(const [(amount: '1500000', bills: '1')]), isNotNull);
      expect(
        p(const [
          (amount: '1500000', bills: '2'),
          (amount: '1500000', bills: '3'),
        ]),
        'Two big-bill levels have the same amount.',
      );
      expect(
        p(const [
          (amount: '1500000', bills: '3'),
          (amount: '2500000', bills: '2'),
        ]),
        'A bigger amount must count as more bills than a smaller one.',
      );
      expect(p(const [], const ['50', '']), 'Enter the rate for every slab.');
    });
  });

  group('Incentives page', () {
    testWidgets('shows each person\'s bills × rate, the totals and the rules', (
      tester,
    ) async {
      final api = _FakeIncentiveApi();
      await _open(tester, api);
      expect(api.asked, [null], reason: 'opens on the server\'s current month');
      expect(find.text('January 2026'), findsOneWidget);
      // Totals.
      expect(find.text('₹350'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      // Per person.
      expect(find.text('Karan CRM · E-2'), findsOneWidget);
      expect(
        find.text('4 bills × ₹50 · 2 customers · 1 big · 1 left out'),
        findsOneWidget,
      );
      expect(find.text('₹200'), findsOneWidget);
      expect(find.text('₹150'), findsOneWidget);
      // The rules in words.
      expect(find.text('• ₹15,00,000 or more counts as 2 bills.'), findsOne);
      expect(find.text('• ₹25,00,000 or more counts as 3 bills.'), findsOne);
      expect(
        find.text(
          '• 0–24 bills ₹50 · 25–49 bills ₹75 · 50–99 bills ₹100 · 100+ bills ₹125',
        ),
        findsOneWidget,
      );
      expect(find.text('• Kitty earns no incentive.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('every entry says why it counted or was left out', (
      tester,
    ) async {
      await _open(tester, _FakeIncentiveApi());
      expect(find.text('Counted'), findsOneWidget);
      expect(find.text('Counted × 2'), findsOneWidget);
      expect(find.text('Counted × 3'), findsOneWidget);
      expect(find.text('Split bill'), findsOneWidget);
      expect(find.text('Duplicate'), findsOneWidget);
      expect(find.text('Total ₹16,00,000 → counts as 2 bills'), findsOneWidget);
      expect(
        find.text('Added to the bill of 12-Jan-2026 (Riya CRM)'),
        findsOneWidget,
      );
      expect(
        find.text('Customer already counted on 12-Jan-2026 (Riya CRM)'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a person shows only their entries; again shows all', (
      tester,
    ) async {
      await _open(tester, _FakeIncentiveApi());
      expect(find.text('Purchase entries — everyone'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('incentive-agent-karan')));
      expect(find.text('Purchase entries — Karan CRM'), findsOneWidget);
      expect(find.byKey(const ValueKey('incentive-entry-e4')), findsOneWidget);
      expect(find.byKey(const ValueKey('incentive-entry-e5')), findsOneWidget);
      expect(find.byKey(const ValueKey('incentive-entry-e1')), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('incentive-agent-karan')));
      expect(find.byKey(const ValueKey('incentive-entry-e1')), findsOneWidget);
    });

    testWidgets('the arrows change the month; an empty month says so', (
      tester,
    ) async {
      final api = _FakeIncentiveApi();
      await _open(tester, api);
      await _tap(tester, find.byKey(const ValueKey('incentives-next-month')));
      expect(api.asked.last, '2026-02');
      expect(find.text('February 2026'), findsOneWidget);
      expect(find.text('No purchase bills in February 2026'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('incentives-prev-month')));
      await _tap(tester, find.byKey(const ValueKey('incentives-prev-month')));
      expect(api.asked.last, '2025-12');
      expect(tester.takeException(), isNull);
    });

    testWidgets('an admin gets the CSV button but not Rules', (tester) async {
      await _open(tester, _FakeIncentiveApi(canEdit: false), role: 'admin');
      expect(
        find.byKey(const ValueKey('incentives-export-conversions')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('incentives-edit-rules')), findsNothing);
    });

    testWidgets(
      'a CRM user sees "My incentive": own numbers, no Rules, no CSV',
      (tester) async {
        await _open(tester, _MineIncentiveApi(), role: 'user');
        expect(find.text('My incentive'), findsOneWidget);
        expect(find.text('This month'), findsOneWidget);
        expect(find.text('By CRM user'), findsNothing);
        expect(find.text('My purchase entries'), findsOneWidget);
        expect(find.textContaining('3 bills × ₹50'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('incentive-entry-m1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('incentive-entry-m2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('incentives-export-conversions')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('incentives-edit-rules')),
          findsNothing,
        );
        expect(
          find.text('Tap a person above to see only their entries.'),
          findsNothing,
        );
        // Their own row is not a filter: tapping it changes nothing.
        await tester.tap(find.byKey(const ValueKey('incentive-agent-riya')));
        await _settle(tester);
        expect(find.text('My purchase entries'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('incentive-entry-m1')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'a CRM user is never offered the CSV, even when loading fails',
      (tester) async {
        await _open(tester, _FailingIncentiveApi(), role: 'user');
        expect(find.text('My incentive'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('incentives-export-conversions')),
          findsNothing,
        );
        // …while the owner keeps it, as before.
        await _open(tester, _FailingIncentiveApi());
        expect(find.text('Incentives'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('incentives-export-conversions')),
          findsOneWidget,
        );
      },
    );

    testWidgets('a CRM user\'s empty month speaks to them', (tester) async {
      await _open(tester, _MineIncentiveApi(), role: 'user');
      await _tap(tester, find.byKey(const ValueKey('incentives-next-month')));
      expect(find.text('No purchase bills in February 2026'), findsOneWidget);
      expect(
        find.text(
          'Your bills appear here once you save the conversion details of a Won lead.',
        ),
        findsOneWidget,
      );
      expect(find.text('My incentive'), findsOneWidget);
    });

    testWidgets('the owner edits the big-bill rule and it is saved', (
      tester,
    ) async {
      final api = _FakeIncentiveApi();
      await _open(tester, api);
      await _tap(tester, find.byKey(const ValueKey('incentives-edit-rules')));
      expect(find.text('Incentive rules'), findsWidgets);
      // The defaults are in the fields.
      expect(find.text('1500000'), findsOneWidget);
      expect(find.text('2500000'), findsOneWidget);
      expect(
        find.text('₹15,00,000'),
        findsOneWidget,
      ); // the amount, read back in lakhs

      // A bigger amount with a smaller count is refused…
      await _type(tester, 'incentive-tier-bills-1', '2');
      expect(
        find.text(
          'A bigger amount must count as more bills than a smaller one.',
        ),
        findsOneWidget,
      );
      // …a sensible change is saved.
      await _type(tester, 'incentive-tier-bills-1', '4');
      await _type(tester, 'incentive-tier-amount-0', '1000000');
      await _type(tester, 'incentive-slab-rate-0', '60');
      expect(
        find.byKey(const ValueKey('incentive-rules-problem')),
        findsNothing,
      );
      await _tap(tester, find.byKey(const ValueKey('incentive-rules-save')));

      expect(api.saved, hasLength(1));
      expect(api.saved.single.toJson()['big_bill_tiers'], [
        {'amount': 1000000.0, 'bills': 2},
        {'amount': 2500000.0, 'bills': 4},
      ]);
      expect((api.saved.single.toJson()['slabs'] as List).first, {
        'from': 0,
        'rate': 60.0,
      });
      // Closed, and the page re-read the month with the new rules.
      expect(find.byKey(const ValueKey('incentive-rules-save')), findsNothing);
      expect(api.asked.length, 2);
      expect(find.text('• ₹10,00,000 or more counts as 2 bills.'), findsOne);
      expect(find.text('Edited'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6)); // let the toast go
      expect(tester.takeException(), isNull);
    });

    testWidgets('a big-bill level can be added and removed', (tester) async {
      final api = _FakeIncentiveApi();
      await _open(tester, api);
      await _tap(tester, find.byKey(const ValueKey('incentives-edit-rules')));
      await _tap(tester, find.byKey(const ValueKey('incentive-tier-add')));
      expect(
        find.byKey(const ValueKey('incentive-tier-amount-2')),
        findsOneWidget,
      );
      expect(
        find.text('Enter the amount for every big-bill level.'),
        findsOneWidget,
      );
      await _tap(tester, find.byKey(const ValueKey('incentive-tier-remove-2')));
      await _tap(tester, find.byKey(const ValueKey('incentive-tier-remove-1')));
      await _tap(tester, find.byKey(const ValueKey('incentive-rules-save')));
      expect(api.saved.single.bigBillTiers.map((t) => t.bills), [2]);
      await tester.pump(const Duration(seconds: 6));
    });
  });
}
