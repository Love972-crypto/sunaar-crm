import 'api_client.dart';

// ============================================================================
// SLA breach report (Day 174) — read-only. GET /v1/reports/sla-breach returns a LIVE snapshot of
// leads currently past their stage SLA (per-lifecycle-stage budget from config.sla.stages, measured
// from stage_entered_at — mirrors slaSweeper). Grouped by stage / branch / agent + the detail list.
// Not date-windowed (there is no breach-history log). See routes/reports.js for the full semantics.
// ============================================================================

int _numI(Object? v) {
  if (v == null) return 0;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? 0;
}

/// One breaching lead.
class SlaBreachRow {
  const SlaBreachRow({
    required this.customerId,
    required this.name,
    required this.lifecycleStage,
    required this.agentName,
    required this.branchName,
    required this.dwellMinutes,
    required this.slaMinutes,
    required this.overMinutes,
    required this.alerted,
  });

  final String customerId;
  final String? name;
  final String lifecycleStage;
  final String? agentName;
  final String? branchName;
  final int dwellMinutes;
  final int slaMinutes;
  final int overMinutes;
  final bool alerted;

  factory SlaBreachRow.fromJson(Map<String, dynamic> j) => SlaBreachRow(
    customerId: (j['customer_id'] ?? '').toString(),
    name: j['name']?.toString(),
    lifecycleStage: (j['lifecycle_stage'] ?? '').toString(),
    agentName: j['agent_name']?.toString(),
    branchName: j['branch_name']?.toString(),
    dwellMinutes: _numI(j['dwell_minutes']),
    slaMinutes: _numI(j['sla_minutes']),
    overMinutes: _numI(j['over_minutes']),
    alerted: j['alerted'] == true,
  );
}

/// One breakdown bucket (by stage / branch / agent). [worstOverMinutes] is 0 for the branch breakdown.
class SlaGroup {
  const SlaGroup({
    required this.label,
    required this.count,
    required this.worstOverMinutes,
  });

  final String label;
  final int count;
  final int worstOverMinutes;

  static SlaGroup fromJson(
    Map<String, dynamic> j,
    String labelKey,
    String fallback,
  ) => SlaGroup(
    label: (j[labelKey] == null || j[labelKey].toString().isEmpty)
        ? fallback
        : j[labelKey].toString(),
    count: _numI(j['count']),
    worstOverMinutes: _numI(j['worst_over_minutes']),
  );
}

/// The full payload.
class SlaBreachReport {
  const SlaBreachReport({
    required this.rows,
    required this.byStage,
    required this.byBranch,
    required this.byAgent,
    required this.total,
    required this.agentsAffected,
    required this.worstOverMinutes,
    required this.capped,
  });

  final List<SlaBreachRow> rows;
  final List<SlaGroup> byStage;
  final List<SlaGroup> byBranch;
  final List<SlaGroup> byAgent;
  final int total;
  final int agentsAffected;
  final int worstOverMinutes;
  final bool capped;

  static List<SlaGroup> _groups(
    Object? raw,
    String labelKey,
    String fallback,
  ) => (raw as List? ?? const [])
      .whereType<Map>()
      .map(
        (g) => SlaGroup.fromJson(g.cast<String, dynamic>(), labelKey, fallback),
      )
      .toList();

  factory SlaBreachReport.fromJson(Map<String, dynamic> j) => SlaBreachReport(
    rows: (j['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((r) => SlaBreachRow.fromJson(r.cast<String, dynamic>()))
        .toList(),
    byStage: _groups(j['by_stage'], 'stage', '—'),
    byBranch: _groups(j['by_branch'], 'branch_name', 'No branch'),
    byAgent: _groups(j['by_agent'], 'agent_name', 'Unassigned'),
    total: _numI(j['total']),
    agentsAffected: _numI(j['agents_affected']),
    worstOverMinutes: _numI(j['worst_over_minutes']),
    capped: j['capped'] == true,
  );
}

class SlaBreachApi {
  SlaBreachApi(this._client);
  final ApiClient _client;

  /// Fetch the live SLA-breach snapshot (no date window).
  Future<SlaBreachReport> fetch() async {
    final res = await _client.dio.get('/v1/reports/sla-breach');
    return SlaBreachReport.fromJson((res.data as Map).cast<String, dynamic>());
  }
}
