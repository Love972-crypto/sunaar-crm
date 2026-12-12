'use strict';
// ============================================================================
// Full-&-Final (FnF) settlement compute (HRMS Phase 4 · Day 8 · §5.8 item 17 · Risk R15). PURE.
// ============================================================================
// DB-FREE + side-effect-free (mirrors services/payrollRun.js + services/salaryStructure.js) so the
// exit-settlement money maths can be exhaustively unit-tested before any DB wiring. The Day-8 route
// (routes/fnf.js) RESOLVES the inputs (the final finalized run line, the encashable leave balances,
// the outstanding loans/arrears, the statutory bases) and PERSISTS the result; NO money math there.
//
// REUSE, DO NOT DUPLICATE THE ENGINE: the earned-salary component is NOT recomputed here — it is read
// FROZEN off a finalized payroll_run_line (DOJ/last-working-day clip already done by the Phase-3 run,
// L-IMMUT). Statutory uses the SAME services/statutory/{epf,esi,pt} the run engine uses. The only new
// money this file introduces is leave-encashment (closing balance × daily_wage) + the netting.
//
// ----------------------------------------------------------------------------
// LOCKED FnF v1 formula (Day-plan Day 8 / R15 / R-DECISIONS — "include notice recovery, defer gratuity"):
//
//   dues (positive):
//     + earned_salary    = the FROZEN net/earned from the final run line (pro-rated, clip already applied)
//     + leave_encashment = SUM(closing balance of every is_encashable PAID leave type) × daily_wage
//     + arrears          = SUM(outstanding employee_arrears)
//   recoveries (deductions):
//     − loan_recovery    = FULL outstanding loan, ACCELERATED (the WHOLE balance, not an installment)
//     − notice_recovery  = admin-entered notice-period shortfall          [INCLUDED in v1]
//     − epf / esi / pt   = statutory on the SETTLEMENT                    [gratuity DEFERRED]
//
//   net_settled = Σ dues − Σ recoveries
//
// FNF.1  EARNED SALARY is supplied FROZEN (the route reads it off a finalized run line). The FnF never
//        re-runs the engine — the clip + LOP proration are already baked into the frozen figure.
// FNF.2  LEAVE ENCASHMENT counts ONLY is_encashable PAID types (the flag the Day-8 migration adds). The
//        route passes the per-type closing balances; here we sum the positive ones × daily_wage.
// FNF.3  LOAN RECOVERY at FnF is the FULL outstanding balance (accelerated) — capped at the dues so the
//        net can never go negative on the loan line alone, with any un-recoverable remainder surfaced
//        (the route still debits the ledger by the recovered amount at `paid`, keyed per loan).
// FNF.4  ALL money via round2/roundRupee — ZERO raw IEEE-754 on money (Day-4 D4.7). Statutory amounts
//        keep their per-statute rounding (EPF roundRupee, ESI ceilRupee, PT roundRupee).
// FNF.5  IMMUTABILITY: this returns a frozen `dues`/`recoveries`/`recovery_applied` the route persists;
//        finalize freezes them; post-finalize reads consume ONLY the frozen JSONB (never re-compute).
// ----------------------------------------------------------------------------

const { round2 } = require('./statutory/money');
const { computeEpf } = require('./statutory/epf');
const { computeEsi } = require('./statutory/esi');
const { computePt } = require('./statutory/pt');

/**
 * Compute ONE employee's Full-&-Final settlement (PURE).
 *
 * @param {object} o
 * @param {number} o.earnedSalary      FNF.1 — FROZEN earned/net from the final finalized run line.
 * @param {number} o.dailyWage         the frozen daily wage (off the run-line snapshot) for encashment.
 * @param {Array}  [o.encashableBalances=[]]  FNF.2 — [{ key, name, closing }] of is_encashable PAID types.
 * @param {number} [o.arrearsOutstanding=0]  SUM(outstanding employee_arrears).
 * @param {Array}  [o.loans=[]]        FNF.3 — [{ loan_id, outstanding }] active loans (FULL balance each).
 * @param {number} [o.noticeRecovery=0]  admin-entered notice-period recovery.
 * @param {object} [o.statutory]       { epf_wage, esi_wage_full, esi_wage_earned, pt_gross, gender,
 *                                       pf_enabled, esi_enabled, pt_enabled, pf_applicable, esi_applicable,
 *                                       apply_pf_ceiling, disabled, ptSlabs, month } — bases for EPF/ESI/PT
 *                                       on the settlement. Omit a base (or disable a toggle) ⇒ that line is 0.
 * @returns {object} { dues:[{key,label,amount}], recoveries:[...], dues_total, recoveries_total,
 *                      net_settled, leave_encashment, loan_recovery, recovery_applied:{loans:[...]},
 *                      loan_recovery_rolled_forward, errors }
 */
