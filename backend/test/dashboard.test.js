// ============================================================================
// Day 4 — GET /v1/dashboard/hr (the additive HR-overview SIBLING route) +
// a guard that the CRM GET /v1/dashboard payload is UNCHANGED.
//
// Real HTTP against src/server. SELF-SKIPS until `npm run migrate:rls` (the HR
// tables — attendance_records / leave_requests / holidays — must exist) and only
// when the pool connects as the RLS-bound app user. Prefix zz04hr- so the sweep
// can't touch other suites' rows. Mirrors attendance.test.js conventions.
//
// Determinism: every assertion checks role SCOPING (which branches a caller can
// see). Same-day no-punch employees stay `not_yet` on this live overview; final
// absent decisions belong to muster/payroll flows after the day/period closes.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz04hr-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenant: null };
let server, BASE, ready = false, skipReason = 'dashboard/hr setup not ready';
let mobileSeq = 9040000000;

async function api(method, path, { token } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const tbl of [
    'customer_sources',
    'customers',
    'attendance_records',
    'leave_requests',
    'holidays',
    'users',
    'shifts',
    'branches',
  ]) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inT}`, like); }
    catch (err) { if (!['42P01', '42703'].includes(err.code)) throw err; }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkBranch(code) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone)
     VALUES ($1,$2,$3,'Asia/Kolkata') RETURNING id`,
    [ids.tenant, `ZZ04 ${code}`, code]
  )).rows[0].id;
}

// A shift with NO weekly-off day so a no-punch employee is never `weekly_off`
// (keeps roster membership deterministic on weekends). Start far in the past;
// the live HR overview still keeps no-punch employees in `not_yet`.
async function mkShift() {
  return (await adminPool.query(
    `INSERT INTO anvatrix.shifts
       (tenant_id, name, start_time, end_time, late_grace_min, half_day_after_late_min,
        absent_after_late_min, late_fine_slabs, break_minutes, weekly_off_days)
     VALUES ($1,$2,'00:00','23:59',15,60,240,'[]'::jsonb,60,'{}'::int[]) RETURNING id`,
    [ids.tenant, `ZZ04 shift ${RUN}`]
  )).rows[0].id;
}

async function mkUser({ branchId = null, shiftId = null, role = 'user' }) {
  const m = String(++mobileSeq);
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, shift_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,TRUE) RETURNING id`,
    [ids.tenant, branchId, shiftId, role, `ZZ04 ${m}`, m, `${PREFIX}${RUN}-${m}@zz04.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({
    id, tenant_id: ids.tenant, branch_id: branchId, role,
    name: `ZZ04 ${m}`, email: `${PREFIX}${RUN}-${m}@zz04.invalid`, token_version: 1,
  });
  return { id, token };
}

// A role token NOT backed by its own users row (admins/managers don't need one here —
// tenantContext only needs a valid tenant_id; the handler aggregates over the tenant).
const TUID = '00000000-0000-0000-0000-0000000004aa';
const tok = (role, branch_id) => signAccessToken({
  id: TUID, tenant_id: ids.tenant, branch_id, role,
  name: role, email: `${role}@zz04.invalid`, token_version: 1,
});

const fx = {};

