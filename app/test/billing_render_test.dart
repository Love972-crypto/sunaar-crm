import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/billing.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/billing_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/billing_page.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

// Render-verifies the Day-32 Billing page: plan catalog + current-plan banner + the
// mandatory loading/error/data states + the subscribe CTA. Fakes BillingApi (no network).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const _plans = [
  BillingPlan(
    code: 'free',
    name: 'Free',
    priceMonthly: 0,
    priceYearly: 0,
    limits: {'max_users': 3, 'max_leads': 500},
    features: {},
  ),
  BillingPlan(
    code: 'starter',
    name: 'Starter',
    priceMonthly: 799,
    priceYearly: 7990,
    limits: {'max_users': 10, 'max_leads': 2000},
    features: {'whatsapp': true},
  ),
  BillingPlan(
    code: 'growth',
    name: 'Growth',
    priceMonthly: 999,
    priceYearly: 9990,
    limits: {'max_users': 50, 'max_leads': 20000},
    features: {'whatsapp': true, 'calls': true},
  ),
  BillingPlan(
    code: 'enterprise',
    name: 'Enterprise',
    priceMonthly: 1499,
    priceYearly: 14990,
    limits: {'max_users': null, 'max_leads': null},
    features: {
      'whatsapp': true,
      'calls': true,
      'ai_followups': true,
      'erp': true,
    },
  ),
];

DioException _dioErr() => DioException(
  requestOptions: RequestOptions(path: '/v1/billing/plans'),
  type: DioExceptionType.connectionError,
);

class _FakeBillingApi extends BillingApi {
  _FakeBillingApi({this.plans = const [], this.sub, this.error, this.subError})
    : super(_DummyClient());
  final List<BillingPlan> plans;
  final BillingSubscription? sub;
  final Object? error; // fails getPlans (and getSubscription)
  final Object?
  subError; // fails ONLY getSubscription (to test independent degradation)

  // Records the last subscribe() args so tests can assert seats/cycle are passed correctly.
  String? lastPlanCode;
  String? lastCycle;
  int? lastSeats;

  @override
  Future<List<BillingPlan>> getPlans() async {
    if (error != null) throw error!;
    return plans;
  }

  @override
  Future<BillingSubscription?> getSubscription() async {
    if (error != null) throw error!;
    if (subError != null) throw subError!;
    return sub;
  }

  @override
  Future<SubscribeResult> subscribe({
    required String planCode,
    required String billingCycle,
    int seats = 1,
  }) async {
    lastPlanCode = planCode;
    lastCycle = billingCycle;
    lastSeats = seats;
    // shortUrl null → _subscribe skips launchUrl (no plugin in widget tests).
    return const SubscribeResult(subscriptionId: 'sub_x', keyId: 'rzp_test_x');
  }
}

