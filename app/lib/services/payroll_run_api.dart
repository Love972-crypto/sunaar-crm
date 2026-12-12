import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/payroll_run.dart';
import '../models/payroll_run_line.dart';
import 'api_client.dart';

String _ymd(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

/// A fetched/mutated run + its lines — the common `{ run, lines }` response shape returned by
/// GET /:id, finalize, definalize, pay, and create (lines == [] on a fresh draft). Recompute
/// returns the same plus a top-level `totals`/`excluded`, but both are already carried on
/// `run.totals`, so this one holder covers every endpoint.
class PayrollRunDetail {
  const PayrollRunDetail({required this.run, this.lines = const []});

  final PayrollRun run;
  final List<PayrollRunLine> lines;

  /// Convenience: the employees skipped from this run (no salary / no group), off `run.totals`.
  List<ExcludedEmployee> get excluded => run.totals.excluded;
}

/// Typed wrapper over the Payroll RUN engine endpoints (src/routes/payrollRuns.js, Phase 3 Day 5).
///
/// The run lifecycle is draft → finalized → paid (definalize undoes finalize; a PAID run is
/// IRREVERSIBLE). WRITES (create/recompute/finalize/definalize/pay) are admin-tier; READS
/// (list/get) are manager-tier — the backend enforces the tier + RLS; this client only shapes
/// requests/responses. Money is read STRAIGHT from the persisted line columns + snapshot
/// (never a client recompute), so a finalized run displays its frozen numbers (D5.4/L-IMMUT-1).
class PayrollRunApi {
  PayrollRunApi(this._client);
  final ApiClient _client;

  static PayrollRunDetail _detail(Map<String, dynamic> data) =>
      PayrollRunDetail(
        run: PayrollRun.fromJson(data['run'] as Map<String, dynamic>),
        lines: ((data['lines'] as List?) ?? const [])
            .map((e) => PayrollRunLine.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  /// `POST /v1/payroll-runs` — create a DRAFT run for [periodStart]..[periodEnd] (YYYY-MM-DD).
  /// [branchId] null/omitted = whole-tenant ALL-BRANCH run (a manager is server-forced to
  /// their own branch regardless). Returns the new run with `lines == []` (no compute yet — the
  /// caller follows up with [recompute]). A duplicate open run for the window → 409
  /// `run_exists_for_period` (the Day-1 partial-unique indexes, incl. the NULL-branch case).
  Future<PayrollRunDetail> createRun({
    required String periodStart,
    required String periodEnd,
    String? branchId,
    String? groupId,
    String? type,
  }) async {
    final res = await _client.dio.post(
      '/v1/payroll-runs',
      data: {
        'period_start': periodStart,
        'period_end': periodEnd,
        // Sent only when non-empty; omitting branch_id is the explicit ALL-BRANCH signal.
        if (branchId != null && branchId.isNotEmpty) 'branch_id': branchId,
        if (groupId != null && groupId.isNotEmpty) 'group_id': groupId,
        if (type != null && type.trim().isNotEmpty) 'type': type.trim(),
      },
    );
    return _detail(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/payroll-runs/:id/recompute` — (re)resolve in-scope employees and compute every
  /// line. IDEMPOTENT while draft (two recomputes → byte-identical lines). Stored per-line
  /// overrides survive (D5.2). Forbidden on a finalized/paid run → 409 `run_locked`. The returned
  /// run carries the refreshed `totals` (count + sum net payable + the `excluded[]` list).
  Future<PayrollRunDetail> recompute(String id) async {
    final res = await _client.dio.post('/v1/payroll-runs/$id/recompute');
    return _detail(res.data as Map<String, dynamic>);
  }

  /// `GET /v1/payroll-runs` — list runs (newest period first), optionally filtered by [status],
  /// period-start range, payroll [module], and visible [groupScope]. Returns the exact
  /// `{ data, page, limit, total }` envelope; this helper returns its parsed run list.
  Future<List<PayrollRun>> list({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async {
    final res = await _client.dio.get(
      '/v1/payroll-runs',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (periodStartFrom != null) 'period_start_from': _ymd(periodStartFrom),
        if (periodStartTo != null) 'period_start_to': _ymd(periodStartTo),
        if (module != null && module.isNotEmpty) 'module': module,
        if (groupScope != null && groupScope.isNotEmpty)
          'group_scope': groupScope,
        'page': page,
        'limit': limit,
      },
    );
    final raw =
        ((res.data as Map<String, dynamic>)['data'] as List?) ?? const [];
    return raw
        .map((e) => PayrollRun.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `GET /v1/payroll-runs` — the full paged envelope (when the caller needs `total` for footer
  /// pagination). Mirrors [list] but preserves the page/limit/total metadata (D6.1).
  Future<({List<PayrollRun> data, int page, int limit, int total})> listPaged({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async {
    final res = await _client.dio.get(
      '/v1/payroll-runs',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (periodStartFrom != null) 'period_start_from': _ymd(periodStartFrom),
        if (periodStartTo != null) 'period_start_to': _ymd(periodStartTo),
        if (module != null && module.isNotEmpty) 'module': module,
        if (groupScope != null && groupScope.isNotEmpty)
          'group_scope': groupScope,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final rows = ((data['data'] as List?) ?? const [])
        .map((e) => PayrollRun.fromJson(e as Map<String, dynamic>))
        .toList();
    final rawTotal = data['total'];
    if (rawTotal is! num ||
        rawTotal < 0 ||
        !rawTotal.isFinite ||
        rawTotal != rawTotal.toInt()) {
      throw StateError('unexpected_payroll_run_total');
    }
    return (
      data: rows,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: rawTotal.toInt(),
    );
  }

  /// `GET /v1/payroll-runs/:id` — one run + its lines. Post-finalize this is a FROZEN read
  /// (persisted columns + snapshot only, never a recompute), so a group edited after finalize
  /// cannot change a finalized line here (D5.4).
  Future<PayrollRunDetail> get(String id) async {
    final res = await _client.dio.get('/v1/payroll-runs/$id');
    return _detail(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/payroll-runs/:id/finalize` — draft → finalized + finalized_by/at; the per-line
  /// snapshot is FROZEN. A draft that was never recomputed → 409 `recompute_required`; an already
  /// finalized run → 409 `already_finalized`; a paid run → 409 `run_locked`.
  Future<PayrollRunDetail> finalize(String id) async {
    final res = await _client.dio.post('/v1/payroll-runs/$id/finalize');
    return _detail(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/payroll-runs/:id/definalize` — finalized → draft (reopens for recompute). A draft
  /// → 409 `not_finalized`; a PAID run → 409 `already_paid` (Pay is irreversible).
  Future<PayrollRunDetail> definalize(String id) async {
    final res = await _client.dio.post('/v1/payroll-runs/$id/definalize');
    return _detail(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/payroll-runs/:id/pay` — finalized → paid + paid_by/at. IRREVERSIBLE. A draft →
  /// 409 `not_finalized`; an already-paid run → 409 `already_paid`.
  Future<PayrollRunDetail> pay(String id) async {
    final res = await _client.dio.post('/v1/payroll-runs/$id/pay');
    return _detail(res.data as Map<String, dynamic>);
  }

  /// `GET /v1/payroll-runs/:id/payout.csv` — the bank-transfer sheet (name, A/C, IFSC, net payable)
  /// for a LOCKED run (finalized/paid only; a draft → 409 `not_finalized`). FROZEN read off the
  /// persisted net_payable. Returns raw CSV bytes (BOM-prefixed UTF-8) for download/save —
  /// mirrors AttendanceApi.exportRegisterCsv.
  Future<Uint8List> payoutCsv(String id) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/payroll-runs/$id/payout.csv',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  /// Replace the complete typed adjustment set for one employee in a draft run.
  /// Each row is `{kind, amount, reason}`; an empty list explicitly clears all.
  Future<List<Map<String, dynamic>>> saveAdjustments(
    String runId,
    String userId,
    List<Map<String, dynamic>> adjustments,
  ) async {
    final res = await _client.dio.put(
      '/v1/payroll-runs/$runId/employees/$userId/adjustments',
      data: {'adjustments': adjustments},
    );
    final data = res.data as Map<String, dynamic>;
    return (data['adjustments'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  /// Persist a single line's one-off OVERRIDES that survive recompute (Day-plan D4.5/D5.2 — the
  /// "+2000 to Ramesh" flow). The engine accepts these via `lineOverrides`:
  ///   • other_earnings / extras / overtime / other_deductions / penalties (Phase 3), AND
  ///   • loan_recovery / arrears_paid (Phase 4 Day 7 — the recovery/arrears dimension is
  ///     computed-but-admin-OVERRIDABLE before finalize; an explicit value incl. 0 wins over the
  ///     auto-proposed installment, mirroring the existing override precedence — payrollRun.js
  ///     D7.1/D7.2 + computePayrollLine lineOverrides).
  ///
  /// STILL NOT WIRED. Even in Phase 4 the backend re-applies overrides from each line's
  /// `snapshot.overrides` on recompute but exposes NO write endpoint to SET them — there is no
  /// `POST/PATCH /v1/payroll-runs/:id/lines/:lineId` (verified against src/routes/payrollRuns.js;
  /// only create/get/recompute/finalize/definalize/pay exist). Calling this throws rather than
  /// hitting a 404 so the gap stays loud; when the override-write route ships, replace the throw
  /// with the real dio call (the new fields already map 1:1 to the engine's lineOverrides keys).
  Future<PayrollRunDetail> saveLineOverride(
    String runId,
    String lineId, {
    num? otherEarnings,
    num? extras,
    num? overtime,
    num? otherDeductions,
    num? penalties,
    num? loanRecovery,
    num? arrearsPaid,
  }) {
    throw UnimplementedError(
      'saveLineOverride: no line-override write endpoint exists in the payroll-runs API '
      '(overrides — incl. the Day-7 loan_recovery/arrears_paid dimensions — are persisted in '
      'snapshot.overrides and re-applied on recompute, but cannot yet be SET from the client). '
      'Wire this to the backend route once it ships.',
    );
  }
}
