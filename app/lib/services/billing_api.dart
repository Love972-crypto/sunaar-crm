import 'api_client.dart';
import '../models/billing.dart';
import '../models/usage_summary.dart';
import '../models/wa_usage.dart';

/// Typed wrapper over the billing endpoints (src/routes/billing.js, §7.15).
class BillingApi {
  BillingApi(this._client);
  final ApiClient _client;

  /// `GET /v1/billing/plans` — the catalog (every member can read).
  Future<List<BillingPlan>> getPlans() async {
    final res = await _client.dio.get('/v1/billing/plans');
    final raw =
        (res.data as Map<String, dynamic>)['plans'] as List? ?? const [];
    return raw
        .map((e) => BillingPlan.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  /// `GET /v1/billing/subscription` — the tenant's current subscription, or null (admin).
  Future<BillingSubscription?> getSubscription() async {
    final res = await _client.dio.get('/v1/billing/subscription');
    final s = (res.data as Map<String, dynamic>)['subscription'];
    return s == null
        ? null
        : BillingSubscription.fromJson((s as Map).cast<String, dynamic>());
  }

  /// `POST /v1/billing/subscription` (admin) — create/upgrade the subscription. Returns the
  /// Razorpay subscription id + public key + our checkout page URL (and the legacy short_url).
  Future<SubscribeResult> subscribe({
    required String planCode,
    required String billingCycle,
    int seats = 1,
  }) async {
    final res = await _client.dio.post(
      '/v1/billing/subscription',
      data: {
        'plan_code': planCode,
        'billing_cycle': billingCycle,
        'seats': seats,
      },
    );
    final d = res.data as Map<String, dynamic>;
    return SubscribeResult(
      subscriptionId: (d['subscription_id'] ?? '').toString(),
      keyId: (d['key_id'] ?? '').toString(),
      shortUrl: d['short_url']?.toString(),
      checkoutUrl: d['checkout_url']?.toString(),
    );
  }

  /// `GET /v1/billing/wa-usage?month=YYYY-MM` (admin) - this tenant's WhatsApp Cloud API
  /// message usage + estimated overage for a month (default = current).
  Future<WaUsage> fetchWaUsage({String? month}) async {
    final res = await _client.dio.get(
      '/v1/billing/wa-usage',
      queryParameters: month != null ? {'month': month} : null,
    );
    return WaUsage.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// `GET /v1/billing/usage` (admin · Day 202) — live plan-cap consumption: seats/leads
  /// used vs cap with the exact predicates the backend enforces on create.
  Future<UsageSummary> fetchUsageSummary() async {
    final res = await _client.dio.get('/v1/billing/usage');
    return UsageSummary.fromJson((res.data as Map).cast<String, dynamic>());
  }
}
