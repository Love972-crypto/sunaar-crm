import '../models/fnf_settlement.dart';
import 'api_client.dart';

String _ymd(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

/// One page of `GET /v1/fnf` — settlements + paging meta (the backend `{ data, page, limit, total }`
/// envelope). Used by the FnF list surface for footer pagination.
class FnfPage {
  const FnfPage({
    required this.data,
    required this.page,
    required this.limit,
    required this.total,
  });

  final List<FnfSettlement> data;
  final int page;
  final int limit;
  final int total;
}

/// Typed wrapper over the Full-&-Final settlement endpoints (src/routes/fnf.js, Phase 4 Day 8 · R15).
///
/// FnF is its OWN immutable artifact with a draft → finalized → paid lifecycle (definalize undoes
/// finalize; a PAID settlement is IRREVERSIBLE and is the ONLY hop that accelerates the Day-7 loan
/// ledger). WRITES (create/recompute/finalize/definalize/pay) are admin-tier; READS (list/get) are
/// manager-tier — the backend enforces the tier + RLS + branch scope; this client only shapes
/// requests/responses. Money is read STRAIGHT from the frozen `dues`/`recoveries` JSONB + `net_settled`
/// (never a client recompute), so a finalized FnF displays its frozen figures (FINALIZE-IMMUTABILITY).
///
/// Until the owner applies the Day-7 + Day-8 migrations BY HAND every handler returns 503
/// `not_migrated`; callers map that to a friendly "ask your admin to run the migration" state.
class FnfApi {
  FnfApi(this._client);
  final ApiClient _client;

  static FnfSettlement _one(Map<String, dynamic> data) =>
      FnfSettlement.fromJson(data['fnf'] as Map<String, dynamic>);

  /// `POST /v1/fnf` — create a DRAFT settlement for [userId] with exit date [lastWorkingDay]
  /// (YYYY-MM-DD). [sourceRunId] optionally pins the finalized run line the earned salary comes from
  /// (else the backend picks the most recent finalized/paid line); [noticeRecovery] seeds the
  /// notice-period shortfall. Returns the new draft with EMPTY breakups (no compute yet — the caller
  /// follows up with [recompute]). A second OPEN settlement for the same employee → 409
  /// `open_settlement_exists` (the partial-unique index). An employee out of the caller's branch scope
  /// → 404 `employee_not_found`.
  Future<FnfSettlement> create({
    required String userId,
    required String lastWorkingDay,
    String? sourceRunId,
    num? noticeRecovery,
  }) async {
    final res = await _client.dio.post(
      '/v1/fnf',
      data: {
        'user_id': userId,
        'last_working_day': lastWorkingDay,
        if (sourceRunId != null && sourceRunId.isNotEmpty)
          'source_run_id': sourceRunId,
        'notice_recovery': ?noticeRecovery,
      },
    );
    return _one(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/fnf/:id/recompute` — (re)resolve EVERY input (the source run line, encashable leave
  /// balances, outstanding loans/arrears, PT slabs) and compute all six lines. IDEMPOTENT while draft
  /// (two recomputes → byte-identical breakups). [noticeRecovery] / [sourceRunId] optionally override
  /// the stored values for this compute. Forbidden on a finalized/paid settlement → 409 `fnf_locked`;
  /// no finalized run line for the employee → 409 `no_finalized_run_line`.
  Future<FnfSettlement> recompute(
    String id, {
    num? noticeRecovery,
    String? sourceRunId,
  }) async {
    final res = await _client.dio.post(
      '/v1/fnf/$id/recompute',
      data: {
        'notice_recovery': ?noticeRecovery,
        if (sourceRunId != null && sourceRunId.isNotEmpty)
          'source_run_id': sourceRunId,
      },
    );
    return _one(res.data as Map<String, dynamic>);
  }

  /// `GET /v1/fnf` — list settlements (newest first), optionally filtered by [status]
  /// ('draft' | 'finalized' | 'paid'). Returns the parsed list (drops the paging meta — use
  /// [listPaged] when `total` is needed for footer pagination). A manager sees only their own
  /// branch's employees' settlements (server-scoped).
  Future<List<FnfSettlement>> list({
    String? status,
    String? search,
    DateTime? lastWorkingFrom,
    DateTime? lastWorkingTo,
    int page = 1,
    int limit = 100,
  }) async {
    final query = search?.trim() ?? '';
    final res = await _client.dio.get(
      '/v1/fnf',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (query.isNotEmpty) 'q': query,
        if (lastWorkingFrom != null) 'last_working_from': _ymd(lastWorkingFrom),
        if (lastWorkingTo != null) 'last_working_to': _ymd(lastWorkingTo),
        'page': page,
        'limit': limit,
      },
    );
    final raw =
        ((res.data as Map<String, dynamic>)['data'] as List?) ?? const [];
    return raw
        .map((e) => FnfSettlement.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `GET /v1/fnf` — the full paged envelope (when the caller needs `total` for footer pagination).
  Future<FnfPage> listPaged({
    String? status,
    String? search,
    // Per-column identity funnels (contains-match, applied server-side).
    String? empCode,
    String? name,
    DateTime? lastWorkingFrom,
    DateTime? lastWorkingTo,
    int page = 1,
    int limit = 100,
  }) async {
    final query = search?.trim() ?? '';
    final res = await _client.dio.get(
      '/v1/fnf',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (query.isNotEmpty) 'q': query,
        if (empCode != null && empCode.trim().isNotEmpty)
          'emp_code': empCode.trim(),
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        if (lastWorkingFrom != null) 'last_working_from': _ymd(lastWorkingFrom),
        if (lastWorkingTo != null) 'last_working_to': _ymd(lastWorkingTo),
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final rows = ((data['data'] as List?) ?? const [])
        .map((e) => FnfSettlement.fromJson(e as Map<String, dynamic>))
        .toList();
    final rawTotal = data['total'];
    if (rawTotal is! num || rawTotal < 0) {
      throw StateError('unexpected_fnf_total');
    }
    return FnfPage(
      data: rows,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: rawTotal.toInt(),
    );
  }

  /// `GET /v1/fnf/:id` — one settlement. Post-finalize this is a FROZEN read (the frozen JSONB +
  /// net_settled off the row, never a recompute), so a loan/leave change after finalize cannot move a
  /// finalized settlement here.
  Future<FnfSettlement> get(String id) async {
    final res = await _client.dio.get('/v1/fnf/$id');
    return _one(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/fnf/:id/finalize` — draft → finalized + finalized_by/at; the dues/recoveries snapshot is
  /// FROZEN. A never-recomputed draft (empty dues) → 409 `recompute_required`; an already-finalized
  /// settlement → 409 `already_finalized`; a paid settlement → 409 `fnf_locked`.
  Future<FnfSettlement> finalize(String id) async {
    final res = await _client.dio.post('/v1/fnf/$id/finalize');
    return _one(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/fnf/:id/definalize` — finalized → draft (reopens for recompute). A draft → 409
  /// `not_finalized`; a PAID settlement → 409 `already_paid` (Pay is irreversible).
  Future<FnfSettlement> definalize(String id) async {
    final res = await _client.dio.post('/v1/fnf/$id/definalize');
    return _one(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/fnf/:id/pay` — finalized → paid + paid_by/at and ACCELERATE the full outstanding loan via
  /// the Day-7 ledger (the one irreversible hop). IRREVERSIBLE. A draft → 409 `not_finalized`; an
  /// already-paid settlement → 409 `already_paid`.
  Future<FnfSettlement> pay(String id) async {
    final res = await _client.dio.post('/v1/fnf/$id/pay');
    return _one(res.data as Map<String, dynamic>);
  }
}
