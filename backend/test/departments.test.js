// ============================================================================
// Sprint 6 / Day 29 — Department CRUD integration tests (§7.13).
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler.
// Safe against live Neon — only `zz9dept-` rows, FK-safe teardown. Prefix disjoint
// from zz9test- (leadAssignedNotify) + zz/zz2/zz6/zz7/zz8 (node --test runs files in parallel).
//
//   T1 CRUD       — admin: create → list (+branch_name +employee_count) → get → patch → deactivate
//   T2 RBAC       — agent('user') → 403 on every endpoint
//   T3 validation — invalid branch / invalid head / duplicate name (per branch) → 4xx
//   T4 guard      — deactivate blocked while active users assigned (DELETE + PATCH)

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz9dept-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenantA: null, branchA: null, adminA: null, agentA: null, empA: null };
const tokens = {};
let server;
let BASE;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mintToken(u) {
  return signAccessToken({
    id: u.id, tenant_id: u.tenantId, branch_id: null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

// tenantContext COMMITs on the response 'finish' event (after the body is sent), so under heavy
// full-suite load a cross-connection read/UPDATE issued right after a POST can race AHEAD of that
// commit. Poll until the just-written row is visible before depending on it. (Mirrors the
// eventually() the comms tests use; passes in isolation, flaked only under parallel-suite load.)
async function eventually(fn, { tries = 100, gapMs = 30 } = {}) {
  for (let i = 0; i < tries; i += 1) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    await new Promise((r) => setTimeout(r, gapMs)); // eslint-disable-line no-await-in-loop
  }
  return null;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.designations WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.departments WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(
      `RLS roles not active (app=${appUser}, admin=${adminUser}). Needs the Day-4 ` +
      `cutover env (ANVATRIX_APP_DB_*/ANVATRIX_PLATFORM_DB_*) in backend/.env.`
    );
  }
  await sweep();

  ids.tenantA = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_A, 'ZZ9 Tenant A', `${SLUG_A}@zz9dept.invalid`]
  )).rows[0].id;
  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, 'ZZ9 HQ', 'ZZ9HQ']
  )).rows[0].id;

  const mkUser = async (role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
       VALUES ($1,$2,$3,$4,$5,$6,TRUE) RETURNING id`,
      [ids.tenantA, role, label, mobile, `${PREFIX}${RUN}-${label}@zz9dept.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.adminA = await mkUser('admin', 'adminA', '9900000001');
  ids.agentA = await mkUser('user', 'agentA', '9900000002');
  ids.empA = await mkUser('user', 'empA', '9900000003');

  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.agentA = mintToken({ id: ids.agentA, tenantId: ids.tenantA, role: 'user', name: 'agentA', email: 'ag@x' });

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

// ── T1: CRUD ─────────────────────────────────────────────────────────────────
describe('T1 department CRUD', () => {
  let deptId;
  it('admin creates a department (201) with branch + head', async () => {
    const r = await api('POST', '/v1/departments', {
      token: tokens.adminA,
      body: { name: 'ZZ9 Sales', branch_id: ids.branchA, head_user_id: ids.adminA },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.department.name, 'ZZ9 Sales');
    assert.equal(r.json.department.branch_name, 'ZZ9 HQ', 'branch joined');
    assert.equal(r.json.department.head_name, 'adminA', 'head joined');
    assert.equal(r.json.department.employee_count, 0);
    assert.equal(typeof r.json.department.employee_count, 'number');
    deptId = r.json.department.id;
  });
  it('lists the department (+ branch filter)', async () => {
    const r = await api('GET', `/v1/departments?branch_id=${ids.branchA}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.ok(r.json.data.some((d) => d.id === deptId));
  });
  it('filters head/status/search before COUNT + paging', async () => {
    const r = await api(
      'GET',
      `/v1/departments?branch_id=${ids.branchA}&search=adminA&head_state=assigned&active=true&page=1&limit=50`,
      { token: tokens.adminA },
    );
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.total, 1);
    assert.deepEqual(r.json.data.map((department) => department.id), [deptId]);

    const unassigned = await api(
      'GET',
      `/v1/departments?branch_id=${ids.branchA}&search=ZZ9%20Sales&head_state=unassigned`,
      { token: tokens.adminA },
    );
    assert.equal(unassigned.status, 200, JSON.stringify(unassigned.json));
    assert.equal(unassigned.json.total, 0);
  });
  it('gets the department + (empty) employees', async () => {
    const r = await api('GET', `/v1/departments/${deptId}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.equal(r.json.department.id, deptId);
    assert.deepEqual(r.json.employees, []);
  });
  it('patches the name', async () => {
    const r = await api('PATCH', `/v1/departments/${deptId}`, {
      token: tokens.adminA, body: { name: 'ZZ9 Sales & Marketing' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.department.name, 'ZZ9 Sales & Marketing');
  });
  it('deactivates (soft delete)', async () => {
    const del = await api('DELETE', `/v1/departments/${deptId}`, { token: tokens.adminA });
    assert.equal(del.status, 200, JSON.stringify(del.json));
    const active = await api('GET', '/v1/departments?active=true', { token: tokens.adminA });
    assert.ok(!active.json.data.some((d) => d.id === deptId), 'hidden from active filter');
  });
});

// ── T2: RBAC ─────────────────────────────────────────────────────────────────
describe('T2 RBAC', () => {
  let dId;
  it('seed', async () => {
    const r = await api('POST', '/v1/departments', {
      token: tokens.adminA, body: { name: 'ZZ9 RBAC', branch_id: ids.branchA },
    });
    dId = r.json.department.id;
  });
  it('agent → 403 on list/get/create/patch/delete', async () => {
    assert.equal((await api('GET', '/v1/departments', { token: tokens.agentA })).status, 403);
    assert.equal((await api('GET', `/v1/departments/${dId}`, { token: tokens.agentA })).status, 403);
    assert.equal((await api('POST', '/v1/departments', { token: tokens.agentA, body: { name: 'x', branch_id: ids.branchA } })).status, 403);
    assert.equal((await api('PATCH', `/v1/departments/${dId}`, { token: tokens.agentA, body: { name: 'x' } })).status, 403);
    assert.equal((await api('DELETE', `/v1/departments/${dId}`, { token: tokens.agentA })).status, 403);
  });
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/departments')).status, 401);
  });
});

// ── T3: validation ───────────────────────────────────────────────────────────
describe('T3 validation', () => {
  it('invalid branch → 400 invalid_branch', async () => {
    const r = await api('POST', '/v1/departments', {
      token: tokens.adminA, body: { name: 'ZZ9 NoBranch', branch_id: '00000000-0000-0000-0000-000000000000' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_branch');
  });
  it('invalid head → 400 invalid_head', async () => {
    const r = await api('POST', '/v1/departments', {
      token: tokens.adminA, body: { name: 'ZZ9 BadHead', branch_id: ids.branchA, head_user_id: '00000000-0000-0000-0000-000000000000' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_head');
  });
  it('duplicate name within the SAME branch → 409 duplicate_name', async () => {
    await api('POST', '/v1/departments', { token: tokens.adminA, body: { name: 'ZZ9 Dup', branch_id: ids.branchA } });
    const r = await api('POST', '/v1/departments', { token: tokens.adminA, body: { name: 'ZZ9 Dup', branch_id: ids.branchA } });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'duplicate_name');
  });
  it('malformed id → 400 invalid_id', async () => {
    const r = await api('PATCH', '/v1/departments/nope', { token: tokens.adminA, body: { name: 'x' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });
});

// ── T4: has-users guard ────────────────────────────────────────────────────────
describe('T4 deactivate guard (active employees assigned)', () => {
  let dId;
  it('create a department + assign an active employee', async () => {
    const r = await api('POST', '/v1/departments', {
      token: tokens.adminA, body: { name: 'ZZ9 Staffed', branch_id: ids.branchA },
    });
    dId = r.json.department.id;
    // The POST's txn COMMITs on 'finish' — poll until the department is visible before the FK-bearing
    // UPDATE, else under full-suite load this races the commit (users_department_id_fkey violation).
    const visible = await eventually(
      async () => (await adminPool.query('SELECT 1 FROM anvatrix.departments WHERE id = $1', [dId])).rowCount > 0,
    );
    assert.ok(visible, 'the created department should be committed/visible before assigning a user');
    await adminPool.query('UPDATE anvatrix.users SET department_id = $1 WHERE id = $2', [dId, ids.empA]);
  });
  it('employee_count reflects the assignment', async () => {
    const r = await api('GET', `/v1/departments/${dId}`, { token: tokens.adminA });
    assert.equal(r.json.department.employee_count, 1);
    assert.ok(r.json.employees.some((e) => e.id === ids.empA));
  });
  it('DELETE is BLOCKED while a user is assigned → 409 department_has_users', async () => {
    const r = await api('DELETE', `/v1/departments/${dId}`, { token: tokens.adminA });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'department_has_users');
    assert.equal(r.json.count, 1);
  });
  it('PATCH {is_active:false} is ALSO guarded → 409', async () => {
    const r = await api('PATCH', `/v1/departments/${dId}`, {
      token: tokens.adminA, body: { is_active: false },
    });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'department_has_users');
  });
  it('after reassigning the user away, deactivate succeeds', async () => {
    await adminPool.query('UPDATE anvatrix.users SET department_id = NULL WHERE id = $1', [ids.empA]);
    const r = await api('DELETE', `/v1/departments/${dId}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
  });
});
