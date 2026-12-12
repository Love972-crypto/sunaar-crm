'use strict';
// ============================================================================
// Salary structure math (Sprint 31 · Day 152-153).
// ============================================================================
// PURE — no DB, no I/O (mirrors services/attendance.js) → unit-testable in isolation.
// Resolves a target annual CTC + a list of component specs into per-line monthly/annual
// amounts, the balancing residual, gross, employer cost, and the EPFO / Code on Wages 2019
// "wages ≥ 50% of CTC" compliance check that the Day-153 builder validates live.
//
// calc_type semantics (calc_value is the input the admin entered):
//   fixed            → calc_value is the MONTHLY rupee amount
//   percent_of_ctc   → calc_value % of monthly CTC
//   percent_of_basic → calc_value % of the resolved BASIC monthly amount
//   percent_of_gross → calc_value % of the target monthly gross (CTC − employer contributions)
//   balancing        → the residual that makes earnings reconcile to the target gross (≤1 allowed)
//
// "wages" for the 50% rule = the sum of is_pf_wage earnings (Basic + DA), per the Code on Wages
// definition. With DA = 0 (the common private-sector case) this reduces to Basic ≥ 50% of CTC.

// Single source of money rounding (shared with the statutory engines).
const { round2 } = require('./statutory/money');

/**
 * @param {object} o
 * @param {number} o.ctcAnnual annual CTC target (rupees)
 * @param {Array<object>} o.components specs: { key, name, component_type, calc_type, calc_value,
 *   is_pf_wage, is_esi_wage, is_bonus_wage, is_gratuity_wage, is_lta_eligible, is_taxable, sort_order }
 * @returns {object} resolved structure (lines + totals + compliance + errors/warnings)
 */
