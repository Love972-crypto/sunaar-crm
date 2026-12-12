'use strict';
// Day 181 — SAML SSO JIT decision logic (pure, DB-free).
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { evaluateSso, normalizeEmail, domainOf } = require('../src/services/ssoProvision');
const oneTimeCode = require('../src/services/oneTimeCode');

test('evaluateSso: existing active user → login (email normalised)', () => {
  const r = evaluateSso({ jitCreate: true, defaultRole: 'user', allowedDomains: [] }, { email: 'A@Corp.com' }, {
    is_active: true,
  });
  assert.deepEqual(r, { ok: true, action: 'login', email: 'a@corp.com' });
});

test('evaluateSso: missing user + jitCreate → create with the admin default role', () => {
  const r = evaluateSso({ jitCreate: true, defaultRole: 'manager', allowedDomains: [] }, {
    email: 'new@corp.com',
    name: 'New Person',
  }, null);
  assert.equal(r.ok, true);
  assert.equal(r.action, 'create');
  assert.equal(r.role, 'manager');
  assert.equal(r.name, 'New Person');
});

test('evaluateSso: JIT NEVER assigns admin/super_admin (escalation guard)', () => {
  for (const bad of ['admin', 'super_admin', 'nonsense', 'agent', 'team_leader']) {
    const r = evaluateSso({ jitCreate: true, defaultRole: bad, allowedDomains: [] }, { email: 'x@corp.com' }, null);
    assert.equal(r.role, 'user', `${bad} must fall back to the safe base role (user)`);
  }
});

test('evaluateSso: missing user + jitCreate off → reject (pre-provisioned only)', () => {
  const r = evaluateSso({ jitCreate: false, defaultRole: 'user', allowedDomains: [] }, { email: 'x@corp.com' }, null);
  assert.deepEqual(r, { ok: false, error: 'not_provisioned' });
});

test('evaluateSso: domain allow-list enforced', () => {
  const cfg = { jitCreate: true, defaultRole: 'user', allowedDomains: ['corp.com'] };
  assert.equal(evaluateSso(cfg, { email: 'x@corp.com' }, null).ok, true);
  assert.deepEqual(evaluateSso(cfg, { email: 'x@evil.com' }, null), { ok: false, error: 'domain_not_allowed' });
});

test('evaluateSso: deactivated existing user is NOT auto-reactivated', () => {
  const r = evaluateSso({ jitCreate: true, defaultRole: 'user', allowedDomains: [] }, { email: 'x@corp.com' }, {
    is_active: false,
  });
  assert.deepEqual(r, { ok: false, error: 'user_inactive' });
});

test('evaluateSso: no / malformed email rejected', () => {
  assert.equal(evaluateSso({ allowedDomains: [] }, { email: '' }, null).error, 'no_email');
  assert.equal(evaluateSso({ allowedDomains: [] }, { email: 'notanemail' }, null).error, 'no_email');
  assert.equal(evaluateSso({ allowedDomains: [] }, {}, null).error, 'no_email');
});

test('helpers: normalizeEmail + domainOf', () => {
  assert.equal(normalizeEmail('  Foo@BAR.com '), 'foo@bar.com');
  assert.equal(domainOf('a@b.com'), 'b.com');
  assert.equal(domainOf('nope'), '');
});

test('oneTimeCode: single-use + returns the payload once', () => {
  const code = oneTimeCode.mint({ access_token: 'a', refresh_token: 'r' });
  assert.deepEqual(oneTimeCode.consume(code), { access_token: 'a', refresh_token: 'r' });
  assert.equal(oneTimeCode.consume(code), null); // second use fails
  assert.equal(oneTimeCode.consume('garbage'), null);
});
