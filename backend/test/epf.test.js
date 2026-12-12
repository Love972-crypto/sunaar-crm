// ============================================================================
// Sprint 32 / Day 156 — EPF/EPS/EDLI engine (PURE unit tests).
// ============================================================================
//   node --test test/epf.test.js

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { computeEpf } = require('../src/services/statutory/epf');

describe('computeEpf — at the ₹15,000 ceiling (canonical figures)', () => {
  const r = computeEpf({ basicPlusDaMonthly: 15000 }); // applyWageCeiling default true
  it('employee PF = 12% = ₹1,800', () => assert.equal(r.employee_pf, 1800));
  it('EPS = 8.33% of 15,000 = ₹1,250', () => assert.equal(r.eps, 1250));
  it('employer EPF = 12% − EPS = ₹550 (the "3.67%" — computed, not hardcoded)', () => {
    assert.equal(r.employer_epf, 550);
    assert.equal(r.employer_share_12pct - r.eps, r.employer_epf);
  });
  it('EDLI = 0.5% of 15,000 = ₹75', () => assert.equal(r.edli, 75));
});

describe('computeEpf — below the ceiling (₹10,000)', () => {
  const r = computeEpf({ basicPlusDaMonthly: 10000 });
  it('employee PF = ₹1,200', () => assert.equal(r.employee_pf, 1200));
  it('EPS = 8.33% × 10,000 = ₹833', () => assert.equal(r.eps, 833));
  it('employer EPF = 1200 − 833 = ₹367 (= 3.67% of 10,000, derived)', () => {
    assert.equal(r.employer_epf, 367);
  });
});

describe('computeEpf — above the ceiling, ceiling APPLIED (₹25,000)', () => {
  const r = computeEpf({ basicPlusDaMonthly: 25000, applyWageCeiling: true });
  it('EPF capped at 15,000 → employee PF ₹1,800, EPS ₹1,250, employer EPF ₹550', () => {
    assert.equal(r.employee_pf, 1800);
    assert.equal(r.eps, 1250);
    assert.equal(r.employer_epf, 550);
  });
});

describe('computeEpf — above the ceiling, NO ceiling (the spec\'s literal formula)', () => {
  // employer_epf = (12% × 25000) − min(8.33% × 25000, ₹1,250) = 3000 − 1250 = 1750
  const r = computeEpf({ basicPlusDaMonthly: 25000, applyWageCeiling: false });
  it('12% on the full wage', () => {
    assert.equal(r.employee_pf, 3000);
    assert.equal(r.employer_share_12pct, 3000);
  });
  it('EPS is STILL capped at ₹1,250', () => assert.equal(r.eps, 1250));
  it('employer EPF = 3000 − 1250 = ₹1,750 — NOT 3.67% (₹917.5) of 25,000', () => {
    assert.equal(r.employer_epf, 1750);
    assert.notEqual(r.employer_epf, Math.round(0.0367 * 25000));
  });
});

describe('computeEpf — employer charges toggle', () => {
  it('excluding EDLI + admin shrinks the employer cost to EPF + EPS only', () => {
    const r = computeEpf({ basicPlusDaMonthly: 15000, includeEmployerCharges: false });
    assert.equal(r.edli, 0);
    assert.equal(r.admin, 0);
    assert.equal(r.total_employer, r.employer_epf + r.eps);
  });
  it('employer_epf is never negative', () => {
    const r = computeEpf({ basicPlusDaMonthly: 1000 });
    assert.ok(r.employer_epf >= 0);
  });
});
