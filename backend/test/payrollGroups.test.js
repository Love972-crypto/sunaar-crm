// ============================================================================
// HRMS Phase 3 / Day 2 — Payroll Group CRUD + RLS-scoped persistence integration tests.
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler.
// Safe against live Neon — only `zzpaygrp-` rows, FK-safe teardown. SELF-SKIPS until
// migrate-payroll-groups.sql + migrate-payroll-group-assignment.sql have run by hand
// (the to_regclass gate makes every handler 503 before that, so the suite stays green).
//
//   T1 list+count   — {data,page,limit,total}; is_active filter; employee_count (direct + branch-inherited)
//   T2 CRUD         — create → get → patch → fetch; duplicate (tenant,name) → 409 duplicate_name
//   T3 validation   — coherent wage heads, divisors and flexible-off actions
//   T4 RBAC         — manager reads; manager write → 403; plain user → 403; no token → 401
//   T5 assignments  — branch/employee assignment; active target checks; all-or-nothing tenant safety
//   T6 DELETE       — soft is_active=false; group_in_use (branch OR user ref); idempotent; unknown → 404
//   T7 ready-gate   — before the migration every handler → 503 not_migrated
//   T8 RLS          — tenant-A group invisible to tenant B; cross-tenant INSERT → 42501

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzpaygrp-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {
  tenantA: null, tenantB: null,
  branchA: null, branchA2: null, branchB: null,
  adminA: null, mgrA: null, agentA: null,
  assignEmp1: null, assignEmp2: null, empB: null,
  empDirect: null, empInherit: null, empOverrideNull: null,
  groupA: null, groupB: null, groupAssign: null, groupInactive: null,
};
const tokens = {};
let server;
let BASE;
let ready = false;
const SKIP = 'payroll_groups tables not migrated yet';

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
    id: u.id, tenant_id: u.tenantId, branch_id: u.branchId ?? null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

