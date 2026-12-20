// Conversion Details of a Won lead (20-Dec-2026, owner request).
//
// The old site's form, in the new CRM. These lock:
//   • the form's rules — what each conversion type needs before Save switches on;
//   • what is sent: only the chosen type's fields, calendar days as YYYY-MM-DD, no client total;
//   • the form itself — Save is off until complete, then sends and closes;
//   • a Won lead's Profile shows "Conversion history" with "Purchase #N" cards and the button to
//     record another; a lead that is not Won shows none of it;
//   • moving a lead to Won opens the form straight away.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/custom_field_def.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/lead_conversion.dart';
import 'package:anvatrix_crm/pages/app/customer_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/widgets/lead_conversion_sheet.dart';
import 'package:anvatrix_crm/widgets/lead_stage_move.dart';

const _showrooms = [
  ConversionShowroom(id: 'b1', code: 'MT-01', name: 'Model Town'),
  ConversionShowroom(id: 'b2', code: 'CL-02', name: 'Civil Lines'),
];

LeadConversion _purchase1() => LeadConversion.fromJson({
  'id': 'v1',
  'conversion_type': 'purchase',
  'store_customer_id': 'CUST-1001',
  'customer_mobile': '9811100055',
  'showroom_name': 'Model Town',
  'branch_id': 'b1',
  'showroom_code': 'MT-01',
  'invoices': [
    {'number': 'INV-101', 'amount': 42000},
    {'number': 'INV-102', 'amount': 8000.5},
  ],
  'purchase_amount': 50000.5,
  'kitty_amount': 0,
  'total_amount': 50000.5,
  'bill_date': '2026-12-19',
  'bill_url': 'https://bills.example.com/inv-101.pdf',
  'recorded_by_name': 'Simran CRM',
  'created_at': '2026-12-20T06:30:00Z',
});

class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(
    super.client, {
    this.stage = 'won',
    List<LeadConversion>? items,
  }) : items = items ?? [];

  String stage;
  final List<LeadConversion> items;
  final List<Map<String, dynamic>> sent = [];
  final List<String> moves = [];
  int listCalls = 0;

  @override
  Future<CustomerDetail> getDetail(String id) async => CustomerDetail(
    customer: Customer(
      id: 'c1',
      name: 'Anita Sharma',
      phone: '+919876543210',
      lifecycleStage: stage,
    ),
    tasks: const [],
    history: const [],
  );

  @override
  Future<List<CustomFieldDef>> fetchFieldDefs() async => const [];

  @override
  Future<LeadConversions> getConversions(String customerId) async {
    listCalls += 1;
    return LeadConversions(
      items: List.of(items),
      showrooms: _showrooms,
      canRecord: stage == 'won',
    );
  }

  @override
  Future<LeadConversion> addConversion(
    String customerId,
    NewLeadConversion conversion, {
    String? idempotencyKey,
  }) async {
    sent.add(conversion.toJson());
    final saved = LeadConversion.fromJson({
      ...conversion.toJson(),
      'id': 'v${items.length + 1}',
      'showroom_name': 'Model Town',
      'showroom_code': 'MT-01',
      'total_amount': 1500,
      'purchase_amount': 1500,
    });
    items.add(saved);
    return saved;
  }

  @override
  Future<Customer> moveStage(String id, String stage, {String? reason}) async {
    moves.add(stage);
    this.stage = stage;
    return Customer(id: id, name: 'Anita Sharma', lifecycleStage: stage);
  }
}

Widget _host(_FakeCustomerApi api, Widget home) => MultiProvider(
  providers: [
    ChangeNotifierProvider<AppState>.value(value: AppState()),
    ChangeNotifierProvider<LoadingController>(
      create: (_) => LoadingController(),
    ),
    Provider<CustomerApi>.value(value: api),
  ],
  child: MaterialApp(theme: buildAppTheme(), home: home),
);

Widget _opener(Future<void> Function(BuildContext) open) => Builder(
  builder: (context) => Scaffold(
    body: Center(
      child: TextButton(
        key: const ValueKey('open'),
        onPressed: () => open(context),
        child: const Text('open'),
      ),
    ),
  ),
);

Future<void> _size(
  WidgetTester tester, [
  Size size = const Size(1300, 1500),
]) async {
  await tester.binding.setSurfaceSize(size);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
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

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await _settle(tester);
}

