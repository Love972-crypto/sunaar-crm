import 'api_client.dart';

// ============================================================================
// Funnel report (Day 171) — read-only. GET /v1/reports/funnel returns, over an IST date window, the
// sales funnel built on customers.lifecycle_stage (the V1 source of truth, mirroring the Pipeline
// kanban): Lead → Opportunity → Customer → Won, each a CUMULATIVE count, plus step-to-step
// conversion. 'lost' is reported separately as leakage. See routes/reports.js for the full semantics.
// ============================================================================

/// node-pg serialises NUMERIC as a STRING and conversion fields can be null — coerce defensively.
double? _num(Object? v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

/// One funnel step. [pctOfTop] is the width relative to the funnel entry (100% at the top, decreasing);
/// [stepConversion] is reached vs the PREVIOUS step. Both are null when the denominator is 0 ('—').
class FunnelStep {
  const FunnelStep({
    required this.name,
    required this.stageType,
    required this.reached,
    required this.pctOfTop,
    required this.stepConversion,
  });

  final String name;
  final String stageType; // 'open' | 'won'
  final int reached;
  final double? pctOfTop;
  final double? stepConversion;

  factory FunnelStep.fromJson(Map<String, dynamic> j) => FunnelStep(
        name: (j['name'] ?? '').toString(),
        stageType: (j['stage_type'] ?? 'open').toString(),
        reached: (j['reached'] as num?)?.toInt() ?? 0,
        pctOfTop: _num(j['pct_of_top']),
        stepConversion: _num(j['step_conversion']),
      );
}

/// The full funnel payload. [hasDealValues] gates the ₹ KPI in the UI (like source-performance).
class FunnelReport {
  const FunnelReport({
    required this.steps,
    required this.total,
    required this.won,
    required this.lost,
    required this.conversion,
    required this.wonValue,
    required this.hasDealValues,
    required this.from,
    required this.to,
  });

  final List<FunnelStep> steps;
  final int total;
  final int won;
  final int lost;
  final double? conversion;
  final double wonValue;
  final bool hasDealValues;
  final String from;
  final String to;

  factory FunnelReport.fromJson(Map<String, dynamic> j) => FunnelReport(
        steps: (j['steps'] as List? ?? const [])
            .whereType<Map>()
            .map((s) => FunnelStep.fromJson(s.cast<String, dynamic>()))
            .toList(),
        total: (j['total'] as num?)?.toInt() ?? 0,
        won: (j['won'] as num?)?.toInt() ?? 0,
        lost: (j['lost'] as num?)?.toInt() ?? 0,
        conversion: _num(j['conversion']),
        wonValue: _num(j['won_value']) ?? 0,
        hasDealValues: j['has_deal_values'] == true,
        from: (j['from'] ?? '').toString(),
        to: (j['to'] ?? '').toString(),
      );
}

class FunnelApi {
  FunnelApi(this._client);
  final ApiClient _client;

  /// Fetch the funnel for [from]..[to] (inclusive, YYYY-MM-DD).
  Future<FunnelReport> fetch({required String from, required String to}) async {
    final res = await _client.dio.get(
      '/v1/reports/funnel',
      queryParameters: {'from': from, 'to': to},
    );
    return FunnelReport.fromJson((res.data as Map).cast<String, dynamic>());
  }
}
