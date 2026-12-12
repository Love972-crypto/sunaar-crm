import '../widgets/paged_list_view.dart';
import 'api_client.dart';

// ============================================================================
// Day 129 — Automation RUN history client (admin-tier). Reads the per-event execution rollup at
// /v1/automations/runs (list, keyset-paginated), /runs/summary (KPI counts), and
// /runs/:eventId/actions (per-action drill incl. the blocked/failed reason). This is the ops surface
// where blocked WhatsApp sends (no consent / unapproved template / quiet hours) finally become visible.
// ============================================================================

/// One automation run = one terminally-processed domain event. `outcome` ∈ processed | generation_cap
/// | error; blocked/failed are per-action COUNTS (a silently-skipped send → outcome processed,
/// actionsBlocked > 0).
class AutomationRun {
  const AutomationRun({
    required this.id,
    required this.eventId,
    required this.eventType,
    required this.outcome,
    required this.matchedRuleCount,
    required this.actionsDone,
    required this.actionsFailed,
    required this.actionsBlocked,
    required this.actionsSkipped,
    this.lastError,
    this.occurredAt,
    this.latencyMs,
  });

  final String id;
  final String eventId;
  final String eventType;
  final String outcome;
  final int matchedRuleCount;
  final int actionsDone;
  final int actionsFailed;
  final int actionsBlocked;
  final int actionsSkipped;
  final String? lastError;
  final DateTime? occurredAt;
  final int? latencyMs;

  bool get hasTrouble =>
      outcome == 'error' || actionsFailed > 0 || actionsBlocked > 0;

  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
  static DateTime? _date(Object? v) =>
      v is String && v.isNotEmpty ? DateTime.tryParse(v) : null;

  factory AutomationRun.fromJson(Map<String, dynamic> j) => AutomationRun(
    id: (j['id'] ?? '').toString(),
    eventId: (j['event_id'] ?? '').toString(),
    eventType: (j['event_type'] ?? '').toString(),
    outcome: (j['outcome'] ?? '').toString(),
    matchedRuleCount: _int(j['matched_rule_count']),
    actionsDone: _int(j['actions_done']),
    actionsFailed: _int(j['actions_failed']),
    actionsBlocked: _int(j['actions_blocked']),
    actionsSkipped: _int(j['actions_skipped']),
    lastError: (j['last_error'] as String?)?.isNotEmpty == true
        ? j['last_error'] as String
        : null,
    occurredAt: _date(j['occurred_at']),
    latencyMs: j['latency_ms'] == null ? null : _int(j['latency_ms']),
  );
}

/// KPI rollup over a rolling window (default 24h).
class RunSummary {
  const RunSummary({
    required this.windowHours,
    required this.total,
    required this.processed,
    required this.generationCap,
    required this.error,
    required this.actionsDone,
    required this.actionsFailed,
    required this.actionsBlocked,
    required this.actionsSkipped,
  });

  final int windowHours;
  final int total;
  final int processed;
  final int generationCap;
  final int error;
  final int actionsDone;
  final int actionsFailed;
  final int actionsBlocked;
  final int actionsSkipped;

  static int _int(Object? v) =>
      v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;

  factory RunSummary.fromJson(Map<String, dynamic> j) {
    final o = j['by_outcome'] is Map ? (j['by_outcome'] as Map) : const {};
    final a = j['actions'] is Map ? (j['actions'] as Map) : const {};
    return RunSummary(
      windowHours: _int(j['window_hours']),
      total: _int(j['total']),
      processed: _int(o['processed']),
      generationCap: _int(o['generation_cap']),
      error: _int(o['error']),
      actionsDone: _int(a['done']),
      actionsFailed: _int(a['failed']),
      actionsBlocked: _int(a['blocked']),
      actionsSkipped: _int(a['skipped']),
    );
  }
}

/// One per-action outcome in the drill (blocked/failed rows carry the reason in [lastError]).
class RunActionDetail {
  const RunActionDetail({
    required this.automationId,
    required this.actionIndex,
    required this.actionType,
    required this.status,
    this.lastError,
  });
  final String automationId;
  final int actionIndex;
  final String actionType;
  final String status;
  final String? lastError;

  factory RunActionDetail.fromJson(Map<String, dynamic> j) => RunActionDetail(
    automationId: (j['automation_id'] ?? '').toString(),
    actionIndex: j['action_index'] is num
        ? (j['action_index'] as num).toInt()
        : 0,
    actionType: (j['action_type'] ?? '').toString(),
    status: (j['status'] ?? '').toString(),
    lastError: (j['last_error'] as String?)?.isNotEmpty == true
        ? j['last_error'] as String
        : null,
  );
}