bool _saveEnabled(WidgetTester tester) {
  final save = find.byKey(const ValueKey('conversion-save'));
  final buttons = find.descendant(
    of: save,
    matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
  );
  return tester.widget<ButtonStyleButton>(buttons.first).onPressed != null;
}

List<String> _missing({
  String type = 'purchase',
  String id = 'CUST-1',
  String mobile = '9811100055',
  String? showroom = 'b1',
  List<({String groupNo, String accountNo, String amount})> kitty = const [
    (groupNo: '', accountNo: '', amount: ''),
  ],
  DateTime? kittyDate,
  List<({String number, String amount})> invoices = const [
    (number: 'INV-1', amount: '1500'),
  ],
  DateTime? billDate,
  String billUrl = '',
}) => conversionFormMissing(
  type: type,
  storeCustomerId: id,
  mobile: mobile,
  showroomId: showroom,
  kitty: kitty,
  kittyDate: kittyDate,
  invoices: invoices,
  billDate: billDate,
  billUrl: billUrl,
);

void main() {
  final day = DateTime(2026, 12, 19);

  group('conversionFormMissing — the form rules', () {
    test('a complete Purchase needs nothing more', () {
      expect(_missing(billDate: day), isEmpty);
    });

    test('Purchase ignores the empty Kitty rows', () {
      expect(_missing(billDate: day, kittyDate: null), isEmpty);
    });

    test('always: Customer ID, a 10-digit mobile, a showroom', () {
      expect(
        _missing(id: '  ', mobile: '98111', showroom: null, billDate: day),
        ['Customer ID', '10-digit mobile', 'Showroom'],
      );
      expect(_missing(mobile: '98111000555', billDate: day), [
        '10-digit mobile',
      ]);
    });

    test('Purchase: invoice number, amount above zero, bill date', () {
      expect(_missing(invoices: const [(number: '', amount: '0')]), [
        'Invoice number',
        'Purchase amount',
        'Bill date',
      ]);
    });

    test('the same invoice number twice is refused', () {
      expect(
        _missing(
          billDate: day,
          invoices: const [
            (number: 'INV-1', amount: '10'),
            (number: 'inv-1', amount: '20'),
          ],
        ),
        ['Different invoice numbers'],
      );
    });

    test('Kitty: group, account, amount, enrolment date — and no invoice', () {
      expect(
        _missing(type: 'kitty', invoices: const [(number: '', amount: '')]),
        [
          'Kitty group no',
          'Kitty account no',
          'Kitty amount',
          'Kitty enrolment date',
        ],
      );
      expect(
        _missing(
          type: 'kitty',
          kitty: const [(groupNo: 'G-1', accountNo: 'A-1', amount: '3000')],
          kittyDate: day,
          invoices: const [(number: '', amount: '')],
        ),
        isEmpty,
      );
    });

    test('Both needs both halves', () {
      expect(
        _missing(
          type: 'both',
          kitty: const [(groupNo: 'G-1', accountNo: 'A-1', amount: '3000')],
          kittyDate: day,
        ),
        ['Bill date'],
      );
    });

    test('the Bill URL is optional, but a typed one must be a real link', () {
      expect(_missing(billDate: day, billUrl: ''), isEmpty);
      expect(
        _missing(billDate: day, billUrl: 'https://bills.example.com/a.pdf'),
        isEmpty,
      );
      expect(_missing(billDate: day, billUrl: 'bill.pdf'), hasLength(1));
      expect(
        _missing(billDate: day, billUrl: 'javascript:alert(1)'),
        hasLength(1),
      );
    });
  });

  group('what is sent', () {
    test('Purchase sends its invoices and day only — no kitty, no total', () {
      final json = NewLeadConversion(
        type: 'purchase',
        storeCustomerId: ' CUST-1 ',
        customerMobile: '9811100055',
        branchId: 'b1',
        kittyEntries: const [
          KittyEntry(groupNo: 'G', accountNo: 'A', amount: 5),
        ],
        kittyEnrolmentDate: day,
        invoices: const [ConversionInvoice(number: 'INV-1', amount: 1500.5)],
        billDate: DateTime(2026, 3, 5),
        billUrl: '  ',
      ).toJson();
      expect(json, {
        'conversion_type': 'purchase',
        'store_customer_id': 'CUST-1',
        'customer_mobile': '9811100055',
        'branch_id': 'b1',
        'invoices': [
          {'number': 'INV-1', 'amount': 1500.5},
        ],
        'bill_date': '2026-03-05',
      });
    });

    test('Kitty sends its lines and enrolment day only', () {
      final json = NewLeadConversion(
        type: 'kitty',
        storeCustomerId: 'C',
        customerMobile: '9811100055',
        branchId: 'b1',
        kittyEntries: const [
          KittyEntry(groupNo: 'G-1', accountNo: 'A-1', amount: 3000),
        ],
        kittyEnrolmentDate: day,
        invoices: const [ConversionInvoice(number: 'X', amount: 1)],
        billDate: day,
      ).toJson();
      expect(json.containsKey('invoices'), isFalse);
      expect(json.containsKey('bill_date'), isFalse);
      expect(json['kitty_enrolment_date'], '2026-12-19');
      expect(json['kitty_entries'], [
        {'group_no': 'G-1', 'account_no': 'A-1', 'amount': 3000.0},
      ]);
    });

    test('a saved conversion reads back with its day, lines and totals', () {
      final v = _purchase1();
      expect(v.billDate, DateTime(2026, 12, 19));
      expect(v.invoices.length, 2);
      expect(v.totalAmount, 50000.5);
      expect(v.hasPurchase, isTrue);
      expect(v.hasKitty, isFalse);
      expect(v.showroomLabel, 'MT-01 — Model Town');
    });
  });

  group('the Conversion Details form', () {
    Future<_FakeCustomerApi> open(WidgetTester tester) async {
      await _size(tester);
      final api = _FakeCustomerApi(ApiClient(AppState()));
      await tester.pumpWidget(
        _host(
          api,
          _opener(
            (context) => showLeadConversionSheet(
              context,
              customerId: 'c1',
              customerName: 'Anita Sharma',
              showrooms: _showrooms,
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await _settle(tester);
      return api;
    }

    testWidgets('Save stays off until the Purchase is complete, then sends it', (
      tester,
    ) async {
      final api = await open(tester);
      expect(find.text('Conversion details'), findsWidgets);
      expect(_saveEnabled(tester), isFalse);
      expect(
        find.text(
          'Still needed: Customer ID, 10-digit mobile, Showroom, Invoice number, '
          'Purchase amount, Bill date',
        ),
        findsOneWidget,
      );
      // A Purchase shows no Kitty fields.
      expect(
        find.byKey(const ValueKey('conversion-kitty-group-0')),
        findsNothing,
      );

      await _type(tester, 'conversion-customer-id', 'CUST-1001');
      await _type(
        tester,
        'conversion-mobile',
        '98111000559999',
      ); // capped at 10
      await _tap(tester, find.byKey(const ValueKey('conversion-showroom')));
      await _tap(tester, find.text('MT-01 — Model Town').last);
      await _type(tester, 'conversion-invoice-number-0', 'INV-101');
      await _type(tester, 'conversion-invoice-amount-0', '1500');
      expect(_saveEnabled(tester), isFalse);
      expect(find.text('Still needed: Bill date'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('conversion-bill-date')));
      await _tap(tester, find.text('Apply')); // the picker opens on today
      expect(find.byKey(const ValueKey('conversion-missing')), findsNothing);
      expect(_saveEnabled(tester), isTrue);

      await _tap(tester, find.byKey(const ValueKey('conversion-save')));
      expect(api.sent, hasLength(1));
      final sent = api.sent.single;
      expect(sent['conversion_type'], 'purchase');
      expect(sent['store_customer_id'], 'CUST-1001');
      expect(sent['customer_mobile'], '9811100055');
      expect(sent['branch_id'], 'b1');
      expect(sent['invoices'], [
        {'number': 'INV-101', 'amount': 1500.0},
      ]);
      expect(sent['bill_date'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
      expect(sent.containsKey('kitty_entries'), isFalse);
      expect(sent.containsKey('bill_url'), isFalse);
      expect(
        find.byKey(const ValueKey('conversion-save')),
        findsNothing,
      ); // closed
      expect(tester.takeException(), isNull);
    });

    testWidgets('a second invoice adds a row and shows the total', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('Total purchase amount'), findsNothing);
      await _tap(tester, find.byKey(const ValueKey('conversion-add-invoice')));
      expect(
        find.byKey(const ValueKey('conversion-invoice-number-1')),
        findsOneWidget,
      );
      await _type(tester, 'conversion-invoice-amount-0', '42000.10');
      await _type(tester, 'conversion-invoice-amount-1', '8000.20');
      expect(find.text('Total purchase amount'), findsOneWidget);
      expect(find.text('₹50,000.30'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('choosing Both shows the Kitty fields next to the Purchase', (
      tester,
    ) async {
      await open(tester);
      await _tap(tester, find.byKey(const ValueKey('conversion-type')));
      await _tap(tester, find.text('Both').last);
      expect(
        find.byKey(const ValueKey('conversion-kitty-group-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('conversion-kitty-date')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('conversion-invoice-number-0')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('a lead\'s Profile', () {
    Future<void> openLead(WidgetTester tester, _FakeCustomerApi api) async {
      await _size(tester, const Size(520, 2200));
      await tester.pumpWidget(
        _host(api, const CustomerDetailPage(id: 'c1', inSheet: true)),
      );
      await _settle(tester);
    }

    testWidgets(
      'Won with a bill: Purchase #1 card and "Record another purchase"',
      (tester) async {
        final api = _FakeCustomerApi(
          ApiClient(AppState()),
          items: [_purchase1()],
        );
        await openLead(tester, api);
        expect(find.text('Conversion history'), findsOneWidget);
        expect(find.text('Purchase #1'), findsOneWidget);
        expect(find.text('Purchase · ₹50,000.50'), findsOneWidget);
        expect(find.text('CUST-1001'), findsOneWidget);
        expect(find.text('MT-01 — Model Town'), findsOneWidget);
        expect(find.text('INV-101 · ₹42,000'), findsOneWidget);
        expect(find.text('INV-102 · ₹8,000.50'), findsOneWidget);
        expect(find.text('Open bill link'), findsOneWidget);
        expect(find.text('Record another purchase'), findsOneWidget);

        await _tap(
          tester,
          find.byKey(const ValueKey('lead-record-conversion')),
        );
        expect(find.byKey(const ValueKey('conversion-save')), findsOneWidget);
        // The same customer: ID, mobile and showroom start filled in from Purchase #1.
        expect(
          find.text('Still needed: Invoice number, Purchase amount, Bill date'),
          findsOneWidget,
        );
        expect(
          find.text('CUST-1001'),
          findsNWidgets(2),
        ); // the card + the field
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Won without a bill yet: invites the first one', (
      tester,
    ) async {
      final api = _FakeCustomerApi(ApiClient(AppState()));
      await openLead(tester, api);
      expect(find.text('Conversion history'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('lead-conversions-empty')),
        findsOneWidget,
      );
      expect(find.text('Add conversion details'), findsOneWidget);
    });

    testWidgets('a lead that is not Won shows no Conversion history', (
      tester,
    ) async {
      final api = _FakeCustomerApi(ApiClient(AppState()), stage: 'lead');
      await openLead(tester, api);
      expect(find.text('Conversion history'), findsNothing);
      expect(
        find.byKey(const ValueKey('lead-record-conversion')),
        findsNothing,
      );
      expect(api.listCalls, 0, reason: 'not even asked for');
    });
  });

  group('moving a lead to Won', () {
    Future<_FakeCustomerApi> move(WidgetTester tester, String to) async {
      await _size(tester);
      final api = _FakeCustomerApi(ApiClient(AppState()), stage: 'opportunity');
      await tester.pumpWidget(
        _host(
          api,
          _opener(
            (context) => moveLeadStage(
              context,
              lead: const Customer(
                id: 'c1',
                name: 'Anita Sharma',
                lifecycleStage: 'opportunity',
              ),
              toStage: to,
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await _settle(tester);
      return api;
    }

    testWidgets('opens the Conversion Details form straight away', (
      tester,
    ) async {
      final api = await move(tester, 'won');
      expect(api.moves, ['won']);
      expect(find.byKey(const ValueKey('conversion-save')), findsOneWidget);
      expect(find.text('Conversion details'), findsWidgets);
      await tester.pump(const Duration(seconds: 6)); // let the toast go
      expect(tester.takeException(), isNull);
    });

    testWidgets('any other stage does not', (tester) async {
      final api = await move(tester, 'customer');
      expect(api.moves, ['customer']);
      expect(find.byKey(const ValueKey('conversion-save')), findsNothing);
      expect(api.listCalls, 0);
      await tester.pump(const Duration(seconds: 6));
    });
  });
}
