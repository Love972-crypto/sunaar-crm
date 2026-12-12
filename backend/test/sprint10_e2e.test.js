// ============================================================================
// Day 50 (T1/T2/T3) — Sprint 10 HR hierarchy E2E + manager scope LOCK.
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler.
// Safe vs live Neon — only zz16test- rows, FK-safe teardown (complete sweep, child→parent),
// prefix disjoint from zz2..zz15 (node --test runs files in PARALLEL, file-per-process).
//
//   • T1  E2E: provision → org tree → onboard an employee (manager + full placement) → that
//              employee reads GET /v1/users/me and sees their org (FIRST /me coverage).
//   • T2  manager roster scope (Day-49 leak fix, now LOCKED + non-vacuous): a branchA
//              manager sees ONLY branchA users; a crafted ?branch_id=<branchB> can't widen it;
//              /:id on a branchB user → 404; a null-branch manager sees nobody on the list AND
//              gets 404 on a null-branch user's detail (Day-50 null/null fix, users.js:157).
//   • T3  cross-branch visibility: admin + super_admin see BOTH branches (NOT branch-scoped).
//              "(unless restricted)" in apptask is Phase-3 — no such column exists in V1.
//
// Invariants: tokens via signAccessToken (NO real /auth/login — seeded rows use FAKE_HASH →
// bcrypt.compare 401 by design; sensitiveLimiter has no test bypass). Org asserted via
// /v1/users/me (HR joins) — NOT /auth/me (publicUser has no HR fields). planKey:'starter'
// (max_users=10) for seat headroom. Complete sweep incl. tenant_subscriptions + refresh_tokens.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { provisionTenant } = require('../src/services/provisionTenant');

const PREFIX = 'zz16test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const email = (tag) => `${PREFIX}${RUN}-${tag}@zz16test.invalid`;

const ids = {
  tenant: null, owner: null,
  branchA: null, branchB: null,
  deptA: null, desigA: null, shiftA: null,
  mgr: null, emp: null,        // T1: a manager + the onboarded employee (branchA)
  userA: null, userB: null,    // T2: plain users in branchA / branchB
  bmA: null, bmNull: null,     // T2: manager in branchA / a null-branch manager
  unassigned: null,            // T2: a null-branch (unassigned) user (null/null detail test)
  adminUser: null,             // T3: a plain admin (assigned to branchA, still sees all)
};
const tokens = {};
let server, BASE;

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
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

