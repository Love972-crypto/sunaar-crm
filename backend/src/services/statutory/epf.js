'use strict';
// ============================================================================
// EPF / EPS / EDLI engine (Sprint 32 · Day 156). PURE.
// ============================================================================
// THE KEY RULE (per the spec — employer EPF is NOT a hardcoded 3.67%):
//     employer_epf = (12% × Basic+DA) − min(8.33% × Basic+DA, ₹1,250)
// i.e. the employer's 12% share, minus the EPS (pension) contribution, where EPS is 8.33% of the
// wage CAPPED at the ₹15,000 statutory ceiling (8.33% × 15,000 = ₹1,250). The "3.67%" you see in
// textbooks is only what's LEFT after EPS when the ₹15,000 ceiling is applied — it falls out of the
// subtraction; it is never assumed.
//
//   • EPS is ALWAYS computed on min(wage, ₹15,000) → max ₹1,250, regardless of the EPF ceiling choice.
//   • applyWageCeiling controls only the 12% EPF base:
//       - true  (common practice): 12% on min(Basic+DA, ₹15,000).
//       - false (the spec's literal formula): 12% on the FULL Basic+DA.
//   • EDLI (0.5%, capped at ₹15,000 → max ₹75) and EPF admin (0.5%) are employer charges.
//
// "Basic+DA" is the PF wage — the sum of the salary structure's is_pf_wage earnings (Day 151/152).

const { roundRupee } = require('./money');

const WAGE_CEILING = 15000; // ₹/month statutory PF wage ceiling
const EPF_RATE = 12; // %
const EPS_RATE = 8.33; // %
const EDLI_RATE = 0.5; // %
const ADMIN_RATE = 0.5; // % (EPF A/c 2 admin charges)

/**
 * @param {object} o
 * @param {number} o.basicPlusDaMonthly  monthly Basic + DA (the PF wage)
 * @param {boolean} [o.applyWageCeiling=true]  apply the ₹15,000 ceiling to the 12% EPF base
 * @param {boolean} [o.includeEmployerCharges=true]  include EDLI + admin in the employer cost
 * @param {number} [o.wageCeiling=15000]
 * @returns {object} full EPF/EPS/EDLI breakdown (monthly, rupees)
 */
function computeEpf({
  basicPlusDaMonthly,
  applyWageCeiling = true,
  includeEmployerCharges = true,
  wageCeiling = WAGE_CEILING,
} = {}) {
  const pfWage = Math.max(0, Number(basicPlusDaMonthly) || 0);

  // EPF (12%) base: ceiling-dependent. EPS base: ALWAYS capped at the ceiling.
  const epfBase = applyWageCeiling ? Math.min(pfWage, wageCeiling) : pfWage;
  const epsBase = Math.min(pfWage, wageCeiling);

  const employeePf = roundRupee((EPF_RATE / 100) * epfBase); // employee's 12%
  const employerShare = roundRupee((EPF_RATE / 100) * epfBase); // employer's matching 12%
  const eps = roundRupee((EPS_RATE / 100) * epsBase); // pension — capped (≤ ₹1,250)
  const employerEpf = employerShare - eps; // ← the spec formula; never negative (12% ≥ 8.33% on ≥ base)

  const edli = includeEmployerCharges ? roundRupee((EDLI_RATE / 100) * Math.min(pfWage, wageCeiling)) : 0;
  const admin = includeEmployerCharges ? roundRupee((ADMIN_RATE / 100) * epfBase) : 0;

  const totalEmployer = employerEpf + eps + edli + admin;

  return {
    pf_wage_monthly: pfWage,
    applied_ceiling: applyWageCeiling,
    epf_base: roundRupee(epfBase),
    eps_base: roundRupee(epsBase),
    employee_pf: employeePf,
    employer_share_12pct: employerShare,
    eps,
    employer_epf: employerEpf,
    edli,
    admin,
    total_employer: totalEmployer,
    // CTC impact = the employer side (employee_pf is a deduction from take-home, not a CTC add).
    employer_cost_monthly: totalEmployer,
  };
}

module.exports = { computeEpf, WAGE_CEILING, EPF_RATE, EPS_RATE };
