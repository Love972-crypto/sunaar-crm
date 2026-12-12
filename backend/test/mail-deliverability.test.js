// Pure unit test for mail.isUndeliverableAddress (no DB, no SMTP). Guards the fix that stops
// a live sweeper from mailing reserved test/seed addresses (e.g. `@zz13test.invalid`), whose
// bounces flooded the published grievance inbox (admin@anvatrix.org). A real customer address
// must NEVER be classified undeliverable.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const mail = require('../src/mail');

test('isUndeliverableAddress: reserved/non-routable domains are skipped', () => {
  const undeliverable = [
    'zz13test-abc@zz13test.invalid',
    'zz6test-xyz@zz6test.invalid',
    'foo@zztest.invalid',
    'someone@example.com',
    'someone@example.net',
    'someone@example.org',
    'svc@my.test',
    'dev@app.localhost',
    '  Trim-Me@ZZ16TEST.INVALID  ', // trimmed + case-insensitive
  ];
  for (const a of undeliverable) {
    assert.equal(mail.isUndeliverableAddress(a), true, `should skip: ${a}`);
  }
});

test('isUndeliverableAddress: real customer addresses are NEVER skipped', () => {
  const deliverable = [
    'vipin@anvatrix.org',
    'admin@anvatrix.org',
    'customer@gmail.com',
    'sales@some-business.co.in',
    'a.b+tag@outlook.com',
    'owner@mytest.com', // ".com", not the reserved ".test" TLD
    'team@protest.org', // ".org", not "@example.org"
    'hi@latest.in',
  ];
  for (const a of deliverable) {
    assert.equal(mail.isUndeliverableAddress(a), false, `should deliver: ${a}`);
  }
});

test('isUndeliverableAddress: non-string input is safe (false)', () => {
  assert.equal(mail.isUndeliverableAddress(undefined), false);
  assert.equal(mail.isUndeliverableAddress(null), false);
  assert.equal(mail.isUndeliverableAddress(123), false);
});