// Run a raw query under a tenant RLS context as anvatrix_app (mirrors tenantContext.js) — for the
// T7 cross-tenant INSERT-rejection assertion (the route never lets a caller forge a tenant_id).
async function asTenant(tenantId, fn) {
  const c = await pool.connect();
  try {
    await c.query('BEGIN');
    await c.query('SET LOCAL search_path = anvatrix, public');
    await c.query("SELECT set_config('app.tenant_id', $1, true)", [tenantId]);
    return await fn(c);
  } finally {
    await c.query('ROLLBACK').catch(() => {});
    c.release();
  }
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // Optional Payroll V2 dependants must go before their referenced groups/users.
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_runs WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.employee_compensation_versions WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  // Null the assignment FKs first so the groups can be deleted (ON DELETE SET NULL would handle it,
  // but be explicit + tolerant if the FK columns don't exist on an older DB).
  try { await adminPool.query(`UPDATE anvatrix.users SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* column absent */ }
  try { await adminPool.query(`UPDATE anvatrix.branches SET payroll_group_id = NULL WHERE ${inZz}`, like); } catch (_) { /* column absent */ }
  try { await adminPool.query(`DELETE FROM anvatrix.payroll_groups WHERE ${inZz}`, like); } catch (_) { /* table absent */ }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

async function mkTenant(slug, name) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, name, `${slug}@zzpaygrp.invalid`]
  )).rows[0].id;
}
async function mkBranch(tenantId, name, code) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [tenantId, name, code]
  )).rows[0].id;
}
async function mkUser(tenantId, role, label, mobile, branchId = null) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE) RETURNING id`,
    [tenantId, branchId, role, label, mobile, `${PREFIX}${RUN}-${label}@zzpaygrp.invalid`, FAKE_HASH]
  )).rows[0].id;
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.payroll_groups') AS t")).rows[0].t != null;

  // Even before the migration we still boot the server so the T6 ready-gate test can hit a 503.
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  if (!ready) return;

  await sweep();

  ids.tenantA = await mkTenant(SLUG_A, 'ZZ Payroll Group Tenant A');
  ids.tenantB = await mkTenant(SLUG_B, 'ZZ Payroll Group Tenant B');
  ids.branchA = await mkBranch(ids.tenantA, 'ZZ PG HQ', 'ZZPGHQ');
  ids.branchA2 = await mkBranch(ids.tenantA, 'ZZ PG Annexe', 'ZZPGANX');
  ids.branchB = await mkBranch(ids.tenantB, 'ZZ PG Tenant B HQ', 'ZZPGBHQ');

  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA', '9941000001');
  ids.mgrA = await mkUser(ids.tenantA, 'manager', 'mgrA', '9941000002', ids.branchA);
  ids.agentA = await mkUser(ids.tenantA, 'user', 'agentA', '9941000003');
  ids.assignEmp1 = await mkUser(ids.tenantA, 'user', 'assignEmp1', '9941000004');
  ids.assignEmp2 = await mkUser(ids.tenantA, 'user', 'assignEmp2', '9941000005');
  ids.empB = await mkUser(ids.tenantB, 'user', 'empB', '9942000001', ids.branchB);

  ids.groupAssign = (await adminPool.query(
    `INSERT INTO anvatrix.payroll_groups (tenant_id, name) VALUES ($1,$2) RETURNING id`,
    [ids.tenantA, 'ZZ Assignment Group']
  )).rows[0].id;
  ids.groupInactive = (await adminPool.query(
    `INSERT INTO anvatrix.payroll_groups (tenant_id, name, is_active) VALUES ($1,$2,FALSE) RETURNING id`,
    [ids.tenantA, 'ZZ Inactive Assignment Group']
  )).rows[0].id;
  ids.groupB = (await adminPool.query(
    `INSERT INTO anvatrix.payroll_groups (tenant_id, name) VALUES ($1,$2) RETURNING id`,
    [ids.tenantB, 'B-only group']
  )).rows[0].id;

  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.mgrA = mintToken({ id: ids.mgrA, tenantId: ids.tenantA, role: 'manager', name: 'mgrA', email: 'm@x', branchId: ids.branchA });
  tokens.agentA = mintToken({ id: ids.agentA, tenantId: ids.tenantA, role: 'user', name: 'agentA', email: 'ag@x' });
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

function fullConfig() {
  return {
    gross_wages_heads: [
      { key: 'basic', name: 'Basic', calc_type: 'percent_of_gross', calc_value: 50, is_pf_wage: true, is_esi_wage: true },
      { key: 'hra', name: 'HRA', calc_type: 'percent_of_basic', calc_value: 40 },
      { key: 'special', name: 'Special Allowance', calc_type: 'balancing' },
    ],
    other_deduction_heads: [
      // Locked rule: only percent_* heads carry calc_value (fixed/balancing forbid it).
      { key: 'welfare', name: 'Welfare', calc_type: 'percent_of_gross', calc_value: 1 },
    ],
    statutory: { pf_enabled: true, esi_enabled: true, pt_enabled: true, lwf_enabled: false, tds_enabled: false, pf_apply_wage_ceiling: true },
    rules: { daily_wage_basis: 'calendar_days', off_day_multiplier: 2, overtime_model: 'hourly_from_salary', overtime_multiplier: 1.5, overtime_weekend_multiplier: 2, rounding: 'rupee', cycle: 'calendar_month' },
  };
}

// ── T1: list shape + is_active filter + employee_count ───────────────────────────
describe('T1 list + employee_count', () => {
  it('creates a group, assigns direct + branch-inherited employees, counts both', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Create the group via the API (admin).
    const created = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: { name: 'Monthly With Compliance', config: fullConfig() } });
    assert.equal(created.status, 201, JSON.stringify(created.json));
    ids.groupA = created.json.group.id;
    assert.equal(created.json.group.employee_count, 0, 'fresh group has 0 employees');

    // Seed employees AFTER creation (adminPool, controlled prefix):
    //  - empDirect: users.payroll_group_id = groupA (DIRECT)        → counts
    //  - empInherit: branchA→groupA, own override NULL              → counts
    //  - empOverrideNull: branchA but its own override = groupA too → counts (direct)
    ids.empDirect = await mkUser(ids.tenantA, 'user', 'empDirect', '9941000010');
    ids.empInherit = await mkUser(ids.tenantA, 'user', 'empInherit', '9941000011', ids.branchA);
    ids.empOverrideNull = await mkUser(ids.tenantA, 'user', 'empBranchNoMap', '9941000012', ids.branchA2);
    await adminPool.query('UPDATE anvatrix.users SET payroll_group_id = $1 WHERE id = $2', [ids.groupA, ids.empDirect]);
    await adminPool.query('UPDATE anvatrix.branches SET payroll_group_id = $1 WHERE id = $2', [ids.groupA, ids.branchA]);
    // empOverrideNull is in branchA2 which maps to NOTHING → must NOT count.

    const g = await api('GET', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA });
    assert.equal(g.status, 200, JSON.stringify(g.json));
    // empDirect (direct) + empInherit (branch-inherited, null override) + mgrA (branchA, null override).
    // empOverrideNull (branchA2, no group map) does NOT count; agentA (no branch) does NOT count.
    assert.equal(g.json.group.employee_count, 3, JSON.stringify(g.json.group));
  });

  it('GET / returns {data,page,limit,total} with employee_count per row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/payroll-groups', { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(Array.isArray(r.json.data));
    assert.equal(r.json.page, 1);
    assert.equal(r.json.limit, 100);
    assert.equal(typeof r.json.total, 'number');
    const row = r.json.data.find((x) => x.id === ids.groupA);
    assert.ok(row, 'created group is in the list');
    assert.equal(row.employee_count, 3);
    assert.equal(typeof row.employee_count, 'number', 'employee_count is ::int, not a BIGINT string');
  });

  it('is_active filter excludes/includes correctly', async (t) => {
    if (!ready) return t.skip(SKIP);
    const onlyActive = await api('GET', '/v1/payroll-groups?is_active=true', { token: tokens.adminA });
    assert.equal(onlyActive.status, 200);
    assert.ok(onlyActive.json.data.every((x) => x.is_active === true));
    const onlyInactive = await api('GET', '/v1/payroll-groups?is_active=false', { token: tokens.adminA });
    assert.equal(onlyInactive.status, 200);
    assert.ok(onlyInactive.json.data.every((x) => x.is_active === false));
  });

  it('search, daily-wage, EPF and ESI filters share the exact paged scope', async (t) => {
    if (!ready) return t.skip(SKIP);
    const enabled = await api(
      'GET',
      '/v1/payroll-groups?search=Monthly&daily_wage_basis=calendar_days&epf_enabled=true&esi_enabled=true&is_active=true&page=1&limit=50',
      { token: tokens.adminA },
    );
    assert.equal(enabled.status, 200, JSON.stringify(enabled.json));
    assert.equal(enabled.json.total, 1);
    assert.deepEqual(enabled.json.data.map((group) => group.id), [ids.groupA]);

    const defaultsOff = await api(
      'GET',
      '/v1/payroll-groups?search=ZZ%20Assignment&daily_wage_basis=calendar_days&epf_enabled=false&esi_enabled=false&page=1&limit=50',
      { token: tokens.adminA },
    );
    assert.equal(defaultsOff.status, 200, JSON.stringify(defaultsOff.json));
    assert.equal(defaultsOff.json.total, 1);
    assert.deepEqual(defaultsOff.json.data.map((group) => group.id), [ids.groupAssign]);

    const invalid = await api('GET', '/v1/payroll-groups?daily_wage_basis=lunar_cycle', {
      token: tokens.adminA,
    });
    assert.equal(invalid.status, 400);
    assert.equal(invalid.json.error, 'invalid_query');
  });
});

