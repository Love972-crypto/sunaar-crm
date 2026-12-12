'use strict';
// Day 202 — tenant plan-usage endpoint + the platform cross-tenant usage report
// (docs/DAY202-PLAN.md). Live Neon, zz-prefixed rows, child-first sweep.
//
//   • GET /v1/billing/usage     — live seat/lead counts vs plan caps, RLS-scoped, admin-tier.
//   • GET /platform/tenants/usage — platform_owner/platform_admin ONLY, and the FIRST
//     writer of platform_audit_log (§7.18.5 write-then-serve — asserted here).
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { signPlatformAccessToken } = require('../src/middleware/platformAuth');

const PREFIX = 'zzd202-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
let server;
let BASE;
const ids = {};
const tokens = {};

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function sweep() {
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  const like = [`${PREFIX}%`];
  // Children before parents (a crashed run must not poison the next one).
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenant_subscriptions WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
  // The audit rows reference platform_users (NOT NULL FK) — delete them first.
  await adminPool.query(
    `DELETE FROM anvatrix.platform_audit_log
      WHERE platform_user_id IN (SELECT id FROM anvatrix.platform_users WHERE email LIKE $1)`,
    [`${PREFIX}%`]
  );
  await adminPool.query(`DELETE FROM anvatrix.platform_users WHERE email LIKE $1`, [`${PREFIX}%`]);
}

async function mkTenant(tag) {
  const slug = `${PREFIX}${RUN}${tag}`;
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, slug, `${slug}@zzd202.invalid`]
  )).rows[0].id;
}

let mobileSeq = 10;
async function mkUser(tenantId, role, label, { active = true } = {}) {
  mobileSeq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,TRUE,$7) RETURNING id`,
    [tenantId, role, label, ('9' + RUN).slice(0, 10) + String(mobileSeq),
     `${PREFIX}${RUN}-${label}@zzd202.invalid`, FAKE_HASH, active]
  )).rows[0].id;
  return {
    id,
    token: signAccessToken({ id, tenant_id: tenantId, branch_id: null, role, name: label, email: `${label}@x`, token_version: 1 }),
  };
}

async function mkCustomer(tenantId, name, { deleted = false } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, deleted_at)
     VALUES ($1,$2,'lead', CASE WHEN $3 THEN now() ELSE NULL END) RETURNING id`,
    [tenantId, name, deleted]
  )).rows[0].id;
}

