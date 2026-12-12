// ============================================================================
// Sprint 6 / Day 29 — Designation CRUD integration tests (§7.13).
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler.
// Safe against live Neon — only `zz10test-` rows, FK-safe teardown. Prefix disjoint
// from zz/zz2/zz6/zz7/zz8/zz9 (node --test runs files in parallel).
//
//   T1 CRUD       — admin: create → list (+department_name +employee_count) → get → patch → deactivate
//   T2 RBAC       — agent('user') → 403 on every endpoint
//   T3 validation — invalid department / duplicate name (per department) → 4xx
//   T4 guard      — deactivate blocked while active users assigned (DELETE + PATCH)

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz10test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenantA: null, branchA: null, deptA: null, adminA: null, agentA: null, empA: null };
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

// tenantContext COMMITs on the HTTP response's 'finish' event, which can lag the response
// under parallel load. Before a cross-connection (adminPool) reference to a row just created
// via HTTP, wait until it's visible — else a read-your-write FK race fires under load.
async function waitVisible(table, id) {
  for (let i = 0; i < 100; i++) {
    const { rows } = await adminPool.query(`SELECT 1 FROM anvatrix.${table} WHERE id = $1`, [id]);
    if (rows.length) return;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error(`${table} ${id} not visible after wait`);
}

function mintToken(u) {
  return signAccessToken({
    id: u.id, tenant_id: u.tenantId, branch_id: null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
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
    [SLUG_A, 'ZZ10 Tenant A', `${SLUG_A}@zz10test.invalid`]
  )).rows[0].id;
  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, 'ZZ10 HQ', 'ZZ10HQ']
  )).rows[0].id;
  ids.deptA = (await adminPool.query(
    `INSERT INTO anvatrix.departments (tenant_id, branch_id, name) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, ids.branchA, 'ZZ10 Sales']
  )).rows[0].id;

  const mkUser = async (role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
       VALUES ($1,$2,$3,$4,$5,$6,TRUE) RETURNING id`,
      [ids.tenantA, role, label, mobile, `${PREFIX}${RUN}-${label}@zz10test.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.adminA = await mkUser('admin', 'adminA', '9910000001');
  ids.agentA = await mkUser('user', 'agentA', '9910000002');
  ids.empA = await mkUser('user', 'empA', '9910000003');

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
describe('T1 designation CRUD', () => {
  let dgId;
  it('admin creates a designation (201) with department + level', async () => {
    const r = await api('POST', '/v1/designations', {
      token: tokens.adminA,
      body: { name: 'ZZ10 Manager', department_id: ids.deptA, level: 3 },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.designation.name, 'ZZ10 Manager');
    assert.equal(r.json.designation.level, 3);
    assert.equal(r.json.designation.department_name, 'ZZ10 Sales', 'department joined');
    assert.equal(r.json.designation.branch_name, 'ZZ10 HQ', 'branch joined via department');
    assert.equal(r.json.designation.employee_count, 0);
    dgId = r.json.designation.id;
  });
  it('lists the designation (+ department filter)', async () => {
    const r = await api('GET', `/v1/designations?department_id=${ids.deptA}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.ok(r.json.data.some((g) => g.id === dgId));
  });
  it('filters branch/department/level/status before COUNT + paging', async () => {
    const r = await api(
      'GET',
      `/v1/designations?branch_id=${ids.branchA}&department_id=${ids.deptA}&search=ZZ10%20Manager&level_band=one_to_three&active=true&page=1&limit=50`,
      { token: tokens.adminA },
    );
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.total, 1);
    assert.deepEqual(r.json.data.map((designation) => designation.id), [dgId]);

    const unset = await api(
      'GET',
      `/v1/designations?department_id=${ids.deptA}&search=ZZ10%20Manager&level_band=unset`,
      { token: tokens.adminA },
    );
    assert.equal(unset.status, 200, JSON.stringify(unset.json));
    assert.equal(unset.json.total, 0);
  });
  it('gets the designation + (empty) employees', async () => {
    const r = await api('GET', `/v1/designations/${dgId}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.equal(r.json.designation.id, dgId);
    assert.deepEqual(r.json.employees, []);
  });
  it('patches name + level', async () => {
    const r = await api('PATCH', `/v1/designations/${dgId}`, {
      token: tokens.adminA, body: { name: 'ZZ10 Sr Manager', level: 4 },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.designation.name, 'ZZ10 Sr Manager');
    assert.equal(r.json.designation.level, 4);
  });
  it('deactivates (soft delete)', async () => {
    const del = await api('DELETE', `/v1/designations/${dgId}`, { token: tokens.adminA });
    assert.equal(del.status, 200, JSON.stringify(del.json));
    const active = await api('GET', '/v1/designations?active=true', { token: tokens.adminA });
    assert.ok(!active.json.data.some((g) => g.id === dgId), 'hidden from active filter');
  });
});

// ── T2: RBAC ─────────────────────────────────────────────────────────────────
describe('T2 RBAC', () => {
  let gId;
  it('seed', async () => {
    const r = await api('POST', '/v1/designations', {
      token: tokens.adminA, body: { name: 'ZZ10 RBAC', department_id: ids.deptA },
    });
    gId = r.json.designation.id;
  });
  it('agent → 403 on list/get/create/patch/delete', async () => {
    assert.equal((await api('GET', '/v1/designations', { token: tokens.agentA })).status, 403);
    assert.equal((await api('GET', `/v1/designations/${gId}`, { token: tokens.agentA })).status, 403);
    assert.equal((await api('POST', '/v1/designations', { token: tokens.agentA, body: { name: 'x', department_id: ids.deptA } })).status, 403);
    assert.equal((await api('PATCH', `/v1/designations/${gId}`, { token: tokens.agentA, body: { name: 'x' } })).status, 403);
    assert.equal((await api('DELETE', `/v1/designations/${gId}`, { token: tokens.agentA })).status, 403);
  });
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/designations')).status, 401);
  });
});

// ── T3: validation ───────────────────────────────────────────────────────────
describe('T3 validation', () => {
  it('invalid department → 400 invalid_department', async () => {
    const r = await api('POST', '/v1/designations', {
      token: tokens.adminA, body: { name: 'ZZ10 NoDept', department_id: '00000000-0000-0000-0000-000000000000' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_department');
  });
  it('duplicate name within the SAME department → 409 duplicate_name', async () => {
    await api('POST', '/v1/designations', { token: tokens.adminA, body: { name: 'ZZ10 Dup', department_id: ids.deptA } });
    const r = await api('POST', '/v1/designations', { token: tokens.adminA, body: { name: 'ZZ10 Dup', department_id: ids.deptA } });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'duplicate_name');
  });
  it('malformed id → 400 invalid_id', async () => {
    const r = await api('PATCH', '/v1/designations/nope', { token: tokens.adminA, body: { name: 'x' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });
});

// ── T4: has-users guard ──────────────────────────────────────────────────────
describe('T4 deactivate guard (active employees assigned)', () => {
  let gId;
  it('create a designation + assign an active employee', async () => {
    const r = await api('POST', '/v1/designations', {
      token: tokens.adminA, body: { name: 'ZZ10 Staffed', department_id: ids.deptA },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    gId = r.json.designation.id;
    await waitVisible('designations', gId); // avoid the read-your-write FK race under parallel load
    await adminPool.query('UPDATE anvatrix.users SET designation_id = $1 WHERE id = $2', [gId, ids.empA]);
  });
  it('employee_count reflects the assignment', async () => {
    const r = await api('GET', `/v1/designations/${gId}`, { token: tokens.adminA });
    assert.equal(r.json.designation.employee_count, 1);
    assert.ok(r.json.employees.some((e) => e.id === ids.empA));
  });
  it('DELETE is BLOCKED while a user is assigned → 409 designation_has_users', async () => {
    const r = await api('DELETE', `/v1/designations/${gId}`, { token: tokens.adminA });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'designation_has_users');
    assert.equal(r.json.count, 1);
  });
  it('PATCH {is_active:false} is ALSO guarded → 409', async () => {
    const r = await api('PATCH', `/v1/designations/${gId}`, {
      token: tokens.adminA, body: { is_active: false },
    });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'designation_has_users');
  });
  it('after reassigning the user away, deactivate succeeds', async () => {
    await adminPool.query('UPDATE anvatrix.users SET designation_id = NULL WHERE id = $1', [ids.empA]);
    const r = await api('DELETE', `/v1/designations/${gId}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
  });
});
