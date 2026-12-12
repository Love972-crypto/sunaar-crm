'use strict';
// Pure unit tests for the FB leadgen field mapper (Day 111) — no DB, no network.

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { mapLeadFields } = require('../src/services/leadgenMapper');

describe('mapLeadFields', () => {
  it('maps canonical fields (full_name/email/phone/city)', () => {
    const out = mapLeadFields([
      { name: 'full_name', values: ['Asha Rao'] },
      { name: 'email', values: ['Asha@Gmail.com'] },
      { name: 'phone_number', values: ['9876543210'] },
      { name: 'city', values: ['Delhi'] },
    ]);
    assert.equal(out.name, 'Asha Rao');
    assert.equal(out.email, 'Asha@Gmail.com'); // raw preserved
    assert.equal(out.emailNormalized, 'asha@gmail.com');
    assert.equal(out.phoneE164, '+919876543210');
    assert.equal(out.phoneType, 'MOBILE');
    assert.equal(out.city, 'Delhi');
    assert.deepEqual(out.customFields, {});
  });

  it('builds name from first_name + last_name when full_name absent', () => {
    const out = mapLeadFields([
      { name: 'first_name', values: ['Asha'] },
      { name: 'last_name', values: ['Rao'] },
    ]);
    assert.equal(out.name, 'Asha Rao');
  });

  it('routes non-canonical questions into customFields (never dropped)', () => {
    const out = mapLeadFields([
      { name: 'email', values: ['x@y.com'] },
      { name: 'Budget?', values: ['80L'] },
      { name: 'Preferred location', values: ['South', 'East'] }, // multi-value kept as array
    ]);
    assert.equal(out.customFields['Budget?'], '80L');
    assert.deepEqual(out.customFields['Preferred location'], ['South', 'East']);
  });

  it('phone-less, email-only lead: phoneE164 null, email mapped', () => {
    const out = mapLeadFields([{ name: 'email', values: ['only@mail.com'] }]);
    assert.equal(out.phoneE164, null);
    assert.equal(out.emailNormalized, 'only@mail.com');
  });

  it('falls back to a default name when none provided', () => {
    const out = mapLeadFields([{ name: 'email', values: ['a@b.com'] }]);
    assert.equal(out.name, 'Facebook lead');
  });

  it('never throws on garbage / empty / missing values', () => {
    assert.equal(mapLeadFields(null).name, 'Facebook lead');
    assert.equal(mapLeadFields([]).name, 'Facebook lead');
    assert.equal(mapLeadFields([{ name: 'email' }]).email, null); // no values array
    assert.equal(mapLeadFields([{ values: ['x'] }]).name, 'Facebook lead'); // no name key
  });

  it('rejects a toll-free / invalid phone (normalizePhone returns null)', () => {
    const out = mapLeadFields([{ name: 'phone_number', values: ['1800123456'] }]);
    assert.equal(out.phoneE164, null);
  });
});
