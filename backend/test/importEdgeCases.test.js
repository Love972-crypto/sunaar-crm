// ============================================================================
// Sprint-5 / Day-25 T3 — import EDGE CASES (Indian gotchas §7.10). PURE, no DB:
// weird phones, Excel .0/scientific artifacts, Hindi/Devanagari encoding,
// missing required column, Indian lakh numbers, gmail dedup-normalisation.
// ============================================================================
const test = require('node:test');
const assert = require('node:assert/strict');

const { normalizePhone, normalizeEmail } = require('../src/services/normalize');
const parse = require('../src/services/importParse');
const apply = require('../src/services/importApply');

test('phone — common Indian variants all canonicalise to +919876543210', () => {
  for (const raw of [
    '9876543210',
    '+91 98765 43210',
    '098765 43210', // STD leading 0
    '0091-9876543210', // intl 00
    '+919876543210',
    '(98765) 43210',
    '98765-43210',
  ]) {
    const p = normalizePhone(raw);
    assert.ok(p && p.e164 === '+919876543210', `"${raw}" → ${p && p.e164}`);
  }
});

test('phone — Excel ".0" float + scientific-notation artifacts (§7.10)', () => {
  assert.equal(normalizePhone('9876543210.0')?.e164, '+919876543210');
  assert.equal(normalizePhone('9.87654321e9')?.e164, '+919876543210');
});

test('phone — junk / too-short → null (skipped, not crash)', () => {
  assert.equal(normalizePhone('12345'), null);
  assert.equal(normalizePhone(''), null);
  assert.equal(normalizePhone('not a phone'), null);
  assert.equal(normalizePhone(null), null);
});

test('encoding — UTF-8 Devanagari (Hindi) round-trips intact', () => {
  const hindi = 'राहुल शर्मा';
  assert.equal(parse.decodeBytes(Buffer.from(hindi, 'utf8'), 'UTF-8'), hindi);
});

test('validate — a row with NO Name fails (missing required column)', () => {
  const headers = ['Mobile', 'City'];
  const row = ['9876543210', 'Pune'];
  const f = apply.buildRow(headers, row, { Mobile: 'phone', City: 'city' });
  assert.equal(apply.validateRow(f).ok, false);
  // …but WITH a name it passes even when phone is junk (phone-less lead allowed).
  const f2 = apply.buildRow(['Name', 'Mobile'], ['Ravi', '123'], { Name: 'name', Mobile: 'phone' });
  assert.equal(apply.validateRow(f2).ok, true);
});

test('number — Indian lakh grouping strips to a plain integer', () => {
  assert.equal(parse.cleanIndianNumber('1,00,000'), 100000);
  assert.equal(parse.cleanIndianNumber('12,34,567'), 1234567);
});

test('email — gmail dot/+tag normalisation for dedup', () => {
  assert.equal(normalizeEmail('Jane.Doe+promo@googlemail.com'), 'janedoe@gmail.com');
  assert.equal(normalizeEmail('  RAVI@Example.COM '), 'ravi@example.com');
});

test('date — ambiguous numeric stays the CONFIRMED interpretation (no silent guess)', () => {
  assert.equal(apply.parseDate('03/04/2024', 'DMY'), '2024-04-03'); // 3 April
  assert.equal(apply.parseDate('03/04/2024', 'MDY'), '2024-03-04'); // 4 March
});
