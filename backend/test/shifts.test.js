// ============================================================================
// Sprint 6 / Day 29 — Shift CRUD integration tests (§7.13).
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler.
// Safe against live Neon — only `zz11test-` rows. Prefix disjoint from the others.
// REQUIRES the Day-29 T3 `shifts.is_active` migration (SHIFT_COLS reads s.is_active).
//
//   T1 CRUD       — admin: create → list (+employee_count) → get → patch → deactivate
//   T2 RBAC       — agent('user') → 403 on every endpoint
//   T3 validation — start==end / bad time format / duplicate name → 4xx
//   T4 guard      — deactivate blocked while active users assigned (DELETE + PATCH)
//   T5 fine ladder— tiered late_fine_slabs: round-trip + every reject rule + 4 closed holes

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz11test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenantA: null, adminA: null, agentA: null, empA: null };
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

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.shifts WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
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
    [SLUG_A, 'ZZ11 Tenant A', `${SLUG_A}@zz11test.invalid`]
  )).rows[0].id;

  const mkUser = async (role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
       VALUES ($1,$2,$3,$4,$5,$6,TRUE) RETURNING id`,
      [ids.tenantA, role, label, mobile, `${PREFIX}${RUN}-${label}@zz11test.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.adminA = await mkUser('admin', 'adminA', '9920000001');
  ids.agentA = await mkUser('user', 'agentA', '9920000002');
  ids.empA = await mkUser('user', 'empA', '9920000003');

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
describe('T1 shift CRUD', () => {
  let sId;
  it('admin creates a shift (201) with the owner tiered ladder + offs', async () => {
    const r = await api('POST', '/v1/shifts', {
      token: tokens.adminA,
      body: {
        name: 'ZZ11 General', start_time: '09:30', end_time: '18:30',
        break_minutes: 45, late_grace_min: 15,
        late_fine_slabs: [
          { upto_min: 30, fine: '29.00' },
          { upto_min: 45, fine: '59.00' },
          { upto_min: 90, fine: '100.00' },
        ],
        half_day_after_late_min: 91, // last slab 90 == 91 − 1
        absent_after_late_min: 181,
        weekly_off_days: [0, 6, 6], // de-duped → [0,6]
      },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.shift.name, 'ZZ11 General');
    assert.equal(r.json.shift.start_time, '09:30');
    assert.equal(r.json.shift.end_time, '18:30');
    // The ladder round-trips canonically (numbers for minutes, 2dp money STRINGS).
    assert.deepEqual(r.json.shift.late_fine_slabs, [
      { upto_min: 30, fine: '29.00' },
      { upto_min: 45, fine: '59.00' },
      { upto_min: 90, fine: '100.00' },
    ]);
    assert.equal(typeof r.json.shift.late_fine_slabs[0].fine, 'string', 'money kept as string');
    assert.deepEqual(r.json.shift.weekly_off_days, [0, 6], 'de-duped + sorted');
    assert.equal(r.json.shift.employee_count, 0);
    sId = r.json.shift.id;
  });
  it('an overnight shift (end < start) is allowed', async () => {
    const r = await api('POST', '/v1/shifts', {
      token: tokens.adminA, body: { name: 'ZZ11 Night', start_time: '22:00', end_time: '06:00' },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
  });
  it('filters overnight/weekly-off/staffing/status before COUNT + paging', async () => {
    const overnight = await api(
      'GET',
      '/v1/shifts?search=ZZ11%20Night&overnight=true&staffing=unassigned&active=true&page=1&limit=50',
      { token: tokens.adminA },
    );
    assert.equal(overnight.status, 200, JSON.stringify(overnight.json));
    assert.equal(overnight.json.total, 1);
    assert.equal(overnight.json.data[0].name, 'ZZ11 Night');

    const sunday = await api(
      'GET',
      '/v1/shifts?search=ZZ11%20General&overnight=false&weekly_off_day=0&staffing=unassigned',
      { token: tokens.adminA },
    );
    assert.equal(sunday.status, 200, JSON.stringify(sunday.json));
    assert.equal(sunday.json.total, 1);
    assert.equal(sunday.json.data[0].id, sId);
  });
  it('lists + gets + patches + deactivates', async () => {
    assert.ok((await api('GET', '/v1/shifts', { token: tokens.adminA })).json.data.some((s) => s.id === sId));
    assert.equal((await api('GET', `/v1/shifts/${sId}`, { token: tokens.adminA })).json.shift.id, sId);
    const p = await api('PATCH', `/v1/shifts/${sId}`, { token: tokens.adminA, body: { late_grace_min: 20 } });
    assert.equal(p.status, 200, JSON.stringify(p.json));
    assert.equal(p.json.shift.late_grace_min, 20);
    assert.equal((await api('DELETE', `/v1/shifts/${sId}`, { token: tokens.adminA })).status, 200);
    const active = await api('GET', '/v1/shifts?active=true', { token: tokens.adminA });
    assert.ok(!active.json.data.some((s) => s.id === sId), 'hidden from active filter');
  });
});

// ── T2: RBAC ─────────────────────────────────────────────────────────────────
describe('T2 RBAC', () => {
  let sId;
  it('seed', async () => {
    const r = await api('POST', '/v1/shifts', {
      token: tokens.adminA, body: { name: 'ZZ11 RBAC', start_time: '09:00', end_time: '17:00' },
    });
    sId = r.json.shift.id;
  });
  it('agent → 403 on list/get/create/patch/delete', async () => {
    assert.equal((await api('GET', '/v1/shifts', { token: tokens.agentA })).status, 403);
    assert.equal((await api('GET', `/v1/shifts/${sId}`, { token: tokens.agentA })).status, 403);
    assert.equal((await api('POST', '/v1/shifts', { token: tokens.agentA, body: { name: 'x', start_time: '09:00', end_time: '17:00' } })).status, 403);
    assert.equal((await api('PATCH', `/v1/shifts/${sId}`, { token: tokens.agentA, body: { name: 'x' } })).status, 403);
    assert.equal((await api('DELETE', `/v1/shifts/${sId}`, { token: tokens.agentA })).status, 403);
  });
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/shifts')).status, 401);
  });
});

// ── T3: validation ───────────────────────────────────────────────────────────
describe('T3 validation', () => {
  it('start == end → 400 (zero-length shift)', async () => {
    const r = await api('POST', '/v1/shifts', {
      token: tokens.adminA, body: { name: 'ZZ11 Zero', start_time: '09:00', end_time: '09:00' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('bad time format → 400', async () => {
    const r = await api('POST', '/v1/shifts', {
      token: tokens.adminA, body: { name: 'ZZ11 BadTime', start_time: '9am', end_time: '5pm' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('duplicate name → 409 duplicate_name', async () => {
    await api('POST', '/v1/shifts', { token: tokens.adminA, body: { name: 'ZZ11 Dup', start_time: '09:00', end_time: '17:00' } });
    const r = await api('POST', '/v1/shifts', { token: tokens.adminA, body: { name: 'ZZ11 Dup', start_time: '10:00', end_time: '18:00' } });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'duplicate_name');
  });
  it('partial PATCH of one time that equals the STORED other → 400 (zero-length)', async () => {
    const c = await api('POST', '/v1/shifts', {
      token: tokens.adminA, body: { name: 'ZZ11 Partial', start_time: '09:00', end_time: '17:00' },
    });
    const r = await api('PATCH', `/v1/shifts/${c.json.shift.id}`, {
      token: tokens.adminA, body: { start_time: '17:00' }, // would equal stored end_time
    });
    assert.equal(r.status, 400, JSON.stringify(r.json));
    assert.equal(r.json.error, 'invalid_body');
  });
  it('malformed id → 400 invalid_id', async () => {
    const r = await api('PATCH', '/v1/shifts/nope', { token: tokens.adminA, body: { name: 'x' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });
});

// ── T4: has-users guard ──────────────────────────────────────────────────────
describe('T4 deactivate guard (active employees assigned)', () => {
  let sId;
  it('create a shift + assign an active employee', async () => {
    const r = await api('POST', '/v1/shifts', {
      token: tokens.adminA, body: { name: 'ZZ11 Staffed', start_time: '09:00', end_time: '17:00' },
    });
    sId = r.json.shift.id;
    await adminPool.query('UPDATE anvatrix.users SET shift_id = $1 WHERE id = $2', [sId, ids.empA]);
  });
  it('employee_count reflects the assignment', async () => {
    const r = await api('GET', `/v1/shifts/${sId}`, { token: tokens.adminA });
    assert.equal(r.json.shift.employee_count, 1);
    assert.ok(r.json.employees.some((e) => e.id === ids.empA));
  });
  it('DELETE is BLOCKED while a user is assigned → 409 shift_has_users', async () => {
    const r = await api('DELETE', `/v1/shifts/${sId}`, { token: tokens.adminA });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'shift_has_users');
    assert.equal(r.json.count, 1);
  });
  it('PATCH {is_active:false} is ALSO guarded → 409', async () => {
    const r = await api('PATCH', `/v1/shifts/${sId}`, {
      token: tokens.adminA, body: { is_active: false },
    });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'shift_has_users');
  });
  it('after reassigning the user away, deactivate succeeds', async () => {
    await adminPool.query('UPDATE anvatrix.users SET shift_id = NULL WHERE id = $1', [ids.empA]);
    const r = await api('DELETE', `/v1/shifts/${sId}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
  });
});

// ── T5: tiered fine ladder (§7.13) — accept paths + every reject rule + closed holes ──
describe('T5 tiered fine ladder validation', () => {
  let seq = 0;
  // A valid single-fine baseline (grace 15, one slab ending at half-1=90, half 91, absent 181).
  const base = (over = {}) => ({
    name: `ZZ11 Fine ${(seq += 1)}`,
    start_time: '09:00', end_time: '18:00',
    late_grace_min: 15, half_day_after_late_min: 91, absent_after_late_min: 181,
    late_fine_slabs: [{ upto_min: 90, fine: '50.00' }],
    ...over,
  });
  const post = (over) => api('POST', '/v1/shifts', { token: tokens.adminA, body: base(over) });
  const rejects = async (over, label) => {
    const r = await post(over);
    assert.equal(r.status, 400, `${label} should 400 — got ${r.status} ${JSON.stringify(r.json)}`);
    assert.equal(r.json.error, 'invalid_body', label);
  };

  // accept paths ----------------------------------------------------------------
  it('multi-tier owner ladder is accepted (201)', async () => {
    const r = await post({ late_fine_slabs: [
      { upto_min: 30, fine: '29.00' }, { upto_min: 45, fine: '59.00' }, { upto_min: 90, fine: '100.00' },
    ] });
    assert.equal(r.status, 201, JSON.stringify(r.json));
  });
  it('single flat fine (one tier at half-1) is accepted', async () => {
    assert.equal((await post({})).status, 201);
  });
  it('no-fine policy (empty array) is accepted + round-trips []', async () => {
    const r = await post({ late_fine_slabs: [] });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.deepEqual(r.json.shift.late_fine_slabs, []);
  });
  it('a leading FREE (0.00) tier is allowed (only first)', async () => {
    const r = await post({ late_fine_slabs: [{ upto_min: 30, fine: '0.00' }, { upto_min: 90, fine: '100.00' }] });
    assert.equal(r.status, 201, JSON.stringify(r.json));
  });

  // reject rules ----------------------------------------------------------------
  it('R8 duplicate ceilings → 400', () => rejects(
    { late_fine_slabs: [{ upto_min: 90, fine: '29.00' }, { upto_min: 90, fine: '59.00' }] }, 'dup'));
  it('R8 descending ceilings → 400', () => rejects(
    { late_fine_slabs: [{ upto_min: 90, fine: '59.00' }, { upto_min: 45, fine: '29.00' }] }, 'descending'));
  it('R9 first tier at/below grace → 400', () => rejects(
    { late_grace_min: 30, late_fine_slabs: [{ upto_min: 30, fine: '29.00' }, { upto_min: 90, fine: '100.00' }] }, 'first<=grace'));
  it('R10 last tier != half_day−1 (dead-ceiling hole #1) → 400', () => rejects(
    { late_fine_slabs: [{ upto_min: 80, fine: '50.00' }] }, 'last!=half-1'));
  it('R11 tier at/past half-day → 400', () => rejects(
    { late_fine_slabs: [{ upto_min: 91, fine: '50.00' }] }, 'at half-day'));
  it('R12 mid-ladder free (0.00) tier → 400', () => rejects(
    { late_fine_slabs: [{ upto_min: 30, fine: '29.00' }, { upto_min: 45, fine: '0.00' }, { upto_min: 90, fine: '100.00' }] }, 'free mid'));
  it("R6+R12 non-canonical zero '0' mid-ladder (hole #3) → 400", () => rejects(
    { late_fine_slabs: [{ upto_min: 30, fine: '29.00' }, { upto_min: 45, fine: '0' }, { upto_min: 90, fine: '100.00' }] }, "'0' mid"));
  it("R6 fine '29' (no 2dp) → 400", () => rejects({ late_fine_slabs: [{ upto_min: 90, fine: '29' }] }, "'29'"));
  it("R6 fine '29.005' (3dp) → 400", () => rejects({ late_fine_slabs: [{ upto_min: 90, fine: '29.005' }] }, '3dp'));
  it("R6 leading-zero '029.00' → 400", () => rejects({ late_fine_slabs: [{ upto_min: 90, fine: '029.00' }] }, 'leading0'));
  it("R6 negative '-29.00' → 400", () => rejects({ late_fine_slabs: [{ upto_min: 90, fine: '-29.00' }] }, 'negative'));
  it('R7 fine over the ₹100000 cap → 400', () => rejects({ late_fine_slabs: [{ upto_min: 90, fine: '100001.00' }] }, 'cap'));
  it('R4 fractional upto_min → 400', () => rejects({ late_fine_slabs: [{ upto_min: 90.5, fine: '50.00' }] }, 'fractional min'));
  it('R5 upto_min 0 → 400', () => rejects({ late_grace_min: 0, late_fine_slabs: [{ upto_min: 0, fine: '50.00' }] }, 'min 0'));
  it('R2 unknown slab key → 400', () => rejects({ late_fine_slabs: [{ upto_min: 90, fine: '50.00', from_min: 16 }] }, 'extra key'));
  it('R2 missing fine → 400', () => rejects({ late_fine_slabs: [{ upto_min: 90 }] }, 'missing fine'));
  it('R3 more than 8 tiers → 400', () => {
    const many = [];
    for (let i = 1; i <= 9; i += 1) many.push({ upto_min: i, fine: '10.00' });
    return rejects({ half_day_after_late_min: 10, absent_after_late_min: 200, late_fine_slabs: many }, '9 tiers');
  });
  it('R15 absent not after half-day → 400', () => rejects(
    { half_day_after_late_min: 91, absent_after_late_min: 91 }, 'absent<=half'));
  it('R15 half-day not after grace → 400', () => rejects(
    { late_grace_min: 100, half_day_after_late_min: 91, late_fine_slabs: [] }, 'half<=grace'));
  it('R16 dead-fine window (grace meets half-day, hole #2) → 400', () => rejects(
    { late_grace_min: 119, half_day_after_late_min: 120, absent_after_late_min: 240, late_fine_slabs: [{ upto_min: 119, fine: '50.00' }] }, 'dead band'));

  // PATCH coherence (R17) -------------------------------------------------------
  it('R17 PATCH absent below the STORED half-day → 400 (merged-row coherence)', async () => {
    const c = await post({ name: 'ZZ11 PatchAbsent' });
    const r = await api('PATCH', `/v1/shifts/${c.json.shift.id}`, {
      token: tokens.adminA, body: { absent_after_late_min: 50 }, // stored half-day 91
    });
    assert.equal(r.status, 400, JSON.stringify(r.json));
    assert.equal(r.json.error, 'invalid_body');
  });
  it('R18 PATCH replacing slabs with an invalid ladder → 400', async () => {
    const c = await post({ name: 'ZZ11 PatchSlabs' });
    const r = await api('PATCH', `/v1/shifts/${c.json.shift.id}`, {
      token: tokens.adminA, body: { late_fine_slabs: [{ upto_min: 200, fine: '50.00' }] }, // 200 >= half 91
    });
    assert.equal(r.status, 400);
  });
  it('PATCH to a valid new ladder succeeds + round-trips', async () => {
    const c = await post({ name: 'ZZ11 PatchOk' });
    const r = await api('PATCH', `/v1/shifts/${c.json.shift.id}`, {
      token: tokens.adminA,
      body: {
        half_day_after_late_min: 61, absent_after_late_min: 180,
        late_fine_slabs: [{ upto_min: 40, fine: '20.00' }, { upto_min: 60, fine: '40.00' }],
      },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(r.json.shift.late_fine_slabs, [
      { upto_min: 40, fine: '20.00' }, { upto_min: 60, fine: '40.00' },
    ]);
  });
});