Widget _wrap(BillingApi billingApi) {
  final appState = AppState();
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
      Provider<BillingApi>.value(value: billingApi),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const BillingPage()),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('renders the 4 plan cards + title + monthly price', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(_FakeBillingApi(plans: _plans)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Billing & plans'), findsOneWidget);
    expect(find.text('Free'), findsWidgets);
    expect(find.text('Starter'), findsOneWidget);
    expect(find.text('Growth'), findsOneWidget);
    expect(find.text('Enterprise'), findsOneWidget);
    expect(find.text('₹799'), findsOneWidget); // starter monthly
    // Enterprise is transparently priced + self-serve — NO "Custom", NO "Contact sales".
    expect(find.text('₹1,499'), findsOneWidget); // enterprise monthly, grouped
    expect(find.text('Custom'), findsNothing);
    expect(find.widgetWithText(AppButton, 'Contact sales'), findsNothing);
    expect(
      find.widgetWithText(AppButton, 'Upgrade'),
      findsWidgets,
    ); // starter/growth/enterprise
  });

  testWidgets('shows the current-plan banner + Current chip', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        _FakeBillingApi(
          plans: _plans,
          sub: const BillingSubscription(
            planCode: 'starter',
            planName: 'Starter',
            status: 'active',
            billingCycle: 'monthly',
            seats: 5,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('Current plan: Starter'), findsOneWidget);
    expect(
      find.text('Current plan'),
      findsWidgets,
    ); // the chip on the Starter card
  });

  testWidgets('shows an error + Retry', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(_FakeBillingApi(error: _dioErr())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Could not load billing'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('plan cards do not overflow at 390px', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_wrap(_FakeBillingApi(plans: _plans)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Starter'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('highlights Growth with a POPULAR badge', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(_FakeBillingApi(plans: _plans)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Growth is the flagship → exactly one POPULAR badge (not shown on the current plan).
    expect(find.text('POPULAR'), findsOneWidget);
    expect(
      find.text('/mo'),
      findsWidgets,
    ); // monthly suffix on the priced cards
  });

  testWidgets('yearly cycle shows the Save pill + /yr suffix', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(_FakeBillingApi(plans: _plans)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('Yearly · 2 months free'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('/yr'), findsWidgets); // suffix flipped to yearly
    expect(
      find.textContaining('Save '),
      findsWidgets,
    ); // savings vs paying monthly
    expect(find.text('₹7,990'), findsOneWidget); // starter yearly, grouped
  });

  testWidgets('a past_due plan shows Renew (not Subscribe / Current chip)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        _FakeBillingApi(
          plans: _plans,
          sub: const BillingSubscription(
            planCode: 'growth',
            planName: 'Growth',
            status: 'past_due',
            billingCycle: 'monthly',
            seats: 3,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.widgetWithText(AppButton, 'Renew'),
      findsOneWidget,
    ); // dunning → renew
    expect(
      find.text('Current plan'),
      findsNothing,
    ); // NOT an inert "current" chip
    expect(find.textContaining('Payment due'), findsOneWidget); // banner status
    expect(
      find.text('Free forever'),
      findsOneWidget,
    ); // Free is the inert fallback
  });

  testWidgets('an expired paid plan falls back to Free', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        _FakeBillingApi(
          plans: _plans,
          sub: const BillingSubscription(
            planCode: 'growth',
            planName: 'Growth',
            status: 'expired',
            billingCycle: 'monthly',
            seats: 3,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.textContaining('has expired'),
      findsOneWidget,
    ); // banner copy, not "Current plan: Growth"
    expect(
      find.text('Current plan'),
      findsOneWidget,
    ); // Free is current again (one chip)
    expect(
      find.widgetWithText(AppButton, 'Upgrade'),
      findsWidgets,
    ); // paid plans are available again
  });

  testWidgets('empty plan catalog shows an empty state (no blank area)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(_FakeBillingApi(plans: const [])));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('No plans available'), findsOneWidget);
  });

  testWidgets(
    'a trial (unpaid) plan shows Complete payment, not an inert Current chip',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          _FakeBillingApi(
            plans: _plans,
            sub: const BillingSubscription(
              planCode: 'growth',
              planName: 'Growth',
              status: 'trial',
              billingCycle: 'monthly',
              seats: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.widgetWithText(AppButton, 'Complete payment'),
        findsOneWidget,
      );
      expect(
        find.text('Current plan'),
        findsNothing,
      ); // trial is NOT the healthy green chip
      expect(
        find.textContaining('Pending activation'),
        findsOneWidget,
      ); // banner
    },
  );

  testWidgets(
    'Renew preserves the seat count + the plan\'s own cycle (not the toggle)',
    (tester) async {
      _wide(tester);
      final fake = _FakeBillingApi(
        plans: _plans,
        sub: const BillingSubscription(
          planCode: 'growth',
          planName: 'Growth',
          status: 'past_due',
          billingCycle: 'yearly',
          seats: 5,
        ),
      );
      await tester.pumpWidget(_wrap(fake));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.widgetWithText(AppButton, 'Renew'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(fake.lastSeats, 5, reason: 'Renew must NOT reset 5 seats to 1');
      expect(
        fake.lastCycle,
        'yearly',
        reason: 'Renew uses the sub cycle, not the monthly toggle',
      );
      expect(fake.lastPlanCode, 'growth');
    },
  );

  testWidgets(
    'a subscription-read failure degrades to the catalog (not a dead error page)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(_FakeBillingApi(plans: _plans, subError: _dioErr())),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Growth'), findsOneWidget); // catalog still shown
      expect(
        find.textContaining('Could not load billing'),
        findsNothing,
      ); // NOT the error state
      expect(
        find.textContaining('Free plan'),
        findsOneWidget,
      ); // banner fell back to Free
    },
  );
}
