// ============================================================================
// Sprint 32 / Day 157 — ESI engine (PURE unit tests).
// ============================================================================
//   node --test test/esi.test.js

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { computeEsi } = require('../src/services/statutory/esi');

describe('computeEsi — applicable (gross ≤ ₹21,000)', () => {
  it('₹18,000: employee 0.75% = 135, employer 3.25% = 585', () => {
    const r = computeEsi({ grossMonthly: 18000 });
    assert.equal(r.applicable, true);
    assert.equal(r.employee_esi, 135);
    assert.equal(r.employer_esi, 585);
    assert.equal(r.total_esi, 720);
  });
  it('rounds each contribution UP to the next rupee', () => {
    const r = computeEsi({ grossMonthly: 18001 });
    // 0.75% × 18001 = 135.0075 → 136 ; 3.25% × 18001 = 585.0325 → 586
    assert.equal(r.employee_esi, 136);
    assert.equal(r.employer_esi, 586);
  });
  it('at the ₹21,000 threshold it is still applicable', () => {
    const r = computeEsi({ grossMonthly: 21000 });
    assert.equal(r.applicable, true);
    assert.equal(r.employee_esi, 158); // 157.5 → 158
    assert.equal(r.employer_esi, 683); // 682.5 → 683
  });
});

describe('computeEsi — above threshold (not applicable)', () => {
  it('₹21,001 is out of ESI → zero', () => {
    const r = computeEsi({ grossMonthly: 21001 });
    assert.equal(r.applicable, false);
    assert.equal(r.employee_esi, 0);
    assert.equal(r.employer_esi, 0);
    assert.equal(r.total_esi, 0);
  });
});

describe('computeEsi — disabled ₹25,000 threshold', () => {
  it('₹25,000 disabled IS applicable', () => {
    const r = computeEsi({ grossMonthly: 25000, disabled: true });
    assert.equal(r.applicable, true);
    assert.equal(r.threshold, 25000);
    assert.equal(r.employee_esi, 188); // 187.5 → 188
    assert.equal(r.employer_esi, 813); // 812.5 → 813
  });
  it('₹25,001 disabled is out', () => {
    const r = computeEsi({ grossMonthly: 25001, disabled: true });
    assert.equal(r.applicable, false);
  });
  it('₹22,000 WITHOUT disability is out (uses the ₹21,000 threshold)', () => {
    const r = computeEsi({ grossMonthly: 22000, disabled: false });
    assert.equal(r.applicable, false);
  });
});

describe('computeEsi — zero gross', () => {
  it('₹0 gross is not applicable', () => {
    const r = computeEsi({ grossMonthly: 0 });
    assert.equal(r.applicable, false);
    assert.equal(r.total_esi, 0);
  });
});