function computeStructure({ ctcAnnual, components }) {
  const errors = [];
  const warnings = [];
  const ctc = Number(ctcAnnual) || 0;
  const ctcMonthly = round2(ctc / 12);
  if (ctc <= 0) errors.push('invalid_ctc'); // 0 / null / NaN must not silently "succeed" as a ₹0 structure

  const lines = (components || []).map((c) => ({
    key: c.key,
    name: c.name,
    component_type: c.component_type || 'earning',
    calc_type: c.calc_type || 'fixed',
    calc_value: c.calc_value === undefined || c.calc_value === null ? null : Number(c.calc_value),
    is_pf_wage: !!c.is_pf_wage,
    is_esi_wage: !!c.is_esi_wage,
    is_bonus_wage: !!c.is_bonus_wage,
    is_gratuity_wage: !!c.is_gratuity_wage,
    is_lta_eligible: !!c.is_lta_eligible,
    is_taxable: c.is_taxable === undefined ? true : !!c.is_taxable,
    sort_order: c.sort_order || 0,
    amount_monthly: 0,
    amount_annual: 0,
  }));

  // Pass A — fixed + percent_of_ctc (no intra-list dependency).
  for (const l of lines) {
    if (l.calc_type === 'fixed') l.amount_monthly = round2(l.calc_value || 0);
    else if (l.calc_type === 'percent_of_ctc') l.amount_monthly = round2(((l.calc_value || 0) / 100) * ctcMonthly);
  }

  // Basis: BASIC resolved in pass A (a percent_of_ctc or fixed line keyed 'BASIC').
  const basicLines = lines.filter((l) => l.key === 'BASIC');
  if (basicLines.length > 1) errors.push('multiple_basic_components');
  const basicMonthly = basicLines.length ? basicLines[0].amount_monthly : 0;

  // Pass B — percent_of_basic.
  for (const l of lines) {
    if (l.calc_type === 'percent_of_basic') l.amount_monthly = round2(((l.calc_value || 0) / 100) * basicMonthly);
  }

  // Employer contributions known so far → gross target = CTC − employer cost.
  const employerKnownMonthly = lines
    .filter((l) => l.component_type === 'employer_contribution' && l.calc_type !== 'balancing')
    .reduce((s, l) => s + l.amount_monthly, 0);
  const grossTargetMonthly = round2(ctcMonthly - employerKnownMonthly);

  // Pass C — percent_of_gross.
  for (const l of lines) {
    if (l.calc_type === 'percent_of_gross') l.amount_monthly = round2(((l.calc_value || 0) / 100) * grossTargetMonthly);
  }

  // Pass D — balancing earning absorbs the residual to hit the gross target (≤1 allowed).
  const balancing = lines.filter((l) => l.calc_type === 'balancing');
  if (balancing.length > 1) errors.push('multiple_balancing_components');
  if (balancing.some((l) => l.component_type !== 'earning')) errors.push('balancing_must_be_earning');
  const nonBalancingEarningsMonthly = lines
    .filter((l) => l.component_type === 'earning' && l.calc_type !== 'balancing')
    .reduce((s, l) => s + l.amount_monthly, 0);
  if (balancing.length >= 1) {
    const residual = round2(grossTargetMonthly - nonBalancingEarningsMonthly);
    if (residual < 0) errors.push('over_allocated'); // fixed/percent earnings already exceed the gross target
    balancing[0].amount_monthly = residual < 0 ? 0 : residual;
    for (let i = 1; i < balancing.length; i += 1) balancing[i].amount_monthly = 0;
  }

  // Annualise + clamp negatives (a negative input is a config error, not a credit).
  for (const l of lines) {
    if (l.amount_monthly < 0) { errors.push(`negative_amount:${l.key}`); l.amount_monthly = 0; }
    l.amount_monthly = round2(l.amount_monthly);
    l.amount_annual = round2(l.amount_monthly * 12);
  }

  const earnings = lines.filter((l) => l.component_type === 'earning');
  const grossMonthly = round2(earnings.reduce((s, l) => s + l.amount_monthly, 0));
  const employerContribMonthly = round2(
    lines.filter((l) => l.component_type === 'employer_contribution').reduce((s, l) => s + l.amount_monthly, 0)
  );
  // CTC = gross + employer contributions. Deduction lines reduce take-home; they are NOT added to CTC.
  const totalMonthly = round2(grossMonthly + employerContribMonthly);

  // EPFO / Code on Wages: wages (Basic+DA = the is_pf_wage earnings) must be ≥ 50% of CTC.
  const wagesMonthly = round2(earnings.filter((l) => l.is_pf_wage).reduce((s, l) => s + l.amount_monthly, 0));
  const basicPctOfCtc = ctcMonthly > 0 ? round2((basicMonthly / ctcMonthly) * 100) : 0;
  const wagesPctOfCtc = ctcMonthly > 0 ? round2((wagesMonthly / ctcMonthly) * 100) : 0;
  // 1-paisa tolerance so a perfectly-50% split isn't tripped by rounding.
  const epfoCompliant = ctcMonthly > 0 && wagesMonthly + 0.01 >= round2(0.5 * ctcMonthly);
  if (ctcMonthly > 0 && !epfoCompliant) warnings.push('wages_below_50pct_ctc');

  // Reconciliation: gross + employer contributions should equal CTC. Report drift (rounding-tolerant).
  const unallocatedMonthly = round2(ctcMonthly - totalMonthly);
  const reconciled = Math.abs(unallocatedMonthly) <= 0.5;
  if (!reconciled) warnings.push('ctc_not_reconciled');

  return {
    ctc_annual: round2(ctc),
    ctc_monthly: ctcMonthly,
    lines,
    gross_monthly: grossMonthly,
    gross_annual: round2(grossMonthly * 12),
    employer_cost_monthly: employerContribMonthly,
    employer_cost_annual: round2(employerContribMonthly * 12),
    total_monthly: totalMonthly,
    total_annual: round2(totalMonthly * 12),
    basic_monthly: round2(basicMonthly),
    basic_annual: round2(basicMonthly * 12),
    wages_monthly: wagesMonthly,
    wages_annual: round2(wagesMonthly * 12),
    basic_pct_of_ctc: basicPctOfCtc,
    wages_pct_of_ctc: wagesPctOfCtc,
    epfo_compliant: epfoCompliant,
    reconciled,
    unallocated_monthly: unallocatedMonthly,
    errors,
    warnings,
  };
}

module.exports = { computeStructure, round2 };
