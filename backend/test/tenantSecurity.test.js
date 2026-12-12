'use strict';
// Day 183/184 — per-tenant IP allowlist + session timeout core (pure, DB-free).
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { parseSecurity, ipAllowed, validateAllowlist } = require('../src/services/tenantSecurity');

test('parseSecurity: pulls allowlist + timeout, defaults when absent', () => {
  assert.deepEqual(parseSecurity(null), { ipAllowlist: [], sessionTimeoutMinutes: null });
  assert.deepEqual(parseSecurity({}), { ipAllowlist: [], sessionTimeoutMinutes: null });
  assert.deepEqual(
    parseSecurity({ security: { ip_allowlist: ['1.2.3.4', '10.0.0.0/8'], session_timeout_minutes: 60 } }),
    { ipAllowlist: ['1.2.3.4', '10.0.0.0/8'], sessionTimeoutMinutes: 60 }
  );
  // junk is filtered to safe defaults
  assert.deepEqual(
    parseSecurity({ security: { ip_allowlist: 'nope', session_timeout_minutes: 'x' } }),
    { ipAllowlist: [], sessionTimeoutMinutes: null }
  );
});

test('ipAllowed: empty list allows all; single IP + CIDR match; misses deny', () => {
  assert.equal(ipAllowed([], '203.0.113.9'), true); // no restriction
  assert.equal(ipAllowed(['203.0.113.9'], '203.0.113.9'), true);
  assert.equal(ipAllowed(['203.0.113.9'], '203.0.113.10'), false);
  assert.equal(ipAllowed(['10.0.0.0/8'], '10.55.4.2'), true); // inside the /8
  assert.equal(ipAllowed(['10.0.0.0/8'], '11.0.0.1'), false); // outside
  assert.equal(ipAllowed(['192.168.1.0/24', '203.0.113.9'], '192.168.1.77'), true);
  assert.equal(ipAllowed(['192.168.1.0/24'], '192.168.2.1'), false);
  // a list is set but no client IP → deny (safe)
  assert.equal(ipAllowed(['10.0.0.0/8'], null), false);
  assert.equal(ipAllowed(['10.0.0.0/8'], ''), false);
  // IPv4-mapped IPv6 (client behind a v6 proxy) still matches a v4 rule
  assert.equal(ipAllowed(['10.0.0.0/8'], '::ffff:10.1.2.3'), true);
  // a malformed stored entry is skipped, not thrown — the valid one still matches
  assert.equal(ipAllowed(['garbage', '203.0.113.9'], '203.0.113.9'), true);
});

test('validateAllowlist: accepts IPs/CIDRs, trims blanks, rejects junk + oversize', () => {
  assert.deepEqual(validateAllowlist(['1.2.3.4', ' 10.0.0.0/8 ', '']), { ok: true, list: ['1.2.3.4', '10.0.0.0/8'] });
  assert.deepEqual(validateAllowlist([]), { ok: true, list: [] });
  assert.equal(validateAllowlist(['1.2.3.999']).ok, false); // bad octet
  assert.equal(validateAllowlist(['10.0.0.0/40']).ok, false); // bad CIDR bits
  assert.equal(validateAllowlist('nope').ok, false); // not a list
  assert.equal(validateAllowlist(Array.from({ length: 101 }, () => '1.2.3.4')).bad, 'too_many');
});
