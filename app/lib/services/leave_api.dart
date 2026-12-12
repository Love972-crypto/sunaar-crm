import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/leave_balance.dart';
import '../models/leave_request.dart';
import '../widgets/paged_list_view.dart';
import 'api_client.dart';

class LeaveRequestFilterOptions {
  const LeaveRequestFilterOptions({
    required this.branches,
    required this.departments,
    required this.designations,
    required this.leaveTypes,
  });

  static const empty = LeaveRequestFilterOptions(
    branches: {},
    departments: {},
    designations: {},
    leaveTypes: {},
  );

  final Map<String, String> branches;
  final Map<String, String> departments;
  final Map<String, String> designations;
  final Map<String, String> leaveTypes;
}

Map<String, String> _leaveFilterOptionMap(dynamic raw, String fallback) {
  final options = <String, String>{};
  for (final item in raw as List? ?? const []) {
    if (item is! Map) continue;
    final id = item['id']?.toString().trim() ?? '';
    final name = item['name']?.toString().trim() ?? '';
    if (id.isNotEmpty) options[id] = name.isEmpty ? fallback : name;
  }
  return Map.unmodifiable(options);
}

/// Leave endpoints (Day 63) on /v1/leave — the backend shipped + tested Day 62.
///
///  • [submitRequest] carries a FRESH `Idempotency-Key` per tap (network-retry dedup — NOT the
///    double-tap guard, which is the dialog's `_submitting` button gate). A reused key with a
///    different body would 422.
///  • [decide] / [cancel] send NO key — the server's CAS (`WHERE status='pending'`) is the gate;
///    a replay correctly returns 409 invalid_state.
class LeaveApi {
  LeaveApi(this._client);
  final ApiClient _client;

