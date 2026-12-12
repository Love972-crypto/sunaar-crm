// ============================================================================
// HRMS Phase 3 / Day 4 — payroll RUN compute engine (PURE unit tests).
// ============================================================================
// No DB — exercises services/payrollRun.computePayrollLine directly. Runs anywhere:
//   node --test test/payrollRunCompute.test.js
// Covers the full Day-4 MONEY acceptance list: perfect-attendance-with-holidays per basis,
// unpaid-day proration, half-day, off-day-worked multiplier, paid-vs-unpaid leave, each
// statutory toggle on/off, an above-ESI-threshold-with-LOP employee, and a golden line.

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { computePayrollLine, expandHeads, paidDayRatio } = require('../src/services/payrollRun');
const { round2 } = require('../src/services/statutory/money');

// ---- fixtures --------------------------------------------------------------
// A standard 50/40/balance head set (gross-anchored). BASIC is the PF wage; all 3 are ESI wages.
const HEADS = [
  { key: 'BASIC', name: 'Basic', calc_type: 'percent_of_gross', calc_value: 50, is_pf_wage: true, is_esi_wage: true, sort_order: 10 },
  { key: 'HRA', name: 'HRA', calc_type: 'percent_of_basic', calc_value: 40, is_pf_wage: false, is_esi_wage: true, sort_order: 20 },
  { key: 'SPECIAL', name: 'Special Allowance', calc_type: 'balancing', calc_value: null, is_pf_wage: false, is_esi_wage: true, sort_order: 100 },
];

// PT slab: ₹0 below 15k, ₹200 above (single-state, gender 'all').
const PT_SLABS = [
  { state_code: 'MH', gender: 'all', income_from: 0, income_to: 15000, monthly_tax: 0 },
  { state_code: 'MH', gender: 'all', income_from: 15000.01, income_to: null, monthly_tax: 200 },
];

const baseGroup = (over = {}) => ({
  gross_wages_heads: HEADS,
  daily_wage_basis: 'calendar_days',
  off_day_comp_multiplier: 2,
  pf_enabled: true, esi_enabled: true, pt_enabled: true, tds_enabled: false,
  ...over,
});

// ===========================================================================
// D4.1 — gross-anchored head expander
// ===========================================================================
describe('D4.1 head expansion (gross-anchored, NOT computeStructure)', () => {
  const e = expandHeads(30000, HEADS);
  it('heads sum back to gross', () => assert.equal(e.heads_sum_monthly, 30000));
  it('BASIC = 50% of gross', () => assert.equal(e.basic_monthly, 15000));
  it('HRA = 40% of basic', () => assert.equal(e.heads.find((h) => h.key === 'HRA').amount_monthly, 6000));
  it('SPECIAL balances to gross', () => assert.equal(e.heads.find((h) => h.key === 'SPECIAL').amount_monthly, 9000));
  it('PF base = Σ(is_pf_wage) hand breakup', () => assert.equal(e.pf_wage_monthly, 15000));
  it('ESI base = Σ(is_esi_wage) hand breakup', () => assert.equal(e.esi_wage_monthly, 30000));
  it('reconciled, no errors', () => { assert.equal(e.reconciled, true); assert.deepEqual(e.errors, []); });
});

// ===========================================================================
// D4.2 — perfect attendance ⇒ ratio 1.0 on EVERY basis, even with holidays
// ===========================================================================
describe('D4.2 perfect attendance with company holidays ⇒ ratio 1.0 (every basis)', () => {
  // 30-day month, 4 weekly-offs, 2 holidays, employee present all working days, no LOP.
  const att = {
    calendar_days: 30, working_days: 24, holiday_days: 2,
    unpaid_days: 0, absent_days: 0, half_days: 0,
  };
  for (const basis of ['calendar_days', 'working_days', 'fixed_26']) {
    it(`basis=${basis} ⇒ ratio 1.0 (holiday + full attendance does NOT dock pay)`, () => {
      const rd = paidDayRatio(basis, att);
      assert.equal(rd.ratio, 1);
      assert.equal(rd.ratio_raw, 1);
    });
  }
  it('earned == gross when perfect (calendar basis)', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true, gender: 'male' },
      groupConfig: baseGroup(), attendance: att, ptSlabs: PT_SLABS,
    });
    assert.equal(r.earned_wages, 30000);
  });
});

// ===========================================================================
// D4.2 — unpaid-day proration + half-day
// ===========================================================================
describe('D4.2 proration (calendar basis): 30000, 30 days, 2 unpaid ⇒ earned 28000', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true, gender: 'male' },
    groupConfig: baseGroup(),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 2, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('earned wages = gross × 28/30 = 28000 (exact, no ratio-rounding loss)', () => assert.equal(r.earned_wages, 28000));
  it('paid_days = 28', () => assert.equal(r.paid_days, 28));
  it('display ratio = 0.93', () => assert.equal(r.paid_day_ratio, 0.93));
});

describe('D4.2 half-day counts 0.5', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup(),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 1 },
    ptSlabs: PT_SLABS,
  });
  it('paid_days = 29.5', () => assert.equal(r.paid_days, 29.5));
  it('earned = 30000 × 29.5/30 = 29500', () => assert.equal(r.earned_wages, 29500));
});

