'use strict';
// ============================================================================
// Payroll RUN compute engine (HRMS Phase 3 · Day 4). PURE — no DB, no I/O.
// ============================================================================
// THE single highest-risk money artifact in the phase. It is DB-FREE and side-effect-free
// (mirrors services/salaryStructure.js + services/attendance.js) precisely so it can be
// exhaustively unit-tested before any DB wiring (Day 5 routes call it row-by-row).
//
// ONE function: computePayrollLine({ employee, groupConfig, attendance, ptSlabs,
//   extras, otherEarnings, lineOverrides }) → a full per-employee payroll line + a frozen
// `snapshot` object (heads + flags + rates + basis + employer-side EPS/EDLI/employer-ESI)
// that Day 5 persists into the run-line snapshot column for the filing-grade payslip (Day 8).
//
// ----------------------------------------------------------------------------
// LOCKED money decisions (Day-plan D4.1–D4.7 — resolve every reviewer contradiction):
//
// D4.1  HEAD EXPANSION is a NEW gross-anchored 2-pass expander — NOT computeStructure
//       (which is CTC-anchored: ctcAnnual / percent_of_gross = % of CTC − employer / EPFO
//       balancing — the WRONG engine here). We expand the employee's GROSS (monthly_salary)
//       bottom-up through the group's gross_wages_heads: resolve percent_of_basic AFTER Basic
//       in a 2-pass, then balancing absorbs the residual to reconcile heads back to gross.
//       PF base = Σ(is_pf_wage heads); ESI base = Σ(is_esi_wage heads). No CTC target, no
//       employer-contribution subtraction, no EPFO-50% gate.
//
// D4.2  PAID-DAY RATIO is SUBTRACTIVE and PER-BASIS (kills the additive/holiday contradiction):
//         calendar_days: paid = calendar_days − unpaid_days − absent_days − 0.5×half_days
//                        (weekly-offs, holidays AND paid leave are already INSIDE calendar_days,
//                         so they need NO additive term → perfect attendance ⇒ ratio 1.0 even
//                         in a month with company holidays). divisor = calendar_days.
//         working_days:  divisor = working_days (= calendar − weekly_offs − holidays);
//                        numerator uses the SAME domain: working_days − unpaid − absent − 0.5×half.
//         fixed_26:      divisor 26; LOP deducts gross/26 per unpaid/absent (+0.5 per half),
//                        capped so present-all ⇒ gross (ratio clamped to ≤ 1.0).
//       earned_wages = gross_wages × ratio, ratio clamped to [0, 1].
//
// D4.3  OFF-DAY-WORKED is an EXPLICIT input (off_days_worked) — NOT inferred from the muster
//       WO bucket (a punch on a weekly-off is hidden by the muster's H>WO>present precedence).
//       Adds off_days_worked × daily_wage × off_day_multiplier into other_earnings.
//
// D4.4  STATUTORY BASE, PER STATUTE (kills the full-vs-earned ambiguity):
//         EPF  → base = EARNED (LOP-prorated) Basic+DA, ₹15k ceiling still applies.
//         ESI  → ELIGIBILITY judged on the FULL monthly ESI-gross (an employee just above
//                ₹21k with LOP must NOT falsely become ESI-eligible); CONTRIBUTION on the
//                EARNED ESI-gross. applicable = computeEsi({grossMonthly: fullEsiGross}).applicable;
//                if applicable → contribution = computeEsi({grossMonthly: earnedEsiGross}), else 0.
//         PT   → slab selected on the FULL monthly gross (LOP must not silently drop the slab).
//         TDS  → DESCOPED from v1: tds = 0, snapshot tds_mode:'manual'. tds_enabled honoured
//                only as a placeholder flag ("Monthly Payroll without Compliance" deducts TDS
//                manually). A real annualised projection is a later-phase Open Question.
//       Each statutory line is 0 when the group toggle is OFF or the employee flag is false.
//
// D4.5  LINE OVERRIDES survive recompute: lineOverrides (other_earnings / extras / overtime /
//       other_deductions / penalties) are applied ON TOP of computed values, so an owner's
//       one-off "+2000 to Ramesh" is not wiped by a recompute.
//
// D4.6  PENALTY single-source: penalties = the passed attendance.penalty_amount only (Day 5
//       sources it solely from SUM(attendance_records.late_fine_amount)). No second engine.
//
// D4.7  ALL money via roundRupee/round2 (no raw IEEE-754 on money). Exactly:
//         net_payable = gross_earnings − (epf + esi + pt + tds + penalties + other_deductions)
//
// ----------------------------------------------------------------------------
// LOCKED MONEY decisions added in Phase-4 Day 7 (Loan/Advance + Arrears — Risk R3 / R-DECISIONS):
//
// D7.1  LOAN RECOVERY is a SEPARATE engine dimension, NEVER folded into the owner-override
//       other_deductions. It is COMPUTED from the schedule (the route resolves the proposed
//       installment as "outstanding − already-recovered-by-THIS-run") and passed in as
//       `loanRecovery`, BUT it is override-able with its own precedence mirroring lineOverrides
//       (lineOverrides.loan_recovery wins where provided, incl. an explicit 0). It is folded into
//       totalDeductions and frozen into the line + snapshot at finalize.
//
// D7.2  ARREARS is paid through the run as a TYPED earning `arrears_paid` (computed input, also
//       override-able via lineOverrides.arrears_paid), folded into gross_earnings — distinct from the
//       generic other_earnings override so the payslip shows it as its own row.
//
// D7.3  EXTENDED NET FORMULA (supersedes D4.7 for Phase-4):
//         gross_earnings = earned_wages + arrears_paid + other_earnings + extras + overtime
//         net_payable    = gross_earnings
//                          − (epf + esi + pt + tds + penalties + other_deductions + loan_recovery)
//
// D7.4  CAP-AT-NET + ROLL-FORWARD (Indian wage law — a deduction can never drive net negative):
//       loan_recovery is capped at net_before_recovery = gross_earnings − (epf+esi+pt+tds+penalties+
//       other_deductions). If the proposed installment exceeds that, recover only what's left
//       (recover = max(0, min(proposed, net_before_recovery))) and surface the un-recovered remainder
//       in `loan_recovery_rolled_forward` (the route rolls it into the next run via the ledger). net is
//       therefore always ≥ 0.
// ----------------------------------------------------------------------------
// LOCKED MONEY decisions added in Phase-4 Day 9 (OT payout + comp-off — Risks R2 / R5 / R7):
//
// D9.1  OT PAYOUT (resolves R2 — OT money was silently dropped: overtimeFinal was hard-coded 0).
//       OT money is now COMPUTED from tracked minutes via a per-group model. Three models live in
//       payroll_groups.rules.overtime_model:
//         fixed              → ₹/hr flat:  amount = (minutes/60) × overtime_rate
//         multiplier         → wage × mult: amount = (minutes/60) × hourlyBase × overtime_multiplier
//         hourly_from_salary → (DEFAULT)   amount = (minutes/60) × hourlyBase × weekendOrWeekday-mult
//       where hourlyBase = dailyWage / OT_HOURS_PER_DAY (8h standard working day). The DEFAULT model
//       is `hourly_from_salary` with 1.5× on weekday minutes and 2.0× on weekend+holiday minutes.
//       For `multiplier`, overtime_multiplier applies uniformly (one rate); for `fixed`, overtime_rate
//       is a flat ₹/hr with no weekday/weekend split. Weekday vs weekend+holiday minutes are passed in
//       split (attendance.overtime_minutes_weekday / _weekend; their sum is the legacy overtime_minutes,
//       which is the back-compat fallback when no split is supplied → treated as all weekday).
//
// D9.2  OT TOGGLE (resolves R5 — toggle/threshold semantics). `overtime_enabled=off` (groupConfig
//       .overtime_enabled === false) ZEROES the PAYOUT path only — minutes still flow in for audit
//       (the route keeps tracking + re-derives them). overtimeFinal flows through the SAME override
//       precedence as Day-7 loan: an explicit lineOverrides.overtime (incl. 0) wins over the computed
//       value, so a recompute wipes neither a computed OT nor a manual override. The OT rate + minutes
//       + amount are FROZEN into the snapshot at finalize (FINALIZE-IMMUTABILITY).
//
//       Note on R5 minute re-derivation: the per-row overtime_minutes were stamped with the hard
//       OT_GRACE_MIN=30 at punch-out. The route RE-DERIVES minutes at run time from raw punch_in/out +
//       the tenant overtime_threshold_min (mirrors how penalties re-derive), so a threshold change is
//       consistent for the whole month — this engine consumes the already-re-derived split.
//
// D9.3  COMP-OFF (resolves R7 — double-pay). Comp-off is a seeded paid leave type COMP_OFF
//       (is_paid, is_compoff). It is MUTUALLY EXCLUSIVE with off-day cash: when comp-off is on
//       (groupConfig.compoff_enabled === true) the engine sets the EFFECTIVE off_day_multiplier to 0
//       for off-day-worked days (the worker earns a COMP_OFF leave CREDIT instead of cash — the route
//       credits the balance + the credit expires per a window). The XOR is enforced HERE so the engine
//       can NEVER pay both off-day cash AND grant a credit for the same day. The snapshot freezes the
//       comp-off-credited day count + the effective off-day multiplier actually paid.
// ----------------------------------------------------------------------------

