'use strict';
// ============================================================================
// ESI engine (Sprint 32 · Day 157). PURE.
// ============================================================================
// ESIC contributions (current rates since 1 Jul 2019):
//   • Employee: 0.75% of gross wages
//   • Employer: 3.25% of gross wages
//   • Applicability: gross ≤ ₹21,000/month (₹25,000 for an employee with disability).
//     Above the threshold the employee is OUT of ESI (this engine is a point-in-time calc; the
//     "continue till the contribution period ends" continuation is a payroll-run concern, not here).
//   • Rounding: ESIC rounds EACH contribution UP to the next rupee (ceilRupee).
//
// "gross" here is the ESI wage — the sum of the salary structure's is_esi_wage earnings (Day 151/152):
// nearly all cash allowances paid at intervals ≤ 2 months (excludes annual LTA, etc.).

const { ceilRupee } = require('./money');

const THRESHOLD = 21000; // ₹/month
const DISABLED_THRESHOLD = 25000; // ₹/month (persons with disability)
const EMPLOYEE_RATE = 0.75; // %
const EMPLOYER_RATE = 3.25; // %

/**
 * @param {object} o
 * @param {number} o.grossMonthly  monthly ESI gross (sum of is_esi_wage earnings)
 * @param {boolean} [o.disabled=false]  apply the ₹25,000 disabled threshold
 * @param {number} [o.threshold=21000]
 * @param {number} [o.disabledThreshold=25000]
 * @returns {object} { applicable, threshold, employee_esi, employer_esi, total_esi, ... }
 */
function computeEsi({
  grossMonthly,
  disabled = false,
  threshold = THRESHOLD,
  disabledThreshold = DISABLED_THRESHOLD,
} = {}) {
  const gross = Math.max(0, Number(grossMonthly) || 0);
  const limit = disabled ? disabledThreshold : threshold;
  const applicable = gross > 0 && gross <= limit;

  // Each contribution rounded UP to the next rupee (ESIC rule).
  const employeeEsi = applicable ? ceilRupee((EMPLOYEE_RATE / 100) * gross) : 0;
  const employerEsi = applicable ? ceilRupee((EMPLOYER_RATE / 100) * gross) : 0;

  return {
    gross_monthly: gross,
    applicable,
    threshold: limit,
    disabled: !!disabled,
    employee_esi: employeeEsi,
    employer_esi: employerEsi,
    total_esi: employeeEsi + employerEsi,
    // CTC impact = the employer share (employee_esi is a take-home deduction).
    employer_cost_monthly: employerEsi,
  };
}

module.exports = { computeEsi, THRESHOLD, DISABLED_THRESHOLD, EMPLOYEE_RATE, EMPLOYER_RATE };
