// ============================================================================
// Sprint 32 / Day 159 — TDS / income-tax engine (PURE unit tests), FY 2025-26.
// ============================================================================
//   node --test test/tds.test.js

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { computeTds } = require('../src/services/statutory/tds');

describe('TDS — NEW regime FY 2025-26 (Budget 2025)', () => {
  it('₹12.75L salary → ₹12L taxable → §87A makes tax NIL', () => {
    const r = computeTds({ annualSalaryIncome: 1275000, regime: 'new' });
    assert.equal(r.taxable_income, 1200000);
    assert.equal(r.tax_before_rebate, 60000); // 5%×4L + 10%×4L
    assert.equal(r.rebate_87a, 60000);
    assert.equal(r.annual_tax, 0);
  });
  it('₹16.75L salary → ₹16L taxable → ₹1,20,000 + 4% cess = ₹1,24,800', () => {
    const r = computeTds({ annualSalaryIncome: 1675000, regime: 'new' });
    assert.equal(r.taxable_income, 1600000);
    assert.equal(r.tax_before_rebate, 120000);
    assert.equal(r.rebate_87a, 0); // above ₹12L → no rebate
    assert.equal(r.cess, 4800);
    assert.equal(r.annual_tax, 124800);
    assert.equal(r.monthly_tds, 10400);
  });
  it('₹24.75L salary → ₹24L taxable → ₹3,00,000 + cess', () => {
    const r = computeTds({ annualSalaryIncome: 2475000, regime: 'new' });
    assert.equal(r.taxable_income, 2400000);
    assert.equal(r.tax_before_rebate, 300000);
    assert.equal(r.annual_tax, 312000); // 300000 + 4% cess
  });
  it('new regime is age-agnostic (senior == below_60)', () => {
    const a = computeTds({ annualSalaryIncome: 1675000, regime: 'new', ageCategory: 'below_60' });
    const b = computeTds({ annualSalaryIncome: 1675000, regime: 'new', ageCategory: 'super_senior_80' });
    assert.equal(a.annual_tax, b.annual_tax);
  });
});

describe('TDS — OLD regime FY 2025-26', () => {
  it('₹10.5L salary, no 80C → ₹10L taxable → ₹1,12,500 + cess = ₹1,17,000', () => {
    const r = computeTds({ annualSalaryIncome: 1050000, regime: 'old', deductions: 0 });
    assert.equal(r.taxable_income, 1000000);
    assert.equal(r.tax_before_rebate, 112500);
    assert.equal(r.cess, 4500);
    assert.equal(r.annual_tax, 117000);
  });
  it('₹5.5L salary → ₹5L taxable → §87A makes tax NIL', () => {
    const r = computeTds({ annualSalaryIncome: 550000, regime: 'old' });
    assert.equal(r.taxable_income, 500000);
    assert.equal(r.rebate_87a, 12500);
    assert.equal(r.annual_tax, 0);
  });
  it('80C deductions reduce taxable income', () => {
    const r = computeTds({ annualSalaryIncome: 1050000, regime: 'old', deductions: 150000 });
    assert.equal(r.taxable_income, 850000); // 1050000 - 50000 std - 150000
    assert.equal(r.chapter_via_deductions, 150000);
  });
  it('senior (60–80) gets the ₹3L basic exemption', () => {
    const r = computeTds({ annualSalaryIncome: 650000, regime: 'old', ageCategory: 'senior_60_80' });
    assert.equal(r.taxable_income, 600000);
    assert.equal(r.tax_before_rebate, 30000); // 5%×2L + 20%×1L
  });
  it('super-senior (80+) ₹5.5L salary → ₹5L taxable → nil (₹5L exemption)', () => {
    const r = computeTds({ annualSalaryIncome: 550000, regime: 'old', ageCategory: 'super_senior_80' });
    assert.equal(r.taxable_income, 500000);
    assert.equal(r.tax_before_rebate, 0);
    assert.equal(r.annual_tax, 0);
  });
});

describe('TDS — surcharge', () => {
  it('new regime ₹60.75L → ₹60L taxable → 10% surcharge', () => {
    const r = computeTds({ annualSalaryIncome: 6075000, regime: 'new' });
    assert.equal(r.taxable_income, 6000000);
    assert.equal(r.tax_before_rebate, 1380000); // ...+ 30%×36L
    assert.equal(r.surcharge_rate_pct, 10);
    assert.equal(r.surcharge, 138000);
    assert.equal(r.cess, 60720); // 4% of (1380000 + 138000)
    assert.equal(r.annual_tax, 1578720);
  });
  it('below ₹50L taxable has no surcharge', () => {
    const r = computeTds({ annualSalaryIncome: 1675000, regime: 'new' });
    assert.equal(r.surcharge_rate_pct, 0);
    assert.equal(r.surcharge, 0);
  });
  it('new regime surcharge caps at 25% (no 37%)', () => {
    const r = computeTds({ annualSalaryIncome: 60000000, regime: 'new' }); // ₹6Cr
    assert.equal(r.surcharge_rate_pct, 25);
  });
  it('old regime surcharge reaches 37% above ₹5Cr', () => {
    const r = computeTds({ annualSalaryIncome: 60000000, regime: 'old' });
    assert.equal(r.surcharge_rate_pct, 37);
  });
});

describe('TDS — surcharge marginal relief', () => {
  it('income just above ₹50L → surcharge almost wiped out by marginal relief', () => {
    // salary 50,75,001 → taxable 50,00,001 (just over the ₹50L surcharge threshold)
    const r = computeTds({ annualSalaryIncome: 5075001, regime: 'new' });
    assert.equal(r.taxable_income, 5000001);
    assert.equal(r.surcharge_rate_pct, 10);
    assert.ok(r.marginal_relief > 100000, `relief was ${r.marginal_relief}`);
    assert.ok(r.surcharge < 100, `surcharge was ${r.surcharge}`); // only ~₹1 of marginal income worth
  });
  it('income well above ₹50L (₹60L taxable) → no relief, full surcharge', () => {
    const r = computeTds({ annualSalaryIncome: 6075000, regime: 'new' });
    assert.equal(r.taxable_income, 6000000);
    assert.equal(r.marginal_relief, 0);
    assert.equal(r.surcharge, 138000);
    assert.equal(r.annual_tax, 1578720); // unchanged by the marginal-relief addition
  });
  it('below ₹50L has no surcharge and no relief', () => {
    const r = computeTds({ annualSalaryIncome: 1675000, regime: 'new' });
    assert.equal(r.surcharge, 0);
    assert.equal(r.marginal_relief, 0);
  });
});

describe('TDS — guards', () => {
  it('unknown FY/regime throws', () => {
    assert.throws(() => computeTds({ annualSalaryIncome: 100000, fy: '1999-00' }));
  });
  it('zero income → zero tax', () => {
    assert.equal(computeTds({ annualSalaryIncome: 0 }).annual_tax, 0);
  });
});