// One seeded user (adminPool bypasses RLS + the seat cap — intentional; cap is covered by
// employee_import.test.js). Returns the new user id.
async function mkUser(o) {
  const r = await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, branch_id, department_id, designation_id, shift_id, reporting_to_user_id,
        role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,TRUE) RETURNING id`,
    [
      ids.tenant, o.branchId || null, o.deptId || null, o.desigId || null, o.shiftId || null,
      o.reportsTo || null, o.role || 'user', o.name, o.mobile, o.email, FAKE_HASH,
    ]
  );
  return r.rows[0].id;
}

// FK-safe teardown of EVERYTHING provisionTenant + applyTemplate + this test create
// (children → parents). Best-effort per table so the final tenant DELETE never trips an FK.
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
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like); }
    catch (_) { /* table absent / not this schema → skip */ }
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

  // Tenant + super_admin (owner) via the real provisioning path. starter → max_users = 10.
  const prov = await provisionTenant(adminPool, {
    company: 'ZZ16 Co',
    billingEmail: `${SLUG}@zz16test.invalid`,
    industryKey: 'real_estate',
    planKey: 'starter',
    branchCity: 'Bengaluru',
    branchState: '29',
    admin: { name: 'ZZ16 Owner', mobile: '9160000001', email: email('owner'), passwordHash: FAKE_HASH },
  });
  ids.tenant = prov.tenantId;
  ids.owner = prov.user.id;
  tokens.owner = signAccessToken(prov.user); // super_admin

  // Two branches + a dept/designation/shift under branchA (the org tree T1 places against).
  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,'ZZ16 Branch A','ZZ16A') RETURNING id`,
    [ids.tenant]
  )).rows[0].id;
  ids.branchB = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,'ZZ16 Branch B','ZZ16B') RETURNING id`,
    [ids.tenant]
  )).rows[0].id;
  ids.deptA = (await adminPool.query(
    `INSERT INTO anvatrix.departments (tenant_id, branch_id, name) VALUES ($1,$2,'ZZ16 Sales') RETURNING id`,
    [ids.tenant, ids.branchA]
  )).rows[0].id;
  ids.desigA = (await adminPool.query(
    `INSERT INTO anvatrix.designations (tenant_id, department_id, name, level) VALUES ($1,$2,'ZZ16 Manager',3) RETURNING id`,
    [ids.tenant, ids.deptA]
  )).rows[0].id;
  ids.shiftA = (await adminPool.query(
    `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time) VALUES ($1,'ZZ16 General','09:00','18:00') RETURNING id`,
    [ids.tenant]
  )).rows[0].id;

  // T1: a manager (the "reports-to") first, THEN the employee pointing at it in one INSERT.
  ids.mgr = await mkUser({
    name: 'ZZ16 Boss', mobile: '9160000002', email: email('boss'),
    branchId: ids.branchA, deptId: ids.deptA, desigId: ids.desigA, shiftId: ids.shiftA,
  });
  ids.emp = await mkUser({
    name: 'ZZ16 Employee', mobile: '9160000003', email: email('emp'),
    branchId: ids.branchA, deptId: ids.deptA, desigId: ids.desigA, shiftId: ids.shiftA,
    reportsTo: ids.mgr,
  });
  tokens.emp = signAccessToken({
    id: ids.emp, tenant_id: ids.tenant, branch_id: ids.branchA, role: 'user',
    name: 'ZZ16 Employee', email: email('emp'), token_version: 1,
  });

  // T2 fixtures: a plain user in each branch + a real branchA manager + a null-branch manager
  // + a null-branch (unassigned) user.
  ids.userA = await mkUser({ name: 'ZZ16 User A', mobile: '9160000004', email: email('usera'), branchId: ids.branchA });
  ids.userB = await mkUser({ name: 'ZZ16 User B', mobile: '9160000005', email: email('userb'), branchId: ids.branchB });
  ids.bmA = await mkUser({ role: 'manager', name: 'ZZ16 BM A', mobile: '9160000006', email: email('bma'), branchId: ids.branchA });
  ids.bmNull = await mkUser({ role: 'manager', name: 'ZZ16 BM Null', mobile: '9160000007', email: email('bmnull') });
  ids.unassigned = await mkUser({ name: 'ZZ16 Unassigned', mobile: '9160000008', email: email('unassigned') });
  ids.adminUser = await mkUser({ role: 'admin', name: 'ZZ16 Admin', mobile: '9160000009', email: email('admin'), branchId: ids.branchA });

  tokens.bmA = signAccessToken({
    id: ids.bmA, tenant_id: ids.tenant, branch_id: ids.branchA, role: 'manager',
    name: 'ZZ16 BM A', email: email('bma'), token_version: 1,
  });
  tokens.bmNull = signAccessToken({
    id: ids.bmNull, tenant_id: ids.tenant, branch_id: null, role: 'manager',
    name: 'ZZ16 BM Null', email: email('bmnull'), token_version: 1,
  });
  tokens.admin = signAccessToken({
    id: ids.adminUser, tenant_id: ids.tenant, branch_id: ids.branchA, role: 'admin',
    name: 'ZZ16 Admin', email: email('admin'), token_version: 1,
  });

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

describe('T1 — HR hierarchy E2E: employee sees their org via GET /v1/users/me', () => {
  it('returns the employee + full org placement (branch/dept/designation/shift/reports-to)', async () => {
    const r = await api('GET', '/v1/users/me', { token: tokens.emp });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const u = r.json.user;
    assert.ok(u, 'a user object is returned');
    assert.equal(u.id, ids.emp, 'it is the caller');
    assert.equal(u.branch_name, 'ZZ16 Branch A');
    assert.equal(u.department_name, 'ZZ16 Sales');
    assert.equal(u.designation_name, 'ZZ16 Manager');
    assert.equal(u.shift_name, 'ZZ16 General');
    assert.equal(u.reporting_to_name, 'ZZ16 Boss');
  });

  it('a plain employee (role=user) may read /me even with no requireRole gate', async () => {
    const r = await api('GET', '/v1/users/me', { token: tokens.emp });
    assert.equal(r.status, 200);
    assert.equal(r.json.user.role, 'user');
  });
});

describe('T2 — manager roster scope (Day-49 leak fix, locked)', () => {
  it('a branchA manager LIST sees only branchA users (branchB user absent)', async () => {
    const r = await api('GET', '/v1/users?limit=50', { token: tokens.bmA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const got = r.json.data.map((u) => u.id);
    assert.ok(got.includes(ids.userA), 'sees a branchA user');
    assert.ok(!got.includes(ids.userB), 'does NOT see the branchB user');
    assert.ok(r.json.data.every((u) => u.branch_id === ids.branchA), 'every row is branchA');
  });

  it('a crafted ?branch_id=<branchB> CANNOT widen a branchA manager (server predicate wins)', async () => {
    const r = await api('GET', `/v1/users?branch_id=${ids.branchB}&limit=50`, { token: tokens.bmA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const got = r.json.data.map((u) => u.id);
    assert.ok(!got.includes(ids.userB), 'branchB user still not visible');
    assert.ok(r.json.data.every((u) => u.branch_id === ids.branchA), 'still only branchA rows');
  });

  it('a branchA manager may read a branchA user detail (200)', async () => {
    const r = await api('GET', `/v1/users/${ids.userA}`, { token: tokens.bmA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.id, ids.userA);
  });

  it('a branchA manager gets 404 (not 403) on a branchB user detail (existence not leaked)', async () => {
    const r = await api('GET', `/v1/users/${ids.userB}`, { token: tokens.bmA });
    assert.equal(r.status, 404, JSON.stringify(r.json));
  });

  it('a null-branch manager LIST sees nobody (safe-empty)', async () => {
    const r = await api('GET', '/v1/users?limit=50', { token: tokens.bmNull });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.data.length, 0, 'null-branch manager sees an empty roster');
  });

  it('a null-branch manager gets 404 on a null-branch user detail (closes the null/null leak)', async () => {
    // Without the users.js:157 null guard this returns 200 (JS null !== null === false) — a leak.
    const r = await api('GET', `/v1/users/${ids.unassigned}`, { token: tokens.bmNull });
    assert.equal(r.status, 404, JSON.stringify(r.json));
  });
});

describe('T3 — cross-branch visibility: admin + super_admin are NOT branch-restricted', () => {
  it('admin sees users from BOTH branches', async () => {
    const r = await api('GET', '/v1/users?limit=50', { token: tokens.admin });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const got = r.json.data.map((u) => u.id);
    assert.ok(got.includes(ids.userA), 'admin sees branchA user');
    assert.ok(got.includes(ids.userB), 'admin sees branchB user');
  });

  it('super_admin (owner) sees users from BOTH branches', async () => {
    const r = await api('GET', '/v1/users?limit=50', { token: tokens.owner });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const got = r.json.data.map((u) => u.id);
    assert.ok(got.includes(ids.userA), 'super_admin sees branchA user');
    assert.ok(got.includes(ids.userB), 'super_admin sees branchB user');
  });
});
