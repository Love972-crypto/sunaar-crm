import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/attendance_month.dart';
import '../models/attendance_register.dart';
import '../models/correction.dart';
import '../models/punch_result.dart';
import 'api_client.dart';

/// Attendance punch endpoints (Day 52/53).
///  • `today()`   — GET /v1/attendance/today; the page's load snapshot. NO Idempotency-Key
///    (a read; a key would let the middleware cache a stale status forever).
///  • `punchIn` / `punchOut` — a FRESH Idempotency-Key per call (never reused across in/out,
///    or the server 422s a reused key with a different body). `is_mock_location` is ALWAYS
///    sent (required field, no server default; iOS/web pass false).
class AttendanceApi {
  AttendanceApi(this._client);
  final ApiClient _client;

  static String freshIdempotencyKey(
    String prefix, {
    Random? random,
    DateTime? now,
  }) {
    final nonce = (random ?? Random()).nextInt(0x7fffffff).toRadixString(16);
    return '$prefix-${(now ?? DateTime.now()).microsecondsSinceEpoch}-$nonce';
  }

  /// Human label for a queued OFFLINE attendance action, keyed by the punch
  /// prefix ('pin'/'pout'/'brk'/'end') used across [_punch]. Exposed (static) so
  /// the "N pending" UI and tests share one source — the old inline
  /// `prefix == 'in'` ternary was a dead branch that mislabelled every action.
  static String queueLabelFor(String prefix) =>
      const {
        'pin': 'Punch in',
        'pout': 'Punch out',
        'brk': 'Break',
        'end': 'End day',
      }[prefix] ??
      'Attendance';

  Future<TodayStatus> today() async {
    final res = await _client.dio.get('/v1/attendance/today');
    return TodayStatus.fromJson(res.data as Map<String, dynamic>);
  }

  /// The caller's OWN month history + summary (MyAttendancePage). `month` = 'YYYY-MM'.
  Future<AttendanceMonth> myMonth(String month) async {
    final res = await _client.dio.get(
      '/v1/attendance/me',
      queryParameters: {'month': month},
    );
    return AttendanceMonth.fromJson(res.data as Map<String, dynamic>);
  }

  /// ONE employee's month history + summary, read by an admin/manager from the
  /// Employee 360 Attendance tab (GET /v1/attendance/user/:id). Same shape as `myMonth`
  /// (no lat/lng PII). A manager is server-forced to their own branch (404 otherwise).
  /// `month` = 'YYYY-MM'.
  Future<AttendanceMonth> fetchUserMonth(String userId, String month) async {
    final res = await _client.dio.get(
      '/v1/attendance/user/$userId',
      queryParameters: {'month': month},
    );
    return AttendanceMonth.fromJson(res.data as Map<String, dynamic>);
  }

  /// Legacy branch roster endpoint. branch_id is required for admin/super_admin;
  /// ignored (server-forced) for a manager.
  Future<BranchRoster> branchToday({String? branchId}) async {
    final res = await _client.dio.get(
      '/v1/attendance/branch-today',
      queryParameters: branchId != null ? {'branch_id': branchId} : null,
    );
    return BranchRoster.fromJson(res.data as Map<String, dynamic>);
  }

  // ── Attendance Register / Muster (Phase 2 Day 1/2) ─────────────────────────────
  // The all-team employee×day matrix (GET /v1/attendance/register). `branch_id` is
  // OPTIONAL for admin/super_admin (omitted → every in-scope branch, merged), ignored
  // (server-forced) for a manager. `employee_id` restricts to one user in scope.

  /// The all-team muster matrix for [from]..[to] (YYYY-MM-DD). Mirrors [fetchUserMonth]
  /// (query-param GET). `branch_id`/`employee_id` are sent ONLY when non-null.
  Future<AttendanceRegister> register({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
  }) async {
    final res = await _client.dio.get(
      '/v1/attendance/register',
      queryParameters: {
        'from': from,
        'to': to,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (employeeId != null && employeeId.isNotEmpty)
          'employee_id': employeeId,
      },
    );
    return AttendanceRegister.fromJson(res.data as Map<String, dynamic>);
  }

