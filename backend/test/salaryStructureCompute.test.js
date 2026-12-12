// ============================================================================
// Sprint 31 / Day 152 — salary structure compute engine (PURE unit tests).
// ============================================================================
// No DB — exercises services/salaryStructure.computeStructure directly. Runs anywhere.
//   node --test test/salaryStructureCompute.test.js

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { computeStructure, round2 } = require('../src/services/salaryStructure');

// Helper: a component spec with sensible flag defaults.
function comp(key, calc_type, calc_value, flags = {}) {
  return {
    key, name: key, component_type: flags.component_type || 'earning',
    calc_type, calc_value,
    is_pf_wage: !!flags.pf, is_esi_wage: flags.esi !== false, is_bonus_wage: !!flags.bonus,
    is_gratuity_wage: !!flags.gratuity, is_lta_eligible: !!flags.lta,
    is_taxable: flags.taxable !== false, sort_order: flags.sort || 0,
  };
}

describe('computeStructure — standard compliant breakup', () => {
  const r = computeStructure({
    ctcAnnual: 1_200_000,
    components: [
      comp('BASIC', 'percent_of_ctc', 50, { pf: true, bonus: true, gratuity: true, sort: 10 }),
      comp('HRA', 'percent_of_basic', 40, { sort: 30 }),
      comp('SPECIAL', 'balancing', null, { sort: 100 }),
    ],
  });
  it('CTC monthly is CTC/12', () => assert.equal(r.ctc_monthly, 100_000));
  it('BASIC = 50% of CTC monthly', () => assert.equal(r.basic_monthly, 50_000));
  it('HRA = 40% of BASIC', () => {
    assert.equal(r.lines.find((l) => l.key === 'HRA').amount_monthly, 20_000);
  });
  it('SPECIAL absorbs the residual to hit gross', () => {
    assert.equal(r.lines.find((l) => l.key === 'SPECIAL').amount_monthly, 30_000);
  });
  it('gross = sum of earnings = 100000', () => assert.equal(r.gross_monthly, 100_000));
  it('wages (Basic+DA) = 50% → EPFO compliant', () => {
    assert.equal(r.wages_monthly, 50_000);
    assert.equal(r.wages_pct_of_ctc, 50);
    assert.equal(r.epfo_compliant, true);
  });
  it('reconciles to CTC (no unallocated)', () => {
    assert.equal(r.unallocated_monthly, 0);
    assert.equal(r.reconciled, true);
  });
  it('annual amounts are monthly × 12', () => {
    assert.equal(r.basic_annual, 600_000);
    assert.equal(r.gross_annual, 1_200_000);
  });
});

describe('computeStructure — non-compliant (Basic below 50%)', () => {
  const r = computeStructure({
    ctcAnnual: 1_200_000,
    components: [
      comp('BASIC', 'percent_of_ctc', 30, { pf: true, sort: 10 }),
      comp('HRA', 'percent_of_basic', 40, { sort: 30 }),
      comp('SPECIAL', 'balancing', null, { sort: 100 }),
    ],
  });
  it('flags non-compliance', () => {
    assert.equal(r.wages_pct_of_ctc, 30);
    assert.equal(r.epfo_compliant, false);
    assert.ok(r.warnings.includes('wages_below_50pct_ctc'));
  });
});

describe('computeStructure — DA counts toward wages', () => {
  const r = computeStructure({
    ctcAnnual: 1_200_000,
    components: [
      comp('BASIC', 'percent_of_ctc', 40, { pf: true, sort: 10 }),     // 40,000
      comp('DA', 'percent_of_basic', 25, { pf: true, sort: 20 }),      // 25% of 40,000 = 10,000
      comp('SPECIAL', 'balancing', null, { sort: 100 }),
    ],
  });
  it('wages = Basic + DA = 50,000 → compliant', () => {
    assert.equal(r.wages_monthly, 50_000);
    assert.equal(r.epfo_compliant, true);
  });
});

describe('computeStructure — employer contribution reduces gross, reconciles CTC', () => {
  const r = computeStructure({
    ctcAnnual: 1_200_000,
    components: [
      comp('BASIC', 'percent_of_ctc', 50, { pf: true, sort: 10 }),
      comp('SPECIAL', 'balancing', null, { sort: 100 }),
      comp('PF_ER', 'fixed', 1800, { component_type: 'employer_contribution', esi: false, sort: 200 }),
    ],
  });
  it('gross target = CTC − employer cost', () => {
    // ctcMonthly 100000 − 1800 employer = 98200 gross; basic 50000 → special 48200
    assert.equal(r.gross_monthly, 98_200);
    assert.equal(r.lines.find((l) => l.key === 'SPECIAL').amount_monthly, 48_200);
  });
  it('employer cost tracked separately', () => assert.equal(r.employer_cost_monthly, 1_800));
  it('total (gross + employer) reconciles to CTC', () => {
    assert.equal(r.total_monthly, 100_000);
    assert.equal(r.reconciled, true);
  });
});

describe('computeStructure — over-allocation + multiple balancing are errors', () => {
  it('fixed earnings exceeding gross → over_allocated', () => {
    const r = computeStructure({
      ctcAnnual: 600_000, // 50,000/mo
      components: [
        comp('BASIC', 'fixed', 40_000, { pf: true, sort: 10 }),
        comp('HRA', 'fixed', 30_000, { sort: 30 }), // 70k > 50k gross
        comp('SPECIAL', 'balancing', null, { sort: 100 }),
      ],
    });
    assert.ok(r.errors.includes('over_allocated'));
  });
  it('two balancing components → multiple_balancing_components', () => {
    const r = computeStructure({
      ctcAnnual: 600_000,
      components: [
        comp('BASIC', 'percent_of_ctc', 50, { pf: true, sort: 10 }),
        comp('SPECIAL', 'balancing', null, { sort: 100 }),
        comp('OTHER', 'balancing', null, { sort: 101 }),
      ],
    });
    assert.ok(r.errors.includes('multiple_balancing_components'));
  });
});

describe('computeStructure — guards', () => {
  it('zero / missing CTC is an error, not a silent ₹0 structure', () => {
    const r = computeStructure({ ctcAnnual: 0, components: [comp('BASIC', 'fixed', 1000, { pf: true })] });
    assert.ok(r.errors.includes('invalid_ctc'));
  });
  it('a non-earning balancing component is rejected', () => {
    const r = computeStructure({
      ctcAnnual: 1_200_000,
      components: [
        comp('BASIC', 'percent_of_ctc', 50, { pf: true }),
        comp('PF_ER', 'balancing', null, { component_type: 'employer_contribution' }),
      ],
    });
    assert.ok(r.errors.includes('balancing_must_be_earning'));
  });
});

describe('round2', () => {
  it('rounds half up to 2dp', () => {
    assert.equal(round2(1234.005), 1234.01);
    assert.equal(round2(0.1 + 0.2), 0.3);
  });
});
