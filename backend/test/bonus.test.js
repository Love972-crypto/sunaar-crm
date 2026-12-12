// ============================================================================
// Sprint 32 / Day 154 — Payment of Bonus Act engine (PURE unit tests).
// ============================================================================
//   node --test test/bonus.test.js

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { computeBonus } = require('../src/services/statutory/bonus');

describe('computeBonus — eligibility (§2(13), ₹21,000 ceiling)', () => {
  it('Basic+DA above ₹21,000 is NOT eligible → zero bonus', () => {
    const r = computeBonus({ basicPlusDaMonthly: 25000 });
    assert.equal(r.eligible, false);
    assert.equal(r.bonus_total, 0);
  });
  it('Basic+DA at ₹21,000 IS eligible', () => {
    const r = computeBonus({ basicPlusDaMonthly: 21000 });
    assert.equal(r.eligible, true);
  });
});

describe('computeBonus — §12 ₹7,000 floor cap (no state min wage)', () => {
  it('wage above ₹7,000 is capped to ₹7,000 → ₹6,997 minimum bonus', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000 });
    assert.equal(r.calc_wage_monthly, 7000); // capped at the ₹7,000 floor
    assert.equal(r.bonus_total, 6997); // 7000 × 8.33% × 12
    assert.equal(r.rate_pct, 8.33);
  });
  it('wage below ₹7,000 uses the actual wage', () => {
    const r = computeBonus({ basicPlusDaMonthly: 6000 });
    assert.equal(r.calc_wage_monthly, 6000);
    assert.equal(r.bonus_total, 5998); // 6000 × 8.33% × 12 = 5997.6 → 5998
  });
});

describe('computeBonus — references state minimum wage (§12 "whichever is higher")', () => {
  it('a state min wage above ₹7,000 RAISES the calculation cap', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000, stateMinWageMonthly: 12000 });
    assert.equal(r.calc_wage_monthly, 12000); // max(7000, 12000) = 12000, capped at actual 15000
    assert.equal(r.bonus_total, 11995); // 12000 × 8.33% × 12 = 11995.2 → 11995
  });
  it('a state min wage below ₹7,000 leaves the floor at ₹7,000', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000, stateMinWageMonthly: 5000 });
    assert.equal(r.calc_wage_monthly, 7000);
  });
  it('actual wage below the min-wage cap uses the actual wage', () => {
    const r = computeBonus({ basicPlusDaMonthly: 5000, stateMinWageMonthly: 12000 });
    assert.equal(r.calc_wage_monthly, 5000); // min(5000, 12000)
  });
});

describe('computeBonus — rate band (8.33%–20%)', () => {
  it('a declared rate above 20% is clamped to 20%', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000, ratePct: 25 });
    assert.equal(r.rate_pct, 20);
    assert.equal(r.bonus_total, 16800); // 7000 × 20% × 12
  });
  it('a declared rate below 8.33% is clamped up to 8.33%', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000, ratePct: 5 });
    assert.equal(r.rate_pct, 8.33);
  });
  it('reports the min (8.33%) and max (20%) reference bonuses', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000 });
    assert.equal(r.bonus_at_min_8_33, 6997);
    assert.equal(r.bonus_at_max_20, 16800);
  });
});

describe('computeBonus — monthly is derived from the annual total', () => {
  it('bonus_monthly = round(bonus_total / months)', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000 }); // total 6997, 12 months
    assert.equal(r.bonus_total, 6997);
    assert.equal(r.bonus_monthly, 583); // round(6997/12) = round(583.08) = 583
  });
  it('zero months → zero monthly and zero total (no orphan monthly figure)', () => {
    const r = computeBonus({ basicPlusDaMonthly: 15000, months: 0 });
    assert.equal(r.bonus_total, 0);
    assert.equal(r.bonus_monthly, 0);
  });
});

describe('computeBonus — part-year proration', () => {
  it('6 months → half the annual bonus', () => {
    const full = computeBonus({ basicPlusDaMonthly: 15000, months: 12 });
    const half = computeBonus({ basicPlusDaMonthly: 15000, months: 6 });
    // 7000 × 8.33% × 6 = 3498.6 → 3499
    assert.equal(half.bonus_total, 3499);
    assert.ok(half.bonus_total < full.bonus_total);
  });
});