// ===========================================================================
// D4.2 — paid-vs-unpaid leave (the core Day-1.5 split)
// ===========================================================================
describe('D4.2 paid leave does NOT dock; unpaid leave docks', () => {
  const paid = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup(),
    // 3 paid-leave days, 0 unpaid → full pay.
    attendance: { calendar_days: 30, working_days: 26, paid_leave_days: 3, unpaid_days: 0, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  const unpaid = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup(),
    attendance: { calendar_days: 30, working_days: 26, paid_leave_days: 0, unpaid_days: 3, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('paid leave ⇒ earned == gross', () => assert.equal(paid.earned_wages, 30000));
  it('unpaid leave ⇒ earned == 27000 (3 LOP days)', () => assert.equal(unpaid.earned_wages, 27000));
});

// ===========================================================================
// D4.2 — working_days + fixed_26 divisor behaviour
// ===========================================================================
describe('D4.2 paid half-day leave reconciles with half-day attendance', () => {
  const group = baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false });

  it('half-day work + paid half-day leave is one payable day with zero LOP', () => {
    const monthly = computePayrollLine({
      employee: { pay_basis: 'monthly', rate_amount: 30000, pf_applicable: false, esi_applicable: false },
      groupConfig: group,
      attendance: {
        calendar_days: 30, working_days: 26,
        half_days: 1, paid_leave_days: 0.5, paid_half_day_topup: 0.5,
      },
    });
    const daily = computePayrollLine({
      employee: { pay_basis: 'daily', rate_amount: 1000, pf_applicable: false, esi_applicable: false },
      groupConfig: group,
      attendance: {
        calendar_days: 1, working_days: 1,
        half_days: 1, paid_leave_days: 0.5, paid_half_day_topup: 0.5,
      },
    });
    assert.equal(monthly.lop_days, 0);
    assert.equal(monthly.earned_wages, 30000);
    assert.equal(monthly.snapshot.paid_half_day_topup, 0.5);
    assert.equal(daily.paid_days, 1);
    assert.equal(daily.earned_wages, 1000);
  });

  it('paid half-day leave with no work pays only 0.5 day', () => {
    const monthly = computePayrollLine({
      employee: { pay_basis: 'monthly', rate_amount: 30000, pf_applicable: false, esi_applicable: false },
      groupConfig: group,
      attendance: {
        calendar_days: 30, working_days: 26,
        paid_leave_days: 0.5, absent_days: 0.5, paid_half_day_topup: 0,
      },
    });
    const daily = computePayrollLine({
      employee: { pay_basis: 'daily', rate_amount: 1000, pf_applicable: false, esi_applicable: false },
      groupConfig: group,
      attendance: {
        calendar_days: 1, working_days: 1,
        paid_leave_days: 0.5, absent_days: 0.5,
      },
    });
    assert.equal(monthly.lop_days, 0.5);
    assert.equal(monthly.paid_days, 29.5);
    assert.equal(monthly.earned_wages, 29500);
    assert.equal(daily.paid_days, 0.5);
    assert.equal(daily.earned_wages, 500);
  });

  it('unpaid half-day leave with no work docks the full unworked day', () => {
    const monthly = computePayrollLine({
      employee: { pay_basis: 'monthly', rate_amount: 30000, pf_applicable: false, esi_applicable: false },
      groupConfig: group,
      attendance: {
        calendar_days: 30, working_days: 26,
        unpaid_days: 0.5, absent_days: 0.5,
      },
    });
    assert.equal(monthly.lop_days, 1);
    assert.equal(monthly.paid_days, 29);
    assert.equal(monthly.earned_wages, 29000);
  });
});

describe('D4.2 working_days basis: divisor = working_days, same domain', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 26000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ daily_wage_basis: 'working_days' }),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 2, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('divisor = 26', () => assert.equal(r.divisor, 26));
  it('earned = 26000 × 24/26 = 24000', () => assert.equal(r.earned_wages, 24000));
});

describe('D4.2 fixed_26 basis: gross/26 per unpaid day, capped at present-all', () => {
  const lop = computePayrollLine({
    employee: { monthly_salary: 26000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ daily_wage_basis: 'fixed_26' }),
    attendance: { calendar_days: 31, working_days: 27, unpaid_days: 1, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('divisor = 26', () => assert.equal(lop.divisor, 26));
  it('1 unpaid ⇒ earned = 26000 × 25/26 = 25000', () => assert.equal(lop.earned_wages, 25000));
  const full = computePayrollLine({
    employee: { monthly_salary: 26000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ daily_wage_basis: 'fixed_26' }),
    // present every day of a 31-day month: ratio capped at 1.0, not 31/26.
    attendance: { calendar_days: 31, working_days: 27, unpaid_days: 0, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('present-all in a 31-day month ⇒ ratio capped at 1.0 (earned == gross)', () => assert.equal(full.earned_wages, 26000));
});

// ===========================================================================
// D4.3 — off-day-worked × daily_wage × multiplier
// ===========================================================================
describe('D4.3 off-day-worked adds off_days × daily_wage × multiplier', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ off_day_comp_multiplier: 2 }),
    // 1 week-off worked, multiplier 2, calendar 30 ⇒ daily wage 1000 ⇒ +2000.
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0, off_days_worked: 1 },
    ptSlabs: PT_SLABS,
  });
  it('daily wage = 30000/30 = 1000; off-day pay = 1 × 1000 × 2 = 2000', () => assert.equal(r.off_day_pay, 2000));
  it('off-day pay lands in other_earnings', () => assert.equal(r.other_earnings, 2000));
  it('gross_earnings includes the off-day pay', () => assert.equal(r.gross_earnings, 32000));
  it('snapshot freezes an atomic other-earnings breakdown', () => {
    assert.equal(r.snapshot.earning_application.off_day_pay, 2000);
    assert.equal(r.snapshot.earning_application.unused_flex_off_pay, 0);
    assert.equal(r.snapshot.earning_application.other_earnings_total, r.other_earnings);
  });
});