const { round2, roundRupee } = require('./statutory/money');
const { computeEpf } = require('./statutory/epf');
const { computeEsi } = require('./statutory/esi');
const { computePt } = require('./statutory/pt');

const VALID_BASES = [
  'calendar_days', 'working_days', 'fixed_26', 'fixed_custom', 'flexible_entitlement',
];
const FIXED_DIVISOR = 26;

// D9.1 — OT money models + defaults. hourlyBase = dailyWage / OT_HOURS_PER_DAY (a standard 8h day).
const VALID_OT_MODELS = ['fixed', 'multiplier', 'hourly_from_salary'];
const DEFAULT_OT_MODEL = 'hourly_from_salary';          // LOCKED tenant default (Open-Q #1)
const OT_HOURS_PER_DAY = 8;                              // standard working-day hours for the hourly base
const DEFAULT_OT_WEEKDAY_MULT = 1.5;                    // LOCKED 1.5× weekday
const DEFAULT_OT_WEEKEND_MULT = 2.0;                    // LOCKED 2.0× weekend + holiday
const DEFAULT_OT_MULTIPLIER = 1.5;                      // `multiplier` model: uniform default when unset

// ----------------------------------------------------------------------------
// D4.1 — gross-anchored 2-pass head expander. PURE.
// Expands `grossMonthly` through the group heads (Basic → percent_of_basic → balancing residual)
// and returns the per-head amounts + the is_pf_wage / is_esi_wage sub-totals.
// ----------------------------------------------------------------------------
function expandHeads(grossMonthly, heads) {
  const gross = Math.max(0, Number(grossMonthly) || 0);
  const errors = [];

  const lines = (heads || []).map((h) => ({
    key: h.key,
    name: h.name || h.key,
    calc_type: h.calc_type || 'fixed',
    calc_value: h.calc_value === undefined || h.calc_value === null ? null : Number(h.calc_value),
    is_pf_wage: !!h.is_pf_wage,
    is_esi_wage: !!h.is_esi_wage,
    sort_order: h.sort_order || 0,
    amount_monthly: 0,
  }));

  // Pass A — fixed + percent_of_gross (% of the employee GROSS, not a CTC-derived target).
  for (const l of lines) {
    if (l.calc_type === 'fixed') l.amount_monthly = round2(l.calc_value || 0);
    else if (l.calc_type === 'percent_of_gross') l.amount_monthly = round2(((l.calc_value || 0) / 100) * gross);
  }

  // BASIC resolved in pass A.
  const basicLines = lines.filter((l) => l.key === 'BASIC');
  if (basicLines.length > 1) errors.push('multiple_basic_heads');
  const basicMonthly = basicLines.length ? basicLines[0].amount_monthly : 0;

  // Pass B — percent_of_basic (depends on the resolved Basic).
  for (const l of lines) {
    if (l.calc_type === 'percent_of_basic') l.amount_monthly = round2(((l.calc_value || 0) / 100) * basicMonthly);
  }

  // Pass C — balancing earning absorbs the residual to reconcile heads back to GROSS (≤1).
  const balancing = lines.filter((l) => l.calc_type === 'balancing');
  if (balancing.length > 1) errors.push('multiple_balancing_heads');
  const nonBalancing = lines
    .filter((l) => l.calc_type !== 'balancing')
    .reduce((s, l) => s + l.amount_monthly, 0);
  if (balancing.length >= 1) {
    const residual = round2(gross - nonBalancing);
    if (residual < 0) errors.push('over_allocated');
    balancing[0].amount_monthly = residual < 0 ? 0 : residual;
    for (let i = 1; i < balancing.length; i += 1) balancing[i].amount_monthly = 0;
  }

  // Clamp negatives (a negative input is a config error, not a credit) + round.
  for (const l of lines) {
    if (l.amount_monthly < 0) { errors.push(`negative_amount:${l.key}`); l.amount_monthly = 0; }
    l.amount_monthly = round2(l.amount_monthly);
  }

  const headsSum = round2(lines.reduce((s, l) => s + l.amount_monthly, 0));
  const pfWageMonthly = round2(lines.filter((l) => l.is_pf_wage).reduce((s, l) => s + l.amount_monthly, 0));
  const esiWageMonthly = round2(lines.filter((l) => l.is_esi_wage).reduce((s, l) => s + l.amount_monthly, 0));
  // Reconciliation drift (rounding-tolerant) — when no balancing head soaks the residual the heads
  // may not sum to gross; we surface it but ALWAYS anchor proration to the employee gross.
  const reconciled = Math.abs(round2(gross - headsSum)) <= 0.5;
  if (heads && heads.length && !reconciled) errors.push('heads_not_reconciled');

  return {
    gross_monthly: gross,
    basic_monthly: round2(basicMonthly),
    heads: lines,
    heads_sum_monthly: headsSum,
    pf_wage_monthly: pfWageMonthly,
    esi_wage_monthly: esiWageMonthly,
    reconciled,
    errors,
  };
}

