// ============================================================================
// Pure unit tests for the tiered-fine engine + validator (services/shiftFines.js).
// No DB, no server — runs anywhere. The boundary matrix here MUST match the Flutter
// mirror (app/test/shift_fines_test.dart) and the HTTP suite (shifts.test.js T5).
// ============================================================================

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { validateLadder, classifyLate, slabSchema } = require('../src/services/shiftFines');

const ownerShift = {
  late_grace_min: 15,
  half_day_after_late_min: 91,
  absent_after_late_min: 181,
  late_fine_slabs: [
    { upto_min: 30, fine: '29.00' },
    { upto_min: 45, fine: '59.00' },
    { upto_min: 90, fine: '100.00' },
  ],
};

describe('classifyLate — owner boundary matrix (convention b)', () => {
  const cases = [
    [0, 'present', '0.00'], [14, 'present', '0.00'], [15, 'present', '0.00'],
    [16, 'late_fined', '29.00'], [29, 'late_fined', '29.00'], [30, 'late_fined', '29.00'],
    [31, 'late_fined', '59.00'], [45, 'late_fined', '59.00'],
    [46, 'late_fined', '100.00'], [89, 'late_fined', '100.00'], [90, 'late_fined', '100.00'],
    [91, 'half_day', '0.00'], [180, 'half_day', '0.00'], [181, 'absent', '0.00'], [999, 'absent', '0.00'],
  ];
  for (const [m, status, fine] of cases) {
    it(`m=${m} → ${status} ${fine}`, () => {
      const o = classifyLate(m, ownerShift);
      assert.equal(o.status, status);
      assert.equal(o.fine, fine);
    });
  }
});

describe('classifyLate — single + no-fine', () => {
  it('single flat fine 16..119 → 50.00, 120 half-day (hole #2 round-trip)', () => {
    const s = { late_grace_min: 15, half_day_after_late_min: 120, absent_after_late_min: 240,
      late_fine_slabs: [{ upto_min: 119, fine: '50.00' }] };
    assert.equal(classifyLate(16, s).fine, '50.00');
    assert.equal(classifyLate(119, s).fine, '50.00');
    assert.equal(classifyLate(120, s).status, 'half_day');
    assert.equal(classifyLate(240, s).status, 'absent');
  });
  it('empty slabs → past grace is "late" (unfined)', () => {
    const s = { late_grace_min: 10, half_day_after_late_min: 60, absent_after_late_min: 180, late_fine_slabs: [] };
    assert.equal(classifyLate(5, s).status, 'present');
    assert.equal(classifyLate(11, s).status, 'late');
    assert.equal(classifyLate(11, s).fine, '0.00');
    assert.equal(classifyLate(60, s).status, 'half_day');
  });
});

describe('validateLadder', () => {
  const ok = (o) => assert.equal(validateLadder(o), null);
  const bad = (o) => assert.notEqual(validateLadder(o), null);
  const base = (over) => ({
    late_grace_min: 15, half_day_after_late_min: 91, absent_after_late_min: 181,
    late_fine_slabs: [{ upto_min: 90, fine: '50.00' }], ...over,
  });

  it('accepts owner multi-tier', () => ok(base({ late_fine_slabs: ownerShift.late_fine_slabs })));
  it('accepts single', () => ok(base({})));
  it('accepts empty (no-fine)', () => ok(base({ late_fine_slabs: [] })));
  it('accepts leading free tier', () =>
    ok(base({ late_fine_slabs: [{ upto_min: 30, fine: '0.00' }, { upto_min: 90, fine: '100.00' }] })));
  it('R15 absent <= half', () => bad(base({ absent_after_late_min: 91 })));
  it('R15 half <= grace', () => bad(base({ late_grace_min: 100, late_fine_slabs: [] })));
  it('R16 dead-fine window', () =>
    bad(base({ late_grace_min: 119, half_day_after_late_min: 120, absent_after_late_min: 240,
      late_fine_slabs: [{ upto_min: 119, fine: '50.00' }] })));
  it('R9 first <= grace', () =>
    bad(base({ late_grace_min: 30, late_fine_slabs: [{ upto_min: 30, fine: '29.00' }, { upto_min: 90, fine: '100.00' }] })));
  it('R8 duplicate', () =>
    bad(base({ late_fine_slabs: [{ upto_min: 90, fine: '29.00' }, { upto_min: 90, fine: '59.00' }] })));
  it('R8 descending (must reject on the as-submitted order — not auto-sort)', () =>
    bad(base({ late_fine_slabs: [{ upto_min: 90, fine: '59.00' }, { upto_min: 45, fine: '29.00' }] })));
  it('R3 more than 8 tiers', () => {
    const many = [];
    for (let i = 1; i <= 9; i += 1) many.push({ upto_min: i, fine: '10.00' });
    bad({ late_grace_min: 0, half_day_after_late_min: 10, absent_after_late_min: 200, late_fine_slabs: many });
  });
  it('R10 last != half-1', () => bad(base({ late_fine_slabs: [{ upto_min: 80, fine: '50.00' }] })));
  it('R11 at half-day', () => bad(base({ late_fine_slabs: [{ upto_min: 91, fine: '50.00' }] })));
  it('R12 mid free tier', () =>
    bad(base({ late_fine_slabs: [{ upto_min: 30, fine: '29.00' }, { upto_min: 45, fine: '0.00' }, { upto_min: 90, fine: '100.00' }] })));
});

describe('slabSchema — money + shape', () => {
  const okFine = (f) => assert.equal(slabSchema.safeParse({ upto_min: 30, fine: f }).success, true, f);
  const badFine = (f) => assert.equal(slabSchema.safeParse({ upto_min: 30, fine: f }).success, false, f);
  it('accepts canonical money', () => { okFine('0.00'); okFine('29.00'); okFine('100000.00'); });
  it('rejects non-canonical / negative / over-cap', () => {
    badFine('29'); badFine('29.0'); badFine('29.005'); badFine('029.00');
    badFine('0'); badFine('-29.00'); badFine('100001.00');
  });
  it('rejects fractional minute / extra key / missing fine', () => {
    assert.equal(slabSchema.safeParse({ upto_min: 30.5, fine: '29.00' }).success, false);
    assert.equal(slabSchema.safeParse({ upto_min: 30, fine: '29.00', from: 1 }).success, false);
    assert.equal(slabSchema.safeParse({ upto_min: 30 }).success, false);
  });
});