before(async () => {
  await sweep();
  ids.tenantA = await mkTenant('a');
  ids.tenantB = await mkTenant('b');

  const adminA = await mkUser(ids.tenantA, 'admin', 'adminA');
  const agentA = await mkUser(ids.tenantA, 'user', 'agentA');
  await mkUser(ids.tenantA, 'user', 'exA', { active: false }); // inactive — NOT a seat
  const managerA = await mkUser(ids.tenantA, 'manager', 'mgrA');
  tokens.adminA = adminA.token;
  tokens.agentA = agentA.token;
  tokens.managerA = managerA.token;

  const adminB = await mkUser(ids.tenantB, 'admin', 'adminB');
  tokens.adminB = adminB.token;

  await mkCustomer(ids.tenantA, 'Lead A1');
  await mkCustomer(ids.tenantA, 'Lead A2', { deleted: true }); // soft-deleted — NOT counted
  await mkCustomer(ids.tenantB, 'Lead B1');
  await mkCustomer(ids.tenantB, 'Lead B2');
  await mkCustomer(ids.tenantB, 'Lead B3');

  const pu = (await adminPool.query(
    `INSERT INTO anvatrix.platform_users (email, name, password_hash, role, token_version, totp_enabled)
     VALUES ($1,'Staff',$2,'platform_admin',1,TRUE) RETURNING id, role, name, email, token_version`,
    [`${PREFIX}${RUN}@staff.invalid`, FAKE_HASH]
  )).rows[0];
  ids.platformUser = pu.id;
  tokens.staff = signPlatformAccessToken(pu, { mfaVerified: true }).token;
  const support = (await adminPool.query(
    `INSERT INTO anvatrix.platform_users (email, name, password_hash, role, token_version, totp_enabled)
     VALUES ($1,'Support',$2,'platform_support',1,TRUE) RETURNING id, role, name, email, token_version`,
    [`${PREFIX}${RUN}-sup@staff.invalid`, FAKE_HASH]
  )).rows[0];
  tokens.support = signPlatformAccessToken(support, { mfaVerified: true }).token;

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { await sweep(); }
  finally {
    if (server) await new Promise((r) => server.close(r));
    const { pool } = require('../src/db');
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('GET /v1/billing/usage (tenant self-usage)', () => {
  it('returns live counts with the enforcement predicates (active users / non-deleted leads)', async () => {
    const r = await api('GET', '/v1/billing/usage', { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    // 3 ACTIVE users (adminA, agentA, mgrA) — the inactive one is not a seat.
    assert.equal(r.json.seats.used, 3);
    // 1 live lead — the soft-deleted one is not counted (assertLeadCapacity's predicate).
    assert.equal(r.json.leads.used, 1);
    assert.equal(typeof r.json.plan_code, 'string');
    assert.match(r.json.period_label, /^\d{4}-\d{2}$/);
    // caps mirror the tenant's effective plan limits exactly (null = unlimited)
    const plan = (await adminPool.query(
      `SELECT limits FROM anvatrix.subscription_plans WHERE code = $1`, [r.json.plan_code]
    )).rows[0];
    const expMaxUsers = plan && plan.limits && plan.limits.max_users != null ? Number(plan.limits.max_users) : null;
    assert.equal(r.json.seats.max, expMaxUsers, 'seat cap = the plan limit the backend enforces');
  });

  it('two-tenant isolation: A\'s numbers are independent of B\'s rows', async () => {
    const a = await api('GET', '/v1/billing/usage', { token: tokens.adminA });
    const b = await api('GET', '/v1/billing/usage', { token: tokens.adminB });
    assert.equal(a.json.seats.used, 3);
    assert.equal(a.json.leads.used, 1);
    assert.equal(b.json.seats.used, 1, 'B sees only its own user');
    assert.equal(b.json.leads.used, 3, 'B sees only its own leads');
  });

  it('manager and plain user are 403 (admin-tier read)', async () => {
    const m = await api('GET', '/v1/billing/usage', { token: tokens.managerA });
    assert.equal(m.status, 403);
    const u = await api('GET', '/v1/billing/usage', { token: tokens.agentA });
    assert.equal(u.status, 403);
    const none = await api('GET', '/v1/billing/usage', {});
    assert.equal(none.status, 401);
  });
});

describe('GET /platform/tenants/usage (cross-tenant, audited)', () => {
  it('platform_admin gets per-tenant rows with honest counts', async () => {
    const r = await api('GET', '/platform/tenants/usage', { token: tokens.staff });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.match(r.json.month, /^\d{4}-\d{2}$/);
    const rowA = r.json.tenants.find((t) => t.id === ids.tenantA);
    assert.ok(rowA, 'tenant A present');
    assert.equal(rowA.active_users, 3);
    assert.equal(rowA.leads, 1);
    const rowB = r.json.tenants.find((t) => t.id === ids.tenantB);
    assert.equal(rowB.active_users, 1);
    assert.equal(rowB.leads, 3);
    // NO tenant-user PII in the payload.
    const flat = JSON.stringify(r.json);
    assert.ok(!flat.includes('@zzd202.invalid'), 'no user emails leak');
  });

  it('the read is AUDITED write-then-serve (first platform_audit_log writer)', async () => {
    const beforeN = (await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.platform_audit_log WHERE platform_user_id = $1`,
      [ids.platformUser]
    )).rows[0].n;
    const r = await api('GET', '/platform/tenants/usage', { token: tokens.staff });
    assert.equal(r.status, 200);
    // Write-then-serve: by the time the response exists, the row exists — no polling needed.
    const rows = (await adminPool.query(
      `SELECT action, request_method, request_path, response_status, jwt_jti
         FROM anvatrix.platform_audit_log
        WHERE platform_user_id = $1 ORDER BY created_at DESC`,
      [ids.platformUser]
    )).rows;
    assert.equal(rows.length, beforeN + 1, 'exactly one new audit row per read');
    assert.equal(rows[0].action, 'tenant_usage_report');
    assert.equal(rows[0].request_method, 'GET');
    assert.equal(rows[0].request_path, '/platform/tenants/usage');
    assert.equal(rows[0].response_status, 200);
    assert.ok(rows[0].jwt_jti, 'the authorizing token jti is recorded');
  });

  it('platform_support is 403; a tenant admin token is 401; unauth is 401', async () => {
    const s = await api('GET', '/platform/tenants/usage', { token: tokens.support });
    assert.equal(s.status, 403, 'support role excluded from business metrics');
    const t = await api('GET', '/platform/tenants/usage', { token: tokens.adminA });
    assert.equal(t.status, 401, 'a tenant JWT is not a platform token');
    const none = await api('GET', '/platform/tenants/usage', {});
    assert.equal(none.status, 401);
  });
});
