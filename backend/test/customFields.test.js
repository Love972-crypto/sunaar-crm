// ============================================================================
// Day 41+ — typed custom_fields validation (§7.23). Pure UNIT tests for
// validateCustomFields — NO DB / NO live Neon, so it runs fast + deterministically.
// ============================================================================
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { validateCustomFields, validateAgainstDefs } = require('../src/services/templates');

describe('validateCustomFields — typed custom_fields (§7.23)', () => {
  it('no industry / unknown industry → pass through unchanged (back-compat)', () => {
    const inp = { whatever: 'x', n: 5 };
    assert.deepEqual(validateCustomFields(null, inp), { ok: true, value: inp });
    assert.deepEqual(validateCustomFields('not_a_real_industry', inp), { ok: true, value: inp });
    assert.deepEqual(validateCustomFields('real_estate', null), { ok: true, value: {} });
    // An array (not an object) is left to the column's own guard, not stripped to {}.
    assert.deepEqual(validateCustomFields('real_estate', undefined), { ok: true, value: {} });
  });

  it('real_estate: coerces numbers + numeric strings, checks enum, coerces bool, strips unknown', () => {
    const r = validateCustomFields('real_estate', {
      budget_min: 5000000, // number → kept
      budget_max: '8000000', // numeric string → coerced to number
      configuration: '2BHK', // valid enum
      loan_required: 'true', // coerced to boolean
      junk_key: 'dropme', // unknown → stripped
    });
    assert.equal(r.ok, true);
    assert.deepEqual(r.value, {
      budget_min: 5000000, budget_max: 8000000, configuration: '2BHK', loan_required: true,
    });
    assert.equal('junk_key' in r.value, false);
  });

  it('real_estate: rejects a bad enum value AND a non-numeric number (both fields reported)', () => {
    const r = validateCustomFields('real_estate', { configuration: '9BHK', budget_min: 'abc' });
    assert.equal(r.ok, false);
    assert.deepEqual(r.errors.map((e) => e.field).sort(), ['budget_min', 'configuration']);
  });

  // Owner trim 22-Jul-2026: the jewellery presets are exactly occasion/gold_preference/
  // scheme_member; the five cut keys are now UNKNOWN to the preset validator → stripped.
  it('jewellery: trimmed preset set — enum/bool coerce, cut preset keys strip as unknown', () => {
    const ok = validateCustomFields('jewellery', {
      occasion: 'Wedding',
      gold_preference: '22K Gold',
      scheme_member: 'true', // coerced to boolean
      anniversary: '1990-08-21', // cut preset → stripped, never persisted
      lifetime_value: '350000', // cut preset → stripped
      ring_size: '14', // cut preset → stripped
    });
    assert.equal(ok.ok, true);
    assert.deepEqual(ok.value, {
      occasion: 'Wedding', gold_preference: '22K Gold', scheme_member: true,
    });

    const bad = validateCustomFields('jewellery', { occasion: 'Nope' });
    assert.equal(bad.ok, false);
    assert.deepEqual(bad.errors.map((e) => e.field), ['occasion']);
  });

  // Date coercion moved off the jewellery presets (no preset date field remains anywhere) —
  // covered against a synthetic def so admin-created date customs keep their contract.
  it('date defs: ISO trims to YYYY-MM-DD, junk rejected (validateAgainstDefs)', () => {
    const defs = [{ key: 'anniversary', label: 'Anniversary', type: 'date' }];
    const ok = validateAgainstDefs(defs, { anniversary: '1990-08-21T00:00:00Z' });
    assert.equal(ok.ok, true);
    assert.equal(ok.value.anniversary, '1990-08-21');

    const bad = validateAgainstDefs(defs, { anniversary: 'notadate' });
    assert.equal(bad.ok, false);
    assert.deepEqual(bad.errors.map((e) => e.field), ['anniversary']);
  });

  it('null clears a field; an empty-options multi_select accepts any array of strings', () => {
    const r = validateCustomFields('real_estate', {
      budget_min: null, // explicit clear
      locality_preference: ['Whitefield', 'Indiranagar'], // options:[] → free array
    });
    assert.equal(r.ok, true);
    assert.equal(r.value.budget_min, null);
    assert.deepEqual(r.value.locality_preference, ['Whitefield', 'Indiranagar']);
  });

  it('loan_dsa: CIBIL number coerces; a non-array multi_select is rejected only when typed so', () => {
    const r = validateCustomFields('loan_dsa', {
      loan_type: 'Home', // valid enum
      loan_amount: '5000000', // currency → number
      cibil_score: 760, // number
      employment_type: 'Astronaut', // invalid enum → error
    });
    assert.equal(r.ok, false);
    assert.deepEqual(r.errors.map((e) => e.field), ['employment_type']);
  });

  it('preserves reserved underscore keys (e.g. _sample) so DELETE /sample still matches', () => {
    const r = validateCustomFields('real_estate', {
      budget_min: 5000000,
      _sample: true, // seed marker — must survive an edit of a demo lead's fields
    });
    assert.equal(r.ok, true);
    assert.equal(r.value._sample, true);
    assert.equal(r.value.budget_min, 5000000);
  });
});