class AutomationRunsApi {
  AutomationRunsApi(this._client);
  final ApiClient _client;

  String _iso(DateTime value) => value.toUtc().toIso8601String();

  /// Authoritative trigger catalogue used by the Event filter. It comes from
  /// the backend domain-event registry, never from the current run page.
  Future<List<String>> eventTypes() async {
    final res = await _client.dio.get('/v1/automations/runs/event-types');
    final data = res.data;
    if (data is! Map || data['event_types'] is! List) {
      throw StateError('unexpected_run_event_types_response');
    }
    final raw = data['event_types'] as List;
    final values = raw
        .whereType<String>()
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    if (values.length != raw.length) {
      throw StateError('unexpected_run_event_types_response');
    }
    return values;
  }

  /// Keyset-paginated compact list. [outcomeState] follows the visible chip
  /// states; [outcome] and [hasFailures] remain for older callers.
  Future<({List<AutomationRun> runs, String? nextCursor})> list({
    String? eventType,
    String? outcomeState,
    DateTime? from,
    DateTime? to,
    String? outcome,
    bool hasFailures = false,
    String? cursor,
    int limit = 50,
  }) async {
    final res = await _client.dio.get(
      '/v1/automations/runs',
      queryParameters: {
        if (eventType != null && eventType.isNotEmpty) 'event_type': eventType,
        if (outcomeState != null && outcomeState.isNotEmpty)
          'outcome_state': outcomeState,
        if (from != null) 'from': _iso(from),
        if (to != null) 'to': _iso(to),
        if (outcome != null && outcome.isNotEmpty) 'outcome': outcome,
        if (hasFailures) 'has_failures': 'true',
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        'limit': limit,
      },
    );
    final data = res.data;
    if (data is! Map || data['data'] is! List) {
      throw StateError('unexpected_runs_response');
    }
    final runs = (data['data'] as List)
        .whereType<Map>()
        .map((e) => AutomationRun.fromJson(e.cast<String, dynamic>()))
        .toList();
    return (runs: runs, nextCursor: data['next_cursor']?.toString());
  }

  /// Exact server-paged run history for the large-screen table.
  ///
  /// A numeric filtered total is mandatory. Failing closed here prevents the
  /// desktop footer from treating the visible page length as the true total.
  Future<PagedResult<AutomationRun>> listPage({
    String? eventType,
    String? outcomeState,
    DateTime? from,
    DateTime? to,
    String? outcome,
    bool hasFailures = false,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/automations/runs',
      queryParameters: {
        if (eventType != null && eventType.isNotEmpty) 'event_type': eventType,
        if (outcomeState != null && outcomeState.isNotEmpty)
          'outcome_state': outcomeState,
        if (from != null) 'from': _iso(from),
        if (to != null) 'to': _iso(to),
        if (outcome != null && outcome.isNotEmpty) 'outcome': outcome,
        if (hasFailures) 'has_failures': 'true',
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data;
    if (data is! Map || data['data'] is! List) {
      throw StateError('unexpected_runs_response');
    }
    final rawTotal = data['total'];
    if (rawTotal is! num || rawTotal < 0) {
      throw StateError('unexpected_runs_total');
    }
    final runs = (data['data'] as List)
        .whereType<Map>()
        .map((entry) => AutomationRun.fromJson(entry.cast<String, dynamic>()))
        .toList();
    return PagedResult<AutomationRun>(runs, rawTotal.toInt());
  }

  Future<RunSummary> summary({int hours = 24}) async {
    final res = await _client.dio.get(
      '/v1/automations/runs/summary',
      queryParameters: {'hours': hours},
    );
    return RunSummary.fromJson((res.data as Map).cast<String, dynamic>());
  }

  Future<List<RunActionDetail>> actions(String eventId) async {
    final res = await _client.dio.get('/v1/automations/runs/$eventId/actions');
    final data = res.data;
    // Fail closed (like list/summary): a non-{actions:[…]} shape is an auth/contract failure — surface it
    // so the drill shows an error, never a misleading "No per-action detail recorded".
    if (data is! Map || data['actions'] is! List) {
      throw StateError('unexpected_run_actions_response');
    }
    return (data['actions'] as List)
        .whereType<Map>()
        .map((e) => RunActionDetail.fromJson(e.cast<String, dynamic>()))
        .toList();
  }
}
