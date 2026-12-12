// One PERSISTED line of a payroll run — `payroll_run_lines` (HRMS Phase 3 · Day 5/6).
// Mirrors the backend LINE_COLS in src/routes/payrollRuns.js exactly:
//   id, run_id, user_id,
//   full_days, half_days, off_days, off_days_worked, paid_leave_days, unpaid_days, paid_days,
//   daily_wage, gross_wages, earned_wages, arrears_paid, other_earnings, overtime, extras, gross_earnings,
//   epf, esi, pt, tds, penalties, other_deductions, loan_recovery, net_payable, snapshot, created_at, updated_at
//
// Phase-4 MONEY (Day 7/9) adds two FIRST-CLASS money columns to the line — never folded into the
// owner-override other_deductions / other_earnings (R3 / R-DECISIONS):
//   • arrears_paid   — a typed EARNING (folded into gross_earnings, its own labelled row);
//   • loan_recovery  — a typed DEDUCTION (folded into total_deductions, its own labelled row).
// `overtime` is now a REAL computed payout (Day 9 / R2 — no longer "tracked, not paid"); the OT
// rate/minutes/amount are frozen in snapshot.overtime (typed accessor below).
//
// This is the MONEY display row (Day 6 register + Day 7/8 read-only finalized view + payslip).
// Locked decision L-IMMUT-1/D5.4: after finalize ALL reads consume ONLY these persisted columns
// + the `snapshot` — never a live recompute. So the model keeps every money column verbatim and the
// frozen snapshot intact; the page renders from these, not from any client-side maths.
//
// Every `fromJson` here is DEFENSIVE on purpose (mirrors attendance_register.dart):
//   • money columns are `num` (NUMERIC(15,2) can arrive as a JSON number OR a quoted string from pg) —
//     `_num` coerces both and never throws;
//   • the day-breakdown ints default to 0 (a sparse/zero-days line must parse, not crash);
//   • `status`-like strings default to '' / a safe value;
//   • `snapshot` is kept as a raw `Map<String, dynamic>` (the frozen Day-4 object) with a small set of
//     typed accessors for the Day-7/8 filing-grade payslip (overrides, employer-side PF/ESI, earned
//     per-head breakup, the attendance days actually used, tds_mode) — unknown shapes degrade to empty.

/// Coerce a JSON money/number field to `num`. NUMERIC(15,2) may serialize as a number
/// (28000) OR a quoted string ("28000.00") depending on the pg driver path — handle both,
/// and treat null / garbage as 0 so a money cell can never throw.
num _num(Object? o) {
  if (o is num) return o;
  if (o is String) return num.tryParse(o.trim()) ?? 0;
  return 0;
}

/// Coerce to a non-null `int` defaulting to 0 (day-breakdown counts).
int _int(Object? o) {
  if (o is num) return o.toInt();
  if (o is String) return int.tryParse(o.trim()) ?? 0;
  return 0;
}

/// One earnings head as frozen in the line snapshot (`snapshot.heads[]`, Day-4 D4.1).
/// Carries both the FULL monthly amount and the LOP-prorated EARNED amount for the payslip.
class PayrollLineHead {
  const PayrollLineHead({
    this.key = '',
    this.name = '',
    this.calcType = 'fixed',
    this.calcValue,
    this.isPfWage = false,
    this.isEsiWage = false,
    this.amountMonthly = 0,
    this.amountEarned = 0,
  });

  final String key;
  final String name;
  final String calcType;
  final num? calcValue;
  final bool isPfWage;
  final bool isEsiWage;
  final num amountMonthly;
  final num amountEarned;

