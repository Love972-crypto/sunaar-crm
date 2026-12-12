// ============================================================================
// Sprint 32 / Day 158 — Professional Tax engine (PURE unit tests).
// ============================================================================
// Inline slab fixtures (mirror the seed in migrate-professional-tax-slabs.sql) → no DB needed.
//   node --test test/pt.test.js

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { computePt } = require('../src/services/statutory/pt');

const MH = [
  { state_code: 'MH', gender: 'male', income_from: 0, income_to: 7500, monthly_tax: 0, special_month: null, special_month_tax: null },
  { state_code: 'MH', gender: 'male', income_from: 7501, income_to: 10000, monthly_tax: 175, special_month: null, special_month_tax: null },
  { state_code: 'MH', gender: 'male', income_from: 10001, income_to: null, monthly_tax: 200, special_month: 2, special_month_tax: 300 },
  { state_code: 'MH', gender: 'female', income_from: 0, income_to: 25000, monthly_tax: 0, special_month: null, special_month_tax: null },
  { state_code: 'MH', gender: 'female', income_from: 25001, income_to: null, monthly_tax: 200, special_month: 2, special_month_tax: 300 },
];
const KA = [
  { state_code: 'KA', gender: 'all', income_from: 0, income_to: 24999, monthly_tax: 0, special_month: null, special_month_tax: null },
  { state_code: 'KA', gender: 'all', income_from: 25000, income_to: null, monthly_tax: 200, special_month: 2, special_month_tax: 300 },
];
const WB = [
  { state_code: 'WB', gender: 'all', income_from: 0, income_to: 10000, monthly_tax: 0 },
  { state_code: 'WB', gender: 'all', income_from: 10001, income_to: 15000, monthly_tax: 110 },
  { state_code: 'WB', gender: 'all', income_from: 15001, income_to: 25000, monthly_tax: 130 },
  { state_code: 'WB', gender: 'all', income_from: 25001, income_to: 40000, monthly_tax: 150 },
  { state_code: 'WB', gender: 'all', income_from: 40001, income_to: null, monthly_tax: 200 },
];
const MP = [
  { state_code: 'MP', gender: 'all', income_from: 0, income_to: 18750, monthly_tax: 0 },
  { state_code: 'MP', gender: 'all', income_from: 18751, income_to: 25000, monthly_tax: 125 },
  { state_code: 'MP', gender: 'all', income_from: 25001, income_to: 33333, monthly_tax: 167 },
  { state_code: 'MP', gender: 'all', income_from: 33334, income_to: null, monthly_tax: 208, special_month: 3, special_month_tax: 212 },
];

describe('computePt — Maharashtra (gender-specific + Feb special)', () => {
  it('male ₹12,000 → ₹200/mo, ₹300 in Feb, ₹2,500/yr', () => {
    const r = computePt({ slabs: MH, grossMonthly: 12000, gender: 'male', month: 2 });
    assert.equal(r.monthly_tax, 200);
    assert.equal(r.this_month_tax, 300); // February
    assert.equal(r.annual, 2500); // 11×200 + 300
  });
  it('male ₹12,000 in a normal month → ₹200', () => {
    const r = computePt({ slabs: MH, grossMonthly: 12000, gender: 'male', month: 1 });
    assert.equal(r.this_month_tax, 200);
  });
  it('male ₹8,000 → ₹175/mo', () => {
    assert.equal(computePt({ slabs: MH, grossMonthly: 8000, gender: 'male' }).monthly_tax, 175);
  });
  it('FEMALE ₹12,000 is exempt (₹25,000 threshold) → ₹0', () => {
    const r = computePt({ slabs: MH, grossMonthly: 12000, gender: 'female' });
    assert.equal(r.monthly_tax, 0);
    assert.equal(r.annual, 0);
  });
  it('female ₹30,000 → ₹200/mo, ₹2,500/yr', () => {
    const r = computePt({ slabs: MH, grossMonthly: 30000, gender: 'female' });
    assert.equal(r.monthly_tax, 200);
    assert.equal(r.annual, 2500);
  });
});

describe('computePt — Karnataka / West Bengal / Madhya Pradesh', () => {
  it('KA ₹30,000 → ₹200/mo, ₹300 in Feb, ₹2,500/yr (revised 1 Apr 2025)', () => {
    const r = computePt({ slabs: KA, grossMonthly: 30000, gender: 'all', month: 2 });
    assert.equal(r.monthly_tax, 200);
    assert.equal(r.this_month_tax, 300);
    assert.equal(r.annual, 2500); // 11×200 + 300
  });
  it('KA ₹20,000 → exempt', () => {
    assert.equal(computePt({ slabs: KA, grossMonthly: 20000 }).annual, 0);
  });
  it('WB ₹18,000 → ₹130/mo, ₹1,560/yr', () => {
    const r = computePt({ slabs: WB, grossMonthly: 18000 });
    assert.equal(r.monthly_tax, 130);
    assert.equal(r.annual, 1560);
  });
  it('MP ₹40,000 in March → ₹212; ₹208 normally; ₹2,500/yr', () => {
    const r = computePt({ slabs: MP, grossMonthly: 40000, month: 3 });
    assert.equal(r.monthly_tax, 208);
    assert.equal(r.this_month_tax, 212);
    assert.equal(r.annual, 2500); // 11×208 + 212
  });
});

describe('computePt — no-PT state', () => {
  it('an unconfigured state (no slabs) is not levied → ₹0', () => {
    const r = computePt({ slabs: [], grossMonthly: 50000, gender: 'male' });
    assert.equal(r.levied, false);
    assert.equal(r.annual, 0);
    assert.equal(r.this_month_tax, 0);
  });
});

describe('computePt — gender fallback', () => {
  it('unknown gender on a gendered state falls back to the male baseline', () => {
    const r = computePt({ slabs: MH, grossMonthly: 12000, gender: 'all' });
    assert.equal(r.gender_applied, 'male');
    assert.equal(r.monthly_tax, 200);
  });
});