function computeFnf({
  earnedSalary = 0,
  dailyWage = 0,
  encashableBalances = [],
  arrearsOutstanding = 0,
  loans = [],
  noticeRecovery = 0,
  statutory = {},
} = {}) {
  const errors = [];

  // ── DUES ────────────────────────────────────────────────────────────────────────────────
  const earned = Math.max(0, round2(Number(earnedSalary) || 0));
  const dWage = Math.max(0, round2(Number(dailyWage) || 0));

  // FNF.2 — leave encashment: SUM(positive closing balance) × daily_wage. Negative/zero balances skipped.
  let encashDays = 0;
  for (const b of encashableBalances || []) {
    const closing = Number(b && b.closing) || 0;
    if (closing > 0) encashDays = round2(encashDays + closing);
  }
  const leaveEncashment = Math.max(0, round2(encashDays * dWage));

  const arrears = Math.max(0, round2(Number(arrearsOutstanding) || 0));

  const dues = [
    { key: 'earned_salary', label: 'Earned salary (final period)', amount: earned },
    { key: 'leave_encashment', label: 'Leave encashment', amount: leaveEncashment },
    { key: 'arrears', label: 'Pending arrears', amount: arrears },
  ];
  const duesTotal = round2(dues.reduce((s, d) => s + d.amount, 0));

  // ── STATUTORY on the settlement (same engines as the run; each 0 when its base/toggle is off) ──
  const st = statutory || {};
  const pfEnabled = st.pf_enabled !== false;
  const esiEnabled = st.esi_enabled !== false;
  const ptEnabled = st.pt_enabled !== false;
  const pfActive = pfEnabled && st.pf_applicable !== false;
  const esiActive = esiEnabled && st.esi_applicable !== false;
  const applyPfCeiling = st.apply_pf_ceiling !== false;

  const epfRes = pfActive && Number(st.epf_wage) > 0
    ? computeEpf({ basicPlusDaMonthly: Number(st.epf_wage), applyWageCeiling: applyPfCeiling })
    : null;
  const epf = epfRes ? epfRes.employee_pf : 0;

  // ESI: eligibility on the FULL esi-wage, contribution on the EARNED esi-wage (mirrors the run, D4.4).
  const esiFull = Number(st.esi_wage_full) || 0;
  const esiEarned = st.esi_wage_earned != null ? Number(st.esi_wage_earned) : esiFull;
  const disabled = !!st.disabled;
  const esiEligible = esiActive && esiFull > 0
    ? computeEsi({ grossMonthly: esiFull, disabled }).applicable
    : false;
  const esiRes = esiEligible ? computeEsi({ grossMonthly: esiEarned, disabled }) : null;
  const esi = esiRes ? esiRes.employee_esi : 0;

  const ptRes = ptEnabled && Number(st.pt_gross) > 0
    ? computePt({ slabs: st.ptSlabs || [], grossMonthly: Number(st.pt_gross), gender: st.gender || 'all', month: st.month ?? null })
    : null;
  const pt = ptRes ? ptRes.this_month_tax : 0;

  // ── RECOVERIES ────────────────────────────────────────────────────────────────────────────
  // FNF.3 — loan recovery = the FULL outstanding of every active loan (accelerated). Cap the TOTAL loan
  // recovery at what the dues can bear AFTER notice + statutory so the net never goes negative; surface
  // any un-recoverable remainder. Apportion the recovered total across loans oldest-first for the ledger.
  const notice = Math.max(0, round2(Number(noticeRecovery) || 0));
  const nonLoanRecoveries = round2(notice + epf + esi + pt);

  const loanList = (loans || [])
    .map((l) => ({ loan_id: l.loan_id, outstanding: Math.max(0, round2(Number(l.outstanding) || 0)) }))
    .filter((l) => l.outstanding > 0);
  const loanOutstandingTotal = round2(loanList.reduce((s, l) => s + l.outstanding, 0));

  const roomForLoan = Math.max(0, round2(duesTotal - nonLoanRecoveries));
  const loanRecovery = Math.max(0, round2(Math.min(loanOutstandingTotal, roomForLoan)));
  const loanRolledForward = round2(loanOutstandingTotal - loanRecovery);

  // Apportion the recovered total across loans oldest-first (the route passes loans created-asc), never
  // exceeding a loan's own outstanding; the last funded loan absorbs the rounding residual.
  const recoveryApplied = { loans: [] };
  let remaining = loanRecovery;
  for (const l of loanList) {
    if (remaining <= 0) break;
    const share = round2(Math.min(l.outstanding, remaining));
    if (share > 0) recoveryApplied.loans.push({ loan_id: l.loan_id, amount: share });
    remaining = round2(remaining - share);
  }

  const recoveries = [
    { key: 'loan_recovery', label: 'Loan recovery (full, accelerated)', amount: loanRecovery },
    { key: 'notice_recovery', label: 'Notice-period recovery', amount: notice },
    { key: 'epf', label: 'EPF (employee)', amount: epf },
    { key: 'esi', label: 'ESI (employee)', amount: esi },
    { key: 'pt', label: 'Professional Tax', amount: pt },
  ];
  const recoveriesTotal = round2(recoveries.reduce((s, r) => s + r.amount, 0));

  const netSettled = round2(duesTotal - recoveriesTotal);
  if (netSettled < 0) errors.push('net_negative'); // should not happen (loan capped); flagged for audit

  return {
    dues,
    recoveries,
    dues_total: duesTotal,
    recoveries_total: recoveriesTotal,
    net_settled: netSettled,
    // Convenience scalars (also present in the arrays) for callers/tests.
    earned_salary: earned,
    leave_encashment: leaveEncashment,
    leave_encashment_days: encashDays,
    arrears,
    notice_recovery: notice,
    epf,
    esi,
    pt,
    loan_recovery: loanRecovery,
    loan_recovery_rolled_forward: loanRolledForward,
    recovery_applied: recoveryApplied,
    daily_wage: dWage,
    errors,
  };
}

module.exports = { computeFnf };