// Recurring non-statutory deductions use the same resolved gross/basic anchors as
// the earning heads. Payroll Groups rejects unsupported balancing/CTC forms, so
// every accepted row is computed here instead of being silently stored and ignored.
function expandDeductionHeads(grossMonthly, basicMonthly, heads, earnedRatio = 1) {
  const gross = Math.max(0, Number(grossMonthly) || 0);
  const basic = Math.max(0, Number(basicMonthly) || 0);
  const ratio = Math.max(0, Math.min(1, Number(earnedRatio) || 0));
  const errors = [];
  const lines = (heads || []).map((h) => {
    const value = Math.max(0, Number(h.calc_value) || 0);
    let full = 0;
    if (h.calc_type === 'fixed') full = value;
    else if (h.calc_type === 'percent_of_gross') full = gross * value / 100;
    else if (h.calc_type === 'percent_of_basic') full = basic * value / 100;
    else errors.push(`unsupported_calc_type:${h.key || 'unknown'}`);
    const amountMonthly = round2(Math.max(0, full));
    return {
      key: h.key,
      name: h.name || h.key,
      calc_type: h.calc_type,
      calc_value: value,
      amount_monthly: amountMonthly,
      amount_earned: round2(amountMonthly * ratio),
    };
  });
  return {
    lines,
    total_monthly: round2(lines.reduce((s, l) => s + l.amount_monthly, 0)),
    total_earned: round2(lines.reduce((s, l) => s + l.amount_earned, 0)),
    errors,
  };
}

// ----------------------------------------------------------------------------
// D4.2 — subtractive, per-basis paid-day ratio + divisor. PURE.
// Returns { paid_days, divisor, ratio (clamped [0,1]), basis }.
// ----------------------------------------------------------------------------
function paidDayRatio(basis, att) {
  // Payroll V2 passes a full-period policy denominator separately from the
  // employee's clipped active/to-date span. Legacy aliases deliberately mean
  // "full period = active period" so older callers keep identical maths.
  const calendar = Math.max(0,
    Number(att.full_calendar_days ?? att.calendar_days) || 0);
  const activeCalendar = Math.max(0,
    Number(att.active_calendar_days ?? att.calendar_days) || 0);
  const working = Math.max(0,
    Number(att.full_working_days ?? att.working_days) || 0);
  const activeWorking = Math.max(0,
    Number(att.active_working_days ?? att.working_days) || 0);
  const unpaid = Math.max(0, Number(att.unpaid_days) || 0);
  const absent = Math.max(0, Number(att.absent_days) || 0);
  const half = Math.max(0, Number(att.half_days) || 0);
  const paidHalfDayTopup = Math.max(0,
    Number(att.paid_half_day_topup) || 0);

  // The LOP domain that DOCKS pay: unpaid (LWP) + absent + half-day halves. Paid leave, weekly-offs
  // and holidays are NOT in here (they live inside the divisor and are fully paid) → perfect
  // attendance ⇒ ratio 1.0 even in a month with company holidays.
  const halfDayLop = Math.max(0, 0.5 * half - paidHalfDayTopup);
  const lop = unpaid + absent + halfDayLop;

  let divisor;
  let paidDays;
  let activeRequiredDays;
  if (basis === 'fixed_26') {
    divisor = FIXED_DIVISOR;
    paidDays = FIXED_DIVISOR - lop;            // capped: present-all ⇒ 26/26 = 1.0
    activeRequiredDays = att.active_fixed_days != null
      ? Math.max(0, Number(att.active_fixed_days) || 0)
      : (att.full_calendar_days != null || att.active_calendar_days != null)
        ? (calendar > 0 ? FIXED_DIVISOR * activeCalendar / calendar : 0)
        : FIXED_DIVISOR;
  } else if (basis === 'fixed_custom') {
    divisor = Math.max(0, Number(att.fixed_divisor) || 0);
    activeRequiredDays = att.active_fixed_days != null
      ? Math.max(0, Number(att.active_fixed_days) || 0)
      : (att.full_calendar_days != null || att.active_calendar_days != null)
        ? (calendar > 0 ? divisor * activeCalendar / calendar : 0)
        : divisor;
  } else if (basis === 'flexible_entitlement') {
    const fullFlex = Math.max(0,
      Number(att.full_flex_off_entitlement ?? att.flex_off_entitlement) || 0);
    const activeFlex = Math.max(0,
      Number(att.active_flex_off_entitlement ?? att.flex_off_entitlement) || 0);
    divisor = Math.max(0, calendar - fullFlex);
    activeRequiredDays = Math.max(0, activeCalendar - activeFlex);
  } else if (basis === 'working_days') {
    divisor = working;
    paidDays = working - lop;                   // SAME domain as the divisor
    activeRequiredDays = activeWorking;
  } else { // calendar_days (default)
    divisor = calendar;
    activeRequiredDays = activeCalendar;
  }

  activeRequiredDays = Math.max(0, Math.min(divisor, activeRequiredDays));
  paidDays = Math.max(0, activeRequiredDays - lop);

  // RAW (un-rounded) ratio drives the earned-money maths so the rupee result is exact
  // (gross 30000 × 28/30 = 28000 exactly; a pre-rounded 0.93 would wrongly yield 27900).
  let ratioRaw = divisor > 0 ? paidDays / divisor : 0;
  if (ratioRaw < 0) ratioRaw = 0;
  if (ratioRaw > 1) ratioRaw = 1;               // clamp: present-all never exceeds full pay

  return {
    paid_days: round2(paidDays),
    divisor: round2(divisor),
    full_divisor: round2(divisor),
    active_required_days: round2(activeRequiredDays),
    payable_required_days: round2(paidDays),
    ratio_raw: ratioRaw,
    ratio: round2(ratioRaw),                     // 2dp display ratio
    basis,
  };
}

// Daily wage for off-day comp + the fixed_26 per-day reference. Basis-aware divisor.
function dailyWage(basis, gross, att) {
  const divisor = paidDayRatio(basis, att).divisor;
  return divisor > 0 ? round2(gross / divisor) : 0;
}

