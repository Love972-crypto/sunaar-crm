/// A catalog plan from `GET /v1/billing/plans`. `limits` (null value = unlimited) and
/// `features` are free-form maps mirroring the backend JSONB.
class BillingPlan {
  const BillingPlan({
    required this.code,
    required this.name,
    required this.priceMonthly,
    required this.priceYearly,
    required this.limits,
    required this.features,
    this.isPublic = true,
  });

  final String code;
  final String name;
  final double priceMonthly;
  final double priceYearly;
  final Map<String, dynamic> limits;
  final Map<String, dynamic> features;
  final bool isPublic;

  bool get isFree => code == 'free';
  bool get isEnterprise => code == 'enterprise';

  factory BillingPlan.fromJson(Map<String, dynamic> j) => BillingPlan(
        code: (j['code'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        priceMonthly: (j['price_monthly'] as num?)?.toDouble() ?? 0,
        priceYearly: (j['price_yearly'] as num?)?.toDouble() ?? 0,
        limits: (j['limits'] as Map?)?.cast<String, dynamic>() ?? const {},
        features: (j['features'] as Map?)?.cast<String, dynamic>() ?? const {},
        isPublic: j['is_public'] != false,
      );
}

/// The tenant's current subscription from `GET /v1/billing/subscription` (null if none).
class BillingSubscription {
  const BillingSubscription({
    required this.planCode,
    required this.planName,
    required this.status,
    required this.billingCycle,
    this.seats,
  });

  final String planCode;
  final String planName;
  final String status; // trial | active | past_due | suspended | expired | cancelled
  final String billingCycle;
  final int? seats;

  bool get isActive => status == 'active';

  factory BillingSubscription.fromJson(Map<String, dynamic> j) => BillingSubscription(
        planCode: (j['plan_code'] ?? '').toString(),
        planName: (j['plan_name'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        billingCycle: (j['billing_cycle'] ?? 'monthly').toString(),
        seats: (j['seats'] as num?)?.toInt(),
      );
}

/// Result of `POST /v1/billing/subscription` — what the client needs to open Checkout.
class SubscribeResult {
  const SubscribeResult({
    required this.subscriptionId,
    required this.keyId,
    this.shortUrl,
    this.checkoutUrl,
  });
  final String subscriptionId;
  final String keyId;
  final String? shortUrl;

  /// Our backend-served Standard-Checkout page — PREFERRED over [shortUrl]
  /// (Razorpay's rzp.io hosted page is not enabled on every account).
  final String? checkoutUrl;
}