// ===========================================================================
// D4.4 — EPF on EARNED Basic+DA (ceiling still applies)
// ===========================================================================
describe('D4.4 EPF on EARNED Basic+DA with ₹15k ceiling', () => {
  it('full attendance: PF on Basic 15000 → 1800', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup(),
      attendance: { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 },
      ptSlabs: PT_SLABS,
    });
    // earned Basic = 15000 (capped at 15000 ceiling) → 12% = 1800.
    assert.equal(r.epf, 1800);
    assert.equal(r.snapshot.pf_wage_earned, 15000);
  });
  it('LOP shrinks the PF base below the ceiling', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 24000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup(),
      // Basic = 12000; 30/30 ratio with 6 unpaid ⇒ earned Basic = 12000 × 24/30 = 9600.
      attendance: { calendar_days: 30, working_days: 26, unpaid_days: 6, absent_days: 0, half_days: 0 },
      ptSlabs: PT_SLABS,
    });
    assert.equal(r.snapshot.pf_wage_earned, 9600);
    assert.equal(r.epf, 1152); // 12% × 9600
  });
});

// ===========================================================================
// D4.4 — ESI eligibility on FULL gross, contribution on EARNED gross
// ===========================================================================
describe('D4.4 ESI eligibility on FULL gross, contribution on EARNED', () => {
  it('₹21,000 full ESI-gross with 5 LOP days STAYS ESI-applicable; contribution on earned', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 21000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup(),
      attendance: { calendar_days: 30, working_days: 26, unpaid_days: 5, absent_days: 0, half_days: 0 },
      ptSlabs: PT_SLABS,
    });
    // Full ESI-gross 21000 ≤ 21000 → eligible (must NOT drop out due to LOP).
    assert.equal(r.snapshot.flags.esi_eligible, true);
    // earned ESI-gross = 21000 × 25/30 = 17500 → employee ESI = ceil(0.75% × 17500) = ceil(131.25) = 132.
    assert.equal(r.snapshot.esi_gross_earned, 17500);
    assert.equal(r.esi, 132);
  });
  it('above ₹21,000 full gross ⇒ NOT eligible even with LOP pushing earned below threshold', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup(),
      // earned would be ~17500 (< 21k) but eligibility is on the FULL 30000 → out of ESI.
      attendance: { calendar_days: 30, working_days: 26, unpaid_days: 12, absent_days: 0, half_days: 0 },
      ptSlabs: PT_SLABS,
    });
    assert.equal(r.snapshot.flags.esi_eligible, false);
    assert.equal(r.esi, 0);
  });
});

// ===========================================================================
// D4.4 — PT slab on FULL gross (LOP does not drop the slab)
// ===========================================================================
describe('D4.4 PT slab selected on FULL gross, unchanged by LOP', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true, gender: 'male' },
    groupConfig: baseGroup(),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 10, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('PT = 200 (full-gross slab) despite heavy LOP', () => assert.equal(r.pt, 200));
  it('snapshot records full PT gross', () => assert.equal(r.snapshot.pt_gross_full, 30000));
});

// ===========================================================================
// D4.4 — TDS descoped: always 0, snapshot tds_mode:'manual'
// ===========================================================================
describe('D4.4 TDS descoped v1', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ tds_enabled: true }),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('tds = 0 even when tds_enabled', () => assert.equal(r.tds, 0));
  it('snapshot tds_mode = manual', () => assert.equal(r.snapshot.tds_mode, 'manual'));
});

// ===========================================================================
// D4.4 — each statutory line 0 when toggle off OR employee flag false
// ===========================================================================
describe('D4.4 statutory toggles + employee flags', () => {
  const att = { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 };
  const emp = { monthly_salary: 20000, pf_applicable: true, esi_applicable: true };

  it('group toggle off ⇒ that statute is 0', () => {
    const r = computePayrollLine({ employee: emp, groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }), attendance: att, ptSlabs: PT_SLABS });
    assert.equal(r.epf, 0); assert.equal(r.esi, 0); assert.equal(r.pt, 0);
  });
  it('employee pf_applicable=false ⇒ EPF 0 (group still on)', () => {
    const r = computePayrollLine({ employee: { ...emp, pf_applicable: false }, groupConfig: baseGroup(), attendance: att, ptSlabs: PT_SLABS });
    assert.equal(r.epf, 0);
  });
  it('employee esi_applicable=false ⇒ ESI 0', () => {
    const r = computePayrollLine({ employee: { ...emp, esi_applicable: false }, groupConfig: baseGroup(), attendance: att, ptSlabs: PT_SLABS });
    assert.equal(r.esi, 0);
  });
  it('toggles on + flags on ⇒ statutory fire', () => {
    const r = computePayrollLine({ employee: emp, groupConfig: baseGroup(), attendance: att, ptSlabs: PT_SLABS });
    assert.ok(r.epf > 0); assert.ok(r.esi > 0);
  });
});

// ===========================================================================
// D4.5 — line overrides survive recompute
// ===========================================================================
describe('D4.5 lineOverrides survive (override beats engine default)', () => {
  const att = { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0, off_days_worked: 1 };
  it('override other_earnings replaces the computed off-day pay', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup(), attendance: att, ptSlabs: PT_SLABS,
      lineOverrides: { other_earnings: 5000 }, // owner's one-off +5000, NOT the computed 2000
    });
    assert.equal(r.other_earnings, 5000);
    assert.equal(r.gross_earnings, 35000);
  });
  it('override penalties + other_deductions flow into the net', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup(), attendance: { ...att, off_days_worked: 0 }, ptSlabs: PT_SLABS,
      lineOverrides: { penalties: 500, other_deductions: 1000 },
    });
    assert.equal(r.penalties, 500);
    assert.equal(r.other_deductions, 1000);
  });
  it('zero override is honoured (not treated as "use default")', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup(), attendance: att, ptSlabs: PT_SLABS,
      lineOverrides: { other_earnings: 0 }, // explicit 0 wipes the computed 2000 off-day pay
    });
    assert.equal(r.other_earnings, 0);
  });
});