  factory PayrollLineHead.fromJson(Map<String, dynamic> j) => PayrollLineHead(
    key: (j['key'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    calcType: (j['calc_type'] ?? 'fixed').toString(),
    calcValue: j['calc_value'] == null ? null : _num(j['calc_value']),
    isPfWage: j['is_pf_wage'] == true,
    isEsiWage: j['is_esi_wage'] == true,
    amountMonthly: _num(j['amount_monthly']),
    amountEarned: _num(j['amount_earned']),
  );
}

/// Employer-side statutory figures frozen in `snapshot.employer` (Day-4 D8.1 / M-PAYSLIP-1) —
/// EPS / EDLI / admin + employer EPF & ESI, for the filing-grade payslip.
class PayrollEmployerContribution {
  const PayrollEmployerContribution({
    this.epf = 0,
    this.eps = 0,
    this.edli = 0,
    this.admin = 0,
    this.pfTotal = 0,
    this.esi = 0,
  });

  final num epf;
  final num eps;
  final num edli;
  final num admin;
  final num pfTotal;
  final num esi;

  factory PayrollEmployerContribution.fromJson(Map<String, dynamic> j) =>
      PayrollEmployerContribution(
        epf: _num(j['epf']),
        eps: _num(j['eps']),
        edli: _num(j['edli']),
        admin: _num(j['admin']),
        pfTotal: _num(j['pf_total']),
        esi: _num(j['esi']),
      );
}

/// A single payroll run line — one employee's frozen money + day breakdown for the period.
class PayrollRunLine {
  const PayrollRunLine({
    this.id = '',
    this.runId = '',
    this.userId,
    // Day breakdown (ints, default 0).
    this.fullDays = 0,
    this.halfDays = 0,
    this.offDays = 0,
    this.offDaysWorked = 0,
    this.paidLeaveDays = 0,
    this.unpaidDays = 0,
    this.paidDays = 0,
    // Money (num — NUMERIC(15,2)).
    this.dailyWage = 0,
    this.grossWages = 0,
    this.earnedWages = 0,
    this.arrearsPaid = 0,
    this.otherEarnings = 0,
    this.overtime = 0,
    this.extras = 0,
    this.grossEarnings = 0,
    this.epf = 0,
    this.esi = 0,
    this.pt = 0,
    this.tds = 0,
    this.penalties = 0,
    this.otherDeductions = 0,
    this.loanRecovery = 0,
    this.netPayable = 0,
    // The frozen Day-4 snapshot (kept raw; typed accessors below).
    this.snapshot = const {},
  });

  final String id;
  final String runId;

  /// The employee id; may be NULL on an offboarded line (user_id ON DELETE SET NULL).
  final String? userId;

  // ── Day breakdown ───────────────────────────────────────────────────────────
  final int fullDays;
  final int halfDays;
  final int offDays;
  final int offDaysWorked;
  final num paidLeaveDays;
  final num unpaidDays;
  final num paidDays;

  // ── Money (all `num`) ───────────────────────────────────────────────────────
  final num dailyWage;
  final num grossWages;
  final num earnedWages;

  /// Day-7 typed EARNING: pending arrears paid through this run (folded into gross_earnings),
  /// its own labelled row — NOT buried in other_earnings.
  final num arrearsPaid;

  final num otherEarnings;

  /// Day-9 REAL OT payout (computed from minutes × model rate), override-aware. No longer the
  /// Phase-3 "tracked, not paid" zero — the rate/minutes/amount are frozen in `otSnapshot`.
  final num overtime;

  final num extras;
  final num grossEarnings;
  final num epf;
  final num esi;
  final num pt;
  final num tds;
  final num penalties;
  final num otherDeductions;

  /// Day-7 typed DEDUCTION: loan/advance installment recovered this run (folded into
  /// total_deductions), its own labelled row — NOT buried in other_deductions. Capped at net.
  final num loanRecovery;

  final num netPayable;

  /// The frozen Day-4 snapshot (heads, flags, rates, employer figures, overrides,
  /// attendance_used, tds_mode). Kept as a raw map so unknown/added keys survive a
  /// round-trip; the accessors below expose the load-bearing parts safely.
  final Map<String, dynamic> snapshot;

  // ── Snapshot accessors (defensive — unknown shapes degrade to empty/defaults) ──

  /// Sum of the statutory + penalty + other + loan-recovery deductions =
  /// `epf+esi+pt+tds+penalties+other_deductions+loan_recovery` (Day-7 D7.1 formula). The display
  /// value the payslip footer states as "Total Deductions". Computed from the persisted columns
  /// (NOT a recompute) so it stays frozen post-finalize.
  num get totalDeductions =>
      epf + esi + pt + tds + penalties + otherDeductions + loanRecovery;

  /// The frozen OT detail (`snapshot.overtime`) — enabled flag, model, rate, minutes, computed vs
  /// final amount (Day-9 D9.1/D9.2). Empty map (degrades to defaults) on a pre-Phase-4 line.
  Map<String, dynamic> get otSnapshot {
    final o = snapshot['overtime'];
    return o is Map ? o.cast<String, dynamic>() : const {};
  }

  /// Total OT minutes frozen in the snapshot (for the "X min" hint beside the OT amount); 0 when
  /// none tracked or pre-Phase-4.
  num get overtimeMinutes => _num(otSnapshot['total_minutes']);

  /// The owner-entered per-line overrides re-applied on every recompute (D5.2). Empty when none.
  Map<String, dynamic> get overrides {
    final ov = snapshot['overrides'];
    return ov is Map ? ov.cast<String, dynamic>() : const {};
  }

  /// The attendance day inputs actually used to compute this line (`snapshot.attendance_used`).
  Map<String, dynamic> get attendanceUsed {
    final a = snapshot['attendance_used'];
    return a is Map ? a.cast<String, dynamic>() : const {};
  }

  /// The frozen earnings heads (full + earned amounts) for the payslip breakup.
  List<PayrollLineHead> get heads {
    final h = snapshot['heads'];
    if (h is! List) return const [];
    return h
        .whereType<Map>()
        .map((e) => PayrollLineHead.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// Employer-side PF/ESI figures for the filing-grade payslip (`snapshot.employer`).
  PayrollEmployerContribution get employer {
    final e = snapshot['employer'];
    return e is Map
        ? PayrollEmployerContribution.fromJson(e.cast<String, dynamic>())
        : const PayrollEmployerContribution();
  }

  /// The pay basis used (calendar_days | working_days | fixed_26); '' if unknown.
  String get basis => (snapshot['basis'] ?? '').toString();

  /// TDS handling mode — 'manual' in Phase 3 (TDS descoped, tds == 0 — D4.4).
  String get tdsMode => (snapshot['tds_mode'] ?? '').toString();

  factory PayrollRunLine.fromJson(Map<String, dynamic> j) {
    final snap = j['snapshot'];
    return PayrollRunLine(
      id: (j['id'] ?? '').toString(),
      runId: (j['run_id'] ?? '').toString(),
      // Keep null (offboarded line) distinct from '' so the UI can tell them apart.
      userId: j['user_id']?.toString(),
      fullDays: _int(j['full_days']),
      halfDays: _int(j['half_days']),
      offDays: _int(j['off_days']),
      offDaysWorked: _int(j['off_days_worked']),
      paidLeaveDays: _num(j['paid_leave_days']),
      unpaidDays: _num(j['unpaid_days']),
      paidDays: _num(j['paid_days']),
      dailyWage: _num(j['daily_wage']),
      grossWages: _num(j['gross_wages']),
      earnedWages: _num(j['earned_wages']),
      arrearsPaid: _num(j['arrears_paid']),
      otherEarnings: _num(j['other_earnings']),
      overtime: _num(j['overtime']),
      extras: _num(j['extras']),
      grossEarnings: _num(j['gross_earnings']),
      epf: _num(j['epf']),
      esi: _num(j['esi']),
      pt: _num(j['pt']),
      tds: _num(j['tds']),
      penalties: _num(j['penalties']),
      otherDeductions: _num(j['other_deductions']),
      loanRecovery: _num(j['loan_recovery']),
      netPayable: _num(j['net_payable']),
      // snapshot may arrive as a Map (pg jsonb) — anything else degrades to {}.
      snapshot: snap is Map ? snap.cast<String, dynamic>() : const {},
    );
  }
}
