import 'api_client.dart';

// ============================================================================
// Source Performance report (Day 119) — read-only. GET /v1/reports/source-performance returns, per
// lead SOURCE over an IST date window: leads captured (cohort), how many are now won, conversion %,
// and won deal value (where recorded). Attribution is FIRST-TOUCH; the won signal is current
// lifecycle_stage='won'. See routes/reports.js for the full semantics.
// ============================================================================

/// node-pg serialises NUMERIC as a STRING and `conversion` can be null — coerce defensively, never a
/// bare cast.
double? _num(Object? v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

/// One source's row. [conversion] is null when [leads] is 0 (renders '—', never NaN).
class SourcePerfRow {
  const SourcePerfRow({
    required this.source,
    required this.leads,
    required this.won,
    required this.conversion,
    required this.wonValue,
  });

  final String source;
  final int leads;
  final int won;
  final double? conversion;
  final double wonValue;

  factory SourcePerfRow.fromJson(Map<String, dynamic> j) => SourcePerfRow(
    source: (j['source'] ?? 'unknown').toString(),
    leads: (j['leads'] as num?)?.toInt() ?? 0,
    won: (j['won'] as num?)?.toInt() ?? 0,
    conversion: _num(j['conversion']),
    wonValue: _num(j['won_value']) ?? 0,
  );
}

/// Roll-up across every source (the KPI row).
class SourcePerfTotals {
  const SourcePerfTotals({
    required this.leads,
    required this.won,
    required this.conversion,
    required this.wonValue,
  });

  final int leads;
  final int won;
  final double? conversion;
  final double wonValue;

  factory SourcePerfTotals.fromJson(Map<String, dynamic> j) => SourcePerfTotals(
    leads: (j['leads'] as num?)?.toInt() ?? 0,
    won: (j['won'] as num?)?.toInt() ?? 0,
    conversion: _num(j['conversion']),
    wonValue: _num(j['won_value']) ?? 0,
  );
}

/// The full report payload. [hasDealValues] gates the ₹ column/KPI in the UI.
class SourcePerfReport {
  const SourcePerfReport({
    required this.rows,
    required this.totals,
    required this.hasDealValues,
    required this.from,
    required this.to,
  });

  final List<SourcePerfRow> rows;
  final SourcePerfTotals totals;
  final bool hasDealValues;
  final String from;
  final String to;

  factory SourcePerfReport.fromJson(Map<String, dynamic> j) => SourcePerfReport(
    rows: (j['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((r) => SourcePerfRow.fromJson(r.cast<String, dynamic>()))
        .toList(),
    totals: SourcePerfTotals.fromJson(
      ((j['totals'] as Map?) ?? const {}).cast<String, dynamic>(),
    ),
    hasDealValues: j['has_deal_values'] == true,
    from: (j['from'] ?? '').toString(),
    to: (j['to'] ?? '').toString(),
  );
}

class SourcePerformanceApi {
  SourcePerformanceApi(this._client);
  final ApiClient _client;

  /// Fetch the report for [from]..[to] (inclusive, YYYY-MM-DD).
  Future<SourcePerfReport> fetch({
    required String from,
    required String to,
  }) async {
    final res = await _client.dio.get(
      '/v1/reports/source-performance',
      queryParameters: {'from': from, 'to': to},
    );
    return SourcePerfReport.fromJson((res.data as Map).cast<String, dynamic>());
  }
}
