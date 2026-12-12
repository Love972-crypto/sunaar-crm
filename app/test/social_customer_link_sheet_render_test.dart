import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/social_inbox_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_side_sheet.dart';
import 'package:anvatrix_crm/widgets/brand_loading_view.dart';
import 'package:anvatrix_crm/widgets/social_customer_link_sheet.dart';
import 'package:anvatrix_crm/widgets/social_inbox_widgets.dart';

class _Client extends ApiClient {
  _Client() : super(AppState());
}

class _Customers extends CustomerApi {
  _Customers() : super(_Client());

  final List<Customer> rows = _defaultCustomers;
  final List<String> searches = <String>[];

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
    final query = search?.trim().toLowerCase() ?? '';
    searches.add(query);
    final filtered = rows
        .where((customer) {
          if (query.isEmpty) return true;
          return <String?>[
            customer.name,
            customer.phone,
            customer.email,
            customer.city,
          ].any((value) => value?.toLowerCase().contains(query) == true);
        })
        .toList(growable: false);
    final start = ((page - 1) * limit).clamp(0, filtered.length);
    final end = (start + limit).clamp(start, filtered.length);
    return CustomerPage(
      items: filtered.sublist(start, end),
      page: page,
      limit: limit,
      total: filtered.length,
    );
  }
}

class _PendingCustomers extends _Customers {
  final pending = Completer<CustomerPage>();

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
  }) => pending.future;
}

enum _LinkMode {
  success,
  conflict,
  forbidden,
  ambiguousLinked,
  ambiguousUnknown,
}

class _Social extends SocialInboxApi {
  _Social({this.mode = _LinkMode.success}) : super(_Client());

  final _LinkMode mode;
  int linkCalls = 0;
  int reconcileCalls = 0;

  DioException _failure(int status, String code) {
    final request = RequestOptions(
      path: '/v1/social/inbox/thread-1/link-customer',
    );
    return DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: status,
        data: {'error': code},
      ),
      type: DioExceptionType.badResponse,
    );
  }

  @override
  Future<SocialCustomerLinkResult> linkCustomer(
    String threadId, {
    required String customerId,
  }) async {
    linkCalls += 1;
    return switch (mode) {
      _LinkMode.success => const SocialCustomerLinkResult(
        threadId: 'thread-1',
        customerId: 'customer-1',
        customerName: 'Aarav Shah',
        linkedThreads: 2,
      ),
      _LinkMode.conflict => throw _failure(
        409,
        'social_identity_source_conflict',
      ),
      _LinkMode.forbidden => throw _failure(403, 'forbidden'),
      _LinkMode.ambiguousLinked ||
      _LinkMode.ambiguousUnknown => throw DioException(
        requestOptions: RequestOptions(
          path: '/v1/social/inbox/thread-1/link-customer',
        ),
        type: DioExceptionType.connectionTimeout,
      ),
    };
  }

  @override
  Future<SocialThread?> findThreadById(
    String threadId, {
    required String platform,
    String? query,
    int maxPages = 4,
  }) async {
    reconcileCalls += 1;
    if (mode == _LinkMode.ambiguousLinked) {
      return _thread(customerId: 'customer-1', customerName: 'Aarav Shah');
    }
    if (mode == _LinkMode.ambiguousUnknown) return null;
    return _thread();
  }
}

class _SheetHost extends StatefulWidget {
  const _SheetHost({
    required this.thread,
    required this.customers,
    required this.social,
  });

  final SocialThread thread;
  final CustomerApi customers;
  final SocialInboxApi social;

  @override
  State<_SheetHost> createState() => _SheetHostState();
}

class _SheetHostState extends State<_SheetHost> {
  SocialCustomerLinkResult? result;

  Future<void> _open() async {
    final linked = await showAppSideSheet<SocialCustomerLinkResult>(
      context,
      child: SocialCustomerLinkSheet(
        thread: widget.thread,
        customerApi: widget.customers,
        socialApi: widget.social,
      ),
    );
    if (mounted && linked != null) setState(() => result = linked);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: result == null
          ? AppButton(label: 'Open link flow', onPressed: _open)
          : Text('Linked to ${result!.customerName}'),
    ),
  );
}

const _defaultCustomers = <Customer>[
  Customer(
    id: 'customer-1',
    name: 'Aarav Shah',
    phone: '+919876543210',
    email: 'aarav@example.com',
    city: 'Ahmedabad',
    lifecycleStage: 'lead',
  ),
  Customer(
    id: 'customer-2',
    name: 'Meera Patel',
    phone: '+919123456780',
    city: 'Surat',
    lifecycleStage: 'opportunity',
  ),
];

SocialThread _thread({String? customerId, String? customerName}) =>
    SocialThread(
      id: 'thread-1',
      platform: 'instagram',
      channelKind: 'dm',
      status: 'open',
      unreadCount: 1,
      lastMessageAt: DateTime(2026, 7, 11),
      lastMessagePreview: 'Can you share pricing?',
      username: 'new_buyer',
      customerId: customerId,
      customerName: customerName,
    );

Widget _app(
  ThemeMode mode, {
  CustomerApi? customers,
  SocialInboxApi? social,
  SocialThread? thread,
}) => MaterialApp(
  theme: buildLightTheme(),
  darkTheme: buildDarkTheme(),
  themeMode: mode,
  home: HrmsClayScope(
    child: _SheetHost(
      thread: thread ?? _thread(),
      customers: customers ?? _Customers(),
      social: social ?? _Social(),
    ),
  ),
);

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.text('Open link flow'));
  await tester.pumpAndSettle();
}

Finder get _linkButton => find.widgetWithText(AppButton, 'Link CRM lead');

