// ============================================================================
// Day 49 (T3) — POST /v1/users/import (bulk employee CSV import).
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler.
// Safe vs live Neon — only zz15test- rows, FK-safe teardown, prefix disjoint from
// zz2..zz14 (node --test runs files in parallel).
//
//   • happy path + edges — a valid row imports; a dup-email row + an unknown-branch row
//     are SKIPPED with reasons; the created user is UNVERIFIED + org-placed by NAME.
//   • seat cap          — importing past the plan's max_users (free = 3) → 402.
//   • RBAC / validation — agent → 403; empty CSV → 400.
//
// Cap arithmetic (free max_users = 3): owner + agent = 2 active before; the happy import
// adds 1 → 3 (OK); the seat-cap import would make 4 → 402. Robust regardless of how the
// provisioned subscription resolves (the 1-row import fits even the free cap).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { provisionTenant } = require('../src/services/provisionTenant');

const PREFIX = 'zz15test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenant: null, admin: null, agent: null, branch: null };
const tokens = {};
let server;
let BASE;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) {
    try { json = JSON.parse(text); } catch { json = text; }
  }
  return { status: res.status, json };
}

// FK-safe teardown of EVERYTHING provisionTenant + this test create (children → parents).
// Each child DELETE is best-effort (a table may be absent on an older schema) so the final
// tenant DELETE never trips an FK from a table we didn't anticipate.
async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  const tables = [
    'tenant_onboarding_progress',
    'email_verification_tokens', 'refresh_tokens',
    'customer_stage_transitions', 'customer_sources', 'customers',
    'pipeline_stages', 'pipelines',
    'designations', 'departments', 'shifts',
    'tenant_subscriptions', 'users', 'branches',
  ];
  for (const tbl of tables) {
    try {
      await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like);
    } catch (_) { /* table absent / not this schema → skip */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  await sweep();

  const prov = await provisionTenant(adminPool, {
    company: 'ZZ15 Co',
    billingEmail: `${SLUG}@zz15test.invalid`,
    industryKey: 'real_estate',
    planKey: 'free', // max_users = 3
    branchCity: 'Bengaluru',
    branchState: '29',
    admin: { name: 'Owner', mobile: '9150000001', email: `${PREFIX}${RUN}-owner@zz15test.invalid`, passwordHash: FAKE_HASH },
  });
  ids.tenant = prov.tenantId;
  ids.admin = prov.user.id;
  tokens.admin = signAccessToken(prov.user);

  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,'user',$2,$3,$4,$5,TRUE) RETURNING id`,
    [ids.tenant, 'agent', '9150000002', `${PREFIX}${RUN}-agent@zz15test.invalid`, FAKE_HASH]
  )).rows[0].id;
  tokens.agent = signAccessToken({
    id: ids.agent, tenant_id: ids.tenant, branch_id: null, role: 'user',
    name: 'agent', email: 'a@x', token_version: 1,
  });

  // Org tree the CSV resolves names against: branch → dept → designation + a shift.
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,'ZZ15 HQ','ZZ15HQ') RETURNING id`,
    [ids.tenant]
  )).rows[0].id;
  const dept = (await adminPool.query(
    `INSERT INTO anvatrix.departments (tenant_id, branch_id, name) VALUES ($1,$2,'ZZ15 Sales') RETURNING id`,
    [ids.tenant, ids.branch]
  )).rows[0].id;
  await adminPool.query(
    `INSERT INTO anvatrix.designations (tenant_id, department_id, name, level) VALUES ($1,$2,'ZZ15 Exec',5)`,
    [ids.tenant, dept]
  );
  await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time) VALUES ($1,'ZZ15 General','09:00','18:00')`,
    [ids.tenant]
  );

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// 1 valid row (org-placed by name) + a dup-email row + an unknown-branch row.
const CSV =
  'Name,Email,Mobile,Branch,Department,Designation,Shift,Role\n' +
  `Aarav Shah,${PREFIX}${RUN}-aarav@zz15test.invalid,9151000001,ZZ15 HQ,ZZ15 Sales,ZZ15 Exec,ZZ15 General,user\n` +
  `Dup Email,${PREFIX}${RUN}-aarav@zz15test.invalid,9151000003,ZZ15 HQ,,,,user\n` +
  `Bad Branch,${PREFIX}${RUN}-chetan@zz15test.invalid,9151000004,Nowhere,,,,user\n`;

describe('T3 POST /v1/users/import', () => {
  it('agent (role=user) → 403', async () => {
    const r = await api('POST', '/v1/users/import', { token: tokens.agent, body: { csv: CSV } });
    assert.equal(r.status, 403);
  });

  it('empty CSV (header only) → 400', async () => {
    const r = await api('POST', '/v1/users/import', { token: tokens.admin, body: { csv: 'Name,Email\n' } });
    assert.equal(r.status, 400);
  });

  it('imports the valid row, skips dup-email + unknown-branch', async () => {
    const r = await api('POST', '/v1/users/import', { token: tokens.admin, body: { csv: CSV } });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.imported, 1, '1 valid row imported');
    assert.equal(r.json.skipped, 2, 'dup-email + unknown-branch skipped');
    assert.equal(r.json.errors.length, 2);
    assert.equal(r.json.links.length, 1, 'a set-password link for the imported user');
    assert.equal(r.json.links[0].email, `${PREFIX}${RUN}-aarav@zz15test.invalid`);
    assert.ok(/\/auth\/verify\?token=/.test(r.json.links[0].link), 'link is a set-password URL');
  });

  it('the imported user is unverified + org-placed by name (via the list)', async () => {
    // A SEPARATE request → the import's commit (on the prior response's finish) has landed.
    const r = await api('GET', '/v1/users?limit=50', { token: tokens.admin });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const aarav = r.json.data.find(
      (u) => u.email === `${PREFIX}${RUN}-aarav@zz15test.invalid`
    );
    assert.ok(aarav, 'Aarav appears in the directory');
    assert.equal(aarav.is_email_verified, false, 'imported user is unverified');
    assert.equal(aarav.branch_name, 'ZZ15 HQ', 'branch resolved by name');
    assert.equal(aarav.department_name, 'ZZ15 Sales', 'department resolved by name');
    assert.equal(aarav.designation_name, 'ZZ15 Exec', 'designation resolved by name');
    assert.equal(aarav.shift_name, 'ZZ15 General', 'shift resolved by name');
  });

  it('seat cap: a further import past max_users → 402', async () => {
    // Now owner + agent + 1 imported = 3 active = the free cap → any more is 402.
    const csv =
      'Name,Email,Mobile\n' +
      `Extra One,${PREFIX}${RUN}-extra@zz15test.invalid,9151000009\n`;
    const r = await api('POST', '/v1/users/import', { token: tokens.admin, body: { csv } });
    assert.equal(r.status, 402, JSON.stringify(r.json));
    assert.equal(r.json.error, 'plan_limit_reached');
  });
});