// ===========================================================================
// D7 — Loan recovery (separate dimension) + arrears (typed earning)
// ===========================================================================
describe('D7.1/D7.3 loan_recovery is a separate deduction (NOT other_deductions)', () => {
  const att = { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 };
  const emp = { monthly_salary: 30000, pf_applicable: false, esi_applicable: false }; // no statutory → clean math
  it('loan_recovery folds into total_deductions + net, distinct from other_deductions', () => {
    const r = computePayrollLine({
      employee: emp, groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }),
      attendance: att, ptSlabs: PT_SLABS, loanRecovery: 2000,
      lineOverrides: { other_deductions: 1000 },
    });
    assert.equal(r.loan_recovery, 2000);
    assert.equal(r.other_deductions, 1000);                  // coexist — no clobber
    assert.equal(r.total_deductions, 3000);                  // 1000 + 2000
    assert.equal(r.net_payable, 27000);                      // 30000 − 3000
    assert.equal(r.loan_recovery_rolled_forward, 0);
    assert.equal(r.snapshot.loan_recovery, 2000);            // frozen into snapshot
  });
});

describe('D7.4 cap-at-net: a heavy installment never drives net negative; remainder rolls forward', () => {
  const att = { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 };
  it('installment > net is capped; net floors at 0; remainder surfaced', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: false, esi_applicable: false },
      groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }),
      attendance: att, ptSlabs: PT_SLABS,
      loanRecovery: 50000,                                   // way more than the 30000 net-before-loan
      lineOverrides: { other_deductions: 5000 },             // net-before-loan = 25000
    });
    assert.equal(r.loan_recovery, 25000);                    // capped at net-before-loan
    assert.equal(r.net_payable, 0);                          // never negative
    assert.equal(r.loan_recovery_rolled_forward, 25000);     // 50000 − 25000 rolls forward
    assert.equal(r.snapshot.loan_recovery_proposed, 50000);
    assert.equal(r.snapshot.loan_recovery_rolled_forward, 25000);
  });
});

describe('D7.1 loan_recovery override survives (mirrors lineOverrides precedence)', () => {
  const att = { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 };
  const base = { employee: { monthly_salary: 30000, pf_applicable: false, esi_applicable: false },
    groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }), attendance: att, ptSlabs: PT_SLABS };
  it('override beats the computed installment', () => {
    const r = computePayrollLine({ ...base, loanRecovery: 2000, lineOverrides: { loan_recovery: 500 } });
    assert.equal(r.loan_recovery, 500);
  });
  it('explicit 0 override pauses recovery (not treated as "use computed")', () => {
    const r = computePayrollLine({ ...base, loanRecovery: 2000, lineOverrides: { loan_recovery: 0 } });
    assert.equal(r.loan_recovery, 0);
    assert.equal(r.net_payable, 30000);
  });
});

describe('D7.2/D7.3 arrears_paid adds to earnings (typed, distinct from other_earnings)', () => {
  const att = { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 };
  it('arrears_paid folds into gross_earnings + net', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: false, esi_applicable: false },
      groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }),
      attendance: att, ptSlabs: PT_SLABS, arrearsPaid: 4000,
    });
    assert.equal(r.arrears_paid, 4000);
    assert.equal(r.other_earnings, 0);                       // NOT folded into other_earnings
    assert.equal(r.gross_earnings, 34000);                   // 30000 + 4000
    assert.equal(r.net_payable, 34000);
    assert.equal(r.snapshot.arrears_paid, 4000);
  });
  it('arrears override wins; explicit 0 honoured', () => {
    const over = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: false, esi_applicable: false },
      groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }),
      attendance: att, ptSlabs: PT_SLABS, arrearsPaid: 4000, lineOverrides: { arrears_paid: 0 },
    });
    assert.equal(over.arrears_paid, 0);
    assert.equal(over.gross_earnings, 30000);
  });
});

describe('D7 default: no loan/arrears inputs ⇒ zero (back-compat with the 54 Phase-3 tests)', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup(),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
  });
  it('loan_recovery defaults to 0', () => assert.equal(r.loan_recovery, 0));
  it('arrears_paid defaults to 0', () => assert.equal(r.arrears_paid, 0));
  it('rolled-forward defaults to 0', () => assert.equal(r.loan_recovery_rolled_forward, 0));
});

// ===========================================================================
// D4.6 — penalty single-source
// ===========================================================================
describe('D4.6 penalties = attendance.penalty_amount only', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup(),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 0, absent_days: 0, half_days: 0, penalty_amount: 350 },
    ptSlabs: PT_SLABS,
  });
  it('penalties = passed late-fine sum', () => assert.equal(r.penalties, 350));
});

// ===========================================================================
// D4.7 — net payable is exact; PURE module
// ===========================================================================
describe('D4 purity', () => {
  it('module requires only statutory/* + money (no pg/db/r2)', () => {
    const src = require('fs').readFileSync(require('path').join(__dirname, '../src/services/payrollRun.js'), 'utf8');
    assert.ok(!/require\(['"].*(\bpg\b|\/db|database|\br2\b)['"]\)/.test(src), 'must not require pg/db/r2');
    assert.ok(/require\('\.\/statutory\/money'\)/.test(src));
    assert.ok(/require\('\.\/statutory\/epf'\)/.test(src));
  });
});

// ===========================================================================
// D9.1/D9.2 — OT payout (three models) + toggle + override (resolves R2)
// ===========================================================================
// gross 30000, calendar basis, 30-day month, no LOP ⇒ dailyWage = 1000, hourlyBase = 1000/8 = 125.
describe('D9.1 OT model: fixed ₹/hr', () => {
  // 120 min OT × (₹100/hr) = 2h × 100 = 200.
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ overtime_enabled: true, overtime_model: 'fixed', overtime_rate: 100 }),
    attendance: { calendar_days: 30, working_days: 26, overtime_minutes: 120 },
    ptSlabs: PT_SLABS,
  });
  it('line.overtime = 200 (2h × ₹100)', () => assert.equal(r.overtime, 200));
  it('snapshot freezes the OT model + rate + minutes + amount', () => {
    assert.equal(r.snapshot.overtime.model, 'fixed');
    assert.equal(r.snapshot.overtime.rate, 100);
    assert.equal(r.snapshot.overtime.total_minutes, 120);
    assert.equal(r.snapshot.overtime.amount, 200);
  });
  it('OT folds into gross_earnings', () => assert.equal(r.gross_earnings, round2(30000 + 200)));
});

