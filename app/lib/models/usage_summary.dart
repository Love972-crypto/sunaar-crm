/// Day 202 — `GET /v1/billing/usage` result: the tenant's live plan-cap consumption.
/// Counts use the EXACT predicates the backend enforces on create (planLimits.js):
/// seats = active users, leads = non-deleted customers. A null max = unlimited.
class UsageCap {
  const UsageCap({required this.used, this.max});

  final int used;

  /// Plan cap; null = unlimited (Enterprise).
  final int? max;

  bool get unlimited => max == null;

  /// 0..1 consumption, or null when unlimited (a bar/percent against null lies).
  double? get fraction {
    if (max == null || max! <= 0) return null;
    final f = used / max!;
    return f < 0 ? 0 : (f > 1 ? 1 : f);
  }

  int? get remaining =>
      max == null ? null : (max! - used < 0 ? 0 : max! - used);

  factory UsageCap.fromJson(Map<dynamic, dynamic> j) =>
      UsageCap(used: _asInt(j['used']), max: _asIntOrNull(j['max']));
}

class UsageSummary {
  const UsageSummary({
    required this.planCode,
    required this.whatsappEnabled,
    required this.periodLabel,
    required this.seats,
    required this.leads,
    this.subscriptionStatus,
    this.purchasedSeats,
  });

  final String planCode;
  final bool whatsappEnabled;

  /// The current IST billing month, `YYYY-MM` — the page labels itself with this
  /// (live counts under any other month's label would lie).
  final String periodLabel;
  final UsageCap seats;
  final UsageCap leads;
  final String?
  subscriptionStatus; // active | trial | past_due | ... | null (free)
  final int? purchasedSeats; // Razorpay quantity; null when no subscription

  factory UsageSummary.fromJson(Map<dynamic, dynamic> j) {
    final sub = j['subscription'];
    return UsageSummary(
      planCode: (j['plan_code'] ?? 'free').toString(),
      whatsappEnabled: j['whatsapp_enabled'] == true,
      periodLabel: (j['period_label'] ?? '').toString(),
      seats: UsageCap.fromJson((j['seats'] as Map?) ?? const {}),
      leads: UsageCap.fromJson((j['leads'] as Map?) ?? const {}),
      subscriptionStatus: sub is Map ? sub['status']?.toString() : null,
      purchasedSeats: sub is Map ? _asIntOrNull(sub['seats']) : null,
    );
  }
}

int _asInt(dynamic v) => v is int ? v : int.tryParse('$v') ?? 0;
int? _asIntOrNull(dynamic v) =>
    v == null ? null : (v is int ? v : int.tryParse('$v'));