// ── T2: CRUD + duplicate name ────────────────────────────────────────────────────
describe('T2 CRUD', () => {
  it('create → get → patch round-trips config + name', async (t) => {
    if (!ready) return t.skip(SKIP);
    const c = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: { name: 'Hourly', config: { rules: { daily_wage_basis: 'fixed_26' } } } });
    assert.equal(c.status, 201, JSON.stringify(c.json));
    const id = c.json.group.id;
    assert.equal(c.json.group.config.rules.daily_wage_basis, 'fixed_26');

    const patched = await api('PATCH', `/v1/payroll-groups/${id}`, { token: tokens.adminA, body: { name: 'Hourly (Revised)', config: { rules: { daily_wage_basis: 'working_days' } } } });
    assert.equal(patched.status, 200, JSON.stringify(patched.json));
    assert.equal(patched.json.group.name, 'Hourly (Revised)');
    assert.equal(patched.json.group.config.rules.daily_wage_basis, 'working_days');

    const got = await api('GET', `/v1/payroll-groups/${id}`, { token: tokens.adminA });
    assert.equal(got.json.group.name, 'Hourly (Revised)');
  });

  it('empty PATCH → 400 empty_patch; unknown id → 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    const empty = await api('PATCH', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA, body: {} });
    assert.equal(empty.status, 400);
    assert.equal(empty.json.error, 'empty_patch');
    const missing = await api('PATCH', '/v1/payroll-groups/00000000-0000-0000-0000-000000000000', { token: tokens.adminA, body: { name: 'x' } });
    assert.equal(missing.status, 404);
  });

  it('duplicate (tenant,name) → 409 duplicate_name', async (t) => {
    if (!ready) return t.skip(SKIP);
    const dup = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: { name: 'Monthly With Compliance' } });
    assert.equal(dup.status, 409, JSON.stringify(dup.json));
    assert.equal(dup.json.error, 'duplicate_name');
  });
});