describe('D9.1 OT model: multiplier (salary-derived hourly base × multiplier)', () => {
  // 120 min = 2h × hourlyBase 125 × 1.5 = 375 (uniform, no weekday/weekend split).
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ overtime_enabled: true, overtime_model: 'multiplier', overtime_multiplier: 1.5 }),
    attendance: { calendar_days: 30, working_days: 26, overtime_minutes: 120 },
    ptSlabs: PT_SLABS,
  });
  it('line.overtime = 375 (2h × 125 × 1.5)', () => assert.equal(r.overtime, 375));
  it('snapshot rate = the multiplier; hourly_base = 125', () => {
    assert.equal(r.snapshot.overtime.rate, 1.5);
    assert.equal(r.snapshot.overtime.hourly_base, 125);
  });
});

describe('D9.1 OT model: hourly_from_salary (1.5× weekday / 2.0× weekend+holiday) — the DEFAULT', () => {
  // weekday 120m × 125 × 1.5 = 375; weekend 60m × 125 × 2.0 = 250; total 625.
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ overtime_enabled: true, overtime_model: 'hourly_from_salary' }),
    attendance: {
      calendar_days: 30, working_days: 26,
      overtime_minutes: 180, overtime_minutes_weekday: 120, overtime_minutes_weekend: 60,
    },
    ptSlabs: PT_SLABS,
  });
  it('line.overtime = 625 (375 weekday + 250 weekend)', () => assert.equal(r.overtime, 625));
  it('snapshot freezes the day-split multipliers + minutes', () => {
    assert.equal(r.snapshot.overtime.weekday_multiplier, 1.5);
    assert.equal(r.snapshot.overtime.weekend_multiplier, 2.0);
    assert.equal(r.snapshot.overtime.weekday_minutes, 120);
    assert.equal(r.snapshot.overtime.weekend_minutes, 60);
  });
  it('unset model defaults to hourly_from_salary', () => {
    const d = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup({ overtime_enabled: true }), // no model → default
      attendance: { calendar_days: 30, working_days: 26, overtime_minutes: 60 }, // all weekday
      ptSlabs: PT_SLABS,
    });
    assert.equal(d.snapshot.overtime.model, 'hourly_from_salary');
    assert.equal(d.overtime, 187.5); // 1h × 125 × 1.5
  });
});

describe('D9.2 OT toggle: overtime_enabled=off pays 0 but still TRACKS minutes (audit)', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ overtime_enabled: false, overtime_model: 'fixed', overtime_rate: 100 }),
    attendance: { calendar_days: 30, working_days: 26, overtime_minutes: 120 },
    ptSlabs: PT_SLABS,
  });
  it('payout is 0 when disabled', () => assert.equal(r.overtime, 0));
  it('but minutes are still tracked + frozen (re-enable restores from history)', () => {
    assert.equal(r.snapshot.overtime.enabled, false);
    assert.equal(r.snapshot.overtime.total_minutes, 120);
    assert.equal(r.snapshot.overtime.computed_amount, 0);
  });
});

describe('D9.2 OT override survives recompute (mirrors lineOverrides precedence)', () => {
  const base = {
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({ overtime_enabled: true, overtime_model: 'fixed', overtime_rate: 100 }),
    attendance: { calendar_days: 30, working_days: 26, overtime_minutes: 120 },
    ptSlabs: PT_SLABS,
  };
  it('manual lineOverrides.overtime wins over the computed value', () => {
    const r = computePayrollLine({ ...base, lineOverrides: { overtime: 999 } });
    assert.equal(r.overtime, 999);
    assert.equal(r.snapshot.overtime.amount, 999);
    assert.equal(r.snapshot.overtime.computed_amount, 200); // computed still recorded
  });
  it('explicit override 0 is honoured (not treated as "use computed")', () => {
    const r = computePayrollLine({ ...base, lineOverrides: { overtime: 0 } });
    assert.equal(r.overtime, 0);
  });
});

describe('D9 default: no OT input ⇒ 0 (back-compat with the 54 Phase-3 tests)', () => {
  const r = computePayrollLine({
    employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup(), // overtime_enabled undefined → defaults on, but 0 minutes ⇒ 0 pay
    attendance: { calendar_days: 30, working_days: 26 },
    ptSlabs: PT_SLABS,
  });
  it('overtime defaults to 0 (no minutes)', () => assert.equal(r.overtime, 0));
});

