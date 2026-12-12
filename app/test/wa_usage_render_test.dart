import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/wa_usage.dart';
import 'package:anvatrix_crm/pages/app/wa_usage_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/billing_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Day 77 — WhatsApp usage & cost report render smoke. All states via the debugUsage seam
// (deterministic, no network): overage, within-plan, all-free, no-activity, not-entitled, plus
// the loading state (pending API). Timed pump()s for the staged entrance — never pumpAndSettle.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeBillingApi extends BillingApi {
  _FakeBillingApi({this.usage, this.pending = false}) : super(_DummyClient());
  final WaUsage? usage;
  final bool pending;
  @override
  Future<WaUsage> fetchWaUsage({String? month}) {
    if (pending) {
      return Completer<WaUsage>().future; // never resolves, stays in loading
    }
    return Future.value(usage);
  }
}

const _overage = WaUsage(
  month: '2026-05',
  estimated: true,
  whatsappEnabled: true,
  planCode: 'starter',
  included: 500,
  unlimited: false,
  billableConversations: 620,
  freeServiceMessages: 45,
  overageConversations: 120,
  overageEstimateInr: 56.14,
  categories: [
    WaCategoryUsage(category: 'marketing', conversations: 400, rateInr: 0.7846),
    WaCategoryUsage(category: 'utility', conversations: 220, rateInr: 0.115),
  ],
);

const _within = WaUsage(
  month: '2026-05',
  estimated: true,
  whatsappEnabled: true,
  planCode: 'starter',
  included: 500,
  unlimited: false,
  billableConversations: 200,
  freeServiceMessages: 0,
  overageConversations: 0,
  overageEstimateInr: 0,
  categories: [
    WaCategoryUsage(category: 'marketing', conversations: 200, rateInr: 0.7846),
  ],
);

const _allFree = WaUsage(
  month: '2026-05',
  estimated: true,
  whatsappEnabled: true,
  planCode: 'starter',
  included: 500,
  unlimited: false,
  billableConversations: 0,
  freeServiceMessages: 30,
  overageConversations: 0,
  overageEstimateInr: 0,
  categories: [],
);

const _noActivity = WaUsage(
  month: '2026-05',
  estimated: true,
  whatsappEnabled: true,
  planCode: 'starter',
  included: 500,
  unlimited: false,
  billableConversations: 0,
  freeServiceMessages: 0,
  overageConversations: 0,
  overageEstimateInr: 0,
  categories: [],
);

const _free = WaUsage(
  month: '2026-05',
  estimated: true,
  whatsappEnabled: false,
  planCode: 'free',
  included: null,
  unlimited: false,
  billableConversations: 0,
  freeServiceMessages: 0,
  overageConversations: 0,
  overageEstimateInr: 0,
  categories: [],
);

Widget _wrap({WaUsage? debugUsage, bool pending = false}) {
  final appState =
      AppState(); // unauthenticated → no notification poll timer in tests
  final api = ApiClient(appState);
  final notificationApi = NotificationApi(api);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<BillingApi>.value(
        value: _FakeBillingApi(usage: debugUsage, pending: pending),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: WaUsagePage(debugUsage: debugUsage),
    ),
  );
}

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(
    const Duration(milliseconds: 500),
  ); // staged entrance — NOT pumpAndSettle
}

void main() {
  testWidgets(
    'overage state: usage, per-category counts, and an estimated (uncharged) overage',
    (t) async {
      _size(t, 420, 1400);
      await t.pumpWidget(_wrap(debugUsage: _overage));
      await _settle(t);

      expect(
        find.text('WhatsApp usage & cost'),
        findsOneWidget,
      ); // fixed header
      expect(find.textContaining('May 2026'), findsWidgets); // month selector
      expect(
        find.textContaining('620 of 500'),
        findsOneWidget,
      ); // used vs included
      expect(find.text('Marketing'), findsOneWidget);
      expect(find.text('Utility'), findsOneWidget);
      expect(find.text('400'), findsOneWidget);
      expect(find.text('220'), findsOneWidget);
      expect(find.textContaining('Overage estimate'), findsOneWidget);
      expect(find.textContaining('not when queued'), findsOneWidget);
      expect(find.textContaining('Meta bills Cloud API'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('within-allowance state: no overage', (t) async {
    _size(t, 420, 1200);
    await t.pumpWidget(_wrap(debugUsage: _within));
    await _settle(t);

    expect(find.textContaining('200 of 500'), findsOneWidget);
    expect(find.textContaining('Within allowance'), findsOneWidget);
    expect(find.textContaining('extra messages'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'all-free state: zero billable, free service replies shown (not a broken ₹0)',
    (t) async {
      _size(t, 420, 1200);
      await t.pumpWidget(_wrap(debugUsage: _allFree));
      await _settle(t);

      expect(find.textContaining('No billable messages yet'), findsOneWidget);
      expect(find.textContaining('Free service replies'), findsWidgets);
      expect(find.textContaining('Within allowance'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('no-activity state for the month', (t) async {
    _size(t, 420, 1000);
    await t.pumpWidget(_wrap(debugUsage: _noActivity));
    await _settle(t);

    expect(
      find.textContaining('No WhatsApp activity in May 2026'),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'not-entitled (Free plan) shows upgrade, NOT a fake "unlimited"',
    (t) async {
      _size(t, 420, 1000);
      await t.pumpWidget(_wrap(debugUsage: _free));
      await _settle(t);

      expect(
        find.textContaining('WhatsApp is not on this plan'),
        findsOneWidget,
      );
      expect(find.text('See plans'), findsOneWidget);
      expect(
        find.textContaining('Unlimited'),
        findsNothing,
      ); // must not collapse to "unlimited"
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('overage state has no overflow at 360px width', (t) async {
    _size(t, 360, 1600);
    await t.pumpWidget(_wrap(debugUsage: _overage));
    await _settle(t);
    expect(t.takeException(), isNull); // a RenderFlex overflow would throw here
  });
}
