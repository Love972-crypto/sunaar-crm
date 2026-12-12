/// `GET /v1/billing/wa-usage` - tenant-facing WhatsApp Cloud API usage and
/// estimated Meta charges for a month.
class WaUsage {
  const WaUsage({
    required this.month,
    required this.estimated,
    required this.whatsappEnabled,
    required this.planCode,
    required this.included,
    required this.unlimited,
    required this.billableConversations,
    required this.freeServiceMessages,
    required this.overageConversations,
    required this.overageEstimateInr,
    required this.categories,
    this.includedMessages,
    this.billableMessages,
    this.overageMessages,
    this.estimatedMetaChargesInr,
    this.pricingModel,
    this.chargeEvent,
    this.rateBasis,
    this.rateCurrency,
    this.ratesEffectiveFrom,
    this.ratesUpdatedAt,
    this.pricingSource,
    this.pricingSourceUrl,
    this.autoUpdateNote,
  });

  final String month; // YYYY-MM
  final bool estimated;
  final bool whatsappEnabled; // false on Free, distinct from `unlimited`
  final String planCode;
  final int? included; // legacy alias; null = unlimited
  final bool unlimited;

  /// Legacy aliases retained so older test payloads and cached API responses still render.
  final int billableConversations;
  final int overageConversations;

  final int freeServiceMessages;
  final double overageEstimateInr;
  final List<WaCategoryUsage> categories;

  final int? includedMessages;
  final int? billableMessages;
  final int? overageMessages;
  final double? estimatedMetaChargesInr;
  final String? pricingModel;
  final String? chargeEvent;
  final String? rateBasis;
  final String? rateCurrency;
  final String? ratesEffectiveFrom;
  final String? ratesUpdatedAt;
  final String? pricingSource;
  final String? pricingSourceUrl;
  final String? autoUpdateNote;

  int? get includedMessageLimit => includedMessages ?? included;
  int get billableMessageTotal => billableMessages ?? billableConversations;
  int get overageMessageTotal => overageMessages ?? overageConversations;
  double get estimatedMetaCharges =>
      estimatedMetaChargesInr ?? _sumCategoryCost();

  bool get hasActivity => billableMessageTotal > 0 || freeServiceMessages > 0;
  bool get hasOverage => overageMessageTotal > 0;
  bool get allFree => billableMessageTotal == 0 && freeServiceMessages > 0;

  factory WaUsage.fromJson(Map<String, dynamic> j) => WaUsage(
    month: (j['month'] ?? '').toString(),
    estimated: j['estimated'] == true,
    whatsappEnabled: j['whatsapp_enabled'] == true,
    planCode: (j['plan_code'] ?? '').toString(),
    included: (j['included'] as num?)?.toInt(),
    unlimited: j['unlimited'] == true,
    billableConversations:
        (j['billable_conversations'] as num?)?.toInt() ??
        (j['billable_messages'] as num?)?.toInt() ??
        0,
    freeServiceMessages: (j['free_service_messages'] as num?)?.toInt() ?? 0,
    overageConversations:
        (j['overage_conversations'] as num?)?.toInt() ??
        (j['overage_messages'] as num?)?.toInt() ??
        0,
    overageEstimateInr: (j['overage_estimate_inr'] as num?)?.toDouble() ?? 0,
    categories: ((j['categories'] as List?) ?? const [])
        .map(
          (e) => WaCategoryUsage.fromJson((e as Map).cast<String, dynamic>()),
        )
        .toList(),
    includedMessages: (j['included_messages'] as num?)?.toInt(),
    billableMessages: (j['billable_messages'] as num?)?.toInt(),
    overageMessages: (j['overage_messages'] as num?)?.toInt(),
    estimatedMetaChargesInr: (j['estimated_meta_charges_inr'] as num?)
        ?.toDouble(),
    pricingModel: j['pricing_model']?.toString(),
    chargeEvent: j['charge_event']?.toString(),
    rateBasis: j['rate_basis']?.toString(),
    rateCurrency: j['rate_currency']?.toString(),
    ratesEffectiveFrom: j['rates_effective_from']?.toString(),
    ratesUpdatedAt: j['rates_updated_at']?.toString(),
    pricingSource: j['pricing_source']?.toString(),
    pricingSourceUrl: j['pricing_source_url']?.toString(),
    autoUpdateNote: j['auto_update_note']?.toString(),
  );

  double _sumCategoryCost() {
    var total = 0.0;
    for (final c in categories) {
      total += c.estimatedCostInr ?? ((c.rateInr ?? 0) * c.messageCount);
    }
    return total;
  }
}

/// One billable category's message count + its standard per-delivered-message rate.
class WaCategoryUsage {
  const WaCategoryUsage({
    required this.category,
    required this.conversations,
    required this.rateInr,
    this.messages,
    this.estimatedCostInr,
    this.currency,
  });

  final String category; // marketing | utility | authentication
  final int? messages;
  final int conversations; // legacy alias
  final double? rateInr;
  final double? estimatedCostInr;
  final String? currency;

  int get messageCount => messages ?? conversations;

  factory WaCategoryUsage.fromJson(Map<String, dynamic> j) => WaCategoryUsage(
    category: (j['category'] ?? '').toString(),
    conversations:
        (j['conversations'] as num?)?.toInt() ??
        (j['messages'] as num?)?.toInt() ??
        0,
    rateInr: (j['rate_inr'] as num?)?.toDouble(),
    messages: (j['messages'] as num?)?.toInt(),
    estimatedCostInr: (j['estimated_cost_inr'] as num?)?.toDouble(),
    currency: j['currency']?.toString(),
  );
}
