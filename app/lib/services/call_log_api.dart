import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'api_client.dart';
import '../models/call_log_entry.dart';
import '../models/call_report_summary.dart';
import '../widgets/paged_list_view.dart';

class CoachingQueueFilterOption {
  const CoachingQueueFilterOption({
    required this.id,
    required this.name,
    this.empCode,
    this.branchId,
    this.branchName,
  });

  final String id;
  final String name;
  final String? empCode;
  final String? branchId;
  final String? branchName;

  String get identityLabel => [
    if (empCode?.trim().isNotEmpty == true) empCode!.trim(),
    name,
    if (branchName?.trim().isNotEmpty == true) branchName!.trim(),
  ].join(' · ');

  factory CoachingQueueFilterOption.fromJson(Map<String, dynamic> json) =>
      CoachingQueueFilterOption(
        id: json['id'].toString(),
        name: json['name']?.toString() ?? 'Unknown user',
        empCode: json['emp_code']?.toString(),
        branchId: json['branch_id']?.toString(),
        branchName: json['branch_name']?.toString(),
      );
}

class CoachingQueueFilterOptions {
  const CoachingQueueFilterOptions({
    this.branches = const [],
    this.agents = const [],
    this.flaggers = const [],
  });

  final List<CoachingQueueFilterOption> branches;
  final List<CoachingQueueFilterOption> agents;
  final List<CoachingQueueFilterOption> flaggers;

  factory CoachingQueueFilterOptions.fromJson(Map<String, dynamic> json) {
    List<CoachingQueueFilterOption> parse(String key) =>
        ((json[key] as List?) ?? const [])
            .whereType<Map>()
            .map(
              (entry) => CoachingQueueFilterOption.fromJson(
                entry.cast<String, dynamic>(),
              ),
            )
            .toList(growable: false);
    return CoachingQueueFilterOptions(
      branches: parse('branches'),
      agents: parse('agents'),
      flaggers: parse('flaggers'),
    );
  }
}

/// Typed wrapper over the Day-94 (§7.7) customer-detail call endpoints. All I/O flows
/// through [ApiClient], so the bearer-token + 401→refresh interceptor applies.
class CallLogApi {
  CallLogApi(this._client);

  final ApiClient _client;

