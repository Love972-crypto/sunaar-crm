// ============================================================================
// Day 48 (T5) — combined HR-hierarchy end-to-end (§7.13).
// ============================================================================
// Builds the WHOLE tree through the REAL API (admin): 1 tenant → 2 branches →
// 3 departments each → 2 designations each → 1 employee per designation, then
// asserts the joins + employee_count rollups the management pages render. The
// per-entity CRUD/RBAC/validation lives in {departments,designations,shifts}.test.js;
// THIS proves they compose. Safe vs live Neon — only `zz14test-` rows, FK-safe
// teardown, prefix disjoint from zz2..zz13 (node --test runs files in parallel).
//
// Seeding choice (per the Day-48 review): employees are INSERTed via adminPool with
// their placement set in one statement (NOT 12 signup→PATCH round-trips) — bcrypt cost
// + the shared app pool (max=10) make per-employee PATCHes slow/flaky; the read-side
// joins/rollups are exactly what T5 asserts.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz14test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenantA: null, adminA: null, branchA: null, branchB: null };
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

  ids.tenantA = (
    await adminPool.query(
      `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
      [SLUG_A, 'ZZ14 Tenant', `${SLUG_A}@zz14test.invalid`]
    )
  ).rows[0].id;
  ids.branchA = (
    await adminPool.query(
      `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
      [ids.tenantA, 'ZZ14 North', 'ZZ14N']
    )
  ).rows[0].id;
  ids.branchB = (
    await adminPool.query(
      `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
      [ids.tenantA, 'ZZ14 South', 'ZZ14S']
    )
  ).rows[0].id;
  ids.adminA = (
    await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
       VALUES ($1,'admin',$2,$3,$4,$5,TRUE) RETURNING id`,
      [ids.tenantA, 'adminA', '9140000001', `${PREFIX}${RUN}-admin@zz14test.invalid`, FAKE_HASH]
    )
  ).rows[0].id;
  tokens.adminA = signAccessToken({
    id: ids.adminA,
    tenant_id: ids.tenantA,
    branch_id: null,
    role: 'admin',
    name: 'adminA',
    email: 'a@x',
    token_version: 1,
  });

  await new Promise((resolve) => {
    server = app.listen(0, resolve);
  });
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

describe('Day-48 T5 — full HR hierarchy stands up + joins/counts roll up', () => {
  const tree = []; // [{ deptId, branchId, designationIds: [] }]

  it('creates 2 branches × 3 departments × 2 designations via the API', async () => {
    let d = 0;
    for (const branchId of [ids.branchA, ids.branchB]) {
      for (let i = 0; i < 3; i++) {
        const dr = await api('POST', '/v1/departments', {
          token: tokens.adminA,
          body: { name: `ZZ14 Dept ${d}`, branch_id: branchId },
        });
        assert.equal(dr.status, 201, JSON.stringify(dr.json));
        const deptId = dr.json.department.id;
        const designationIds = [];
        for (let j = 0; j < 2; j++) {
          const gr = await api('POST', '/v1/designations', {
            token: tokens.adminA,
            body: { name: `ZZ14 Desg ${d}-${j}`, department_id: deptId, level: j + 1 },
          });
          assert.equal(gr.status, 201, JSON.stringify(gr.json));
          designationIds.push(gr.json.designation.id);
        }
        tree.push({ deptId, branchId, designationIds });
        d++;
      }
    }
    assert.equal(tree.length, 6, '6 departments created');
    assert.equal(tree.reduce((n, t) => n + t.designationIds.length, 0), 12, '12 designations');
  });

  it('seeds 1 employee per designation (12), placed in the tree', async () => {
    let e = 0;
    for (const node of tree) {
      for (const designationId of node.designationIds) {
        await adminPool.query(
          `INSERT INTO anvatrix.users
             (tenant_id, role, name, mobile, email, password_hash, is_email_verified,
              branch_id, department_id, designation_id)
           VALUES ($1,'user',$2,$3,$4,$5,TRUE,$6,$7,$8)`,
          [
            ids.tenantA,
            `ZZ14 Emp ${e}`,
            `914100${(1000 + e).toString()}`,
            `${PREFIX}${RUN}-emp${e}@zz14test.invalid`,
            FAKE_HASH,
            node.branchId,
            node.deptId,
            designationId,
          ]
        );
        e++;
      }
    }
    assert.equal(e, 12, '12 employees seeded');
  });

  it('department list rolls up employee_count (2 each) + joins branch_name', async () => {
    const r = await api('GET', '/v1/departments?limit=50', { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const ours = r.json.data.filter((d) => d.name.startsWith('ZZ14 Dept '));
    assert.equal(ours.length, 6, 'all 6 departments listed');
    for (const d of ours) {
      assert.equal(d.employee_count, 2, `${d.name} rolls up 2 employees`);
      assert.equal(typeof d.employee_count, 'number', 'employee_count is a number (::int cast)');
      assert.ok(d.branch_name && d.branch_name.startsWith('ZZ14 '), `${d.name} joined its branch_name`);
    }
  });

  it('branch filter scopes departments to 3 per branch (no cross-branch bleed)', async () => {
    const ra = await api('GET', `/v1/departments?branch_id=${ids.branchA}&limit=50`, {
      token: tokens.adminA,
    });
    assert.equal(ra.status, 200);
    assert.equal(
      ra.json.data.filter((d) => d.name.startsWith('ZZ14 Dept ')).length,
      3,
      'branch A has exactly 3 departments'
    );
    const rb = await api('GET', `/v1/departments?branch_id=${ids.branchB}&limit=50`, {
      token: tokens.adminA,
    });
    assert.equal(
      rb.json.data.filter((d) => d.name.startsWith('ZZ14 Dept ')).length,
      3,
      'branch B has exactly 3 departments'
    );
  });

  it('designation list scopes to its department (2 each) + joins department_name', async () => {
    const node = tree[0];
    const r = await api('GET', `/v1/designations?department_id=${node.deptId}&limit=50`, {
      token: tokens.adminA,
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.data.length, 2, 'exactly 2 designations in the department');
    for (const g of r.json.data) {
      assert.ok(g.department_name && g.department_name.startsWith('ZZ14 Dept '), 'department_name joined');
    }
  });
});