  /// The muster CSV for the selected range (GET /register/export). Byte-for-byte the
  /// `ResponseType.bytes` path of [exportCorrectionsCsv]; this export is not page-limited.
  Future<Uint8List> exportRegisterCsv({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/attendance/register/export',
      queryParameters: {
        'from': from,
        'to': to,
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (employeeId != null && employeeId.isNotEmpty)
          'employee_id': employeeId,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  /// Batch-upsert muster cells. [adjustments] each = `{user_id, date, status}` where
  /// `status` is a muster code (FD/HD/A/WO/PL/LWP); the server normalises it to the
  /// attendance CHECK domain and ties PL/LWP to the paid/unpaid leave split so a later
  /// recompute sees a genuine pay delta. The reply is a 200 (all applied) or 207
  /// (mixed) `{applied, failed, results[]}` — per-id business failures live in
  /// `results`, never as a thrown 5xx. Plain dio (no Idempotency-Key): each applied id
  /// is a deterministic upsert, so re-Saving the SAME batch changes nothing.
  Future<BulkAdjustResult> bulkAdjust(
    List<AttendanceAdjustment> adjustments,
  ) async {
    final res = await _client.dio.post(
      '/v1/attendance/bulk-adjust',
      data: {
        'adjustments': [for (final a in adjustments) a.toJson()],
      },
    );
    return BulkAdjustResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// Updates one register day's punch-in/out timestamps. Both keys are sent every
  /// time so an admin can intentionally clear either side from the edit drawer.
  Future<void> updateRegisterDay({
    required String userId,
    required String date,
    DateTime? punchInAt,
    DateTime? punchOutAt,
  }) async {
    await _client.dio.patch(
      '/v1/attendance/register/day',
      data: {
        'user_id': userId,
        'date': date,
        'punch_in_at': punchInAt?.toUtc().toIso8601String(),
        'punch_out_at': punchOutAt?.toUtc().toIso8601String(),
      },
    );
  }

  /// Updates an employee's effective-dated shift assignment from [effectiveFrom].
  /// The register resolves shift name/start/end from this history per attendance date.
  Future<void> updateRegisterShift({
    required String userId,
    required String effectiveFrom,
    required String shiftId,
  }) async {
    await _client.dio.patch(
      '/v1/attendance/register/day/shift',
      data: {
        'user_id': userId,
        'effective_from': effectiveFrom,
        'shift_id': shiftId,
      },
    );
  }

  Future<PunchResult> punchIn({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) => _punch(
    '/v1/attendance/punch-in',
    'pin',
    lat,
    lng,
    accuracyM,
    isMock,
    deviceId,
  );

  /// A punch-OUT during the shift does NOT end the day — it puts the employee ON A BREAK
  /// (the accidental-punch-out recovery). The reply's `state` is 'on_break'. Resume with [punchIn].
  Future<PunchResult> punchOut({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) => _punch(
    '/v1/attendance/punch-out',
    'pout',
    lat,
    lng,
    accuracyM,
    isMock,
    deviceId,
  );

  /// The explicit "Take a break" button — deliberately starts a break (state → 'on_break').
  /// Resume with [punchIn] (it detects the open break server-side).
  Future<PunchResult> breakStart({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) => _punch(
    '/v1/attendance/break/start',
    'brk',
    lat,
    lng,
    accuracyM,
    isMock,
    deviceId,
  );

  /// End the working day — the ONLY day-closer (state → 'punched_out'; no re-punch-in after).
  /// Works from 'working' or 'on_break' (an open break is closed first). The UI confirm-guards
  /// this once the shift is over (Vipin's locked overtime rule).
  Future<PunchResult> endDay({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) => _punch(
    '/v1/attendance/end-day',
    'end',
    lat,
    lng,
    accuracyM,
    isMock,
    deviceId,
  );

  Future<PunchResult> _punch(
    String path,
    String prefix,
    double lat,
    double lng,
    double? acc,
    bool isMock,
    String? deviceId,
  ) async {
    // Keep the random bound below 2^31: dart2js compiles `1 << 32` through JS
    // bitwise semantics, which turns it into 0 and makes `Random.nextInt` throw
    // on web before the punch request is even sent.
    final key = freshIdempotencyKey(prefix);
    final res = await _client.dio.post(
      path,
      data: {
        'lat': lat,
        'lng': lng,
        'accuracy_m': ?acc,
        'is_mock_location': isMock,
        if (deviceId != null && deviceId.isNotEmpty) 'device_id': deviceId,
      },
      // D192: a punch is offline-queueable — if the device is offline the request
      // is persisted + replayed on reconnect (the Idempotency-Key dedups a lost-ack
      // replay). The interceptor then ACKs with {queued:true}, surfaced below.
      options: Options(
        headers: {'Idempotency-Key': key},
        extra: {'queueable': true, 'queueLabel': queueLabelFor(prefix)},
      ),
    );
    final data = res.data as Map<String, dynamic>;
    if (data['queued'] == true) return PunchResult.queued();
    return PunchResult.fromJson(data);
  }

  // ── Attendance corrections (Day 58) ────────────────────────────────────────────
  // Plain dio — NO Idempotency-Key (the middleware isn't mounted on correction routes;
  // the DB partial-unique index + the CAS `WHERE final_status=…` are the dedup guards).
  // The UI must disable submit/approve/reject WHILE IN-FLIGHT to stop a double-submit.

  /// Employee files a correction for a past attendance record. Returns the updated
  /// monthly cap ({used, max}) from the 201 body. Times are serialized as UTC ISO-8601
  /// (`.toUtc()` → trailing `Z`) to satisfy the server's `datetime({offset:true})`;
  /// an omitted time is ABSENT from the body (the schema is `.strict()` + `.optional()`).
  ///
  /// Day-5 (Epic B5): `reasonCategory` is REQUIRED (one of [kCorrectionReasonCategories]); the
  /// free-text `reason` is required by the server ONLY when category == 'other' (the UI enforces
  /// the same), so it is sent only when non-empty.
  Future<CorrectionCap> requestCorrection({
    required int attendanceRecordId,
    DateTime? requestedPunchInAt,
    DateTime? requestedPunchOutAt,
    required String reasonCategory,
    String? reason,
  }) async {
    final res = await _client.dio.post(
      '/v1/attendance/correction-request',
      data: {
        'attendance_record_id': attendanceRecordId,
        if (requestedPunchInAt != null)
          'requested_punch_in_at': requestedPunchInAt.toUtc().toIso8601String(),
        if (requestedPunchOutAt != null)
          'requested_punch_out_at': requestedPunchOutAt
              .toUtc()
              .toIso8601String(),
        'reason_category': reasonCategory,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      },
    );
    return CorrectionCap.fromJson(res.data as Map<String, dynamic>);
  }

  /// The employee's OWN corrections + their live cap (GET /corrections/me, one call).
  Future<MyCorrections> myCorrections() async {
    final res = await _client.dio.get('/v1/attendance/corrections/me');
    final data = res.data as Map<String, dynamic>;
    final list = (data['corrections'] as List? ?? const [])
        .map((e) => Correction.fromJson(e as Map<String, dynamic>))
        .toList();
    return MyCorrections(
      corrections: list,
      cap: CorrectionCap.fromJson(
        (data['cap'] as Map<String, dynamic>?) ?? const {'used': 0, 'max': 0},
      ),
    );
  }

  /// The admin/branch queue (GET /corrections). Day-3 (Epic B3): SERVER-paginated —
  /// `page`/`limit` (default 50) and the reply is `{corrections, total, page, limit}` where
  /// `total` is a SEPARATE COUNT(*) (NOT a window-fn), so tab counts + select-all-on-page are
  /// honest on a >500-row tenant. `status` filters one state (the active tab); corrections is
  /// cross-branch for admins so `branchId` is usually omitted (a manager is server-forced
  /// to their own branch regardless). Each row also carries `pattern_week_count` (rolling-7d).
  Future<CorrectionQueuePage> correctionsQueue({
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? from,
    String? to,
    String? reasonCategory,
    String? search,
    // Per-column identity funnels (contains-match, applied server-side).
    String? empCode,
    String? name,
    int page = 1,
    int limit = 50,
  }) async {
    final res = await _client.dio.get(
      '/v1/attendance/corrections',
      queryParameters: {
        'status': ?status,
        if (terminalOnly) 'status_group': 'terminal',
        'branch_id': ?branchId,
        'department_id': ?departmentId,
        'designation_id': ?designationId,
        if (from != null && from.isNotEmpty) 'from': from,
        if (to != null && to.isNotEmpty) 'to': to,
        'reason_category': ?reasonCategory,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (empCode != null && empCode.trim().isNotEmpty)
          'emp_code': empCode.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final items = (data['corrections'] as List? ?? const [])
        .map((e) => Correction.fromJson(e as Map<String, dynamic>))
        .toList();
    final rawTotal = data['total'];
    if (rawTotal is! num ||
        !rawTotal.isFinite ||
        rawTotal < 0 ||
        rawTotal.toDouble() != rawTotal.toInt().toDouble()) {
      throw StateError('unexpected_correction_queue_total');
    }
    return CorrectionQueuePage(items: items, total: rawTotal.toInt());
  }

  /// Complete role/tab/date-scoped option catalogues for the correction queue.
  /// They come from the full matching server scope, never the visible 50 rows.
  Future<CorrectionQueueFilterOptions> correctionQueueFilterOptions({
    String? status,
    bool terminalOnly = false,
    String? from,
    String? to,
  }) async {
    final res = await _client.dio.get(
      '/v1/attendance/corrections/filter-options',
      queryParameters: {
        'status': ?status,
        if (terminalOnly) 'status_group': 'terminal',
        if (from != null && from.isNotEmpty) 'from': from,
        if (to != null && to.isNotEmpty) 'to': to,
      },
    );
    final data = res.data;
    if (data is! Map<String, dynamic>) {
      throw StateError('unexpected_correction_queue_filter_options');
    }
    return CorrectionQueueFilterOptions(
      branches: _correctionFilterOptionMap(data['branches'], 'Branch'),
      departments: _correctionFilterOptionMap(
        data['departments'],
        'Department',
      ),
      designations: _correctionFilterOptionMap(
        data['designations'],
        'Designation',
      ),
    );
  }

  /// Tier-1 (branch) BULK decision (Day 4 / B1). Forwards N pending corrections to the company
  /// tier (approve → branch_approved) or rejects them. `note` is REQUIRED on reject and is
  /// recorded on EVERY rejected row. Returns the 207/200 per-id contract; a raced/terminal id
  /// fails ONLY its own row (`invalid_state`), never the batch.
  Future<CorrectionBulkResult> bulkBranchDecision(
    List<String> ids, {
    required bool approve,
    String? note,
  }) => _bulkDecide(
    '/v1/attendance/corrections/bulk/branch-decision',
    ids,
    approve,
    note,
  );

  /// Tier-2 (company) BULK decision (Day 4 / B2). Approve APPLIES the fix in-txn (irreversible →
  /// applied); reject → company_rejected. admin/super_admin only. Same 207 per-id contract.
  Future<CorrectionBulkResult> bulkCompanyDecision(
    List<String> ids, {
    required bool approve,
    String? note,
  }) => _bulkDecide(
    '/v1/attendance/corrections/bulk/company-decision',
    ids,
    approve,
    note,
  );

  Future<CorrectionBulkResult> _bulkDecide(
    String path,
    List<String> ids,
    bool approve,
    String? note,
  ) async {
    final res = await _client.dio.post(
      path,
      data: {
        'ids': ids,
        'decision': approve ? 'approve' : 'reject',
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
    );
    return CorrectionBulkResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// Full correction report CSV for the selected date range. This endpoint is intentionally
  /// not page-limited, so exports stay complete even if the UI list is later paginated.
  Future<Uint8List> exportCorrectionsCsv({
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    required String from,
    required String to,
    String? reasonCategory,
    String? search,
    // Per-column identity funnels — the export shares the queue's exact predicates.
    String? empCode,
    String? name,
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/attendance/corrections/export',
      queryParameters: {
        'status': ?status,
        if (terminalOnly) 'status_group': 'terminal',
        'branch_id': ?branchId,
        'department_id': ?departmentId,
        'designation_id': ?designationId,
        'from': from,
        'to': to,
        'reason_category': ?reasonCategory,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (empCode != null && empCode.trim().isNotEmpty)
          'emp_code': empCode.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  /// A single correction by id — the detail page + the notification deep-link tap. 404s if
  /// the caller can't see it (an employee may fetch only their own; a manager only theirs).
  Future<Correction> correctionById(String id) async {
    final res = await _client.dio.get('/v1/attendance/corrections/$id');
    return Correction.fromJson(res.data as Map<String, dynamic>);
  }

  /// Tier-1 (branch) decision. Returns the new `final_status`. `note` is REQUIRED on reject.
  Future<String> branchDecision(
    String id, {
    required bool approve,
    String? note,
  }) =>
      _decide('/v1/attendance/corrections/$id/branch-decision', approve, note);

  /// Tier-2 (company) decision. Approve → the backend APPLIES the correction in the same
  /// txn → `applied`. `note` is REQUIRED on reject.
  Future<String> companyDecision(
    String id, {
    required bool approve,
    String? note,
  }) =>
      _decide('/v1/attendance/corrections/$id/company-decision', approve, note);

  Future<String> _decide(String path, bool approve, String? note) async {
    final res = await _client.dio.post(
      path,
      data: {
        'decision': approve ? 'approve' : 'reject',
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
    );
    return ((res.data as Map<String, dynamic>)['final_status'] ?? '')
        .toString();
  }
}

Map<String, String> _correctionFilterOptionMap(Object? raw, String fallback) {
  final options = <String, String>{};
  for (final item in raw as List? ?? const []) {
    if (item is! Map) continue;
    final id = item['id']?.toString().trim() ?? '';
    final name = item['name']?.toString().trim() ?? '';
    if (id.isNotEmpty) options[id] = name.isEmpty ? fallback : name;
  }
  return Map.unmodifiable(options);
}

/// Complete correction-queue filter catalogues for the caller's authoritative
/// role/tab/date scope. These options are independent of the visible page.
class CorrectionQueueFilterOptions {
  const CorrectionQueueFilterOptions({
    required this.branches,
    required this.departments,
    required this.designations,
  });

  static const empty = CorrectionQueueFilterOptions(
    branches: {},
    departments: {},
    designations: {},
  );

  final Map<String, String> branches;
  final Map<String, String> departments;
  final Map<String, String> designations;
}

/// One SERVER page of the corrections queue (Day 3): the rows on this page + the SEPARATE
/// COUNT(*) `total` for the active filter/tab (NOT a window-fn), so the page knows the real
/// tab count and select-all-on-page is honest on a >500-row tenant.
class CorrectionQueuePage {
  const CorrectionQueuePage({required this.items, required this.total});

  final List<Correction> items;
  final int total;
}

/// Per-id outcome of a bulk correction decision (Day 4 / B1·B2 — the 207 partial-result
/// contract). `ok` ids committed; a failed id carries an
/// [error] code (`invalid_state` for a raced/already-decided row, `cannot_decide_own_request`,
/// `forbidden_branch`, …) so the result summary can say "N forwarded, M already decided".
class CorrectionDecisionResult {
  const CorrectionDecisionResult({this.id = '', this.ok = false, this.error});

  final String id;
  final bool ok;
  final String? error;

  factory CorrectionDecisionResult.fromJson(Map<String, dynamic> j) =>
      CorrectionDecisionResult(
        id: (j['id'] ?? '').toString(),
        ok: j['ok'] == true,
        error: j['error']?.toString(),
      );
}

/// The bulk-decision reply: how many ids committed [ok] / [failed] + the per-id [results].
/// Defensive parse — a missing field is a visible zero/empty, never a throw.
class CorrectionBulkResult {
  const CorrectionBulkResult({
    this.ok = 0,
    this.failed = 0,
    this.results = const [],
  });

  final int ok;
  final int failed;
  final List<CorrectionDecisionResult> results;

  bool get allOk => failed == 0;

  /// How many failures were "already decided" (a raced/terminal row) vs other errors —
  /// drives the human result summary ("6 forwarded, 1 already decided").
  int get alreadyDecided =>
      results.where((r) => !r.ok && r.error == 'invalid_state').length;

  factory CorrectionBulkResult.fromJson(Map<String, dynamic> j) =>
      CorrectionBulkResult(
        ok: (j['ok'] as num?)?.toInt() ?? 0,
        failed: (j['failed'] as num?)?.toInt() ?? 0,
        results: ((j['results'] as List?) ?? const [])
            .map(
              (e) =>
                  CorrectionDecisionResult.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
      );
}

/// One cell edit in a bulk-adjust Save: a (user, day) → muster status. `status` is the
/// muster code the grid renders (FD/HD/A/WO/PL/LWP); the backend maps it to the
/// attendance CHECK domain + the paid/unpaid leave split.
class AttendanceAdjustment {
  const AttendanceAdjustment({
    required this.userId,
    required this.date,
    required this.status,
  });

  final String userId;
  final String date; // 'YYYY-MM-DD'
  final String status; // FD|HD|A|WO|PL|LWP

  Map<String, dynamic> toJson() => {
    'user_id': userId,
    'date': date,
    'status': status,
  };
}

/// Per-id outcome of a bulk-adjust row (the 207 partial-result contract). `ok` ids
/// committed; a failed id carries an [error] code (invalid_status / user_not_found /
/// out_of_scope / invalid_date) so the page can flag exactly which cells were rejected.
class AttendanceAdjustmentResult {
  const AttendanceAdjustmentResult({
    this.userId = '',
    this.date = '',
    this.ok = false,
    this.error,
  });

  final String userId;
  final String date;
  final bool ok;
  final String? error;

  factory AttendanceAdjustmentResult.fromJson(Map<String, dynamic> j) =>
      AttendanceAdjustmentResult(
        userId: (j['user_id'] ?? '').toString(),
        date: (j['date'] ?? '').toString(),
        ok: j['ok'] == true,
        error: j['error']?.toString(),
      );
}

/// The bulk-adjust reply: how many cells [applied] / [failed] plus the per-id
/// [results]. Defensive parse — a missing field is a visible zero/empty, never a throw.
class BulkAdjustResult {
  const BulkAdjustResult({
    this.applied = 0,
    this.failed = 0,
    this.results = const [],
  });

  final int applied;
  final int failed;
  final List<AttendanceAdjustmentResult> results;

  bool get allOk => failed == 0;

  factory BulkAdjustResult.fromJson(Map<String, dynamic> j) => BulkAdjustResult(
    applied: (j['applied'] as num?)?.toInt() ?? 0,
    failed: (j['failed'] as num?)?.toInt() ?? 0,
    results: ((j['results'] as List?) ?? const [])
        .map(
          (e) => AttendanceAdjustmentResult.fromJson(e as Map<String, dynamic>),
        )
        .toList(),
  );
}
