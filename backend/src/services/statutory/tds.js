'use strict';
// ============================================================================
// TDS / income-tax engine (Sprint 32 · Day 159). PURE.
// ============================================================================
// Computes annual income tax (and the monthly TDS = annual / 12) under the NEW or OLD regime for
// FY 2025-26, including: progressive slabs, §87A rebate, surcharge (with the new-regime 25% cap),
// and 4% Health & Education cess. Standard deduction is applied against salary; old-regime Chapter
// VI-A deductions (80C etc.) are passed in by the caller (new regime takes ~none → pass 0).
//
// Surcharge MARGINAL RELIEF is applied: the increase in (tax + surcharge) over a surcharge threshold
// can never exceed the increase in income over that threshold (so income just above ₹50L/₹1Cr/etc.
// isn't taxed more than the marginal income). For income < ₹50L surcharge is 0, so this is a no-op there.

const { roundRupee } = require('./money');
const { INCOME_TAX_DATA } = require('./incomeTaxData');

// Progressive tax over [{upto, rate}] brackets (upto null = top).
function slabTax(income, slabs) {
  let tax = 0;
  let prev = 0;
  for (const b of slabs) {
    const upper = b.upto == null ? Infinity : b.upto;
    if (income > prev) {
      const band = Math.min(income, upper) - prev;
      if (band > 0) tax += (band * b.rate) / 100;
    }
    prev = upper;
    if (income <= upper) break;
  }
  return tax;
}

// The applicable surcharge for an income: its rate, the threshold it crosses, and the rate of the
// band BELOW that threshold (needed for marginal relief). `surcharge` is sorted ascending by `over`.
function surchargeInfo(income, surcharge) {
  let idx = -1;
  for (let i = 0; i < surcharge.length; i += 1) if (income > surcharge[i].over) idx = i;
  if (idx < 0) return { rate: 0, threshold: 0, prevRate: 0 };
  return {
    rate: surcharge[idx].rate,
    threshold: surcharge[idx].over,
    prevRate: idx > 0 ? surcharge[idx - 1].rate : 0,
  };
}

/**
 * @param {object} o
 * @param {number} o.annualSalaryIncome  gross annual salary (the taxable salary components)
 * @param {'new'|'old'} [o.regime='new']
 * @param {string} [o.fy='2025-26']
 * @param {'below_60'|'senior_60_80'|'super_senior_80'} [o.ageCategory='below_60']  (old regime only)
 * @param {number} [o.otherIncome=0]  other taxable income added to the slab base
 * @param {number} [o.deductions=0]  Chapter VI-A deductions (old regime; e.g. 80C). New regime → 0.
 * @param {object} [o.data]  override the statutory table (testing)
 * @returns {object} full breakdown incl. annual_tax + monthly_tds
 */
function computeTds({
  annualSalaryIncome,
  regime = 'new',
  fy = '2025-26',
  ageCategory = 'below_60',
  otherIncome = 0,
  deductions = 0,
  data = INCOME_TAX_DATA,
} = {}) {
  const fyData = data[fy];
  if (!fyData || !fyData[regime]) {
    throw new Error(`tds: no statutory data for fy=${fy} regime=${regime}`);
  }
  const cfg = fyData[regime];
  // New regime is age-agnostic; old regime uses the age-based slab set.
  const slabs = regime === 'new'
    ? cfg.slabs.below_60
    : cfg.slabs[ageCategory] || cfg.slabs.below_60;

  const salary = Math.max(0, Number(annualSalaryIncome) || 0);
  const other = Math.max(0, Number(otherIncome) || 0);
  const chapterViA = regime === 'old' ? Math.max(0, Number(deductions) || 0) : 0;

  // Standard deduction applies only against salary income.
  const stdDeduction = Math.min(cfg.standardDeduction, salary);
  const taxableIncome = Math.max(0, salary + other - stdDeduction - chapterViA);

  const taxBeforeRebate = slabTax(taxableIncome, slabs);
  const rebate = taxableIncome <= cfg.rebate.incomeLimit
    ? Math.min(taxBeforeRebate, cfg.rebate.maxAmount)
    : 0;
  const taxAfterRebate = Math.max(0, taxBeforeRebate - rebate);

  const { rate: surchargeRate, threshold, prevRate } = surchargeInfo(taxableIncome, cfg.surcharge);
  let surcharge = (taxAfterRebate * surchargeRate) / 100;

  // Marginal relief: (tax + surcharge) must not rise above the threshold by more than the income
  // does. taxAtThreshold carries the band-below surcharge rate (0 at the first threshold).
  let marginalRelief = 0;
  if (surchargeRate > 0) {
    const taxAtThreshold = slabTax(threshold, slabs); // §87A never applies at these incomes
    const totalAtThreshold = taxAtThreshold * (1 + prevRate / 100);
    const cap = totalAtThreshold + (taxableIncome - threshold);
    const actual = taxAfterRebate + surcharge;
    if (actual > cap) {
      marginalRelief = actual - cap;
      surcharge = Math.max(0, surcharge - marginalRelief);
    }
  }

  const cess = ((taxAfterRebate + surcharge) * cfg.cessPct) / 100;

  const annualTax = roundRupee(taxAfterRebate + surcharge + cess);

  return {
    regime,
    fy,
    age_category: regime === 'old' ? ageCategory : 'below_60',
    gross_income: roundRupee(salary + other),
    standard_deduction: roundRupee(stdDeduction),
    chapter_via_deductions: roundRupee(chapterViA),
    taxable_income: roundRupee(taxableIncome),
    tax_before_rebate: roundRupee(taxBeforeRebate),
    rebate_87a: roundRupee(rebate),
    tax_after_rebate: roundRupee(taxAfterRebate),
    surcharge_rate_pct: surchargeRate,
    surcharge: roundRupee(surcharge),
    marginal_relief: roundRupee(marginalRelief),
    cess: roundRupee(cess),
    annual_tax: annualTax,
    monthly_tds: roundRupee(annualTax / 12),
  };
}

module.exports = { computeTds, slabTax, surchargeInfo };
