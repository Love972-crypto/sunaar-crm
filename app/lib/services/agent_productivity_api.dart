import 'api_client.dart';

// ============================================================================
// Agent productivity report (Day 172) — read-only. GET /v1/reports/agent-productivity returns, per
// sales agent over an IST window: meetings booked + completed (tasks type='meeting'), deals closed
// (customers lifecycle_stage='won', by won_at) and revenue (sum deal_value). Branch-scoped server-side.
// See routes/reports.js for the full semantics. "Calls made" lives on the Call report (not duplicated).
// ============================================================================

/// node-pg serialises NUMERIC as a STRING — coerce defensively.
double _numD(Object? v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString()) ?? 0;
}

int _numI(Object? v) {
  if (v == null) return 0;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? 0;
}

/// One agent's scorecard row.
class AgentProdRow {
  const AgentProdRow({
    required this.agentId,
    required this.name,
    required this.branchName,
    required this.meetingsBooked,
    required this.meetingsCompleted,
    required this.dealsClosed,
    required this.revenue,
  });

  final String agentId;
  final String name;
  final String? branchName;
  final int meetingsBooked;
  final int meetingsCompleted;
  final int dealsClosed;
  final double revenue;

  factory AgentProdRow.fromJson(Map<String, dynamic> j) => AgentProdRow(
    agentId: (j['agent_id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    branchName: j['branch_name']?.toString(),
    meetingsBooked: _numI(j['meetings_booked']),
    meetingsCompleted: _numI(j['meetings_completed']),
    dealsClosed: _numI(j['deals_closed']),
    revenue: _numD(j['revenue']),
  );
}

/// Roll-up across every in-scope agent (the KPI row).
class AgentProdTotals {
  const AgentProdTotals({
    required this.meetingsBooked,
    required this.meetingsCompleted,
    required this.dealsClosed,
    required this.revenue,
  });

  final int meetingsBooked;
  final int meetingsCompleted;
  final int dealsClosed;
  final double revenue;

  factory AgentProdTotals.fromJson(Map<String, dynamic> j) => AgentProdTotals(
    meetingsBooked: _numI(j['meetings_booked']),
    meetingsCompleted: _numI(j['meetings_completed']),
    dealsClosed: _numI(j['deals_closed']),
    revenue: _numD(j['revenue']),
  );
}

/// The full report payload. [hasDealValues] gates the ₹ column/KPI in the UI.
class AgentProductivityReport {
  const AgentProductivityReport({
    required this.rows,
    required this.totals,
    required this.hasDealValues,
    required this.from,
    required this.to,
  });

  final List<AgentProdRow> rows;
  final AgentProdTotals totals;
  final bool hasDealValues;
  final String from;
  final String to;

  factory AgentProductivityReport.fromJson(Map<String, dynamic> j) =>
      AgentProductivityReport(
        rows: (j['rows'] as List? ?? const [])
            .whereType<Map>()
            .map((r) => AgentProdRow.fromJson(r.cast<String, dynamic>()))
            .toList(),
        totals: AgentProdTotals.fromJson(
          ((j['totals'] as Map?) ?? const {}).cast<String, dynamic>(),
        ),
        hasDealValues: j['has_deal_values'] == true,
        from: (j['from'] ?? '').toString(),
        to: (j['to'] ?? '').toString(),
      );
}

class AgentProductivityApi {
  AgentProductivityApi(this._client);
  final ApiClient _client;

  /// Fetch the scorecard for [from]..[to] (inclusive, YYYY-MM-DD).
  Future<AgentProductivityReport> fetch({
    required String from,
    required String to,
  }) async {
    final res = await _client.dio.get(
      '/v1/reports/agent-productivity',
      queryParameters: {'from': from, 'to': to},
    );
    return AgentProductivityReport.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }
}
