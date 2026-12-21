// ============================================================================
// Import row-apply tests (Day 23) — PURE buildRow / parseDate / validateRow.
// ============================================================================
const test = require('node:test');
const assert = require('node:assert/strict');

const apply = require('../src/services/importApply');

test('parseDate — ISO passes through', () => {
  assert.equal(apply.parseDate('2024-03-05', 'ISO'), '2024-03-05');
});

test('parseDate — DMY vs MDY reorder the SAME numeric value differently', () => {
  assert.equal(apply.parseDate('05/03/2024', 'DMY'), '2024-03-05'); // 5 March
  assert.equal(apply.parseDate('05/03/2024', 'MDY'), '2024-05-03'); // 3 May
});

test('parseDate — text-month "20 Jul 2022"', () => {
  assert.equal(apply.parseDate('20 Jul 2022', 'DMY'), '2022-07-20');
});

test('parseDate — invalid / empty → null', () => {
  assert.equal(apply.parseDate('not a date', 'DMY'), null);
  assert.equal(apply.parseDate('', 'DMY'), null);
  assert.equal(apply.parseDate('45/45/2024', 'DMY'), null);
});

test('parseDate — IMPOSSIBLE calendar dates → null (never a string that 500s the import)', () => {
  // In-range regex (day 1..31) but not a real date — must be dropped, not passed
  // to the DATE column where it aborts the whole import transaction.
  assert.equal(apply.parseDate('29/02/2021', 'DMY'), null); // 2021 is not a leap year
  assert.equal(apply.parseDate('31/04/2023', 'DMY'), null); // April has 30 days
  assert.equal(apply.parseDate('31/06/2023', 'DMY'), null); // June has 30 days
  assert.equal(apply.parseDate('2023-02-30', 'ISO'), null); // ISO path too
  // But a REAL leap day passes through.
  assert.equal(apply.parseDate('29/02/2024', 'DMY'), '2024-02-29');
});

test('buildRow — maps fields, parses date, splits tags, ignores unmapped', () => {
  const headers = ['Employee Name', 'Mobile No', 'DOB', 'Tags', 'Junk'];
  const row = ['Aarzoo', '9988988852', '05/03/1990', 'vip, premium', 'xx'];
  const mapping = { 'Employee Name': 'name', 'Mobile No': 'phone', DOB: 'dob', Tags: 'tags' };
  const f = apply.buildRow(headers, row, mapping, { DOB: 'DMY' });
  assert.equal(f.name, 'Aarzoo');
  assert.equal(f.phone, '9988988852');
  assert.equal(f.dob, '1990-03-05');
  assert.deepEqual(f.tags, ['vip', 'premium']);
  assert.equal(f.Junk, undefined);
});

test('buildRow — drops an unknown enum value + omits empty cells', () => {
  const headers = ['Name', 'Stage', 'City'];
  const row = ['Ravi', 'WeirdStage', ''];
  const f = apply.buildRow(headers, row, { Name: 'name', Stage: 'lifecycle_stage', City: 'city' });
  assert.equal(f.name, 'Ravi');
  assert.equal(f.lifecycle_stage, undefined);
  assert.equal(f.city, undefined);
});

test('validateRow — Name is required', () => {
  assert.equal(apply.validateRow({ name: 'Ravi' }).ok, true);
  assert.equal(apply.validateRow({ phone: '999' }).ok, false);
  assert.equal(apply.validateRow({ name: '   ' }).ok, false);
});

// 21-Dec-2026 — the file's "Source" column becomes the lead's source instead of being dropped.
test('importSourceFor: known names map to the app\'s sources, anything else is kept as written', () => {
  assert.deepEqual(apply.importSourceFor('Facebook'), { source: 'fb_lead_ads', source_subtype: 'import' });
  assert.deepEqual(apply.importSourceFor('  fb ads '), { source: 'fb_lead_ads', source_subtype: 'import' });
  assert.deepEqual(apply.importSourceFor('Instagram'), { source: 'instagram_dm', source_subtype: 'import' });
  assert.deepEqual(apply.importSourceFor('Website'), { source: 'web_form', source_subtype: 'import' });
  assert.deepEqual(apply.importSourceFor('WhatsApp'), { source: 'whatsapp_inbound', source_subtype: 'import' });
  assert.deepEqual(apply.importSourceFor('walk-in'), { source: 'manual', source_subtype: 'import' });
  assert.deepEqual(apply.importSourceFor('Referral'), { source: 'referral', source_subtype: 'import' });
  assert.deepEqual(apply.importSourceFor('Exhibition  Ludhiana'), { source: 'excel_import', source_subtype: 'Exhibition Ludhiana' });
  assert.deepEqual(apply.importSourceFor(''), { source: 'excel_import', source_subtype: null });
  assert.deepEqual(apply.importSourceFor(undefined), { source: 'excel_import', source_subtype: null });
  assert.equal(apply.importSourceFor('x'.repeat(200)).source_subtype.length, 60);
});