// ===========================================================================
// D9.3 — comp-off XOR (resolves R7: never both off-day cash AND a credit)
// ===========================================================================
describe('D9.3 comp-off XOR: off-day cash vs comp-off credit are mutually exclusive', () => {
  // 30000, calendar basis, dailyWage 1000, off_day_multiplier 2, 2 off-days worked.
  const att = { calendar_days: 30, working_days: 26, off_days_worked: 2 };
  it('compoff OFF ⇒ pays off-day cash, credits nothing', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup({ compoff_enabled: false }), // off_day_comp_multiplier = 2
      attendance: att, ptSlabs: PT_SLABS,
    });
    assert.equal(r.off_day_pay, 4000);            // 2 × 1000 × 2
    assert.equal(r.compoff_days_credited, 0);
    assert.equal(r.snapshot.off_day_multiplier, 2);
  });
  it('compoff ON ⇒ pays 0 cash, credits 2 comp-off days (effective off-mult 0)', () => {
    const r = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup({ compoff_enabled: true }),
      attendance: att, ptSlabs: PT_SLABS,
    });
    assert.equal(r.off_day_pay, 0);               // XOR: cash is zeroed
    assert.equal(r.compoff_days_credited, 2);     // …a credit is earned instead
    assert.equal(r.snapshot.off_day_multiplier, 0);
    assert.equal(r.snapshot.off_day_multiplier_configured, 2); // the configured value is still frozen
    assert.equal(r.snapshot.compoff_enabled, true);
    assert.equal(r.snapshot.compoff_days_credited, 2);
  });
  it('NEVER both: cash + credit are never simultaneously > 0', () => {
    const on = computePayrollLine({
      employee: { monthly_salary: 30000, pf_applicable: true, esi_applicable: true },
      groupConfig: baseGroup({ compoff_enabled: true }), attendance: att, ptSlabs: PT_SLABS,
    });
    assert.ok(!(on.off_day_pay > 0 && on.compoff_days_credited > 0));
  });
});

// ===========================================================================
// GOLDEN — hand-verified end-to-end line
// ===========================================================================
describe('GOLDEN hand-verified line', () => {
  // Employee gross 20000, calendar basis, 30-day month, 2 unpaid days, male, MH PT slab.
  // Heads: BASIC 10000 (pf+esi), HRA 4000 (esi), SPECIAL 6000 (esi). pf_wage 10000, esi_wage 20000.
  // ratio_raw = 28/30. earned gross = 20000 × 28/30 = 18666.67.
  // earned PF wage = 10000 × 28/30 = 9333.33 → EPF = 12% × 9333.33 = 1120.
  // ESI: full 20000 ≤ 21000 → eligible; earned esi-gross = round2(20000 × 28/30) = 18666.67
  //      → employee ESI = ceilRupee(0.75% × 18666.67) = ceil(140.00025) = 141 (ESIC rounds UP).
  // PT: full gross 20000 > 15000 → 200.
  // gross_earnings = 18666.67. deductions = 1120 + 141 + 200 = 1461. net = 17205.67.
  const r = computePayrollLine({
    employee: { monthly_salary: 20000, pf_applicable: true, esi_applicable: true, gender: 'male' },
    groupConfig: baseGroup(),
    attendance: { calendar_days: 30, working_days: 26, unpaid_days: 2, absent_days: 0, half_days: 0 },
    ptSlabs: PT_SLABS,
    month: 6,
  });
  it('earned wages = 18666.67', () => assert.equal(r.earned_wages, 18666.67));
  it('EPF = 1120', () => assert.equal(r.epf, 1120));
  it('ESI = 141 (ESIC ceil-up rule)', () => assert.equal(r.esi, 141));
  it('PT = 200', () => assert.equal(r.pt, 200));
  it('TDS = 0', () => assert.equal(r.tds, 0));
  it('total deductions = 1461', () => assert.equal(r.total_deductions, 1461));
  it('gross earnings = 18666.67', () => assert.equal(r.gross_earnings, 18666.67));
  it('NET PAYABLE = 17205.67', () => assert.equal(r.net_payable, 17205.67));
  it('snapshot freezes employer EPS/EDLI/employer-ESI', () => {
    assert.ok(r.snapshot.employer.eps > 0);
    assert.ok(r.snapshot.employer.edli > 0);
    assert.ok(r.snapshot.employer.esi > 0);
  });
  it('snapshot freezes basis + heads + flags', () => {
    assert.equal(r.snapshot.basis, 'calendar_days');
    assert.equal(r.snapshot.heads.length, 3);
    assert.equal(r.snapshot.flags.esi_eligible, true);
  });
  it('no errors', () => assert.deepEqual(r.errors, []));
});

// ===========================================================================
// Payroll V2 — configurable/flexible divisor + effective compensation
// ===========================================================================
describe('Payroll V2 flexible entitlement derives the client divisors', () => {
  const cases = [
    { calendar: 31, entitlement: 4, divisor: 27 },
    { calendar: 30, entitlement: 4, divisor: 26 },
    { calendar: 29, entitlement: 4, divisor: 25 },
    { calendar: 28, entitlement: 6, divisor: 22 },
    { calendar: 30, entitlement: 2, divisor: 28 },
  ];
  for (const c of cases) {
    it(`${c.calendar} calendar days - ${c.entitlement} flexible offs = salary/${c.divisor}`, () => {
      const rd = paidDayRatio('flexible_entitlement', {
        calendar_days: c.calendar,
        working_days: c.divisor,
        flex_off_entitlement: c.entitlement,
      });
      assert.equal(rd.divisor, c.divisor);
      assert.equal(rd.ratio_raw, 1);
    });
  }
});

describe('Payroll V2 fixed custom divisor controls monthly LOP', () => {
  const r = computePayrollLine({
    employee: { pay_basis: 'monthly', rate_amount: 31000, pf_applicable: false, esi_applicable: false },
    groupConfig: baseGroup({
      daily_wage_basis: 'fixed_custom', fixed_divisor: 25,
      pf_enabled: false, esi_enabled: false, pt_enabled: false,
    }),
    attendance: { calendar_days: 31, working_days: 27, absent_days: 2 },
  });
  it('uses salary/25 and deducts two days', () => {
    assert.equal(r.divisor, 25);
    assert.equal(r.snapshot.daily_wage, 1240);
    assert.equal(r.lop_deduction, 2480);
    assert.equal(r.earned_wages, 28520);
  });
});