// ── T3: server-side config validation ─────────────────────────────────────────────
describe('T3 config validation', () => {
  it('percent_* head with no calc_value → 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadPercent', config: { gross_wages_heads: [{ key: 'basic', name: 'Basic', calc_type: 'percent_of_gross' }] } } });
    assert.equal(r.status, 400, JSON.stringify(r.json));
    assert.equal(r.json.error, 'invalid_body');
  });
  it('fixed requires calc_value; balancing forbids calc_value', async (t) => {
    if (!ready) return t.skip(SKIP);
    const okFixed = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'OkFixed', config: { gross_wages_heads: [{ key: 'flat', name: 'Flat', calc_type: 'fixed', calc_value: 1000 }] } } });
    assert.equal(okFixed.status, 201, JSON.stringify(okFixed.json));
    const badBalancing = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadBalancing', config: { gross_wages_heads: [{ key: 'bal', name: 'Bal', calc_type: 'balancing', calc_value: 5 }] } } });
    assert.equal(badBalancing.status, 400, JSON.stringify(badBalancing.json));
    assert.equal(badBalancing.json.error, 'invalid_body');
  });
  it('fixed without calc_value is rejected; balancing without it is accepted', async (t) => {
    if (!ready) return t.skip(SKIP);
    const badFixed = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadFixedNoVal', config: { gross_wages_heads: [
        { key: 'flat', name: 'Flat', calc_type: 'fixed' },
      ] } } });
    assert.equal(badFixed.status, 400, JSON.stringify(badFixed.json));
    const okBalancing = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'OkBalancingNoVal', config: { gross_wages_heads: [
        { key: 'bal', name: 'Bal', calc_type: 'balancing' },
      ] } } });
    assert.equal(okBalancing.status, 201, JSON.stringify(okBalancing.json));
  });
  it('unknown daily_wage_basis → 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadBasis', config: { rules: { daily_wage_basis: 'lunar_cycle' } } } });
    assert.equal(r.status, 400, JSON.stringify(r.json));
    assert.equal(r.json.error, 'invalid_body');
  });
  it('rejects percent_of_ctc and balancing deductions; deduction fixed needs a value', async (t) => {
    if (!ready) return t.skip(SKIP);
    const ctc = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadCtcHead', config: { gross_wages_heads: [
        { key: 'ctc', name: 'CTC', calc_type: 'percent_of_ctc', calc_value: 10 },
      ] } } });
    assert.equal(ctc.status, 400, JSON.stringify(ctc.json));

    const balancing = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadDeductionBalancing', config: { other_deduction_heads: [
        { key: 'balance', name: 'Balance', calc_type: 'balancing' },
      ] } } });
    assert.equal(balancing.status, 400, JSON.stringify(balancing.json));

    const fixedMissing = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadDeductionFixedMissing', config: { other_deduction_heads: [
        { key: 'fine', name: 'Fine', calc_type: 'fixed' },
      ] } } });
    assert.equal(fixedMissing.status, 400, JSON.stringify(fixedMissing.json));

    const fixedOk = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'OkDeductionFixed', config: { other_deduction_heads: [
        { key: 'fine', name: 'Fine', calc_type: 'fixed', calc_value: 250 },
      ] } } });
    assert.equal(fixedOk.status, 201, JSON.stringify(fixedOk.json));
  });
  it('fixed_custom divisor is required only for fixed_custom', async (t) => {
    if (!ready) return t.skip(SKIP);
    const missing = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadCustomDivisorMissing', config: { rules: { daily_wage_basis: 'fixed_custom' } } } });
    assert.equal(missing.status, 400, JSON.stringify(missing.json));

    const stray = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadCustomDivisorStray', config: { rules: { daily_wage_basis: 'calendar_days', fixed_divisor: 27 } } } });
    assert.equal(stray.status, 400, JSON.stringify(stray.json));

    const ok = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'OkCustomDivisor', config: { rules: { daily_wage_basis: 'fixed_custom', fixed_divisor: 27 } } } });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));
    assert.equal(ok.json.group.config.rules.fixed_divisor, 27);

    const outsideMonth = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadCustomDivisor32', config: { rules: { daily_wage_basis: 'fixed_custom', fixed_divisor: 32 } } } });
    assert.equal(outsideMonth.status, 400, JSON.stringify(outsideMonth.json));

    const fractional = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadCustomDivisorFraction', config: { rules: { daily_wage_basis: 'fixed_custom', fixed_divisor: 26.5 } } } });
    assert.equal(fractional.status, 400, JSON.stringify(fractional.json));
  });
  it('accepts flexible-entitlement policy and enforces explicit non-cash action coherence', async (t) => {
    if (!ready) return t.skip(SKIP);
    const flexible = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'OkFlexibleEntitlement', config: { rules: {
        daily_wage_basis: 'flexible_entitlement',
        flex_off_entitlement_days: 4,
        off_day_action: 'cash',
        unused_flex_off_action: 'cash',
      } } } });
    assert.equal(flexible.status, 201, JSON.stringify(flexible.json));

    const badUnused = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadUnusedCompoffMultiplier', config: { rules: {
        unused_flex_off_action: 'compoff', unused_flex_off_multiplier: 1.5,
      } } } });
    assert.equal(badUnused.status, 400, JSON.stringify(badUnused.json));

    const badWorkedOff = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadWorkedOffNoneMultiplier', config: { rules: {
        off_day_action: 'none', off_day_multiplier: 2,
      } } } });
    assert.equal(badWorkedOff.status, 400, JSON.stringify(badWorkedOff.json));

    const tooMany = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadFlexibleEntitlementCount', config: { rules: { flex_off_entitlement_days: 32 } } } });
    assert.equal(tooMany.status, 400, JSON.stringify(tooMany.json));

    const zeroCash = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadUnusedCashZero', config: { rules: {
        unused_flex_off_action: 'cash', unused_flex_off_multiplier: 0,
      } } } });
    assert.equal(zeroCash.status, 400, JSON.stringify(zeroCash.json));
  });
  it('non-boolean statutory toggle → 400; unknown config key → 400 (strict)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const toggle = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'BadToggle', config: { statutory: { pf_enabled: 'yes' } } } });
    assert.equal(toggle.status, 400, JSON.stringify(toggle.json));
    const stray = await api('POST', '/v1/payroll-groups', { token: tokens.adminA, body: {
      name: 'StrayKey', config: { gross_wage_heads: [] } } }); // typo'd key
    assert.equal(stray.status, 400, JSON.stringify(stray.json));
  });
});