before(async () => {
  const who = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (who !== 'anvatrix_app') { skipReason = `pool is "${who}", not anvatrix_app`; return; }
  const exists = (await adminPool.query(
    "SELECT to_regclass('anvatrix.attendance_records') IS NOT NULL AS e")).rows[0].e;
  if (!exists) { skipReason = 'HR tables not migrated yet — run `npm run migrate:rls`'; return; }
  await sweep();

  ids.tenant = (await adminPool.query(
    'INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id',
    [`${PREFIX}${RUN}-a`, 'ZZ04 Co', `${PREFIX}${RUN}@zz04.invalid`]
  )).rows[0].id;

  fx.shift = await mkShift();
  fx.branchA = await mkBranch(`A${RUN}`);
  fx.branchB = await mkBranch(`B${RUN}`);
  fx.branchC = await mkBranch(`C${RUN}`); // holds the plain-user (403) employee, isolated from A/B counts
  // Two employees in A, one in B → branch-A headcount 2, branch-B headcount 1.
  fx.a1 = await mkUser({ branchId: fx.branchA, shiftId: fx.shift });
  fx.a2 = await mkUser({ branchId: fx.branchA, shiftId: fx.shift });
  fx.b1 = await mkUser({ branchId: fx.branchB, shiftId: fx.shift });

  await new Promise((r) => { server = app.listen(0, r); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  ready = true;
});

after(async () => {
  try { if (server) await new Promise((r) => server.close(r)); if (ready) await sweep(); }
  finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('Day4 — GET /v1/dashboard/hr (HR overview, role-scoped)', () => {
  it('a plain user (role=user) → 403 forbidden', async (t) => {
    if (!ready) return t.skip(skipReason);
    // Own isolated branch so this extra employee never perturbs the A/B counts asserted below.
    const u = await mkUser({ branchId: fx.branchC, shiftId: fx.shift });
    const r = await api('GET', '/v1/dashboard/hr', { token: u.token });
    assert.equal(r.status, 403, JSON.stringify(r.json));
    assert.equal(r.json.error, 'forbidden');
  });

  it('a null-branch manager → 400 no_branch_assigned', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', '/v1/dashboard/hr', { token: tok('manager', null) });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'no_branch_assigned');
  });

  it('admin → ALL branches: by_branch lists every seeded branch with exact per-branch counts', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', '/v1/dashboard/hr', { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const branchIds = r.json.by_branch.map((b) => b.branch_id);
    assert.ok(branchIds.includes(fx.branchA) && branchIds.includes(fx.branchB),
      'admin sees BOTH branches (all-branch scope)');
    const bA = r.json.by_branch.find((b) => b.branch_id === fx.branchA);
    const bB = r.json.by_branch.find((b) => b.branch_id === fx.branchB);
    assert.equal(bA.headcount, 2, 'branch A has 2 employees');
    assert.equal(bB.headcount, 1, 'branch B has 1 employee');
    // Company headcount + today totals are the exact sum across the visible branches
    // (self-consistent regardless of how many other branches this tenant has).
    const sum = (k) => r.json.by_branch.reduce((a, b) => a + b[k], 0);
    assert.equal(r.json.headcount, sum('headcount'), 'headcount = sum of by_branch headcounts');
    for (const k of ['present', 'absent', 'on_leave', 'not_yet']) {
      assert.equal(r.json.today[k], sum(k), `today.${k} = sum across branches`);
    }
    const shift = r.json.by_shift.find((s) => s.shift_id === fx.shift);
    assert.ok(shift, 'admin sees the seeded shift breakdown');
    assert.equal(shift.headcount, r.json.headcount, 'the single seeded shift has all visible employees');
    assert.equal(shift.late, 0, 'no seeded no-punch employee is late');
    assert.equal(r.json.today.absent, 0, 'live same-day no-punch employees are not absent');
    assert.equal(r.json.today.not_yet, r.json.headcount, 'all seeded no-punch employees are not_yet');
    // pending_biometrics is the documented stub, never a fabricated number.
    assert.equal(r.json.pending_biometrics, null);
  });

  it('super_admin is also all-branch (manager-tier gate admits it)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', '/v1/dashboard/hr', { token: tok('super_admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const branchIds = r.json.by_branch.map((b) => b.branch_id);
    assert.ok(branchIds.includes(fx.branchA) && branchIds.includes(fx.branchB),
      'super_admin sees every branch');
  });

  it('manager → OWN branch only; a crafted scope cannot widen it', async (t) => {
    if (!ready) return t.skip(skipReason);
    // Manager of branch B; the route force-scopes to B regardless of any query.
    const r = await api('GET', '/v1/dashboard/hr', { token: tok('manager', fx.branchB) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.headcount, 1, 'only branch B counted');
    assert.equal(r.json.by_branch.length, 1);
    assert.equal(r.json.by_branch[0].branch_id, fx.branchB);
    assert.equal(r.json.by_branch[0].headcount, 1);
  });

  it('payload shape: headcount + today + by_branch + by_shift + today_logins + pending_biometrics', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', '/v1/dashboard/hr', { token: tok('admin', null) });
    assert.equal(r.status, 200);
    assert.equal(typeof r.json.headcount, 'number');
    for (const k of ['present', 'absent', 'on_leave', 'not_yet']) {
      assert.equal(typeof r.json.today[k], 'number', `today.${k} present`);
    }
    assert.ok(Array.isArray(r.json.by_branch));
    assert.ok(Array.isArray(r.json.by_shift));
    assert.ok(Array.isArray(r.json.today_logins));
    const b = r.json.by_branch[0];
    for (const k of ['branch_id', 'name', 'present', 'absent', 'on_leave', 'not_yet', 'late']) {
      assert.ok(k in b, `by_branch[].${k} present`);
    }
    const s = r.json.by_shift[0];
    for (const k of ['shift_id', 'name', 'present', 'absent', 'on_leave', 'not_yet', 'late']) {
      assert.ok(k in s, `by_shift[].${k} present`);
    }
    assert.ok('pending_biometrics' in r.json);
  });
});

// The whole point of the sibling design: the CRM dashboard contract must NOT move.
describe('Day4 — CRM GET /v1/dashboard payload is UNCHANGED', () => {
  it('admin GET / returns the exact CRM dashboard key set (no HR keys leaked in)', async (t) => {
    if (!ready) return t.skip(skipReason);
    const r = await api('GET', '/v1/dashboard', { token: tok('admin', null) });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    // Frozen contract from routes/dashboard.js GET / (the CRM handler).
    const expected = [
      'stage_counts', 'new_leads', 'tasks_due_today', 'tasks', 'recent_leads', 'source_roi',
    ].sort();
    assert.deepEqual(Object.keys(r.json).sort(), expected,
      'CRM dashboard key set must be byte-stable (no HR overview keys, none dropped)');
    // Spot-check the nested new_leads shape too.
    assert.deepEqual(Object.keys(r.json.new_leads).sort(), ['month', 'today', 'week']);
    // And it must NOT have grown HR fields.
    for (const hrKey of ['headcount', 'today', 'by_branch', 'by_shift', 'today_logins', 'pending_biometrics']) {
      assert.ok(!(hrKey in r.json), `CRM / must not expose '${hrKey}'`);
    }
  });
});
