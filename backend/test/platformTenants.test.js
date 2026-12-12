'use strict';
// Day 186/187/188 — platform-staff tenant entitlements: rate-limit override, silo-mode marker,
// custom-domain activation. Platform-only (a tenant admin can't reach these). Live Neon.
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signPlatformAccessToken } = require('../src/middleware/platformAuth');
const { signAccessToken } = require('../src/middleware/auth');
const planRateCache = require('../src/services/planRateCache');
const whiteLabel = require('../src/services/whiteLabel');

const PREFIX = 'zzpt-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
let server; let BASE;
const ids = { tenant: null, tenantAdmin: null, staffToken: null, supportToken: null };

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await res.text();
  let json = null; if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}
async function sweep() {
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  const like = [`${PREFIX}%`];
  await adminPool.query(`DELETE FROM anvatrix.tenant_subscriptions WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
  await adminPool.query(`DELETE FROM anvatrix.platform_users WHERE email LIKE $1`, [`${PREFIX}%`]);
}

before(async () => {
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [`${PREFIX}${RUN}`, `${PREFIX}${RUN}`, `${PREFIX}${RUN}@zzpt.invalid`]
  )).rows[0].id;
  const adminId = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,'admin','A',$2,$3,$4,TRUE,TRUE) RETURNING id`,
    [ids.tenant, ('9' + RUN + '77').slice(0, 12), `${PREFIX}${RUN}-a@zzpt.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.tenantAdmin = signAccessToken({ id: adminId, tenant_id: ids.tenant, role: 'admin', name: 'A', email: 'a@zzpt.invalid', token_version: 1 });
  const pu = (await adminPool.query(
    `INSERT INTO anvatrix.platform_users (email, name, password_hash, role, token_version, totp_enabled)
     VALUES ($1,'Staff',$2,'platform_admin',1,TRUE) RETURNING id, role, name, email, token_version`,
    [`${PREFIX}${RUN}@staff.invalid`, FAKE_HASH]
  )).rows[0];
  ids.staffToken = signPlatformAccessToken(pu, { mfaVerified: true }).token;
  // A lower-trust platform_support operator — read-capable, but blocked from entitlement mutations.
  const support = (await adminPool.query(
    `INSERT INTO anvatrix.platform_users (email, name, password_hash, role, token_version, totp_enabled)
     VALUES ($1,'Support',$2,'platform_support',1,TRUE) RETURNING id, role, name, email, token_version`,
    [`${PREFIX}${RUN}-sup@staff.invalid`, FAKE_HASH]
  )).rows[0];
  ids.supportToken = signPlatformAccessToken(support, { mfaVerified: true }).token;
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => { try { await sweep(); } finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); } });

describe('platform tenant entitlements', () => {
  it('a TENANT admin token is rejected (platform-only surface)', async () => {
    const r = await api('GET', `/platform/tenants/${ids.tenant}/rate-limit`, { token: ids.tenantAdmin });
    assert.equal(r.status, 401); // tenant JWT is not a platform token
  });

  it('platform_support is READ-capable but FORBIDDEN from entitlement mutations (Day 188 RBAC)', async () => {
    // Reads stay open to support (single-tenant troubleshooting).
    const read = await api('GET', `/platform/tenants/${ids.tenant}/rate-limit`, { token: ids.supportToken });
    assert.equal(read.status, 200, JSON.stringify(read.json));
    // Every mutation is owner/admin-only → 403 for the support role.
    const put = await api('PUT', `/platform/tenants/${ids.tenant}/rate-limit`, { token: ids.supportToken, body: { override_rpm: 5000 } });
    assert.equal(put.status, 403, 'support cannot set a rate-limit override');
    const iso = await api('PUT', `/platform/tenants/${ids.tenant}/isolation`, { token: ids.supportToken, body: { isolation_mode: 'silo' } });
    assert.equal(iso.status, 403, 'support cannot flip isolation');
    const act = await api('POST', `/platform/tenants/${ids.tenant}/domain/activate`, { token: ids.supportToken });
    assert.equal(act.status, 403, 'support cannot activate a custom domain');
    const deact = await api('POST', `/platform/tenants/${ids.tenant}/domain/deactivate`, { token: ids.supportToken });
    assert.equal(deact.status, 403, 'support cannot deactivate a custom domain');
    // The forbidden write must never have persisted an override.
    const ov = (await adminPool.query(`SELECT settings->>'rate_limit_override_rpm' AS o FROM anvatrix.tenants WHERE id=$1`, [ids.tenant])).rows[0].o;
    assert.equal(ov, null, 'no override persisted from the forbidden write');
  });

  it('D188: set + clear a rate-limit override (raises the effective cap)', async () => {
    const set = await api('PUT', `/platform/tenants/${ids.tenant}/rate-limit`, { token: ids.staffToken, body: { override_rpm: 20000 } });
    assert.equal(set.status, 200, JSON.stringify(set.json));
    assert.equal(set.json.effective_rpm, 20000, 'override raises above the free plan default (60)');
    planRateCache.invalidate(ids.tenant);
    const eff = await planRateCache.getTenantRpm(ids.tenant);
    assert.equal(eff, 20000);
    const clear = await api('PUT', `/platform/tenants/${ids.tenant}/rate-limit`, { token: ids.staffToken, body: { override_rpm: null } });
    assert.equal(clear.status, 200);
    planRateCache.invalidate(ids.tenant);
    assert.ok((await planRateCache.getTenantRpm(ids.tenant)) < 20000, 'cleared → back to plan/ceiling');
  });

  it('D187: mark a tenant silo (provisioning marker, not live routing)', async () => {
    const r = await api('PUT', `/platform/tenants/${ids.tenant}/isolation`, { token: ids.staffToken, body: { isolation_mode: 'silo', provisioning_note: 'acme enterprise' } });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.isolation_mode, 'silo');
    assert.equal(r.json.silo.status, 'requested');
    assert.match(r.json.runbook, /SILO-MODE-RUNBOOK/);
    const row = (await adminPool.query(`SELECT isolation_mode FROM anvatrix.tenants WHERE id=$1`, [ids.tenant])).rows[0];
    assert.equal(row.isolation_mode, 'silo');
  });

  it('D186: custom-domain activate requires a verified (pending_activation) domain', async () => {
    // no domain yet → 400
    const noDom = await api('POST', `/platform/tenants/${ids.tenant}/domain/activate`, { token: ids.staffToken });
    assert.equal(noDom.status, 400);
    // seed a pending_activation domain (as the verify flow would leave it) then activate
    await adminPool.query(
      `UPDATE anvatrix.tenants SET settings = jsonb_set(COALESCE(settings,'{}'::jsonb), '{white_label}',
         '{"custom_domain":"crm.acme-pt.com","domain_status":"pending_activation"}'::jsonb) WHERE id=$1`,
      [ids.tenant]
    );
    const act = await api('POST', `/platform/tenants/${ids.tenant}/domain/activate`, { token: ids.staffToken });
    assert.equal(act.status, 200, JSON.stringify(act.json));
    assert.equal(act.json.domain_status, 'active');
    whiteLabel.invalidate();
    assert.equal(await whiteLabel.isActiveCustomOrigin('https://crm.acme-pt.com'), true);
  });
});
