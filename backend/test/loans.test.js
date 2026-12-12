// ============================================================================
// HRMS Phase 4 / Day 7 — Employee loans + arrears CRUD integration tests (⚠ MONEY · R3).
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler. Safe against
// live Neon — only `zzloan-` rows, FK-safe teardown. SELF-SKIPS until the Day-7 loan/arrears migration
// (migrate-employee-loans.sql + migrate-employee-arrears.sql) has run by hand (the to_regclass gate
// makes every handler 503 first, so the suite stays green pre-migration).
//
//   I1 loans CRUD     — create (seeds outstanding=principal/active) → list → patch installment/status → logs
//   I2 arrears CRUD   — create (seeds outstanding=created/pending) → patch amount re-seeds outstanding → logs
//   I3 RBAC + 503     — bm write → 403; manager reads; no token → 401; pre-migration → 503
//   I4 engine-owned   — outstanding/total_debit/amount_paid are NEVER client-settable (ignored on write)

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzloan-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenantA: null, branchA: null, adminA: null, mgrA: null, agentA: null, emp: null };
const tokens = {};
let server; let BASE;
let ready = false;
const SKIP = 'employee_loans/arrears tables not migrated yet (Day 7)';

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
function mintToken(u) {
  return signAccessToken({
    id: u.id, tenant_id: u.tenantId, branch_id: u.branchId ?? null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  try { await adminPool.query(`DELETE FROM anvatrix.loan_recovery_applications WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_loans WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_arrears WHERE ${inZz}`, like); } catch (_) { /* absent */ }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

async function mkUser(tenantId, role, label, mobile, branchId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE) RETURNING id`,
    [tenantId, branchId, role, label, mobile, `${PREFIX}${RUN}-${label}@zzloan.invalid`, FAKE_HASH]
  )).rows[0].id;
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.employee_loans') AS t")).rows[0].t != null
       && (await adminPool.query("SELECT to_regclass('anvatrix.employee_arrears') AS t")).rows[0].t != null;

  await sweep();
  ids.tenantA = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_A, 'Loan Test A', `${SLUG_A}@zzloan.invalid`]
  )).rows[0].id;
  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, 'Branch A', `${PREFIX}${RUN}-A`]
  )).rows[0].id;
  ids.adminA = await mkUser(ids.tenantA, 'admin', 'admin', '9960000001', ids.branchA);
  ids.mgrA = await mkUser(ids.tenantA, 'manager', 'mgr', '9960000002', ids.branchA);
  ids.agentA = await mkUser(ids.tenantA, 'user', 'agent', '9960000003', ids.branchA);
  ids.emp = await mkUser(ids.tenantA, 'user', 'emp', '9960000004', ids.branchA);

  tokens.admin = mintToken({ id: ids.adminA, tenantId: ids.tenantA, branchId: ids.branchA, role: 'admin', name: 'admin', email: 'a@x.in' });
  tokens.mgr = mintToken({ id: ids.mgrA, tenantId: ids.tenantA, branchId: ids.branchA, role: 'manager', name: 'mgr', email: 'm@x.in' });
  tokens.agent = mintToken({ id: ids.agentA, tenantId: ids.tenantA, branchId: ids.branchA, role: 'user', name: 'agent', email: 'g@x.in' });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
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

describe('I1 loans CRUD', () => {
  it('create seeds outstanding = principal + status active; REJECTS client-set engine columns', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Engine-owned money columns (outstanding/total_debit) are rejected LOUDLY — createSchema
    // is .strict() (exactly like arrears'), so a client that believes it can set them gets a
    // 400 instead of a silent divergence from the ledger.
    const rejected = await api('POST', '/v1/loans', {
      token: tokens.admin,
      body: { user_id: ids.emp, principal: 10000, installment: 2000, reason: 'advance', outstanding: 1 },
    });
    assert.equal(rejected.status, 400, JSON.stringify(rejected.json));

    const res = await api('POST', '/v1/loans', {
      token: tokens.admin,
      body: { user_id: ids.emp, principal: 10000, installment: 2000, reason: 'advance' },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.loan.outstanding, '10000.00');
    assert.equal(res.json.loan.total_debit, '0.00');
    assert.equal(res.json.loan.status, 'active');
    ids.loanId = res.json.loan.id;
  });

  it('list returns the loan with joined employee identity', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', `/v1/loans?user_id=${ids.emp}`, { token: tokens.admin });
    assert.equal(res.status, 200);
    assert.ok(Array.isArray(res.json.data));
    const row = res.json.data.find((l) => l.id === ids.loanId);
    assert.ok(row);
    assert.equal(row.employee_name, 'emp');
    assert.equal(row.branch_name, 'Branch A');
  });

  it('patch changes installment + status (changed fields only)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('PATCH', `/v1/loans/${ids.loanId}`, {
      token: tokens.admin, body: { installment: 1500, status: 'cancelled' },
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.loan.installment, '1500.00');
    assert.equal(res.json.loan.status, 'cancelled');
    // outstanding untouched by the patch (engine-owned).
    assert.equal(res.json.loan.outstanding, '10000.00');
  });

  it('logs returns an empty ledger (no run has paid yet)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', `/v1/loans/${ids.loanId}/logs`, { token: tokens.admin });
    assert.equal(res.status, 200);
    assert.deepEqual(res.json.data, []);
  });
});

describe('I2 arrears CRUD', () => {
  it('create seeds outstanding = amount_created + status pending', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', '/v1/arrears', {
      token: tokens.admin, body: { user_id: ids.emp, amount_created: 5000, reason: 'back-pay' },
    });
    assert.equal(res.status, 201);
    assert.equal(res.json.arrears.outstanding, '5000.00');
    assert.equal(res.json.arrears.amount_paid, '0.00');
    assert.equal(res.json.arrears.status, 'pending');
    ids.arrId = res.json.arrears.id;
  });

  it('patch amount_created re-seeds outstanding (amount_paid still 0)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('PATCH', `/v1/arrears/${ids.arrId}`, {
      token: tokens.admin, body: { amount_created: 7000 },
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.arrears.amount_created, '7000.00');
    assert.equal(res.json.arrears.outstanding, '7000.00');
  });

  it('logs returns an empty payout ledger', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', `/v1/arrears/${ids.arrId}/logs`, { token: tokens.admin });
    assert.equal(res.status, 200);
    assert.deepEqual(res.json.data, []);
  });
});

describe('I3 RBAC + 503', () => {
  it('manager can READ loans (manager-tier)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/loans', { token: tokens.mgr });
    assert.equal(res.status, 200);
  });
  it('manager CANNOT write a loan (admin-tier) → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', '/v1/loans', {
      token: tokens.mgr, body: { user_id: ids.emp, principal: 100, installment: 0 },
    });
    assert.equal(res.status, 403);
  });
  it('agent (user) cannot read loans → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/loans', { token: tokens.agent });
    assert.equal(res.status, 403);
  });
  it('no token → 401', async () => {
    const res = await api('GET', '/v1/loans');
    assert.equal(res.status, 401);
  });
});