describe('Payroll V2 unused flexible offs require attendance proof', () => {
  const group = baseGroup({
    daily_wage_basis: 'flexible_entitlement',
    flex_off_entitlement_days: 4,
    unused_flex_off_action: 'cash',
    unused_flex_off_multiplier: 1,
    off_day_action: 'none',
    pf_enabled: false, esi_enabled: false, pt_enabled: false,
  });
  const employee = {
    pay_basis: 'monthly', rate_amount: 27000,
    pf_applicable: false, esi_applicable: false,
  };

  it('working all 31 days proves four extra days and pays salary/27 x 4', () => {
    const r = computePayrollLine({
      employee, groupConfig: group,
      attendance: {
        calendar_days: 31, working_days: 27, full_days: 31,
        flex_off_entitlement: 4, flex_off_taken: 0,
      },
    });
    assert.equal(r.divisor, 27);
    assert.equal(r.unused_flex_off_days, 4);
    assert.equal(r.unused_flex_off_pay, 4000);
    assert.equal(r.gross_earnings, 31000);
    assert.equal(r.snapshot.earning_application.unused_flex_off_pay, 4000);
    assert.equal(
      r.snapshot.earning_application.off_day_pay
        + r.snapshot.earning_application.unused_flex_off_pay
        + r.snapshot.earning_application.other_earning_adjustment
        + r.snapshot.earning_application.residual_legacy_other_earning,
      r.other_earnings
    );
  });

  it('an unused balance without work above the divisor creates no money', () => {
    const r = computePayrollLine({
      employee, groupConfig: group,
      attendance: {
        calendar_days: 31, working_days: 27, full_days: 27,
        flex_off_entitlement: 4, flex_off_taken: 0,
      },
    });
    assert.equal(r.unused_flex_off_days, 0);
    assert.equal(r.unused_flex_off_pay, 0);
  });

  it('super-admin policy none records proof but pays nothing', () => {
    const r = computePayrollLine({
      employee,
      groupConfig: { ...group, unused_flex_off_action: 'none' },
      attendance: {
        calendar_days: 31, working_days: 27, full_days: 31,
        flex_off_entitlement: 4, flex_off_taken: 0,
      },
    });
    assert.equal(r.unused_flex_off_days, 4);
    assert.equal(r.unused_flex_off_pay, 0);
    assert.equal(r.compoff_days_credited, 0);
  });

  it('super-admin policy compoff credits days and never pays cash', () => {
    const r = computePayrollLine({
      employee,
      groupConfig: { ...group, unused_flex_off_action: 'compoff' },
      attendance: {
        calendar_days: 31, working_days: 27, full_days: 31,
        flex_off_entitlement: 4, flex_off_taken: 0,
      },
    });
    assert.equal(r.unused_flex_off_pay, 0);
    assert.equal(r.compoff_days_credited, 4);
  });
});

describe('Payroll V2 daily-rate employees are paid from attendance credits', () => {
  const r = computePayrollLine({
    employee: { pay_basis: 'daily', rate_amount: 1000, pf_applicable: false, esi_applicable: false },
    groupConfig: baseGroup({
      daily_wage_basis: 'flexible_entitlement',
      flex_off_entitlement_days: 4,
      unused_flex_off_action: 'cash',
      unused_flex_off_multiplier: 1,
      off_day_action: 'none',
      pf_enabled: false, esi_enabled: false, pt_enabled: false,
    }),
    attendance: {
      calendar_days: 31, working_days: 27, full_days: 31,
      flex_off_entitlement: 4, flex_off_taken: 0,
    },
  });
  it('pays 31 attended days at the daily rate without double-paying unused offs', () => {
    assert.equal(r.gross_wages, 27000);
    assert.equal(r.earned_wages, 31000);
    assert.equal(r.paid_days, 31);
    assert.equal(r.snapshot.paid_days, 31);
    assert.equal(r.unused_flex_off_days, 4);
    assert.equal(r.unused_flex_off_pay, 0);
    assert.equal(r.net_payable, 31000);
  });
  it('preserves a half-day attendance credit instead of rounding it away', () => {
    const half = computePayrollLine({
      employee: { pay_basis: 'daily', rate_amount: 1000, pf_applicable: false, esi_applicable: false },
      groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }),
      attendance: { calendar_days: 31, working_days: 27, full_days: 30, half_days: 1 },
    });
    assert.equal(half.paid_days, 30.5);
    assert.equal(half.earned_wages, 30500);
  });
  it('cash action adds only the configured premium above the already-paid 1x', () => {
    const premium = computePayrollLine({
      employee: { pay_basis: 'daily', rate_amount: 1000, pf_applicable: false, esi_applicable: false },
      groupConfig: baseGroup({
        daily_wage_basis: 'flexible_entitlement', flex_off_entitlement_days: 4,
        unused_flex_off_action: 'cash', unused_flex_off_multiplier: 1.5,
        off_day_action: 'none', pf_enabled: false, esi_enabled: false, pt_enabled: false,
      }),
      attendance: {
        calendar_days: 31, working_days: 27, full_days: 31,
        flex_off_entitlement: 4, flex_off_taken: 0,
      },
    });
    assert.equal(premium.earned_wages, 31000, 'all attendance credits already receive 1x');
    assert.equal(premium.unused_flex_off_pay, 2000, 'only the extra 0.5x premium is added');
    assert.equal(premium.gross_earnings, 33000);
  });
});

