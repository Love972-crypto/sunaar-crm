// Full-&-Final (FnF) settlement model — `fnf_settlements` (HRMS Phase 4 · Day 8 · §5.8 item 17 · R15).
// Mirrors the backend FNF_COLS in src/routes/fnf.js exactly:
//   id, tenant_id, user_id, source_run_id, last_working_day ('YYYY-MM-DD'),
//   dues (jsonb array of {key,label,amount}), recoveries (same), recovery_applied (jsonb),
//   net_settled, status, notice_recovery, finalized_by, finalized_at, paid_by, paid_at,
//   created_by, created_at, updated_at.
// The LIST endpoint additionally joins employee_name + emp_code.
//
// FnF is its OWN immutable draft → finalized → paid artifact (mirrors a payroll_run): the document an
// exiting employee is most likely to contest, so it FREEZES exactly like a run. It nets the SIX v1
// components, each surfaced as an explicit labelled line out of the frozen `dues`/`recoveries` JSONB:
//   dues       (+): earned salary, leave encashment, arrears
//   recoveries (−): loan recovery, notice recovery, EPF, ESI, PT
// net_settled = dues total − recoveries total (frozen at finalize). Post-finalize the page renders the
// frozen lines + net STRAIGHT off the row (never a client recompute), so a finalized FnF shows its frozen
// numbers — matching the run's FINALIZE-IMMUTABILITY.
//
// DEFENSIVE fromJson (mirrors payroll_run.dart): money is `num` (NUMERIC may serialize as a quoted
// string), every string defaults to '' / a safe value, the line arrays parse to [] when absent, and
// `status` stays a plain string (never asserted against an enum on parse) so an unknown server status
// degrades gracefully rather than throwing.

/// Coerce a JSON money/number field to `num` (NUMERIC may serialize as number or quoted string).
num _num(Object? o) {
  if (o is num) return o;
  if (o is String) return num.tryParse(o.trim()) ?? 0;
  return 0;
}

/// One explicit, labelled line of an FnF breakup — a `{key, label, amount}` entry from the frozen
/// `dues` / `recoveries` JSONB the page renders VERBATIM (the backend owns the labels so the six
/// components read identically on every surface; the client never re-labels them).
class FnfLine {
  const FnfLine({this.key = '', this.label = '', this.amount = 0});

  /// A stable machine key (e.g. `earned_salary`, `leave_encashment`, `loan_recovery`, `epf`).
  final String key;

  /// The human label the backend froze for this line (rendered as-is).
  final String label;

  /// The rupee amount for this line (always stored positive; the side — due vs recovery — is the array
  /// it lives in, not the sign).
  final num amount;

  factory FnfLine.fromJson(Map<String, dynamic> j) => FnfLine(
        key: (j['key'] ?? '').toString(),
        label: (j['label'] ?? '').toString(),
        amount: _num(j['amount']),
      );

  static List<FnfLine> listFrom(Object? raw) => ((raw as List?) ?? const [])
      .whereType<Map>()
      .map((e) => FnfLine.fromJson(e.cast<String, dynamic>()))
      .toList();
}

/// A Full-&-Final settlement (one per exiting employee) and its lifecycle state.
class FnfSettlement {
  const FnfSettlement({
    this.id = '',
    this.userId,
    this.sourceRunId,
    this.lastWorkingDay = '',
    this.dues = const [],
    this.recoveries = const [],
    this.netSettled = 0,
    this.status = 'draft',
    this.noticeRecovery = 0,
    this.employeeName,
    this.empCode,
    this.finalizedBy,
    this.finalizedAt,
    this.paidBy,
    this.paidAt,
    this.createdBy,
    this.createdAt,
    this.updatedAt,
  });

  final String id;

  /// The exiting employee (nullable — the row SET-NULLs the FK on DPDP erasure; the frozen figures
  /// survive in the JSONB regardless).
  final String? userId;

  /// The finalized payroll run line the earned-salary component was sourced from (FROZEN).
  final String? sourceRunId;

  final String lastWorkingDay; // 'YYYY-MM-DD'

  /// Positive components: earned salary, leave encashment, arrears.
  final List<FnfLine> dues;

  /// Deductions: loan recovery, notice recovery, EPF, ESI, PT.
  final List<FnfLine> recoveries;

  /// dues total − recoveries total (frozen at finalize).
  final num netSettled;

  /// 'draft' | 'finalized' | 'paid' (plain string — never throws on an unknown value).
  final String status;

  /// Admin-entered notice-period shortfall recovery (echoed back so the create/recompute form can
  /// re-seed it).
  final num noticeRecovery;

  /// Resolved on the LIST endpoint only (joined off the user row) — null on a single GET.
  final String? employeeName;
  final String? empCode;

  final String? finalizedBy;
  final String? finalizedAt;
  final String? paidBy;
  final String? paidAt;
  final String? createdBy;
  final String? createdAt;
  final String? updatedAt;

  bool get isDraft => status == 'draft';
  bool get isFinalized => status == 'finalized';
  bool get isPaid => status == 'paid';

  /// True once the settlement is LOCKED (finalized OR paid) — recompute/edit are forbidden and the page
  /// must render read-only from the frozen JSONB + net_settled (mirrors the run's L-IMMUT).
  bool get isLocked => isFinalized || isPaid;

  /// Sum of the due lines (the gross dues the employee is owed).
  num get duesTotal => dues.fold<num>(0, (s, l) => s + l.amount);

  /// Sum of the recovery lines (the gross deductions).
  num get recoveriesTotal => recoveries.fold<num>(0, (s, l) => s + l.amount);

  /// A never-recomputed draft carries empty breakups — finalize is blocked until it has figures
  /// (mirrors the backend `recompute_required` guard) so the page can disable Finalize.
  bool get isComputed => dues.isNotEmpty || recoveries.isNotEmpty;

  factory FnfSettlement.fromJson(Map<String, dynamic> j) => FnfSettlement(
        id: (j['id'] ?? '').toString(),
        userId: j['user_id']?.toString(),
        sourceRunId: j['source_run_id']?.toString(),
        lastWorkingDay: (j['last_working_day'] ?? '').toString(),
        dues: FnfLine.listFrom(j['dues']),
        recoveries: FnfLine.listFrom(j['recoveries']),
        netSettled: _num(j['net_settled']),
        status: (j['status'] ?? 'draft').toString(),
        noticeRecovery: _num(j['notice_recovery']),
        employeeName: j['employee_name']?.toString(),
        empCode: j['emp_code']?.toString(),
        finalizedBy: j['finalized_by']?.toString(),
        finalizedAt: j['finalized_at']?.toString(),
        paidBy: j['paid_by']?.toString(),
        paidAt: j['paid_at']?.toString(),
        createdBy: j['created_by']?.toString(),
        createdAt: j['created_at']?.toString(),
        updatedAt: j['updated_at']?.toString(),
      );
}
