'use strict';
// ============================================================================
// Payment of Bonus Act, 1965 — statutory bonus engine (Sprint 32 · Day 154). PURE.
// ============================================================================
// Rules implemented (§2(13), §10, §11, §12):
//   • Eligibility (§2(13)): an employee is covered only if monthly wages (Basic + DA)
//     are ≤ the eligibility ceiling (₹21,000/month since the 2015 amendment).
//   • Bonus wage cap (§12): bonus is computed on Basic + DA, but that base is CAPPED at
//     the HIGHER of ₹7,000/month OR the minimum wage for the scheduled employment
//     (the §12 "whichever is higher" rule — this is why the engine references the
//     state_minimum_wages master, Day 154).
//   • Rate (§10/§11): minimum 8.33% of the (capped) annual bonus wage, maximum 20%.
//   • Period: typically 12 months of an accounting year; pro-rated by `months` for a
//     part-year (minimum 30 working days in the year to qualify — left to the caller).
//
// All amounts in rupees. stateMinWageMonthly is the applicable scheduled-employment
// minimum wage (0 ⇒ only the ₹7,000 statutory floor applies).

const { roundRupee } = require('./money');

const ELIGIBILITY_CEILING = 21000; // ₹/month — Basic+DA above this ⇒ not covered by the Act
const WAGE_FLOOR = 7000; // §12 statutory calculation floor (₹/month)
const MIN_RATE = 8.33; // %
const MAX_RATE = 20; // %

/**
 * @param {object} o
 * @param {number} o.basicPlusDaMonthly  the employee's monthly Basic + DA
 * @param {number} [o.stateMinWageMonthly=0]  min wage for the scheduled employment (state master)
 * @param {number} [o.ratePct=8.33]  declared bonus rate (clamped to 8.33–20%)
 * @param {number} [o.months=12]  months in the accounting period worked
 * @param {number} [o.eligibilityCeiling=21000]  override the §2(13) ceiling
 * @param {number} [o.wageFloor=7000]  override the §12 floor
 * @returns {object} breakdown { eligible, ratePct, calc_wage_monthly, bonus_monthly, bonus_total, ... }
 */
function computeBonus({
  basicPlusDaMonthly,
  stateMinWageMonthly = 0,
  ratePct = MIN_RATE,
  months = 12,
  eligibilityCeiling = ELIGIBILITY_CEILING,
  wageFloor = WAGE_FLOOR,
} = {}) {
  const wage = Math.max(0, Number(basicPlusDaMonthly) || 0);
  const minWage = Math.max(0, Number(stateMinWageMonthly) || 0);
  const m = Math.max(0, Number(months) || 0);
  // Clamp the declared rate into the statutory band.
  const rate = Math.min(MAX_RATE, Math.max(MIN_RATE, Number(ratePct) || MIN_RATE));

  const eligible = wage > 0 && wage <= eligibilityCeiling;

  // §12 calculation wage: actual Basic+DA, capped at max(₹7,000, state minimum wage).
  const ceil = Math.max(wageFloor, minWage);
  const calcWageMonthly = Math.min(wage, ceil);

  // bonus_total (the statutory annual figure) is authoritative; bonus_monthly is DERIVED from it so
  // that bonus_monthly × months reconciles to bonus_total (± a rupee of rounding), never drifts apart.
  const bonusTotal = eligible ? roundRupee(((calcWageMonthly * rate) / 100) * m) : 0;
  const bonusMonthly = eligible && m > 0 ? roundRupee(bonusTotal / m) : 0;

  // Reference points the caller / UI may want to show.
  const bonusAtMin = eligible ? roundRupee(((calcWageMonthly * MIN_RATE) / 100) * m) : 0;
  const bonusAtMax = eligible ? roundRupee(((calcWageMonthly * MAX_RATE) / 100) * m) : 0;

  return {
    eligible,
    rate_pct: rate,
    eligibility_ceiling: eligibilityCeiling,
    wage_floor: wageFloor,
    state_min_wage_monthly: minWage,
    calc_wage_monthly: roundRupee(calcWageMonthly),
    months: m,
    bonus_monthly: bonusMonthly,
    bonus_total: bonusTotal,
    bonus_at_min_8_33: bonusAtMin,
    bonus_at_max_20: bonusAtMax,
  };
}

module.exports = { computeBonus, ELIGIBILITY_CEILING, WAGE_FLOOR, MIN_RATE, MAX_RATE };