describe('Payroll V2 monthly proration separates full divisor from active payable span', () => {
  const employee = {
    pay_basis: 'monthly', rate_amount: 31000,
    pf_applicable: false, esi_applicable: false,
  };
  const group = baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false });

  for (const c of [
    { label: 'DOJ mid-month', active: 17, earned: 17000 },
    { label: 'leaver mid-month', active: 15, earned: 15000 },
    { label: 'current-month to-date projection', active: 10, earned: 10000 },
  ]) {
    it(`${c.label}: full salary/31 prices only ${c.active} active days`, () => {
      const r = computePayrollLine({
        employee, groupConfig: group,
        attendance: {
          calendar_days: c.active, working_days: c.active,
          full_calendar_days: 31, active_calendar_days: c.active,
          full_working_days: 27, active_working_days: c.active,
        },
      });
      assert.equal(r.divisor, 31);
      assert.equal(r.paid_days, c.active);
      assert.equal(r.earned_wages, c.earned);
      assert.equal(r.snapshot.active_required_days, c.active);
      assert.equal(r.snapshot.full_divisor, 31);
      assert.equal(r.snapshot.inactive_proration_deduction, 31000 - c.earned);
      assert.equal(r.lop_deduction, 0, 'inactive tenure is proration, not falsely labelled LOP');
    });
  }

  it('working-days basis uses full scheduled days versus clipped scheduled days', () => {
    const r = computePayrollLine({
      employee: { ...employee, rate_amount: 26000 },
      groupConfig: { ...group, daily_wage_basis: 'working_days' },
      attendance: {
        full_calendar_days: 31, active_calendar_days: 17,
        full_working_days: 26, active_working_days: 14,
      },
    });
    assert.equal(r.divisor, 26);
    assert.equal(r.paid_days, 14);
    assert.equal(r.earned_wages, 14000);
  });

  it('fixed basis proportionally clips its active numerator', () => {
    const r = computePayrollLine({
      employee: { ...employee, rate_amount: 26000 },
      groupConfig: { ...group, daily_wage_basis: 'fixed_26' },
      attendance: {
        full_calendar_days: 30, active_calendar_days: 15,
        full_working_days: 26, active_working_days: 13,
      },
    });
    assert.equal(r.divisor, 26);
    assert.equal(r.paid_days, 13);
    assert.equal(r.earned_wages, 13000);
  });

  it('flexible basis clips the monthly off entitlement proportionately', () => {
    const r = computePayrollLine({
      employee: { ...employee, rate_amount: 27000 },
      groupConfig: { ...group, daily_wage_basis: 'flexible_entitlement' },
      attendance: {
        full_calendar_days: 31, active_calendar_days: 17,
        full_working_days: 27, active_working_days: 15,
        full_flex_off_entitlement: 4,
        active_flex_off_entitlement: 4 * 17 / 31,
      },
    });
    assert.equal(r.divisor, 27);
    assert.equal(r.snapshot.active_required_days, 14.81);
    assert.equal(r.earned_wages, 14806.45);
  });
});

describe('Payroll V2 daily base wages above the divisor remain statutory wages', () => {
  const r = computePayrollLine({
    employee: { pay_basis: 'daily', rate_amount: 500, pf_applicable: true, esi_applicable: true },
    groupConfig: baseGroup({
      daily_wage_basis: 'flexible_entitlement', flex_off_entitlement_days: 4,
      unused_flex_off_action: 'none', off_day_action: 'none', pt_enabled: false,
    }),
    attendance: {
      calendar_days: 31, working_days: 27, full_days: 31,
      flex_off_entitlement: 4,
    },
  });
  it('assesses PF/ESI on all 31 paid daily-rate days, not only the 27-day reference', () => {
    assert.equal(r.gross_wages, 13500);
    assert.equal(r.earned_wages, 15500);
    assert.equal(r.snapshot.pf_wage_earned, 7750);
    assert.equal(r.snapshot.esi_gross_earned, 15500);
    assert.equal(r.epf, 930);
    assert.equal(r.esi, 117);
  });
});

describe('Payroll V2 discretionary deductions never make net negative', () => {
  const r = computePayrollLine({
    employee: { pay_basis: 'monthly', rate_amount: 10000, pf_applicable: false, esi_applicable: false },
    groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: false }),
    attendance: { calendar_days: 30, working_days: 26, full_days: 26 },
    adjustments: { manual_fine: 8000, salary_deduction: 8000 },
  });
  it('caps applied deductions and exposes the rolled-forward remainder', () => {
    assert.equal(r.net_payable, 0);
    assert.equal(r.penalties, 8000);
    assert.equal(r.other_deductions, 2000);
    assert.equal(r.other_deductions_rolled_forward, 6000);
    assert.equal(r.snapshot.deduction_application.manual_fine_applied, 8000);
    assert.equal(r.snapshot.deduction_application.salary_deduction_applied, 2000);
    assert.equal(r.snapshot.deduction_application.other_adjustment_deduction_applied, 0);
    assert.equal(
      r.snapshot.deduction_application.attendance_fine_applied
        + r.snapshot.deduction_application.manual_fine_applied,
      r.penalties
    );
    assert.equal(
      r.snapshot.deduction_application.recurring_legacy_deduction_applied
        + r.snapshot.deduction_application.salary_deduction_applied
        + r.snapshot.deduction_application.other_adjustment_deduction_applied,
      r.other_deductions
    );
  });
});

describe('Payroll V2 statutory deductions reconcile when gross is exhausted', () => {
  const r = computePayrollLine({
    employee: { pay_basis: 'monthly', rate_amount: 16000, pf_applicable: false, esi_applicable: false },
    groupConfig: baseGroup({ pf_enabled: false, esi_enabled: false, pt_enabled: true }),
    attendance: { calendar_days: 30, working_days: 26, absent_days: 30 },
    ptSlabs: PT_SLABS,
  });
  it('caps the applied PT, freezes the uncollected liability, and balances the payslip', () => {
    assert.equal(r.gross_earnings, 0);
    assert.equal(r.pt, 0);
    assert.equal(r.statutory_uncollected, 200);
    assert.equal(r.snapshot.statutory.proposed.pt, 200);
    assert.equal(r.snapshot.statutory.uncollected.pt, 200);
    assert.equal(r.total_deductions, 0);
    assert.equal(r.net_payable, 0);
    assert.equal(r.gross_earnings - r.total_deductions, r.net_payable);
  });
});