// ----------------------------------------------------------------------------
// D9.1 — OT payout. PURE. Converts tracked OT minutes → money via the per-group model.
//   model `fixed`              → (minutes/60) × rate                         (flat ₹/hr, no day split)
//   model `multiplier`         → (minutes/60) × hourlyBase × multiplier      (uniform, no day split)
//   model `hourly_from_salary` → (weekdayMin/60) × hourlyBase × weekdayMult
//                              + (weekendMin/60) × hourlyBase × weekendMult  (DEFAULT, day-split)
// `dWage` is the basis-aware daily wage; hourlyBase = dWage / OT_HOURS_PER_DAY.
// Returns { amount, model, rate, weekdayMinutes, weekendMinutes, totalMinutes, hourlyBase,
//           weekdayMultiplier, weekendMultiplier } — all frozen into the snapshot.
function computeOvertimePay({ model, otConfig = {}, dWage = 0, weekdayMinutes = 0, weekendMinutes = 0 }) {
  const m = VALID_OT_MODELS.includes(model) ? model : DEFAULT_OT_MODEL;
  const wkMin = Math.max(0, Number(weekdayMinutes) || 0);
  const weMin = Math.max(0, Number(weekendMinutes) || 0);
  const totalMin = wkMin + weMin;
  const hourlyBase = round2((Number(dWage) || 0) / OT_HOURS_PER_DAY);

  let amount;
  let rate = null;                 // a single ₹/hr (fixed) or multiplier (multiplier) for the snapshot
  let weekdayMultiplier = null;
  let weekendMultiplier = null;

  if (m === 'fixed') {
    rate = Math.max(0, Number(otConfig.overtime_rate) || 0); // ₹/hr flat
    amount = round2((totalMin / 60) * rate);
  } else if (m === 'multiplier') {
    const mult = Number.isFinite(Number(otConfig.overtime_multiplier)) && Number(otConfig.overtime_multiplier) > 0
      ? Number(otConfig.overtime_multiplier) : DEFAULT_OT_MULTIPLIER;
    rate = mult;
    amount = round2((totalMin / 60) * hourlyBase * mult);
  } else { // hourly_from_salary (DEFAULT) — weekday vs weekend+holiday split
    weekdayMultiplier = Number.isFinite(Number(otConfig.overtime_multiplier)) && Number(otConfig.overtime_multiplier) > 0
      ? Number(otConfig.overtime_multiplier) : DEFAULT_OT_WEEKDAY_MULT;
    weekendMultiplier = Number.isFinite(Number(otConfig.overtime_weekend_multiplier)) && Number(otConfig.overtime_weekend_multiplier) > 0
      ? Number(otConfig.overtime_weekend_multiplier) : DEFAULT_OT_WEEKEND_MULT;
    amount = round2(
      (wkMin / 60) * hourlyBase * weekdayMultiplier +
      (weMin / 60) * hourlyBase * weekendMultiplier
    );
  }

  return {
    amount: Math.max(0, amount),
    model: m,
    rate,
    weekdayMultiplier,
    weekendMultiplier,
    hourlyBase,
    weekdayMinutes: wkMin,
    weekendMinutes: weMin,
    totalMinutes: totalMin,
  };
}

/**
 * Compute ONE employee's payroll line + the frozen snapshot.
 *
 * @param {object} o
 * @param {object} o.employee  { monthly_salary, pf_applicable, esi_applicable, gender, disabled? }
 * @param {object} o.groupConfig  { gross_wages_heads, daily_wage_basis, off_day_comp_multiplier,
 *                                   pf_enabled, esi_enabled, pt_enabled, tds_enabled, apply_pf_ceiling?,
 *                                   D9: overtime_enabled?, overtime_model?, overtime_rate?,
 *                                   overtime_multiplier?, overtime_weekend_multiplier?, compoff_enabled? }
 * @param {object} o.attendance  { full_days, half_days, off_days, off_days_worked, paid_leave_days,
 *                                 paid_half_day_topup?, unpaid_days, absent_days?, calendar_days,
 *                                 working_days, holiday_days,
 *                                 overtime_minutes, penalty_amount,
 *                                 D9: overtime_minutes_weekday?, overtime_minutes_weekend? (split; sum
 *                                 to overtime_minutes — when absent, the legacy total is all weekday) }
 * @param {Array}  [o.ptSlabs=[]]  professional_tax_slabs rows for the employee's state
 * @param {number} [o.extras=0]  ad-hoc earning (e.g. overtime payout resolved upstream)
 * @param {number} [o.otherEarnings=0]  any other one-off earning
 * @param {number} [o.loanRecovery=0]  D7.1 computed loan installment (route resolves it from the
 *                                      schedule as "outstanding − already-recovered-by-THIS-run").
 * @param {number} [o.arrearsPaid=0]  D7.2 computed arrears payout (route resolves from outstanding arrears).
 * @param {object} [o.lineOverrides]  { other_earnings, extras, overtime, other_deductions, penalties,
 *                                       loan_recovery, arrears_paid }
 * @param {number|null} [o.month=null]  1–12 (PT special-month aware)
 * @returns {object} the full line + a `snapshot` object
 */