  static String _freshKey(String prefix) {
    final nonce = Random().nextInt(0x7fffffff).toRadixString(16);
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}-$nonce';
  }

  /// POST /requests → the authoritative {id, status, total_days} (server-computed working days).
  Future<LeaveSubmitResult> submitRequest({
    required String leaveTypeId,
    required String fromDate,
    required String toDate,
    bool isHalfDay = false,
    String? halfDaySession,
    String? reason,
  }) async {
    final res = await _client.dio.post(
      '/v1/leave/requests',
      data: {
        'leave_type_id': leaveTypeId,
        'from_date': fromDate,
        'to_date': toDate,
        'is_half_day': isHalfDay,
        if (isHalfDay && halfDaySession != null)
          'half_day_session': halfDaySession,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      },
      options: Options(headers: {'Idempotency-Key': _freshKey('lr')}),
    );
    final d = res.data as Map<String, dynamic>;
    return LeaveSubmitResult(
      id: d['id'].toString(),
      status: (d['status'] ?? 'pending').toString(),
      totalDays: leaveNum(d['total_days']),
    );
  }

  /// GET /requests?status= → the role-scoped list. The SAME endpoint serves an employee's own
  /// history and a manager's queue; the server scopes by role (and ORs in own rows for managers).
  Future<List<LeaveRequest>> myRequests({
    String? status,
    String? branchId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
  }) async {
    final res = await _client.dio.get(
      '/v1/leave/requests',
      queryParameters: {
        'status': ?status,
        'branch_id': ?branchId,
        'from': ?from,
        'to': ?to,
        'leave_type_id': ?leaveTypeId,
        if (isHalfDay != null) 'is_half_day': isHalfDay.toString(),
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    final d = res.data as Map<String, dynamic>;
    return (d['requests'] as List? ?? const [])
        .map((e) => LeaveRequest.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Employee history over the endpoint's existing page/limit contract.
  /// This intentionally omits `exclude_self=true`, unlike [queue], so a
  /// regular employee receives their own requests. The server already returns
  /// a separate total; this is only a typed client wrapper around that shape.
  Future<PagedResult<LeaveRequest>> myRequestsPage({
    required int page,
    required int limit,
    String? status,
    String? branchId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
  }) async {
    final res = await _client.dio.get(
      '/v1/leave/requests',
      queryParameters: {
        'page': page,
        'limit': limit,
        'status': ?status,
        'branch_id': ?branchId,
        'from': ?from,
        'to': ?to,
        'leave_type_id': ?leaveTypeId,
        if (isHalfDay != null) 'is_half_day': isHalfDay.toString(),
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    final d = res.data as Map<String, dynamic>;
    final items = (d['requests'] as List? ?? const [])
        .map((e) => LeaveRequest.fromJson(e as Map<String, dynamic>))
        .toList();
    final rawTotal = d['total'];
    if (rawTotal is! num || rawTotal < 0) {
      throw StateError('unexpected_leave_queue_total');
    }
    return PagedResult<LeaveRequest>(items, rawTotal.toInt());
  }

  /// Server-paginated approval queue. `exclude_self=true` keeps each returned
  /// row actionable for the current approver. The response total is the
  /// endpoint's separate COUNT over the same role/search/date/status scope.
  Future<PagedResult<LeaveRequest>> queue({
    required int page,
    required int limit,
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
    // Per-column identity funnels (contains-match, applied server-side).
    String? empCode,
    String? name,
  }) async {
    final res = await _client.dio.get(
      '/v1/leave/requests',
      queryParameters: {
        'page': page,
        'limit': limit,
        'exclude_self': true,
        'status': ?status,
        if (terminalOnly) 'status_group': 'terminal',
        'branch_id': ?branchId,
        'department_id': ?departmentId,
        'designation_id': ?designationId,
        'from': ?from,
        'to': ?to,
        'leave_type_id': ?leaveTypeId,
        if (isHalfDay != null) 'is_half_day': isHalfDay.toString(),
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (empCode != null && empCode.trim().isNotEmpty)
          'emp_code': empCode.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      },
    );
    final d = res.data as Map<String, dynamic>;
    final items = (d['requests'] as List? ?? const [])
        .map((e) => LeaveRequest.fromJson(e as Map<String, dynamic>))
        .toList();
    final rawTotal = d['total'];
    if (rawTotal is! num || rawTotal < 0) {
      throw StateError('unexpected_leave_queue_total');
    }
    return PagedResult<LeaveRequest>(items, rawTotal.toInt());
  }

  /// GET /requests?user_id= → ONE employee's requests (Day 4 → Day-3 backend). Admin/manager only;
  /// the server branch-guards the target (bm out-of-branch → 404). Same `{requests:[…]}` shape as
  /// [myRequests], so it parses identically — this is the Leave-tab feed for a colleague's history.
  Future<List<LeaveRequest>> requestsForUser(String userId) async {
    final res = await _client.dio.get(
      '/v1/leave/requests',
      queryParameters: {'user_id': userId},
    );
    final d = res.data as Map<String, dynamic>;
    return (d['requests'] as List? ?? const [])
        .map((e) => LeaveRequest.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<Uint8List> exportLeaveRequestsCsv({
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
    // Per-column identity funnels — the export shares the queue's exact predicates.
    String? empCode,
    String? name,
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/leave/requests/export',
      queryParameters: {
        'exclude_self': true,
        'status': ?status,
        if (terminalOnly) 'status_group': 'terminal',
        'branch_id': ?branchId,
        'department_id': ?departmentId,
        'designation_id': ?designationId,
        'from': ?from,
        'to': ?to,
        'leave_type_id': ?leaveTypeId,
        if (isHalfDay != null) 'is_half_day': isHalfDay.toString(),
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (empCode != null && empCode.trim().isNotEmpty)
          'emp_code': empCode.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  /// Complete filter catalogue for the caller's visible request history. Unlike
  /// values derived from a loaded page, this remains correct when the first 50
  /// rows do not contain every leave type.
  Future<Map<String, String>> requestFilterOptions({
    String? from,
    String? to,
  }) async {
    final res = await _client.dio.get(
      '/v1/leave/requests/filter-options',
      queryParameters: {'from': ?from, 'to': ?to},
    );
    final data = res.data as Map<String, dynamic>;
    return _leaveFilterOptionMap(data['leave_types'], 'Leave');
  }

  /// Complete approval-queue registry catalogues for the caller's role, active
  /// workflow tab, date range, and self-exclusion scope. These are never
  /// derived from the currently loaded 50-row page.
  Future<LeaveRequestFilterOptions> approvalFilterOptions({
    String? status,
    bool terminalOnly = false,
    bool excludeSelf = true,
    String? from,
    String? to,
  }) async {
    final res = await _client.dio.get(
      '/v1/leave/requests/filter-options',
      queryParameters: {
        'status': ?status,
        if (terminalOnly) 'status_group': 'terminal',
        'exclude_self': excludeSelf.toString(),
        'from': ?from,
        'to': ?to,
      },
    );
    final data = res.data as Map<String, dynamic>;
    return LeaveRequestFilterOptions(
      branches: _leaveFilterOptionMap(data['branches'], 'Branch'),
      departments: _leaveFilterOptionMap(data['departments'], 'Department'),
      designations: _leaveFilterOptionMap(data['designations'], 'Designation'),
      leaveTypes: _leaveFilterOptionMap(data['leave_types'], 'Leave'),
    );
  }

  /// GET /requests/:id → a single request (the detail / deep-link target). 404 if not visible.
  Future<LeaveRequest> requestById(String id) async {
    final res = await _client.dio.get('/v1/leave/requests/$id');
    return LeaveRequest.fromJson(res.data as Map<String, dynamic>);
  }

  /// GET /balance → the caller's per-type balances for the current FY.
  Future<List<LeaveBalance>> balance() async {
    final res = await _client.dio.get('/v1/leave/balance');
    final d = res.data as Map<String, dynamic>;
    return (d['balances'] as List? ?? const [])
        .map((e) => LeaveBalance.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// GET /balance/user/:id → ONE employee's per-type balances for the current FY (Day 4 → Day-3
  /// backend). Admin/manager only; the server branch-guards the target (bm out-of-branch → 404).
  /// Mirrors [balance] EXACTLY (same `{balances:[…]}` shape, same read-only projection) but bound to
  /// :id instead of the caller — the Leave tab's balance feed for a colleague.
  Future<List<LeaveBalance>> balanceForUser(String userId) async {
    final res = await _client.dio.get('/v1/leave/balance/user/$userId');
    final d = res.data as Map<String, dynamic>;
    return (d['balances'] as List? ?? const [])
        .map((e) => LeaveBalance.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// GET /balance/summary → the ADMIN report (Day 65): every active employee × type for the
  /// current FY. admin/super_admin are tenant-wide (optional [branchId]); a manager is
  /// SERVER-force-scoped to their own branch (a `branch_id` they pass is ignored, and a manager
  /// with no branch gets 400 `no_branch_assigned` — surfaced to the page as an empty/notice state).
  Future<LeaveBalanceSummary> balanceSummary({
    String? branchId,
    String? fyStart,
  }) async {
    final res = await _client.dio.get(
      '/v1/leave/balance/summary',
      queryParameters: {'branch_id': ?branchId, 'fy_start': ?fyStart},
    );
    return LeaveBalanceSummary.fromJson(res.data as Map<String, dynamic>);
  }

  /// POST /requests/:id/decide → the new status. `note` is REQUIRED on reject (server 400s without).
  Future<String> decide(
    String id, {
    required bool approve,
    String? note,
  }) async {
    final res = await _client.dio.post(
      '/v1/leave/requests/$id/decide',
      data: {
        'decision': approve ? 'approve' : 'reject',
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
    );
    return ((res.data as Map<String, dynamic>)['status'] ?? '').toString();
  }

  /// POST /v1/leave/bulk/decide (Phase-4 Day-4 · B1/B2) — bulk approve/reject for the queue,
  /// single-tier + terminal (no tier ambiguity, unlike corrections). Mirrors the proven 207 contract:
  /// the body is `{ids, decision, note?}`; the server runs the SAME per-id guards as the single
  /// /decide (SoD `cannot_approve_own_request`, role/branch/reporting authz, CAS pending→approved/
  /// rejected, balance re-validate on approve) each in its own SAVEPOINT, returning
  /// `{ok, failed, results:[{id, ok, status?, error?}]}` — 207 when any id failed its own row, 200
  /// when all succeeded, NEVER 5xx for a per-id business failure. A bulk REJECT REQUIRES [note] (the
  /// single batch note is recorded as `rejected_reason` on every rejected row); the server 400s
  /// `note_required_on_reject` if it's missing, so the caller collects it up front via showAppConfirm.
  Future<LeaveBulkResult> bulkDecide({
    required List<String> ids,
    required bool approve,
    String? note,
  }) async {
    final res = await _client.dio.post(
      '/v1/leave/bulk/decide',
      data: {
        'ids': ids,
        'decision': approve ? 'approve' : 'reject',
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
    );
    return LeaveBulkResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// POST /requests/:id/cancel (own request) → the new status (pending→withdrawn | approved→cancelled).
  Future<String> cancel(String id) async {
    final res = await _client.dio.post('/v1/leave/requests/$id/cancel');
    return ((res.data as Map<String, dynamic>)['status'] ?? '').toString();
  }
}

class LeaveSubmitResult {
  const LeaveSubmitResult({
    required this.id,
    required this.status,
    required this.totalDays,
  });
  final String id;
  final String status;
  final double totalDays;
}

/// The parsed `POST /v1/leave/bulk/decide` body (Day 4). [ok]/[failed] are the server's tallies and
/// [rows] is the per-id outcome, so the page can show a result SUMMARY ("6 approved, 1 already
/// decided") instead of a single snackbar. The server never 5xxs a per-id business failure, so a
/// mixed batch resolves here (207) with the failures itemised in [rows], not thrown.
class LeaveBulkResult {
  const LeaveBulkResult({
    required this.ok,
    required this.failed,
    required this.rows,
  });

  final int ok;
  final int failed;
  final List<LeaveBulkRow> rows;

  factory LeaveBulkResult.fromJson(Map<String, dynamic> j) {
    final rows = (j['results'] as List? ?? const [])
        .map((e) => LeaveBulkRow.fromJson(e as Map<String, dynamic>))
        .toList();
    int asInt(dynamic v, int fallback) =>
        v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? fallback;
    return LeaveBulkResult(
      ok: asInt(j['ok'], rows.where((r) => r.ok).length),
      failed: asInt(j['failed'], rows.where((r) => !r.ok).length),
      rows: rows,
    );
  }
}

/// One per-id row of a [LeaveBulkResult]. [ok] true → [status] is the new status; [ok] false →
/// [error] is the per-id business code (`cannot_approve_own_request`, `invalid_state`,
/// `insufficient_balance`, `request_not_found`, …).
class LeaveBulkRow {
  const LeaveBulkRow({
    required this.id,
    required this.ok,
    this.status,
    this.error,
  });

  final String id;
  final bool ok;
  final String? status;
  final String? error;

  factory LeaveBulkRow.fromJson(Map<String, dynamic> j) => LeaveBulkRow(
    id: (j['id'] ?? '').toString(),
    ok: j['ok'] == true,
    status: j['status']?.toString(),
    error: j['error']?.toString(),
  );
}

/// The GET /v1/leave/balance/summary response (Day 65): the FY anchor + one [LeaveBalanceRow]
/// per (employee, leave-type) for every active employee in scope.
class LeaveBalanceSummary {
  const LeaveBalanceSummary({required this.fyStart, required this.rows});
  final String fyStart; // YYYY-MM-DD (the FY's first day)
  final List<LeaveBalanceRow> rows;

  factory LeaveBalanceSummary.fromJson(Map<String, dynamic> j) =>
      LeaveBalanceSummary(
        fyStart: (j['fy_start_date'] ?? '').toString(),
        rows: (j['rows'] as List? ?? const [])
            .map((e) => LeaveBalanceRow.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

/// One employee × leave-type balance row in the admin summary. `accrued/used/available/
/// pending_days` are NUMERIC → node-pg serialises them as STRINGS, so they're parsed via
/// [leaveNum] (a bare cast would turn a 0.5 half-day into 0).
class LeaveBalanceRow {
  const LeaveBalanceRow({
    required this.userId,
    required this.employeeName,
    this.employeeCode,
    this.branchName,
    required this.leaveTypeKey,
    required this.leaveTypeName,
    required this.accrualPattern,
    this.genderRestriction,
    required this.accrued,
    required this.used,
    required this.available,
    required this.pendingDays,
    this.isPaid = true,
    this.accrualEveryNPresentDays,
  });

  final String userId;
  final String employeeName;
  final String? employeeCode;
  final String? branchName;
  final String leaveTypeKey; // EL/CL/SL/ML/PtL/UL
  final String leaveTypeName;
  final String accrualPattern; // monthly | annual | on_join | per_present_days
  final String? genderRestriction; // 'female' | 'male' | null
  final double accrued;
  final double used;
  final double available;
  final double pendingDays;

  /// false ⇒ unpaid (LWP): no balance cap — `available` can go negative and is not a
  /// meaningful countdown; the report shows "No limit" instead (mirrors LeaveBalanceChip).
  final bool isPaid;

  /// Earned-mode divisor (per_present_days): every N present-day-credits earn 1 leave.
  final int? accrualEveryNPresentDays;

  /// ML/PtL: rendered muted (the type unlocks per-employee once gender is recorded).
  bool get isGenderRestricted => genderRestriction != null;

  bool get isEarned => accrualPattern == 'per_present_days';

  factory LeaveBalanceRow.fromJson(Map<String, dynamic> j) => LeaveBalanceRow(
    userId: (j['user_id'] ?? '').toString(),
    employeeName: (j['employee_name'] ?? '').toString(),
    employeeCode: j['employee_code']?.toString(),
    branchName: j['branch_name']?.toString(),
    leaveTypeKey: (j['leave_type_key'] ?? '').toString(),
    leaveTypeName: (j['leave_type_name'] ?? j['leave_type_key'] ?? 'Leave')
        .toString(),
    accrualPattern: (j['accrual_pattern'] ?? 'annual').toString(),
    genderRestriction: j['gender_restriction']?.toString(),
    accrued: leaveNum(j['accrued']),
    used: leaveNum(j['used']),
    available: leaveNum(j['available']),
    pendingDays: leaveNum(j['pending_days']),
    isPaid: j['is_paid'] != false, // absent (older server) → paid
    accrualEveryNPresentDays: (j['accrual_every_n_present_days'] as num?)
        ?.toInt(),
  );
}
