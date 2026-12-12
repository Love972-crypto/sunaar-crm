import '../models/leave_type.dart';
import '../models/leave_assignment.dart';
import 'api_client.dart';

/// Leave-type policy CRUD on /v1/leave/types (Leave Policy, 2026-07-03) — the admin catalogue
/// behind the HR Config → Leave Types screen. Reads are manager-tier; writes admin-tier
/// (server-enforced). SYS_* internal types never appear here (server-filtered).
class LeaveTypeApi {
  LeaveTypeApi(this._client);
  final ApiClient _client;

  /// GET /v1/leave/types → every non-system type, active first. [active] narrows server-side.
  Future<List<LeaveType>> list({bool? active}) async {
    final res = await _client.dio.get(
      '/v1/leave/types',
      queryParameters: {if (active != null) 'active': active.toString()},
    );
    final d = res.data as Map<String, dynamic>;
    return (d['leave_types'] as List? ?? const [])
        .map((e) => LeaveType.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// POST /v1/leave/types → the created row. 409 duplicate_key / 400 reserved_key surface
  /// as DioExceptions for the form to map.
  Future<LeaveType> create(Map<String, dynamic> body) async {
    final res = await _client.dio.post('/v1/leave/types', data: body);
    return LeaveType.fromJson(
      (res.data as Map<String, dynamic>)['leave_type'] as Map<String, dynamic>,
    );
  }

  /// PATCH /v1/leave/types/:id with ONLY the changed fields (`key` is immutable — never send it).
  /// Returns (row, quotaAdjustedRows). After effective-dated assignments are migrated,
  /// type values are defaults for new assignments and never rewrite employee history.
  Future<(LeaveType, int)> update(String id, Map<String, dynamic> patch) async {
    final res = await _client.dio.patch('/v1/leave/types/$id', data: patch);
    final d = res.data as Map<String, dynamic>;
    return (
      LeaveType.fromJson(d['leave_type'] as Map<String, dynamic>),
      (d['quota_adjusted_rows'] as num?)?.toInt() ?? 0,
    );
  }

  /// DELETE = soft deactivate (never blocked; existing history/decisions keep working).
  Future<void> deactivate(String id) async {
    await _client.dio.delete('/v1/leave/types/$id');
  }

  Future<void> reactivate(String id) async {
    await _client.dio.patch('/v1/leave/types/$id', data: {'is_active': true});
  }

  /// Irreversible removal for an already-archived, genuinely unused type.
  /// The server rechecks all request/assignment/balance/credit history and may
  /// return 409 if a concurrent or historical reference makes deletion unsafe.
  Future<void> deletePermanently(String id) async {
    await _client.dio.delete('/v1/leave/types/$id/permanent');
  }

  Future<LeaveAssignmentPage> listAssignments(
    String leaveTypeId, {
    String? search,
    int page = 1,
    int limit = 200,
  }) async {
    final res = await _client.dio.get(
      '/v1/leave/types/$leaveTypeId/assignments',
      queryParameters: {
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = data['assignments'] as List? ?? const [];
    final items = raw
        .map((e) => LeaveAssignment.fromJson(e as Map<String, dynamic>))
        .toList();
    return LeaveAssignmentPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  Future<List<LeaveAssignment>> listAllAssignments(
    String leaveTypeId, {
    String? search,
    int maxRecords = 5000,
  }) async {
    final items = <LeaveAssignment>[];
    var page = 1;
    while (items.length < maxRecords) {
      final result = await listAssignments(
        leaveTypeId,
        search: search,
        page: page,
        limit: 200,
      );
      final remaining = maxRecords - items.length;
      items.addAll(result.items.take(remaining));
      if (result.items.isEmpty ||
          items.length >= result.total ||
          result.items.length < result.limit) {
        break;
      }
      page += 1;
    }
    return items;
  }

  Future<int> assignEmployees(
    String leaveTypeId, {
    required List<String> userIds,
    required num entitlementAmount,
    required String effectiveFrom,
    String? effectiveTo,
  }) async {
    final res = await _client.dio.post(
      '/v1/leave/types/$leaveTypeId/assignments',
      data: {
        'user_ids': userIds,
        'entitlement_amount': entitlementAmount,
        'effective_from': effectiveFrom,
        if (effectiveTo != null && effectiveTo.isNotEmpty)
          'effective_to': effectiveTo,
      },
    );
    final data = res.data as Map<String, dynamic>;
    return (data['assigned'] as num?)?.toInt() ?? userIds.length;
  }

  Future<int> endAssignments(
    String leaveTypeId, {
    required List<String> userIds,
    required String effectiveTo,
  }) async {
    final res = await _client.dio.delete(
      '/v1/leave/types/$leaveTypeId/assignments',
      data: {'user_ids': userIds, 'effective_to': effectiveTo},
    );
    final data = res.data as Map<String, dynamic>;
    return (data['ended'] as num?)?.toInt() ?? userIds.length;
  }

  /// Soft-cancel a scheduled assignment that has never become effective.
  /// Started assignments must use [endAssignments] so their history remains intact.
  Future<int> cancelScheduledAssignment(
    String leaveTypeId,
    String assignmentId,
  ) async {
    final res = await _client.dio.delete(
      '/v1/leave/types/$leaveTypeId/assignments/$assignmentId',
    );
    final data = res.data as Map<String, dynamic>;
    return (data['cancelled'] as num?)?.toInt() ?? 0;
  }
}