// ── T4: RBAC tiers ─────────────────────────────────────────────────────────────────
describe('T4 RBAC', () => {
  it('manager reads; plain user → 403; no token → 401', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/payroll-groups', { token: tokens.mgrA })).status, 200);
    assert.equal((await api('GET', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.mgrA })).status, 200);
    assert.equal((await api('GET', '/v1/payroll-groups', { token: tokens.agentA })).status, 403);
    assert.equal((await api('GET', '/v1/payroll-groups')).status, 401);
  });
  it('writes are admin-tier: manager POST/PATCH/DELETE → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('POST', '/v1/payroll-groups', { token: tokens.mgrA, body: { name: 'MgrTry' } })).status, 403);
    assert.equal((await api('PATCH', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.mgrA, body: { name: 'x' } })).status, 403);
    assert.equal((await api('DELETE', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.mgrA })).status, 403);
  });
});

// ── T5: tenant-safe branch/employee assignment ─────────────────────────────────────
describe('T5 assignment endpoints', () => {
  it('assigns one active same-tenant branch and rejects invalid group/target without mutation', async (t) => {
    if (!ready) return t.skip(SKIP);
    await adminPool.query('UPDATE anvatrix.branches SET payroll_group_id = NULL WHERE id = $1', [ids.branchA2]);

    const ok = await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-branch`, {
      token: tokens.adminA, body: { branch_id: ids.branchA2 },
    });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    assert.equal(ok.json.assigned, 1);
    assert.equal((await adminPool.query(
      'SELECT payroll_group_id FROM anvatrix.branches WHERE id = $1', [ids.branchA2]
    )).rows[0].payroll_group_id, ids.groupAssign);

    const crossTarget = await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-branch`, {
      token: tokens.adminA, body: { branch_id: ids.branchB },
    });
    assert.equal(crossTarget.status, 404, JSON.stringify(crossTarget.json));
    assert.equal(crossTarget.json.error, 'branch_not_found');
    assert.equal((await adminPool.query(
      'SELECT payroll_group_id FROM anvatrix.branches WHERE id = $1', [ids.branchB]
    )).rows[0].payroll_group_id, null);

    for (const unavailableGroup of [ids.groupB, ids.groupInactive]) {
      const rejected = await api('POST', `/v1/payroll-groups/${unavailableGroup}/assign-branch`, {
        token: tokens.adminA, body: { branch_id: ids.branchA2 },
      });
      assert.equal(rejected.status, 404, JSON.stringify(rejected.json));
      assert.equal(rejected.json.error, 'group_not_found');
    }
    assert.equal((await adminPool.query(
      'SELECT payroll_group_id FROM anvatrix.branches WHERE id = $1', [ids.branchA2]
    )).rows[0].payroll_group_id, ids.groupAssign);

    assert.equal((await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-branch`, {
      token: tokens.adminA, body: { branch_id: null },
    })).status, 400);
  });

  it('bulk-assigns distinct employees and is all-or-nothing for cross-tenant targets', async (t) => {
    if (!ready) return t.skip(SKIP);
    const ok = await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-employees`, {
      token: tokens.adminA, body: { user_ids: [ids.assignEmp1, ids.assignEmp2, ids.assignEmp2] },
    });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    assert.equal(ok.json.assigned, 2, 'duplicate ids count once');
    const assigned = await adminPool.query(
      'SELECT id, payroll_group_id FROM anvatrix.users WHERE id = ANY($1::uuid[]) ORDER BY id',
      [[ids.assignEmp1, ids.assignEmp2]]
    );
    assert.equal(assigned.rows.length, 2);
    assert.ok(assigned.rows.every((row) => row.payroll_group_id === ids.groupAssign));

    // Establish a different value, then include a tenant-B id. Validation must reject before UPDATE.
    await adminPool.query('UPDATE anvatrix.users SET payroll_group_id = $1 WHERE id = $2', [ids.groupA, ids.assignEmp1]);
    const mixed = await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-employees`, {
      token: tokens.adminA, body: { user_ids: [ids.assignEmp1, ids.empB] },
    });
    assert.equal(mixed.status, 404, JSON.stringify(mixed.json));
    assert.equal(mixed.json.error, 'employees_not_found');
    assert.equal((await adminPool.query(
      'SELECT payroll_group_id FROM anvatrix.users WHERE id = $1', [ids.assignEmp1]
    )).rows[0].payroll_group_id, ids.groupA, 'valid row was not partially updated');

    // Restore the dedicated assignment group so later groupA deactivation tests stay isolated.
    const restored = await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-employees`, {
      token: tokens.adminA, body: { user_ids: [ids.assignEmp1] },
    });
    assert.equal(restored.status, 200, JSON.stringify(restored.json));

    assert.equal((await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-employees`, {
      token: tokens.adminA, body: { user_ids: [] },
    })).status, 400);
    assert.equal((await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-employees`, {
      token: tokens.adminA, body: { user_ids: Array(501).fill(ids.assignEmp1) },
    })).status, 400);
  });

  it('assignment writes are admin-tier', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-branch`, {
      token: tokens.mgrA, body: { branch_id: ids.branchA2 },
    })).status, 403);
    assert.equal((await api('POST', `/v1/payroll-groups/${ids.groupAssign}/assign-employees`, {
      token: tokens.mgrA, body: { user_ids: [ids.assignEmp1] },
    })).status, 403);
  });
});

// ── T6: DELETE soft-deactivate + in-use guard + idempotency ────────────────────────
describe('T6 DELETE', () => {
  it('in-use group (branch OR user ref) → 409 group_in_use', async (t) => {
    if (!ready) return t.skip(SKIP);
    // groupA is referenced by branchA (branch ref) AND empDirect (user ref) from T1.
    const r = await api('DELETE', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA });
    assert.equal(r.status, 409, JSON.stringify(r.json));
    assert.equal(r.json.error, 'group_in_use');

    // Remove ONLY the user ref → still in use via the branch ref → still 409.
    await adminPool.query('UPDATE anvatrix.users SET payroll_group_id = NULL WHERE id = $1', [ids.empDirect]);
    const stillBranch = await api('DELETE', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA });
    assert.equal(stillBranch.status, 409, 'branch ref alone keeps it in use');
    assert.equal(stillBranch.json.error, 'group_in_use');
  });

  it('once unreferenced → soft-deactivates; re-DELETE is idempotent {ok:true,id}', async (t) => {
    if (!ready) return t.skip(SKIP);
    await adminPool.query('UPDATE anvatrix.branches SET payroll_group_id = NULL WHERE id = $1', [ids.branchA]);
    const del = await api('DELETE', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA });
    assert.equal(del.status, 200, JSON.stringify(del.json));
    assert.equal(del.json.ok, true);
    assert.equal(del.json.id, ids.groupA);
    // Verify it is now is_active=false.
    const after = await api('GET', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA });
    assert.equal(after.json.group.is_active, false);
    // Idempotent second delete.
    const again = await api('DELETE', `/v1/payroll-groups/${ids.groupA}`, { token: tokens.adminA });
    assert.equal(again.status, 200);
    assert.equal(again.json.ok, true);
  });

  it('open filtered runs guard their explicitly selected group when migrated', async (t) => {
    if (!ready) return t.skip(SKIP);
    const capabilities = (await adminPool.query(
      `SELECT to_regclass('anvatrix.payroll_runs') AS payroll_runs`
    )).rows[0];
    if (!capabilities.payroll_runs) return t.skip('optional payroll-run migration not applied');

    if (capabilities.payroll_runs) {
      const created = await api('POST', '/v1/payroll-groups', {
        token: tokens.adminA,
        body: { name: `${PREFIX}${RUN}-run-ref`, config: {} },
      });
      assert.equal(created.status, 201, JSON.stringify(created.json));
      const runGroup = created.json.group;
      const runId = (await adminPool.query(
        `INSERT INTO anvatrix.payroll_runs
           (tenant_id,period_start,period_end,status,group_id,created_by)
         VALUES ($1,'2098-01-01','2098-01-31','draft',$2,$3)
         RETURNING id`,
        [ids.tenantA, runGroup.id, ids.adminA]
      )).rows[0].id;
      const blocked = await api('DELETE', `/v1/payroll-groups/${runGroup.id}`, {
        token: tokens.adminA,
      });
      assert.equal(blocked.status, 409, JSON.stringify(blocked.json));
      assert.equal(blocked.json.error, 'group_in_use');
      await adminPool.query('DELETE FROM anvatrix.payroll_runs WHERE id=$1', [runId]);
      const released = await api('DELETE', `/v1/payroll-groups/${runGroup.id}`, {
        token: tokens.adminA,
      });
      assert.equal(released.status, 200, JSON.stringify(released.json));
    }
  });

  it('unknown id → 404; invalid uuid → 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('DELETE', '/v1/payroll-groups/00000000-0000-0000-0000-000000000000', { token: tokens.adminA })).status, 404);
    assert.equal((await api('DELETE', '/v1/payroll-groups/not-a-uuid', { token: tokens.adminA })).status, 400);
  });
});

// ── T7: ready-gate (always runs, even pre-migration) ───────────────────────────────
describe('T7 ready-gate', () => {
  it('every handler 503 not_migrated before the migration, else normal', async (t) => {
    if (ready) {
      // Post-migration the gate is open — a sanity read is 200.
      assert.equal((await api('GET', '/v1/payroll-groups', { token: tokens.adminA })).status, 200);
      return;
    }
    // Pre-migration: an admin token still 503s on the to_regclass gate. We need a token; without a
    // seeded tenant we mint one against a random uuid (the gate fires before any tenant lookup).
    const tok = signAccessToken({
      id: '00000000-0000-0000-0000-000000000001', tenant_id: '00000000-0000-0000-0000-000000000002',
      branch_id: null, role: 'admin', name: 'x', email: 'x@x', token_version: 1,
    });
    const r = await api('GET', '/v1/payroll-groups', { token: tok });
    assert.equal(r.status, 503, JSON.stringify(r.json));
    assert.equal(r.json.error, 'not_migrated');
  });
});

// ── T8: cross-tenant RLS isolation ─────────────────────────────────────────────────
describe('T8 RLS isolation', () => {
  it('tenant-A group is invisible to tenant B via the API', async (t) => {
    if (!ready) return t.skip(SKIP);
    // groupB is seeded during setup so assignment tests can also exercise cross-tenant ids.
    const tokB = mintToken({ id: ids.adminA, tenantId: ids.tenantB, role: 'admin', name: 'admB', email: 'b@x' });
    // Tenant B cannot fetch tenant A's group.
    const xa = await api('GET', `/v1/payroll-groups/${ids.groupA}`, { token: tokB });
    assert.equal(xa.status, 404, 'A group not visible to B');
    // Tenant A cannot fetch tenant B's group.
    const xb = await api('GET', `/v1/payroll-groups/${ids.groupB}`, { token: tokens.adminA });
    assert.equal(xb.status, 404, 'B group not visible to A');
  });

  it('a cross-tenant INSERT is rejected by WITH CHECK (42501)', async (t) => {
    if (!ready) return t.skip(SKIP);
    await assert.rejects(
      asTenant(ids.tenantA, (c) =>
        c.query(
          `INSERT INTO anvatrix.payroll_groups (tenant_id, name) VALUES ($1,$2)`,
          [ids.tenantB, `${PREFIX}leak`] // tenant_id=B while the context is A → WITH CHECK violation
        )
      ),
      (err) => err.code === '42501'
    );
  });
});
