import 'package:dio/dio.dart';

import 'api_client.dart';

/// One employee loan / advance row from `GET /v1/loans` (HRMS Phase-4 Day 7 ·
/// `backend/db/migrate-employee-loans.sql`).
///
/// The engine recovers a loan in installments through the monthly payroll run.
/// [outstanding] is the running balance still to recover and is the number the
/// Loan list reconciles against what the run actually deducted (the recovery
/// ledger is debited ONLY at the run `pay` transition, keyed `(loan_id, run_id)`
/// — see [RecoveryLogEntry]). A DRAFT recompute only PROPOSES the per-line
/// recovery; it never touches this balance (R3 / R-IMMUT).
///
/// Money columns are `NUMERIC(15,2)` rupees on the backend — node-pg serialises
/// NUMERIC as a String, so each is coerced through [_money] (never an IEEE-754
/// double on money, Day-4 D4.7). The display layer formats with `inr()`.
class EmployeeLoan {
  const EmployeeLoan({
    required this.id,
    required this.userId,
    required this.principal,
    required this.installment,
    required this.totalDebit,
    required this.outstanding,
    required this.status,
    this.reason,
    this.disbursedOn,
    this.employeeName,
    this.empCode,
    this.branchName,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String? userId;

  /// Amount originally disbursed.
  final double principal;

  /// The per-run EMI the engine proposes (cap-at-net; admin-overridable per run).
  final double installment;

  /// Running SUM of what's actually been recovered (= SUM of ledger applications).
  final double totalDebit;

  /// Running balance still to recover. The list's Outstanding ties to this.
  final double outstanding;

  /// active → closed (outstanding hit 0) | cancelled.
  final String status;

  final String? reason;
  final String? disbursedOn; // YYYY-MM-DD

  // Joined identity (the backend LEFT JOINs users for the list — §1.1 "employee
  // identity everywhere"). Null when the endpoint doesn't carry them.
  final String? employeeName;
  final String? empCode;
  final String? branchName;

  final String? createdAt;
  final String? updatedAt;

  bool get isActive => status == 'active';
  bool get isClosed => status == 'closed';
  bool get isCancelled => status == 'cancelled';

  static double _money(Object? v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
  }

  factory EmployeeLoan.fromJson(Map<String, dynamic> j) {
    return EmployeeLoan(
      id: j['id'].toString(),
      userId: j['user_id'] as String?,
      principal: _money(j['principal']),
      installment: _money(j['installment']),
      totalDebit: _money(j['total_debit']),
      outstanding: _money(j['outstanding']),
      status: (j['status'] ?? 'active').toString(),
      reason: (j['reason'] as String?)?.trim().isEmpty ?? true
          ? null
          : (j['reason'] as String?)?.trim(),
      disbursedOn: (j['disbursed_on'] ?? '').toString().isEmpty
          ? null
          : (j['disbursed_on']).toString(),
      employeeName: (j['employee_name'] ?? j['name'] as String?)?.toString(),
      empCode: j['emp_code'] as String?,
      branchName: j['branch_name'] as String?,
      createdAt: (j['created_at'] ?? '').toString().isEmpty
          ? null
          : j['created_at'].toString(),
      updatedAt: (j['updated_at'] ?? '').toString().isEmpty
          ? null
          : j['updated_at'].toString(),
    );
  }
}

/// One employee arrears row (back-pay owed) from `GET /v1/arrears`
/// (`backend/db/migrate-employee-arrears.sql`).
///
/// The engine PAYS arrears through the run as a typed earning (`arrears_paid`),
/// distinct from the generic `other_earnings` override. [outstanding] (= created
/// − paid) is the running balance still owed; it's bumped ONLY at the run `pay`
/// transition, keyed `(arrears_id, run_id)`.
class EmployeeArrears {
  const EmployeeArrears({
    required this.id,
    required this.userId,
    required this.amountCreated,
    required this.amountPaid,
    required this.outstanding,
    required this.status,
    this.reason,
    this.effectiveOn,
    this.employeeName,
    this.empCode,
    this.branchName,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String? userId;

  /// Total arrears originally owed.
  final double amountCreated;

  /// Running SUM paid out so far.
  final double amountPaid;

  /// Running balance still owed (= created − paid).
  final double outstanding;

  /// pending → paid (outstanding hit 0) | cancelled.
  final String status;

  final String? reason;
  final String? effectiveOn; // YYYY-MM-DD

  final String? employeeName;
  final String? empCode;
  final String? branchName;

  final String? createdAt;
  final String? updatedAt;

  bool get isPending => status == 'pending';
  bool get isPaid => status == 'paid';
  bool get isCancelled => status == 'cancelled';

  static double _money(Object? v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
  }

  factory EmployeeArrears.fromJson(Map<String, dynamic> j) {
    return EmployeeArrears(
      id: j['id'].toString(),
      userId: j['user_id'] as String?,
      amountCreated: _money(j['amount_created']),
      amountPaid: _money(j['amount_paid']),
      outstanding: _money(j['outstanding']),
      status: (j['status'] ?? 'pending').toString(),
      reason: (j['reason'] as String?)?.trim().isEmpty ?? true
          ? null
          : (j['reason'] as String?)?.trim(),
      effectiveOn: (j['effective_on'] ?? '').toString().isEmpty
          ? null
          : (j['effective_on']).toString(),
      employeeName: (j['employee_name'] ?? j['name'] as String?)?.toString(),
      empCode: j['emp_code'] as String?,
      branchName: j['branch_name'] as String?,
      createdAt: (j['created_at'] ?? '').toString().isEmpty
          ? null
          : j['created_at'].toString(),
      updatedAt: (j['updated_at'] ?? '').toString().isEmpty
          ? null
          : j['updated_at'].toString(),
    );
  }
}

/// One row of the recovery / payout ledger (`loan_recovery_applications`) — the
/// amount a given payroll run actually recovered (loan) or paid (arrears) for
/// this entity, written at the run `pay` transition. This is the "View Logs"
/// audit trail that lets the Outstanding on the list reconcile to what each run
/// deducted (idempotency-keyed `(loan_id|arrears_id, run_id)` so a re-pay can
/// never double-count).
class RecoveryLogEntry {
  const RecoveryLogEntry({
    required this.id,
    required this.amount,
    this.runId,
    this.appliedAt,
    this.periodStart,
    this.periodEnd,
    this.runStatus,
  });

  final String id;

  /// Recovered (loan) / paid (arrears) by this run.
  final double amount;

  final String? runId;
  final String? appliedAt; // the `pay` timestamp (ISO)

  // The run's period window, joined for a human-readable log row when the
  // backend carries it.
  final String? periodStart;
  final String? periodEnd;
  final String? runStatus;

  static double _money(Object? v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
  }

  factory RecoveryLogEntry.fromJson(Map<String, dynamic> j) {
    return RecoveryLogEntry(
      id: j['id'].toString(),
      amount: _money(j['amount']),
      runId: j['run_id'] as String?,
      appliedAt: (j['applied_at'] ?? '').toString().isEmpty
          ? null
          : j['applied_at'].toString(),
      periodStart: (j['period_start'] ?? '').toString().isEmpty
          ? null
          : j['period_start'].toString(),
      periodEnd: (j['period_end'] ?? '').toString().isEmpty
          ? null
          : j['period_end'].toString(),
      runStatus: j['run_status'] as String?,
    );
  }
}

/// Typed wrapper over the employee-loan endpoints (`/v1/loans`, HRMS Phase-4
/// Day 7). All I/O flows through [ApiClient] so the bearer-token + 401→refresh
/// interceptor applies. Standalone — never imports another api file (mirrors
/// [HolidayApi]).
///
/// WRITES (create / edit / cancel) are admin-tier; the backend enforces the tier
/// + RLS — this client only shapes requests/responses. The recovery itself is
/// produced by the FROZEN Phase-3 engine, never here.
class LoansApi {
  LoansApi(this._client);
  final ApiClient _client;

  /// `GET /v1/loans?user_id=&status=` — list loans/advances (newest first),
  /// optionally filtered to one employee and/or a [status]
  /// ('active' | 'closed' | 'cancelled'). Returns the parsed list off the
  /// `{ data: [...] }` envelope.
  Future<List<EmployeeLoan>> list({String? userId, String? status}) async {
    final res = await _client.dio.get(
      '/v1/loans',
      queryParameters: {
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? (data['loans'] as List?) ?? const [];
    return raw
        .map((e) => EmployeeLoan.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `POST /v1/loans` — record a new loan/advance for an employee. The backend
  /// seeds `outstanding = principal` and `status = 'active'`. [installment] is
  /// the per-run EMI the engine proposes (0 ⇒ recover nothing automatically until
  /// set). Throws a [DioException] the caller maps to inline copy on a 4xx.
  Future<EmployeeLoan> create({
    required String userId,
    required double principal,
    required double installment,
    String? reason,
    String? disbursedOn,
  }) async {
    final res = await _client.dio.post(
      '/v1/loans',
      data: {
        'user_id': userId,
        'principal': principal,
        'installment': installment,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        if (disbursedOn != null && disbursedOn.isNotEmpty)
          'disbursed_on': disbursedOn,
      },
    );
    final data = res.data as Map<String, dynamic>;
    return EmployeeLoan.fromJson(
      (data['loan'] ?? data) as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/loans/:id` — change the per-run [installment] and/or [status]
  /// (only the supplied fields are sent — §2.8 "PATCH only changed fields").
  /// [reason] is editable too. The principal/outstanding are engine-owned and
  /// never client-set here.
  Future<EmployeeLoan> update(
    String id, {
    double? installment,
    String? status,
    String? reason,
  }) async {
    final body = <String, dynamic>{
      'installment': ?installment,
      'status': ?status,
      if (reason != null) 'reason': reason.trim(),
    };
    final res = await _client.dio.patch('/v1/loans/$id', data: body);
    final data = res.data as Map<String, dynamic>;
    return EmployeeLoan.fromJson(
      (data['loan'] ?? data) as Map<String, dynamic>,
    );
  }

  /// `GET /v1/loans/:id/logs` — the recovery-applications ledger for this loan
  /// (what each run actually recovered, newest first). Backs "View Logs" and lets
  /// the Outstanding reconcile to the sum of these amounts.
  Future<List<RecoveryLogEntry>> logs(String id) async {
    final res = await _client.dio.get('/v1/loans/$id/logs');
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? (data['logs'] as List?) ?? const [];
    return raw
        .map((e) => RecoveryLogEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }
}

/// Typed wrapper over the employee-arrears endpoints (`/v1/arrears`, HRMS
/// Phase-4 Day 7). Sibling of [LoansApi]; same admin-tier write rules.
class ArrearsApi {
  ArrearsApi(this._client);
  final ApiClient _client;

  /// `GET /v1/arrears?user_id=&status=` — list arrears (newest first), optionally
  /// filtered to one employee and/or a [status]
  /// ('pending' | 'paid' | 'cancelled').
  Future<List<EmployeeArrears>> list({String? userId, String? status}) async {
    final res = await _client.dio.get(
      '/v1/arrears',
      queryParameters: {
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw =
        (data['data'] as List?) ?? (data['arrears'] as List?) ?? const [];
    return raw
        .map((e) => EmployeeArrears.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `POST /v1/arrears` — record arrears (back-pay) owed to an employee. The
  /// backend seeds `outstanding = amount_created` and `status = 'pending'`; the
  /// engine pays it out through the run.
  Future<EmployeeArrears> create({
    required String userId,
    required double amount,
    String? reason,
    String? effectiveOn,
  }) async {
    final res = await _client.dio.post(
      '/v1/arrears',
      data: {
        'user_id': userId,
        'amount_created': amount,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        if (effectiveOn != null && effectiveOn.isNotEmpty)
          'effective_on': effectiveOn,
      },
    );
    final data = res.data as Map<String, dynamic>;
    return EmployeeArrears.fromJson(
      (data['arrears'] ?? data) as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/arrears/:id` — edit the (still-unpaid) [amount] / [reason], or
  /// cancel via [status]. Only the supplied fields are sent. `amount_paid` /
  /// `outstanding` are engine-owned (bumped at `pay`) and never client-set.
  Future<EmployeeArrears> update(
    String id, {
    double? amount,
    String? status,
    String? reason,
  }) async {
    final body = <String, dynamic>{
      'amount_created': ?amount,
      'status': ?status,
      if (reason != null) 'reason': reason.trim(),
    };
    final res = await _client.dio.patch('/v1/arrears/$id', data: body);
    final data = res.data as Map<String, dynamic>;
    return EmployeeArrears.fromJson(
      (data['arrears'] ?? data) as Map<String, dynamic>,
    );
  }

  /// `GET /v1/arrears/:id/logs` — the payout ledger for this arrears (what each
  /// run actually paid out, newest first). Backs "View Logs".
  Future<List<RecoveryLogEntry>> logs(String id) async {
    final res = await _client.dio.get('/v1/arrears/$id/logs');
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? (data['logs'] as List?) ?? const [];
    return raw
        .map((e) => RecoveryLogEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }
}