void main() {
  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('customer link sheet ${width.toInt()} ${mode.name}', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, width < 600 ? 760 : 900);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(_app(mode));
        await _open(tester);

        expect(find.text('Link CRM lead'), findsWidgets);
        expect(find.text('Aarav Shah'), findsOneWidget);
        expect(find.text('Meera Patel'), findsOneWidget);
        expect(find.text('Not linked'), findsOneWidget);
        expect(find.textContaining('Create'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'search uses the visible CRM customer API and handles no results',
    (tester) async {
      final customers = _Customers();
      await tester.pumpWidget(_app(ThemeMode.light, customers: customers));
      await _open(tester);
      await tester.enterText(find.byType(TextField), 'nobody');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(customers.searches, contains('nobody'));
      expect(find.text('No matching CRM leads'), findsOneWidget);
      expect(find.textContaining('Clear'), findsNothing);
    },
  );

  testWidgets('loading state uses the shared brand loader', (tester) async {
    final customers = _PendingCustomers();
    await tester.pumpWidget(_app(ThemeMode.light, customers: customers));
    await tester.tap(find.text('Open link flow'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(BrandLoadingView), findsOneWidget);
    expect(find.text('Loading CRM leads...'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('successful link closes the sheet with the selected CRM lead', (
    tester,
  ) async {
    final social = _Social();
    await tester.pumpWidget(_app(ThemeMode.light, social: social));
    await _open(tester);
    await tester.tap(find.text('Aarav Shah'));
    await tester.pump();
    await tester.tap(_linkButton);
    await tester.pumpAndSettle();

    expect(social.linkCalls, 1);
    expect(find.text('Linked to Aarav Shah'), findsOneWidget);
  });

  testWidgets('identity conflict blocks relinking', (tester) async {
    final social = _Social(mode: _LinkMode.conflict);
    await tester.pumpWidget(_app(ThemeMode.light, social: social));
    await _open(tester);
    await tester.tap(find.text('Aarav Shah'));
    await tester.pump();
    await tester.tap(_linkButton);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('already linked to another CRM lead'),
      findsOneWidget,
    );
    expect(find.widgetWithText(AppButton, 'Link unavailable'), findsOneWidget);
    expect(social.linkCalls, 1);
  });

  testWidgets('forbidden link shows actionable access copy', (tester) async {
    final social = _Social(mode: _LinkMode.forbidden);
    await tester.pumpWidget(_app(ThemeMode.dark, social: social));
    await _open(tester);
    await tester.tap(find.text('Aarav Shah'));
    await tester.pump();
    await tester.tap(_linkButton);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Ask an admin to review your CRM access'),
      findsOneWidget,
    );
    expect(find.widgetWithText(AppButton, 'Link unavailable'), findsOneWidget);
  });

  testWidgets('ambiguous transport response reconciles without resending', (
    tester,
  ) async {
    final social = _Social(mode: _LinkMode.ambiguousLinked);
    await tester.pumpWidget(_app(ThemeMode.light, social: social));
    await _open(tester);
    await tester.tap(find.text('Aarav Shah'));
    await tester.pump();
    await tester.tap(_linkButton);
    await tester.pumpAndSettle();

    expect(social.linkCalls, 1);
    expect(social.reconcileCalls, 1);
    expect(find.text('Linked to Aarav Shah'), findsOneWidget);
  });

  testWidgets(
    'unconfirmed outcome offers status check, not a second mutation',
    (tester) async {
      final social = _Social(mode: _LinkMode.ambiguousUnknown);
      await tester.pumpWidget(_app(ThemeMode.light, social: social));
      await _open(tester);
      await tester.tap(find.text('Aarav Shah'));
      await tester.pump();
      await tester.tap(_linkButton);
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppButton, 'Check status'), findsOneWidget);
      expect(find.textContaining('cannot confirm the outcome'), findsOneWidget);
      await tester.tap(find.widgetWithText(AppButton, 'Check status'));
      await tester.pumpAndSettle();
      expect(social.linkCalls, 1);
      expect(social.reconcileCalls, greaterThan(1));
    },
  );

  testWidgets('already-linked thread never offers relink', (tester) async {
    await tester.pumpWidget(
      _app(
        ThemeMode.light,
        thread: _thread(customerId: 'customer-1', customerName: 'Aarav Shah'),
      ),
    );
    await _open(tester);

    expect(find.text('Already linked'), findsOneWidget);
    expect(_linkButton, findsNothing);
    expect(find.text('Check status'), findsNothing);
  });

  testWidgets('unlinked card exposes link action and linked card does not', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: HrmsClayScope(
          child: Scaffold(
            body: ListView(
              children: [
                SocialThreadCard(
                  thread: _thread(),
                  onTap: () {},
                  onLinkLead: () {},
                ),
                SocialThreadCard(
                  thread: _thread(
                    customerId: 'customer-1',
                    customerName: 'Aarav Shah',
                  ),
                  onTap: () {},
                  onOpenLead: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.byTooltip('Link existing CRM lead'), findsOneWidget);
    expect(find.byTooltip('Open CRM lead'), findsOneWidget);
  });

  testWidgets('320px keyboard keeps selected lead and link action visible', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(() {
      tester.view.viewInsets = const FakeViewPadding();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_app(ThemeMode.dark));
    await _open(tester);
    await tester.tap(find.text('Aarav Shah'));
    await tester.tap(find.byType(EditableText));
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump(const Duration(milliseconds: 300));

    final media = MediaQuery.of(
      tester.element(find.byType(SocialCustomerLinkSheet)),
    );
    expect(find.text('Selected: Aarav Shah'), findsOneWidget);
    expect(
      tester.getRect(_linkButton).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );
    expect(tester.takeException(), isNull);
  });
}