function computePayrollLine({
  employee = {},
  groupConfig = {},
  attendance = {},
  ptSlabs = [],
  extras = 0,
  otherEarnings = 0,
  loanRecovery = 0,
  arrearsPaid = 0,
  lineOverrides = {},
  adjustments = {},
  month = null,
} = {}) {
  const errors = [];
  const ov = lineOverrides || {};
  const adj = adjustments || {};

  const payBasis = employee.pay_basis === 'daily' ? 'daily' : 'monthly';
  const rateAmount = Math.max(0,
    Number(employee.rate_amount ?? employee.monthly_salary) || 0);
  const basis = VALID_BASES.includes(groupConfig.daily_wage_basis)
    ? groupConfig.daily_wage_basis
    : 'calendar_days';

  const attendanceForBasis = {
    ...attendance,
    fixed_divisor: groupConfig.fixed_divisor ?? attendance.fixed_divisor,
    flex_off_entitlement: attendance.flex_off_entitlement
      ?? groupConfig.flex_off_entitlement_days ?? 0,
    full_flex_off_entitlement: attendance.full_flex_off_entitlement
      ?? attendance.flex_off_entitlement
      ?? groupConfig.flex_off_entitlement_days ?? 0,
    active_flex_off_entitlement: attendance.active_flex_off_entitlement
      ?? attendance.flex_off_entitlement
      ?? groupConfig.flex_off_entitlement_days ?? 0,
  };

  // Resolve the period divisor before expanding heads. For a daily contract the
  // reference gross is rate x standard days; the actual base is rate x payable
  // attendance credits. A monthly contract keeps the subtractive LOP model.
  const rd = paidDayRatio(basis, attendanceForBasis);
  const lopDays = round2(
    Math.max(0, Number(attendance.unpaid_days) || 0)
    + Math.max(0, Number(attendance.absent_days) || 0)
    + Math.max(0,
      0.5 * Math.max(0, Number(attendance.half_days) || 0)
      - Math.max(0, Number(attendance.paid_half_day_topup) || 0))
  );
  const payableDailyCredits = round2(
    Math.max(0, Number(attendance.full_days) || 0)
    + 0.5 * Math.max(0, Number(attendance.half_days) || 0)
    + Math.max(0, Number(attendance.paid_leave_days) || 0)
  );
  const resolvedPaidDays = payBasis === 'daily' ? payableDailyCredits : rd.paid_days;
  const grossWages = payBasis === 'daily'
    ? round2(rateAmount * rd.divisor)
    : rateAmount;

  // ---- D4.1 head expansion (gross-anchored) -----------------------------------------------
  const expansion = expandHeads(grossWages, groupConfig.gross_wages_heads || []);
  for (const e of expansion.errors) errors.push(`heads:${e}`);

  // ---- D4.2 subtractive per-basis ratio ---------------------------------------------------
  const earnedGross = payBasis === 'daily'
    ? Math.max(0, round2(rateAmount * payableDailyCredits))
    : Math.min(grossWages, Math.max(0, round2(grossWages * rd.ratio_raw)));
  // Daily contracts can legitimately earn above the policy reference divisor
  // (for example 31 attended days against a 27-day flexible-off divisor). Keep
  // that ratio above 1 so PF/ESI wage bases and earned salary heads include the
  // extra base-wage days. Monthly contracts remain capped at one salary.
  const rawEarnedToReference = grossWages > 0
    ? Math.max(0, earnedGross / grossWages) : 0;
  const ratioRaw = payBasis === 'daily'
    ? rawEarnedToReference : Math.min(1, rawEarnedToReference);
  const ratio = round2(ratioRaw);
  const pricedLopDays = Math.min(lopDays, rd.active_required_days);
  const lopDeduction = payBasis === 'daily'
    ? round2(rateAmount * lopDays)
    : round2(dailyWage(basis, grossWages, attendanceForBasis) * pricedLopDays);
  const inactiveProrationDeduction = payBasis === 'monthly'
    ? round2(Math.max(0,
      grossWages - (grossWages * rd.active_required_days / Math.max(1, rd.divisor))))
    : 0;

  // Earned gross + earned statutory bases (LOP-prorated on the RAW ratio). Clamp to [0, gross].
  const earnedPfWage = round2(expansion.pf_wage_monthly * ratioRaw);   // EPF on EARNED Basic+DA
  const earnedEsiGross = round2(expansion.esi_wage_monthly * ratioRaw); // ESI contribution on EARNED
  const fullEsiGross = expansion.esi_wage_monthly;                   // ESI eligibility on FULL

  // ---- D4.3 off-day-worked (+ D9.3 comp-off XOR) ------------------------------------------
  const offDaysWorked = Math.max(0, Number(attendance.off_days_worked) || 0);
  const offMultiplier = Number(groupConfig.off_day_comp_multiplier);
  const offMultConfigured = Number.isFinite(offMultiplier) && offMultiplier >= 0 ? offMultiplier : 1;
  const dWage = payBasis === 'daily'
    ? rateAmount
    : dailyWage(basis, grossWages, attendanceForBasis);
  // D9.3 — comp-off is MUTUALLY EXCLUSIVE with off-day cash. When comp-off is ON, the EFFECTIVE
  // off-day multiplier is 0 (the worker earns a COMP_OFF leave credit instead of cash; the route
  // credits the balance). The XOR is enforced here so the engine never pays both.
  const legacyCompoff = groupConfig.compoff_enabled === true;
  const offAction = ['none', 'cash', 'compoff'].includes(groupConfig.off_day_action)
    ? groupConfig.off_day_action
    : (legacyCompoff ? 'compoff' : 'cash');
  const compoffEnabled = offAction === 'compoff';
  const offMult = offAction === 'cash' ? offMultConfigured : 0;
  const offDayPay = round2(offDaysWorked * dWage * offMult);
  // Days that earned a comp-off CREDIT instead of cash (the route consumes this to credit balances).
  const scheduledCompoffDays = compoffEnabled ? offDaysWorked : 0;

  // Flexible monthly offs have no fixed weekday. Cash/comp-off is earned only
  // when attendance proves work ABOVE the required divisor; unused balance by
  // itself never creates money.
  const fullFlexOffEntitlement = Math.max(0,
    Number(attendanceForBasis.full_flex_off_entitlement) || 0);
  const activeFlexOffEntitlement = Math.max(0,
    Number(attendanceForBasis.active_flex_off_entitlement) || 0);
  const flexOffTaken = Math.max(0, Math.min(activeFlexOffEntitlement,
    Number(attendance.flex_off_taken) || 0));
  const regularWorkedCredits = round2(
    Math.max(0, Number(attendance.full_days) || 0)
    + 0.5 * Math.max(0, Number(attendance.half_days) || 0)
  );
  const unusedAvailable = Math.max(0, activeFlexOffEntitlement - flexOffTaken);
  const workedAboveRequirement = Math.max(0,
    regularWorkedCredits - rd.active_required_days);
  const unusedFlexOffDays = round2(Math.min(unusedAvailable, workedAboveRequirement));
  const unusedFlexAction = ['none', 'cash', 'compoff'].includes(groupConfig.unused_flex_off_action)
    ? groupConfig.unused_flex_off_action : 'none';
  const unusedFlexMultiplier = Number.isFinite(Number(groupConfig.unused_flex_off_multiplier))
    && Number(groupConfig.unused_flex_off_multiplier) >= 0
    ? Number(groupConfig.unused_flex_off_multiplier) : 1;
  // Daily employees already receive 1x in their attendance-earned base; only
  // the premium above 1x is extra. Monthly employees receive the configured
  // full extra-day factor because their base covers only the required divisor.
  const unusedFlexFactor = payBasis === 'daily'
    ? Math.max(0, unusedFlexMultiplier - 1)
    : unusedFlexMultiplier;
  const unusedFlexOffPay = unusedFlexAction === 'cash'
    ? round2(unusedFlexOffDays * dWage * unusedFlexFactor) : 0;
  const flexibleCompoffDays = unusedFlexAction === 'compoff' ? unusedFlexOffDays : 0;
  const compoffDaysCredited = round2(scheduledCompoffDays + flexibleCompoffDays);

  // ---- Earnings assembly (D4.5 overrides win where provided) -------------------------------
  const computedOtherEarnings = round2(
    (Number(otherEarnings) || 0) + offDayPay + unusedFlexOffPay
  );
  const otherEarningsFinal = ov.other_earnings !== undefined && ov.other_earnings !== null
    ? round2(Number(ov.other_earnings))
    : round2(computedOtherEarnings + (Number(adj.other_earning) || 0));
  const hasOtherEarningsOverride = ov.other_earnings !== undefined && ov.other_earnings !== null;
  const offDayPayApplied = hasOtherEarningsOverride ? 0 : offDayPay;
  const unusedFlexOffPayApplied = hasOtherEarningsOverride ? 0 : unusedFlexOffPay;
  const otherEarningAdjustmentApplied = hasOtherEarningsOverride
    ? 0 : Math.max(0, round2(Number(adj.other_earning) || 0));
  // Residual absorbs legacy input and any final cent of rounding, guaranteeing
  // that the four atomic rows sum exactly to persisted other_earnings.
  const residualLegacyOtherEarningApplied = round2(
    otherEarningsFinal - offDayPayApplied - unusedFlexOffPayApplied
      - otherEarningAdjustmentApplied
  );
  const extrasFinal = ov.extras !== undefined && ov.extras !== null
    ? round2(Number(ov.extras)) : round2(Number(extras) || 0);
  const incentiveFinal = Math.max(0, round2(Number(adj.incentive) || 0));

  // ---- D9.1/D9.2 OVERTIME payout (resolves R2 — was hard-coded 0) --------------------------
  // Minutes come in already re-derived by the route (R5: raw punches + tenant threshold). Split
  // into weekday vs weekend+holiday for the day-aware model; fall back to the legacy single total
  // (treated as all weekday) when no split is supplied so the 54 Phase-3 fixtures stay green.
  const otEnabled = groupConfig.overtime_enabled !== false; // default on; off ZEROES the payout path
  const legacyOtMinutes = Math.max(0, Number(attendance.overtime_minutes) || 0);
  const hasOtSplit = attendance.overtime_minutes_weekday !== undefined
    || attendance.overtime_minutes_weekend !== undefined;
  const otWeekdayMin = hasOtSplit ? Math.max(0, Number(attendance.overtime_minutes_weekday) || 0) : legacyOtMinutes;
  const otWeekendMin = hasOtSplit ? Math.max(0, Number(attendance.overtime_minutes_weekend) || 0) : 0;
  // When OT is disabled, pay 0 but keep the tracked minutes (audit) — do NOT zero the split.
  const ot = computeOvertimePay({
    model: groupConfig.overtime_model,
    otConfig: {
      overtime_rate: groupConfig.overtime_rate,
      overtime_multiplier: groupConfig.overtime_multiplier,
      overtime_weekend_multiplier: groupConfig.overtime_weekend_multiplier,
    },
    dWage,
    weekdayMinutes: otWeekdayMin,
    weekendMinutes: otWeekendMin,
  });
  const overtimeComputed = otEnabled ? ot.amount : 0; // toggle zeros the PAYOUT, not the tracking
  // Same override precedence as Day-7 loan: an explicit lineOverrides.overtime (incl. 0) wins.
  const overtimeOverride = adj.overtime_override !== undefined
    ? adj.overtime_override : ov.overtime;
  const overtimeFinal = overtimeOverride !== undefined && overtimeOverride !== null
    ? round2(Number(overtimeOverride)) : overtimeComputed;

  // D7.2 — arrears as a TYPED earning (computed input, override-able), distinct from other_earnings.
  const arrearsOverride = adj.arrears_override !== undefined
    ? adj.arrears_override : ov.arrears_paid;
  const arrearsPaidFinal = arrearsOverride !== undefined && arrearsOverride !== null
    ? Math.max(0, round2(Number(arrearsOverride)))
    : Math.max(0, round2(Number(arrearsPaid) || 0));

  const grossEarnings = round2(
    earnedGross + arrearsPaidFinal + incentiveFinal
      + otherEarningsFinal + extrasFinal + overtimeFinal
  );

  // ---- D4.4 statutory orchestration -------------------------------------------------------
  const pfEnabled = groupConfig.pf_enabled !== false; // default on
  const esiEnabled = groupConfig.esi_enabled !== false;
  const ptEnabled = groupConfig.pt_enabled !== false;
  const tdsEnabled = !!groupConfig.tds_enabled; // honoured only as a placeholder flag (TDS descoped)
  const applyPfCeiling = groupConfig.apply_pf_ceiling !== false; // default true (₹15k ceiling)
  const pfActive = pfEnabled && employee.pf_applicable !== false;
  const esiActive = esiEnabled && employee.esi_applicable !== false;

  // EPF on EARNED Basic+DA, ₹15k ceiling.
  const epfRes = pfActive
    ? computeEpf({ basicPlusDaMonthly: earnedPfWage, applyWageCeiling: applyPfCeiling })
    : null;
  const epfProposed = epfRes ? epfRes.employee_pf : 0;

  // ESI eligibility on FULL gross, contribution on EARNED gross.
  const disabled = !!employee.disabled;
  const esiEligible = esiActive
    ? computeEsi({ grossMonthly: fullEsiGross, disabled }).applicable
    : false;
  const esiRes = esiEligible ? computeEsi({ grossMonthly: earnedEsiGross, disabled }) : null;
  const esiProposed = esiRes ? esiRes.employee_esi : 0;

  // PT slab on FULL monthly gross (LOP must not drop the slab).
  const ptRes = ptEnabled
    ? computePt({ slabs: ptSlabs, grossMonthly: grossWages, gender: employee.gender || 'all', month })
    : null;
  const ptProposed = ptRes ? ptRes.this_month_tax : 0;

  // TDS descoped v1 → always 0; mode recorded in the snapshot.
  const tdsProposed = 0;
  const tdsMode = 'manual';

  // ---- Deductions (D4.6 penalty single-source; D4.5 overrides) ----------------------------
  const attendanceFine = ov.penalties !== undefined && ov.penalties !== null
    ? Math.max(0, round2(Number(ov.penalties)))
    : Math.max(0, round2(Number(attendance.penalty_amount) || 0));
  const manualFine = Math.max(0, round2(Number(adj.manual_fine) || 0));
  const penaltiesProposed = round2(attendanceFine + manualFine);

  const recurring = expandDeductionHeads(
    grossWages, expansion.basic_monthly,
    groupConfig.other_deduction_heads || [], ratioRaw
  );
  for (const e of recurring.errors) errors.push(`deductions:${e}`);
  const salaryDeduction = Math.max(0, round2(Number(adj.salary_deduction) || 0));
  const otherAdjustmentDeduction = Math.max(0, round2(Number(adj.other_deduction) || 0));
  const legacyOtherDeduction = ov.other_deductions !== undefined && ov.other_deductions !== null
    ? Math.max(0, round2(Number(ov.other_deductions))) : recurring.total_earned;
  const otherDeductionsProposed = round2(
    legacyOtherDeduction + salaryDeduction + otherAdjustmentDeduction
  );

  // ---- D7.1 loan recovery: a SEPARATE dimension (NOT other_deductions), computed-but-override-able.
  // The proposed installment is the computed input (the route resolves it from the schedule); an
  // explicit lineOverrides.loan_recovery (incl. 0) wins, mirroring the lineOverrides precedence.
  const loanOverride = adj.loan_recovery_override !== undefined
    ? adj.loan_recovery_override : ov.loan_recovery;
  const loanRecoveryProposed = loanOverride !== undefined && loanOverride !== null
    ? Math.max(0, round2(Number(loanOverride)))
    : Math.max(0, round2(Number(loanRecovery) || 0));

  // ---- D7.3/D7.4 net payable with cap-at-net + roll-forward -------------------------------
  // First the NON-loan deductions, then cap the loan installment at what's left so net never < 0.
  // A payslip must reconcile even when extremely heavy LOP leaves less pay than
  // the proposed statutory amounts. Apply them in deterministic PF -> ESI -> PT
  // -> TDS order, expose every uncollected rupee, and never let deductions
  // exceed gross. Normal payroll is unchanged because the room is sufficient.
  let statutoryRoom = grossEarnings;
  const applyStatutory = (proposed) => {
    const applied = round2(Math.min(Math.max(0, proposed), statutoryRoom));
    statutoryRoom = Math.max(0, round2(statutoryRoom - applied));
    return applied;
  };
  const epf = applyStatutory(epfProposed);
  const esi = applyStatutory(esiProposed);
  const pt = applyStatutory(ptProposed);
  const tds = applyStatutory(tdsProposed);
  const statutoryUncollected = {
    epf: round2(epfProposed - epf),
    esi: round2(esiProposed - esi),
    pt: round2(ptProposed - pt),
    tds: round2(tdsProposed - tds),
  };
  const statutoryUncollectedTotal = round2(Object.values(statutoryUncollected)
    .reduce((sum, amount) => sum + amount, 0));
  if (statutoryUncollectedTotal > 0) errors.push('statutory_deductions_capped_at_gross');
  const mandatoryDeductions = round2(epf + esi + pt + tds);
  let discretionaryRoom = Math.max(0, round2(grossEarnings - mandatoryDeductions));
  const penaltiesFinal = round2(Math.min(penaltiesProposed, discretionaryRoom));
  discretionaryRoom = Math.max(0, round2(discretionaryRoom - penaltiesFinal));
  const otherDeductionsFinal = round2(Math.min(otherDeductionsProposed, discretionaryRoom));
  discretionaryRoom = Math.max(0, round2(discretionaryRoom - otherDeductionsFinal));
  // Freeze an atomic applied allocation so the UI never displays the persisted
  // aggregate plus its proposed components (double counting). Allocation is
  // deterministic and remains reconciled when cap-at-net applies.
  const attendanceFineApplied = round2(Math.min(attendanceFine, penaltiesFinal));
  const manualFineApplied = round2(Math.min(
    manualFine, Math.max(0, penaltiesFinal - attendanceFineApplied)
  ));
  const recurringLegacyDeductionApplied = round2(Math.min(
    legacyOtherDeduction, otherDeductionsFinal
  ));
  const salaryDeductionApplied = round2(Math.min(
    salaryDeduction,
    Math.max(0, otherDeductionsFinal - recurringLegacyDeductionApplied)
  ));
  const otherAdjustmentDeductionApplied = round2(Math.min(
    otherAdjustmentDeduction,
    Math.max(0,
      otherDeductionsFinal - recurringLegacyDeductionApplied - salaryDeductionApplied)
  ));
  const penaltiesRolledForward = round2(penaltiesProposed - penaltiesFinal);
  const otherDeductionsRolledForward = round2(otherDeductionsProposed - otherDeductionsFinal);
  const deductionsBeforeLoan = round2(
    mandatoryDeductions + penaltiesFinal + otherDeductionsFinal
  );
  const netBeforeLoan = Math.max(0, round2(grossEarnings - deductionsBeforeLoan));
  // Recover only what the net can bear; surface the un-recovered remainder for the route to roll forward.
  const loanRecoveryFinal = Math.max(0, round2(Math.min(loanRecoveryProposed, Math.max(0, netBeforeLoan))));
  const loanRecoveryRolledForward = round2(loanRecoveryProposed - loanRecoveryFinal);

  const totalDeductions = round2(deductionsBeforeLoan + loanRecoveryFinal);
  const netPayable = Math.max(0, round2(grossEarnings - totalDeductions));

  // ---- Frozen snapshot (Day 8 filing-grade payslip; M-PAYSLIP-1) --------------------------
  const snapshot = {
    basis,
    pay_basis: payBasis,
    rate_amount: rateAmount,
    divisor: rd.divisor,
    full_divisor: rd.full_divisor,
    active_required_days: rd.active_required_days,
    payable_required_days: rd.payable_required_days,
    full_calendar_days: Math.max(0,
      Number(attendanceForBasis.full_calendar_days ?? attendanceForBasis.calendar_days) || 0),
    active_calendar_days: Math.max(0,
      Number(attendanceForBasis.active_calendar_days ?? attendanceForBasis.calendar_days) || 0),
    full_working_days: Math.max(0,
      Number(attendanceForBasis.full_working_days ?? attendanceForBasis.working_days) || 0),
    active_working_days: Math.max(0,
      Number(attendanceForBasis.active_working_days ?? attendanceForBasis.working_days) || 0),
    paid_days: resolvedPaidDays,
    daily_wage: dWage,
    lop_days: lopDays,
    lop_deduction: lopDeduction,
    inactive_proration_deduction: inactiveProrationDeduction,
    payable_daily_credits: payableDailyCredits,
    paid_half_day_topup: Math.max(0,
      Number(attendance.paid_half_day_topup) || 0),
    flex_off_entitlement: fullFlexOffEntitlement,
    full_flex_off_entitlement: fullFlexOffEntitlement,
    active_flex_off_entitlement: activeFlexOffEntitlement,
    flex_off_taken: flexOffTaken,
    unused_flex_off_days: unusedFlexOffDays,
    unused_flex_off_pay: unusedFlexOffPay,
    flexible_off: {
      entitlement: fullFlexOffEntitlement,
      active_entitlement: activeFlexOffEntitlement,
      taken: flexOffTaken,
      regular_worked_credits: regularWorkedCredits,
      worked_above_requirement: round2(workedAboveRequirement),
      unused_days_paid_or_credited: unusedFlexOffDays,
      action: unusedFlexAction,
      multiplier: unusedFlexMultiplier,
      pay: unusedFlexOffPay,
      compoff_days: flexibleCompoffDays,
    },
    earning_application: {
      off_day_pay: offDayPayApplied,
      unused_flex_off_pay: unusedFlexOffPayApplied,
      other_earning_adjustment: otherEarningAdjustmentApplied,
      residual_legacy_other_earning: residualLegacyOtherEarningApplied,
      other_earnings_override_applied: hasOtherEarningsOverride,
      other_earnings_total: otherEarningsFinal,
    },
    // D9.3 — the EFFECTIVE off-day multiplier actually paid (0 when comp-off claimed the day) + the
    // comp-off credit count, frozen so a post-finalize read shows exactly what was paid vs credited.
    off_day_multiplier: offMult,
    off_day_multiplier_configured: offMultConfigured,
    compoff_enabled: compoffEnabled,
    compoff_days_credited: compoffDaysCredited,
    // D9.1/D9.2 — OT rate + minutes + amount frozen (FINALIZE-IMMUTABILITY). enabled=false → paid 0
    // but the tracked minutes are still recorded for audit + re-enable.
    overtime: {
      enabled: otEnabled,
      model: ot.model,
      rate: ot.rate,                         // ₹/hr (fixed) or the multiplier (multiplier model)
      weekday_multiplier: ot.weekdayMultiplier,
      weekend_multiplier: ot.weekendMultiplier,
      hourly_base: ot.hourlyBase,
      weekday_minutes: ot.weekdayMinutes,
      weekend_minutes: ot.weekendMinutes,
      total_minutes: ot.totalMinutes,
      computed_amount: overtimeComputed,     // pre-override computed payout
      amount: overtimeFinal,                 // what actually flowed into gross (override-aware)
    },
    // D7 — recovery dimension frozen into the snapshot (FINALIZE-IMMUTABILITY): the recovered amount,
    // the originally-proposed installment, and any remainder the route must roll forward.
    loan_recovery: loanRecoveryFinal,
    loan_recovery_proposed: loanRecoveryProposed,
    loan_recovery_rolled_forward: loanRecoveryRolledForward,
    arrears_paid: arrearsPaidFinal,
    incentive: incentiveFinal,
    adjustment_amounts: {
      incentive: incentiveFinal,
      other_earning: Math.max(0, round2(Number(adj.other_earning) || 0)),
      manual_fine: manualFine,
      salary_deduction: salaryDeduction,
      other_deduction: otherAdjustmentDeduction,
      overtime_override: adj.overtime_override ?? null,
      loan_recovery_override: adj.loan_recovery_override ?? null,
      arrears_override: adj.arrears_override ?? null,
    },
    recurring_deductions: recurring,
    deduction_application: {
      attendance_fine: attendanceFine,
      manual_fine: manualFine,
      attendance_fine_applied: attendanceFineApplied,
      manual_fine_applied: manualFineApplied,
      penalties_proposed: penaltiesProposed,
      penalties_applied: penaltiesFinal,
      penalties_rolled_forward: penaltiesRolledForward,
      recurring_legacy_deduction_proposed: legacyOtherDeduction,
      salary_deduction_proposed: salaryDeduction,
      other_adjustment_deduction_proposed: otherAdjustmentDeduction,
      recurring_legacy_deduction_applied: recurringLegacyDeductionApplied,
      salary_deduction_applied: salaryDeductionApplied,
      other_adjustment_deduction_applied: otherAdjustmentDeductionApplied,
      other_proposed: otherDeductionsProposed,
      other_applied: otherDeductionsFinal,
      other_rolled_forward: otherDeductionsRolledForward,
      mandatory: mandatoryDeductions,
      statutory_uncollected: statutoryUncollected,
      statutory_uncollected_total: statutoryUncollectedTotal,
    },
    statutory: {
      proposed: { epf: epfProposed, esi: esiProposed, pt: ptProposed, tds: tdsProposed },
      applied: { epf, esi, pt, tds },
      uncollected: statutoryUncollected,
      uncollected_total: statutoryUncollectedTotal,
    },
    // Heads + flags + earned breakup, frozen.
    heads: expansion.heads.map((h) => ({
      key: h.key,
      name: h.name,
      calc_type: h.calc_type,
      calc_value: h.calc_value,
      is_pf_wage: h.is_pf_wage,
      is_esi_wage: h.is_esi_wage,
      amount_monthly: h.amount_monthly,
      amount_earned: round2(h.amount_monthly * ratioRaw),
    })),
    // Rates + bases used.
    pf_wage_full: expansion.pf_wage_monthly,
    pf_wage_earned: earnedPfWage,
    esi_gross_full: fullEsiGross,
    esi_gross_earned: earnedEsiGross,
    pt_gross_full: grossWages,
    // Statutory flags as resolved.
    flags: {
      pf_enabled: pfEnabled,
      esi_enabled: esiEnabled,
      pt_enabled: ptEnabled,
      tds_enabled: tdsEnabled,
      pf_applicable: employee.pf_applicable !== false,
      esi_applicable: employee.esi_applicable !== false,
      apply_pf_ceiling: applyPfCeiling,
      esi_eligible: esiEligible,
    },
    // Employer-side figures for the payslip (EPS / EDLI / employer-EPF / employer-ESI).
    employer: {
      epf: epfRes ? epfRes.employer_epf : 0,
      eps: epfRes ? epfRes.eps : 0,
      edli: epfRes ? epfRes.edli : 0,
      admin: epfRes ? epfRes.admin : 0,
      pf_total: epfRes ? epfRes.total_employer : 0,
      esi: esiRes ? esiRes.employer_esi : 0,
    },
    tds_mode: tdsMode, // descoped v1 — deducted manually
  };

  return {
    // Day breakdown.
    basis,
    pay_basis: payBasis,
    rate_amount: rateAmount,
    paid_days: resolvedPaidDays,
    divisor: rd.divisor,
    paid_day_ratio: ratio,
    lop_days: lopDays,
    lop_deduction: lopDeduction,
    paid_half_day_topup: Math.max(0,
      Number(attendance.paid_half_day_topup) || 0),
    inactive_proration_deduction: inactiveProrationDeduction,
    flex_off_entitlement: fullFlexOffEntitlement,
    active_flex_off_entitlement: activeFlexOffEntitlement,
    flex_off_taken: flexOffTaken,
    unused_flex_off_days: unusedFlexOffDays,
    unused_flex_off_pay: unusedFlexOffPay,
    off_days_worked: offDaysWorked,
    // Earnings.
    gross_wages: grossWages,
    earned_wages: earnedGross,
    off_day_pay: offDayPay,
    // D9.3 — comp-off credits earned this run (the route credits the COMP_OFF leave balance). When
    // compoff_enabled, off_day_pay is 0 (XOR) and these days are credited as paid leave instead.
    compoff_days_credited: compoffDaysCredited,
    arrears_paid: arrearsPaidFinal,
    incentive: incentiveFinal,
    other_earnings: otherEarningsFinal,
    extras: extrasFinal,
    overtime: overtimeFinal,
    gross_earnings: grossEarnings,
    // Statutory + deductions.
    epf,
    esi,
    pt,
    tds,
    penalties: penaltiesFinal,
    penalties_rolled_forward: penaltiesRolledForward,
    other_deductions: otherDeductionsFinal,
    other_deductions_rolled_forward: otherDeductionsRolledForward,
    // D7 — loan recovery as its own deduction line (NOT other_deductions); remainder rolls forward.
    loan_recovery: loanRecoveryFinal,
    loan_recovery_rolled_forward: loanRecoveryRolledForward,
    total_deductions: totalDeductions,
    statutory_uncollected: statutoryUncollectedTotal,
    // Net.
    net_payable: netPayable,
    // Diagnostics + frozen snapshot.
    snapshot,
    errors,
  };
}

module.exports = {
  computePayrollLine, expandHeads, expandDeductionHeads, paidDayRatio, dailyWage, computeOvertimePay,
  VALID_BASES,
  VALID_OT_MODELS, DEFAULT_OT_MODEL, OT_HOURS_PER_DAY,
  DEFAULT_OT_WEEKDAY_MULT, DEFAULT_OT_WEEKEND_MULT, DEFAULT_OT_MULTIPLIER,
};
