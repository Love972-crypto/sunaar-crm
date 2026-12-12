import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/usage_summary.dart';
import 'package:anvatrix_crm/models/wa_usage.dart';
import 'package:anvatrix_crm/pages/app/usage_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/billing_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/sync_health_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Day 202 — Plan-usage page render smoke. All states via the debug seams (deterministic,
// no network): normal (near-limit amber), unlimited caps, WA-disabled, cap-reached red,
// loading (pending API) and the 403/forbidden error. Timed pump()s — never pumpAndSettle.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeBillingApi extends BillingApi {
  _FakeBillingApi({this.pending = false}) : super(_DummyClient());
  final bool pending;
  @override
  Future<UsageSummary> fetchUsageSummary() {
    if (pending) return Completer<UsageSummary>().future; // stays loading
    return Future.error(
      StateError('unexpected call — debug seam should be used'),
    );
  }

  @override
  Future<WaUsage> fetchWaUsage({String? month}) {
    if (pending) return Completer<WaUsage>().future;
    return Future.error(StateError('unexpected'));
  }
}

class _FakeSyncHealthApi extends SyncHealthApi {
  _FakeSyncHealthApi() : super(_DummyClient());
  @override
  Future<StorageSummary> fetchStorageSummary() =>
      Completer<StorageSummary>().future;
}

const _waOver = WaUsage(
  month: '2026-07',
  estimated: true,
  whatsappEnabled: true,
  planCode: 'starter',
  included: 500,
  unlimited: false,
  billableConversations: 620,
  freeServiceMessages: 45,
  overageConversations: 120,
  overageEstimateInr: 56.14,
  estimatedMetaChargesInr: 356.4,
  categories: [],
);

const _storage = StorageSummary(
  r2Configured: true,
  recordingCount: 12,
  totalBytes: 2147483648, // 2.00 GB
  unsizedCount: 0,
  retentionDays: 180,
);

const _normal = UsageSummary(
  planCode: 'starter',
  whatsappEnabled: true,
  periodLabel: '2026-07',
  seats: UsageCap(used: 8, max: 10),
  leads: UsageCap(used: 120, max: 500),
  subscriptionStatus: 'active',
  purchasedSeats: 10,
);

const _unlimited = UsageSummary(
  planCode: 'enterprise',
  whatsappEnabled: true,
  periodLabel: '2026-07',
  seats: UsageCap(used: 42, max: null),
  leads: UsageCap(used: 90000, max: null),
  subscriptionStatus: 'active',
);

const _waOff = UsageSummary(
  planCode: 'free',
  whatsappEnabled: false,
  periodLabel: '2026-07',
  seats: UsageCap(used: 2, max: 3),
  leads: UsageCap(used: 40, max: 100),
);

const _full = UsageSummary(
  planCode: 'starter',
  whatsappEnabled: false,
  periodLabel: '2026-07',
  seats: UsageCap(used: 10, max: 10),
  leads: UsageCap(used: 100, max: 500),
  subscriptionStatus: 'active',
);

Widget _wrap({
  UsageSummary? summary,
  WaUsage? wa,
  StorageSummary? storage,
  Object? error,
  bool pending = false,
}) {
  final appState = AppState(); // unauthenticated → no notification poll timer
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
      Provider<BillingApi>.value(value: _FakeBillingApi(pending: pending)),
      Provider<SyncHealthApi>.value(value: _FakeSyncHealthApi()),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: UsagePage(
        debugSummary: summary,
        debugWa: wa,
        debugStorage: storage,
        debugError: error,
      ),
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
  await t.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets(
    'normal state: caps, amber near-limit words, WA overage, storage',
    (t) async {
      _size(t, 1280, 1400);
      await t.pumpWidget(
        _wrap(summary: _normal, wa: _waOver, storage: _storage),
      );
      await _settle(t);

      expect(find.text('Plan usage'), findsOneWidget);
      expect(
        find.textContaining('Current billing period · Jul 2026'),
        findsOneWidget,
      );
      expect(find.text('8 / 10'), findsOneWidget); // seats
      expect(
        find.text('2 seats left'),
        findsOneWidget,
      ); // ≥80% words, not color alone
      expect(find.text('120 / 500'), findsOneWidget); // leads
      expect(find.text('620 / 500'), findsOneWidget); // WA billable vs included
      expect(find.text('120 over plan — billed at month end'), findsOneWidget);
      expect(find.text('₹356.40'), findsOneWidget); // estimated charges
      expect(find.text('Estimated — final per Meta invoice'), findsOneWidget);
      expect(find.text('2.00 GB'), findsOneWidget); // storage
      expect(find.textContaining('12 recordings'), findsOneWidget);
      expect(find.text('Starter'), findsOneWidget); // plan tile
    },
  );

  testWidgets('unlimited caps render as Unlimited — never X / null', (t) async {
    _size(t, 900, 1200);
    await t.pumpWidget(
      _wrap(summary: _unlimited, wa: _waOver, storage: _storage),
    );
    await _settle(t);

    expect(find.text('42'), findsOneWidget); // bare used count
    expect(find.text('90000'), findsOneWidget);
    expect(find.text('Unlimited plan'), findsNWidgets(2));
    expect(find.textContaining('null'), findsNothing);
  });

  testWidgets('WhatsApp-disabled tenant gets a muted WA tile, not ₹0.00', (
    t,
  ) async {
    _size(t, 420, 1200);
    await t.pumpWidget(_wrap(summary: _waOff));
    await _settle(t);

    expect(find.text('WhatsApp not enabled on this plan'), findsOneWidget);
    expect(find.textContaining('₹'), findsNothing); // no fake zero-cost tile
  });

  testWidgets('cap reached: red words prompt an upgrade', (t) async {
    _size(t, 420, 1200);
    await t.pumpWidget(_wrap(summary: _full));
    await _settle(t);

    expect(find.text('10 / 10'), findsOneWidget);
    expect(
      find.text('Seat limit reached — upgrade to add users'),
      findsOneWidget,
    );
  });

  testWidgets('loading state shows the brand loader', (t) async {
    _size(t, 420, 1200);
    await t.pumpWidget(_wrap(pending: true));
    await _settle(t);
    expect(find.text('Loading usage...'), findsOneWidget);
  });

  testWidgets('403 renders the admins-only message (no retry loop)', (t) async {
    _size(t, 420, 1200);
    final e = DioException(
      requestOptions: RequestOptions(path: '/v1/billing/usage'),
      response: Response(
        requestOptions: RequestOptions(path: '/v1/billing/usage'),
        statusCode: 403,
      ),
    );
    await t.pumpWidget(_wrap(error: e));
    await _settle(t);
    expect(find.text('Only admins can view plan usage.'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });
}