  /// `GET /v1/calls?customer_id=` — the per-customer Calls list (newest first),
  /// keyset-paginated. Scope-gated server-side (an agent who can't see the customer, or
  /// another agent's calls, gets nothing). Returns 503 → `not_migrated` before the
  /// call-logs migration (the page maps that to a friendly empty state).
  Future<CallLogPage> fetchCalls(
    String customerId, {
    String? before,
    String? beforeId,
  }) async {
    final res = await _client.dio.get(
      '/v1/calls',
      queryParameters: {
        'customer_id': customerId,
        'before': ?before,
        'before_id': ?beforeId,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['calls'] as List?) ?? const [];
    final cursor = data['next_cursor'];
    return CallLogPage(
      calls: raw
          .map((e) => CallLogEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      hasMore: data['has_more'] == true,
      nextCursor: cursor is Map<String, dynamic>
          ? (
              before: cursor['before'].toString(),
              beforeId: cursor['before_id'].toString(),
            )
          : null,
    );
  }

  /// `GET /v1/calls/:id/recording/url[?download=1]` — a fresh 15-min presigned URL, fetched
  /// LAZILY on the play/download tap (never cached, never embedded in the list) so the TTL
  /// is always fresh. [download] forces a save (Content-Disposition: attachment) instead of
  /// inline playback. Throws [DioException] (404 = no active recording, 503 = storage off).
  Future<String> fetchRecordingUrl(
    String callId, {
    bool download = false,
  }) async {
    final res = await _client.dio.get(
      '/v1/calls/$callId/recording/url',
      queryParameters: download ? {'download': '1'} : null,
    );
    return (res.data as Map<String, dynamic>)['url'].toString();
  }

  /// `GET /v1/calls/:id/notes` — the call's quick agent notes (newest first).
  Future<List<CallNote>> fetchNotes(String callId) async {
    final res = await _client.dio.get('/v1/calls/$callId/notes');
    final raw =
        ((res.data as Map<String, dynamic>)['notes'] as List?) ?? const [];
    return raw
        .map((e) => CallNote.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `POST /v1/calls/:id/notes` — append a quick agent note. [idempotencyKey] (a FRESH key
  /// per save tap) collapses a double-submit / transport retry into one row.
  Future<CallNote> addNote(
    String callId,
    String body, {
    String? idempotencyKey,
  }) async {
    final res = await _client.dio.post(
      '/v1/calls/$callId/notes',
      data: {'body': body},
      options: idempotencyKey == null
          ? null
          : Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
    return CallNote.fromJson(
      (res.data as Map<String, dynamic>)['note'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/calls/:id/flag` — mark/unmark "important" for manager review (T4). Idempotent.
  /// Throws a `DioException` with 403 `flag_protected` when an agent tries to clear a flag a
  /// manager set (the caller maps that to a calm "a manager flagged this" message).
  Future<void> setImportant(String callId, bool isImportant) async {
    await _client.dio.patch(
      '/v1/calls/$callId/flag',
      data: {'is_important': isImportant},
    );
  }

  /// Complete role-scoped option catalogs for Coaching Queue header/FAB
  /// filters. The server derives these from all visible flagged calls rather
  /// than the current 50-row page, so a user never loses a valid choice.
  Future<CoachingQueueFilterOptions> fetchCoachingQueueFilterOptions() async {
    final res = await _client.dio.get(
      '/v1/calls/coaching-queue/filter-options',
    );
    return CoachingQueueFilterOptions.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  /// Day 99 — `GET /v1/calls/coaching-queue` — the manager queue of flagged calls across scope
  /// (newest call first), keyset-paginated. Role-gated server-side; 503 `not_migrated` before
  /// the Day-94 coaching migration (the page maps that to a friendly empty state).
  ///
  /// [branchId] / [agentId] / [from]-[to] (inclusive IST days, YYYY-MM-DD) are ADDITIVE
  /// server-side filters — they can only narrow the role scope, never widen it.
  Future<CoachingQueuePage> fetchCoachingQueue({
    String? branchId,
    String? agentId,
    String? callType,
    String? flaggedById,
    String? feedbackState,
    String? from,
    String? to,
    String? q,
    String? before,
    String? beforeId,
  }) async {
    final res = await _client.dio.get(
      '/v1/calls/coaching-queue',
      queryParameters: {
        'branch_id': ?branchId,
        'agent_id': ?agentId,
        'call_type': ?callType,
        'flagged_by_id': ?flaggedById,
        'feedback_state': ?feedbackState,
        'from': ?from,
        'to': ?to,
        if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
        'before': ?before,
        'before_id': ?beforeId,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['calls'] as List?) ?? const [];
    final cursor = data['next_cursor'];
    return CoachingQueuePage(
      entries: raw
          .map((e) => CoachingQueueEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      hasMore: data['has_more'] == true,
      nextCursor: cursor is Map<String, dynamic>
          ? (
              before: cursor['before'].toString(),
              beforeId: cursor['before_id'].toString(),
            )
          : null,
    );
  }

  /// Exact server-paged coaching registry used by the large-screen data table.
  /// The endpoint applies the same role, branch, agent, date and search scope
  /// to both the page query and its separate COUNT.
  Future<PagedResult<CoachingQueueEntry>> fetchCoachingQueuePage({
    required int page,
    required int limit,
    String? branchId,
    String? agentId,
    String? callType,
    String? flaggedById,
    String? feedbackState,
    String? from,
    String? to,
    String? q,
  }) async {
    final res = await _client.dio.get(
      '/v1/calls/coaching-queue',
      queryParameters: {
        'page': page,
        'limit': limit,
        'branch_id': ?branchId,
        'agent_id': ?agentId,
        'call_type': ?callType,
        'flagged_by_id': ?flaggedById,
        'feedback_state': ?feedbackState,
        'from': ?from,
        'to': ?to,
        if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
      },
    );
    final data = res.data;
    if (data is! Map || data['calls'] is! List || data['total'] is! num) {
      throw StateError('unexpected_coaching_page_response');
    }
    final items = (data['calls'] as List)
        .whereType<Map>()
        .map(
          (entry) => CoachingQueueEntry.fromJson(entry.cast<String, dynamic>()),
        )
        .toList();
    return PagedResult<CoachingQueueEntry>(
      items,
      (data['total'] as num).toInt(),
    );
  }

  /// Day 99 — `POST /v1/calls/:id/coaching-feedback` — a manager/admin writes review feedback.
  /// note_type is derived SERVER-SIDE (manager_feedback unless the reviewer is the call's agent);
  /// the agent is notified. [idempotencyKey] (fresh per save tap) dedupes a double-submit.
  Future<CallNote> addCoachingFeedback(
    String callId,
    String body, {
    String? idempotencyKey,
  }) async {
    final res = await _client.dio.post(
      '/v1/calls/$callId/coaching-feedback',
      data: {'body': body},
      options: idempotencyKey == null
          ? null
          : Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
    return CallNote.fromJson(
      (res.data as Map<String, dynamic>)['note'] as Map<String, dynamic>,
    );
  }

  /// `GET /v1/calls/report` — the manager/owner "all calls" registry. Search, agent,
  /// branch, date, type, duration, lead, and recording filters share the same server scope.
  /// oversight list (EVERY synced call across the viewer's scope, newest first), keyset-paginated.
  /// Role-gated server-side; 503 `not_migrated` before the call-logs migration. Reuses
  /// [CoachingQueueEntry] (the report payload is a compatible subset — flagged/feedback fields
  /// stay null/0). [from]/[to] are inclusive IST days (YYYY-MM-DD) so the log honours the same
  /// window as the analytics summary.
  Future<CoachingQueuePage> fetchReport({
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
    String? before,
    String? beforeId,
    int? limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/calls/report',
      queryParameters: {
        'agent_id': ?agentId,
        'branch_id': ?branchId,
        'from': ?from,
        'to': ?to,
        'q': ?q,
        'call_type': ?callType,
        'duration_bucket': ?durationBucket,
        'lead_state': ?leadState,
        'recording_state': ?recordingState,
        'before': ?before,
        'before_id': ?beforeId,
        'limit': ?limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['calls'] as List?) ?? const [];
    final cursor = data['next_cursor'];
    return CoachingQueuePage(
      entries: raw
          .map((e) => CoachingQueueEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      hasMore: data['has_more'] == true,
      nextCursor: cursor is Map<String, dynamic>
          ? (
              before: cursor['before'].toString(),
              beforeId: cursor['before_id'].toString(),
            )
          : null,
    );
  }

  /// Exact server-paged All calls registry for the large-screen data table.
  Future<PagedResult<CoachingQueueEntry>> fetchReportPage({
    required int page,
    required int limit,
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
  }) async {
    final res = await _client.dio.get(
      '/v1/calls/report',
      queryParameters: {
        'page': page,
        'limit': limit,
        'agent_id': ?agentId,
        'branch_id': ?branchId,
        'from': ?from,
        'to': ?to,
        if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
        'call_type': ?callType,
        'duration_bucket': ?durationBucket,
        'lead_state': ?leadState,
        'recording_state': ?recordingState,
      },
    );
    final data = res.data;
    if (data is! Map || data['calls'] is! List || data['total'] is! num) {
      throw StateError('unexpected_call_report_page_response');
    }
    final items = (data['calls'] as List)
        .whereType<Map>()
        .map(
          (entry) => CoachingQueueEntry.fromJson(entry.cast<String, dynamic>()),
        )
        .toList();
    return PagedResult<CoachingQueueEntry>(
      items,
      (data['total'] as num).toInt(),
    );
  }

  /// Complete All calls CSV for the same search/filter/date/role predicate as
  /// [fetchReport] and [fetchReportPage]. The server owns the export so it is
  /// never limited to the table's current 50-row page.
  Future<Uint8List> exportReportCsv({
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/calls/report/export',
      queryParameters: {
        'agent_id': ?agentId,
        'branch_id': ?branchId,
        'from': ?from,
        'to': ?to,
        if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
        'call_type': ?callType,
        'duration_bucket': ?durationBucket,
        'lead_state': ?leadState,
        'recording_state': ?recordingState,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    final data = res.data;
    if (data == null) {
      throw StateError('unexpected_call_report_export_response');
    }
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  /// Pre-rolled Call report KPIs and branch/agent/day rollups over the chosen
  /// inclusive IST window, under the same backend role scope as All calls.
  Future<CallReportSummary> fetchSummary({
    String? from,
    String? to,
    String? agentId,
    String? branchId,
  }) async {
    final res = await _client.dio.get(
      '/v1/calls/report/summary',
      queryParameters: {
        'from': ?from,
        'to': ?to,
        'agent_id': ?agentId,
        'branch_id': ?branchId,
      },
    );
    return CallReportSummary.fromJson(res.data as Map<String, dynamic>);
  }
}
