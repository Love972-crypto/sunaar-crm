// ============================================================================
// Sprint 6 / Day 26 — Branch management integration tests (§7.13/§7.14).
// ============================================================================
// Drives the REAL Express app over HTTP (app.listen(0)), so every request flows
// the true chain: authRequired → tenantContext (RLS) → requireRole (RBAC) → handler.
//
// Safe-by-construction against live Neon (like sprint2.test.js): creates ONLY rows
// under the disjoint `zz6test-` prefix and tears them down FK-safe on success AND
// failure. NEVER touches the real `anvatrix` tenant. `node --test` runs files in
// PARALLEL, so the prefix must NOT overlap sprint1 (`zztest-`) / sprint2 (`zz2test-`).
//
// Covers (also pre-covers Day-30 T2 RBAC + T3 isolation):
//   T1  CRUD          — admin: create → list (+employee_count) → get → patch → deactivate
//   T2  RBAC          — agent('user') → 403 on every endpoint; manager reads but cannot write
//   T3  isolation     — tenant B can't read tenant A's branch (404); same name in 2 tenants ≠ collision
//   T4  validation    — geofence cap (>5km → 400), lat/lng must pair, cross-tenant manager rejected
//   T5  guards        — employee_count reflects assignment; deactivate blocked while users assigned
//   T6  users list    — GET /v1/users (manager picker source) lists + filters; agent → 403
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server'); // require.main !== module → does NOT auto-listen
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz6test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {
  tenantA: null, tenantB: null,
  adminA: null, bmA: null, agentA: null, empA: null, adminB: null,
};
const tokens = {};
let server;
let BASE;

async function api(method, path, { token, body, headers } = {}) {
  const h = { 'content-type': 'application/json', ...(headers || {}) };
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

function mintToken(u) {
  return signAccessToken({
    id: u.id,
    tenant_id: u.tenantId,
    branch_id: u.branchId || null,
    role: u.role,
    name: u.name,
    email: u.email,
    token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(
      `RLS roles not active (app=${appUser}, admin=${adminUser}). These tests need the ` +
      `Day-4 cutover env (ANVATRIX_APP_DB_*/ANVATRIX_PLATFORM_DB_*) in backend/.env.`
    );
  }
  await sweep();

  ids.tenantA = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_A, 'ZZ6 Tenant A', `${SLUG_A}@zz6test.invalid`]
  )).rows[0].id;
  ids.tenantB = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_B, 'ZZ6 Tenant B', `${SLUG_B}@zz6test.invalid`]
  )).rows[0].id;

  const mkUser = async (tenantId, role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
       VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
      [tenantId, role, label, mobile, `${PREFIX}${RUN}-${label}@zz6test.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA', '9600000001');
  ids.bmA = await mkUser(ids.tenantA, 'manager', 'bmA', '9600000002');
  ids.agentA = await mkUser(ids.tenantA, 'user', 'agentA', '9600000003');
  ids.empA = await mkUser(ids.tenantA, 'user', 'empA', '9600000004');
  ids.adminB = await mkUser(ids.tenantB, 'admin', 'adminB', '9600000005');

  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.bmA = mintToken({ id: ids.bmA, tenantId: ids.tenantA, role: 'manager', name: 'bmA', email: 'bm@x' });
  tokens.agentA = mintToken({ id: ids.agentA, tenantId: ids.tenantA, role: 'user', name: 'agentA', email: 'ag@x' });
  tokens.adminB = mintToken({ id: ids.adminB, tenantId: ids.tenantB, role: 'admin', name: 'adminB', email: 'b@x' });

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

// ── T1: CRUD lifecycle ───────────────────────────────────────────────────────
describe('T1 branch CRUD: create → list → get → patch → deactivate', () => {
  let branchId;

  it('admin creates a branch (201) with geofence + manager', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA,
      body: {
        name: 'ZZ6 HQ', code: 'HQ-A', city: 'Bengaluru', address: '100 MG Road',
        latitude: 12.9716, longitude: 77.5946, geofence_radius_m: 150,
        manager_user_id: ids.empA,
      },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.ok(r.json.branch && r.json.branch.id);
    assert.equal(r.json.branch.geofence_radius_m, 150);
    assert.equal(r.json.branch.timezone, 'Asia/Kolkata', 'DB default applied');
    assert.equal(r.json.branch.is_active, true);
    assert.equal(r.json.branch.employee_count, 0, 'new branch has no employees yet');
    assert.equal(r.json.branch.manager_name, 'empA', 'manager joined by name');
    assert.equal(typeof r.json.branch.latitude, 'number', 'lat is a JSON number, not a string');
    branchId = r.json.branch.id;
  });

  it('lists the branch (paged shape)', async () => {
    const r = await api('GET', '/v1/branches', { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.ok(Array.isArray(r.json.data));
    assert.ok(r.json.data.some((b) => b.id === branchId), 'created branch is listed');
  });

  it('filters geofence/type/status and searches code/manager before COUNT + paging', async () => {
    const r = await api(
      'GET',
      '/v1/branches?search=empA&geofence=configured&branch_type=standard&active=true&page=1&limit=50',
      { token: tokens.adminA },
    );
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.total, 1);
    assert.deepEqual(r.json.data.map((branch) => branch.id), [branchId]);

    const missing = await api('GET', '/v1/branches?search=HQ-A&geofence=missing', {
      token: tokens.adminA,
    });
    assert.equal(missing.status, 200, JSON.stringify(missing.json));
    assert.equal(missing.json.total, 0);
  });

  it('per-column identity funnels narrow one atomic column each (16-Jul-2026)', async () => {
    // The BRANCH header funnel is a case-insensitive contains-match on ONLY the
    // branch name — at this point tenant A has exactly one branch, 'ZZ6 HQ'.
    const byName = await api('GET', `/v1/branches?name=${encodeURIComponent('zz6 h')}`, {
      token: tokens.adminA,
    });
    assert.equal(byName.status, 200, JSON.stringify(byName.json));
    assert.equal(byName.json.total, 1);
    assert.deepEqual(byName.json.data.map((branch) => branch.id), [branchId]);

    // Unlike `search`, the name funnel must NOT match code/city/manager columns.
    const byManagerName = await api('GET', '/v1/branches?name=empA', {
      token: tokens.adminA,
    });
    assert.equal(byManagerName.status, 200, JSON.stringify(byManagerName.json));
    assert.equal(byManagerName.json.total, 0, 'name funnel never widens to the manager column');

    // Funnel + search AND together — a non-matching name yields the honest zero envelope.
    const combo = await api('GET', '/v1/branches?search=empA&name=no-such-branch', {
      token: tokens.adminA,
    });
    assert.equal(combo.status, 200, JSON.stringify(combo.json));
    assert.equal(combo.json.total, 0);
    assert.deepEqual(combo.json.data, []);
  });

  it('gets the branch + its (empty) employee list', async () => {
    const r = await api('GET', `/v1/branches/${branchId}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.equal(r.json.branch.id, branchId);
    assert.deepEqual(r.json.employees, [], 'no employees assigned yet');
  });

  it('patches name + radius', async () => {
    const r = await api('PATCH', `/v1/branches/${branchId}`, {
      token: tokens.adminA,
      body: { name: 'ZZ6 Head Office', geofence_radius_m: 300 },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.branch.name, 'ZZ6 Head Office');
    assert.equal(r.json.branch.geofence_radius_m, 300);
  });

  it('rejects an invalid timezone (400), accepts a valid IANA zone (Day-47)', async () => {
    const bad = await api('PATCH', `/v1/branches/${branchId}`, {
      token: tokens.adminA,
      body: { timezone: 'Mars/Olympus' },
    });
    assert.equal(bad.status, 400, JSON.stringify(bad.json));
    const ok = await api('PATCH', `/v1/branches/${branchId}`, {
      token: tokens.adminA,
      body: { timezone: 'Asia/Dubai' },
    });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    assert.equal(ok.json.branch.timezone, 'Asia/Dubai');
  });

  it('deactivates (soft delete) then it is filterable as inactive', async () => {
    const del = await api('DELETE', `/v1/branches/${branchId}`, { token: tokens.adminA });
    assert.equal(del.status, 200, JSON.stringify(del.json));
    assert.equal(del.json.ok, true);

    const stillThere = await api('GET', `/v1/branches/${branchId}`, { token: tokens.adminA });
    assert.equal(stillThere.status, 200, 'soft delete keeps the row (reversible)');
    assert.equal(stillThere.json.branch.is_active, false);

    const active = await api('GET', '/v1/branches?active=true', { token: tokens.adminA });
    assert.ok(!active.json.data.some((b) => b.id === branchId), 'hidden from active filter');
  });
});

// ── T7 (Day 92): default branch is protected from deactivation, still renameable ──
// The signup "Head Office" anchors the super_admin (provisionTenant sets is_default).
// It can be renamed but never deactivated (DELETE or PATCH is_active:false → 409).
describe('T7 default branch: protected from deactivation, still renameable', () => {
  let defId;

  it('seeds a default branch (is_default=TRUE) directly', async () => {
    defId = (await adminPool.query(
      `INSERT INTO anvatrix.branches (tenant_id, name, code, is_default)
       VALUES ($1,$2,$3,TRUE) RETURNING id`,
      [ids.tenantA, 'ZZ6 Default HQ', 'DEF-A']
    )).rows[0].id;
    assert.ok(defId);
    const r = await api('GET', `/v1/branches/${defId}`, { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.branch.is_default, true, 'GET surfaces is_default');
  });

  it('DELETE on the default branch → 409 cannot_deactivate_default_branch', async () => {
    const r = await api('DELETE', `/v1/branches/${defId}`, { token: tokens.adminA });
    assert.equal(r.status, 409, JSON.stringify(r.json));
    assert.equal(r.json.error, 'cannot_deactivate_default_branch');
    const still = await api('GET', `/v1/branches/${defId}`, { token: tokens.adminA });
    assert.equal(still.json.branch.is_active, true, 'still active after the blocked delete');
  });

  it('PATCH {is_active:false} on the default branch → 409', async () => {
    const r = await api('PATCH', `/v1/branches/${defId}`, {
      token: tokens.adminA, body: { is_active: false },
    });
    assert.equal(r.status, 409, JSON.stringify(r.json));
    assert.equal(r.json.error, 'cannot_deactivate_default_branch');
  });

  it('PATCH rename on the default branch → 200 (renaming stays allowed)', async () => {
    const r = await api('PATCH', `/v1/branches/${defId}`, {
      token: tokens.adminA, body: { name: 'ZZ6 Renamed HQ' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.branch.name, 'ZZ6 Renamed HQ');
    assert.equal(r.json.branch.is_default, true, 'still the default after rename');
  });
});

// ── T2: RBAC ─────────────────────────────────────────────────────────────────
describe('T2 RBAC: agent forbidden everywhere; manager reads but cannot write', () => {
  let bId;
  it('seeds a branch for the role checks', async () => {
    const r = await api('POST', '/v1/branches', { token: tokens.adminA, body: { name: 'ZZ6 RBAC', code: 'RBAC-A' } });
    assert.equal(r.status, 201);
    bId = r.json.branch.id;
  });

  it('agent (role=user) → 403 on list/get/create/patch/delete', async () => {
    assert.equal((await api('GET', '/v1/branches', { token: tokens.agentA })).status, 403);
    assert.equal((await api('GET', `/v1/branches/${bId}`, { token: tokens.agentA })).status, 403);
    assert.equal((await api('POST', '/v1/branches', { token: tokens.agentA, body: { name: 'ZZ6 nope' } })).status, 403);
    assert.equal((await api('PATCH', `/v1/branches/${bId}`, { token: tokens.agentA, body: { name: 'x' } })).status, 403);
    assert.equal((await api('DELETE', `/v1/branches/${bId}`, { token: tokens.agentA })).status, 403);
  });

  it('manager can READ but not WRITE', async () => {
    assert.equal((await api('GET', '/v1/branches', { token: tokens.bmA })).status, 200);
    assert.equal((await api('GET', `/v1/branches/${bId}`, { token: tokens.bmA })).status, 200);
    assert.equal((await api('POST', '/v1/branches', { token: tokens.bmA, body: { name: 'ZZ6 bm' } })).status, 403);
    assert.equal((await api('PATCH', `/v1/branches/${bId}`, { token: tokens.bmA, body: { name: 'x' } })).status, 403);
  });

  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/branches')).status, 401);
  });
});

// ── T3: tenant isolation ─────────────────────────────────────────────────────
describe('T3 isolation: cross-tenant read 404; same branch name in 2 tenants ≠ collision', () => {
  let aBranch;
  it('tenant A creates "ZZ6 Mumbai"', async () => {
    const r = await api('POST', '/v1/branches', { token: tokens.adminA, body: { name: 'ZZ6 Mumbai', code: 'MUM-A' } });
    assert.equal(r.status, 201);
    aBranch = r.json.branch.id;
  });
  it('tenant B admin cannot read tenant A branch (404)', async () => {
    const r = await api('GET', `/v1/branches/${aBranch}`, { token: tokens.adminB });
    assert.equal(r.status, 404);
  });
  it('tenant B can create the SAME name "ZZ6 Mumbai" (no collision)', async () => {
    const r = await api('POST', '/v1/branches', { token: tokens.adminB, body: { name: 'ZZ6 Mumbai', code: 'MUM-B' } });
    assert.equal(r.status, 201, JSON.stringify(r.json));
  });
  it('duplicate name WITHIN a tenant → 409', async () => {
    // Distinct code so the ONLY collision is the name → asserts duplicate_name (not _code).
    const r = await api('POST', '/v1/branches', { token: tokens.adminA, body: { name: 'ZZ6 Mumbai', code: 'MUM-A2' } });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'duplicate_name');
  });
});

// ── T4: validation ───────────────────────────────────────────────────────────
describe('T4 validation: geofence cap, lat/lng pairing, cross-tenant manager', () => {
  it('geofence > 5km → 400', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA, body: { name: 'ZZ6 BigFence', code: 'BIGF-A', geofence_radius_m: 9000 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('geofence exactly 5km → ok', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA, body: { name: 'ZZ6 MaxFence', code: 'MAXF-A', geofence_radius_m: 5000 },
    });
    assert.equal(r.status, 201);
  });
  it('geofence below the 10m floor (5) → 400 (Day-51 T5 reconcile)', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA, body: { name: 'ZZ6 TinyFence', code: 'TINY-A', geofence_radius_m: 5 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('PATCH geofence > 5km → 400 (Day-51 T5 reconcile — only POST was covered)', async () => {
    const made = await api('POST', '/v1/branches', {
      token: tokens.adminA, body: { name: 'ZZ6 PatchFence', code: 'PATF-A' },
    });
    assert.equal(made.status, 201, JSON.stringify(made.json));
    const r = await api('PATCH', `/v1/branches/${made.json.branch.id}`, {
      token: tokens.adminA, body: { name: 'ZZ6 PatchFence', geofence_radius_m: 9000 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('latitude without longitude → 400', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA, body: { name: 'ZZ6 HalfGeo', code: 'HALF-A', latitude: 19.07 },
    });
    assert.equal(r.status, 400);
  });
  it('manager from another tenant → 400 invalid_manager', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA, body: { name: 'ZZ6 BadMgr', code: 'BADM-A', manager_user_id: ids.adminB },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_manager');
  });
  it('missing code → 400 invalid_body (branch code is mandatory)', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA, body: { name: 'ZZ6 NoCode' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
});

// ── T5: employee count + deactivate guard ────────────────────────────────────
describe('T5 employee_count + deactivate guard', () => {
  let bId;
  it('create a branch and assign an active user to it', async () => {
    const r = await api('POST', '/v1/branches', { token: tokens.adminA, body: { name: 'ZZ6 Staffed', code: 'STAF-A' } });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    bId = r.json.branch.id;
    // The create txn COMMITs on the response's 'finish' (tenantContext.settle) — a direct DB
    // write referencing the new row can race that commit (users_branch_id_fkey). Poll first.
    let seen = false;
    for (let i = 0; i < 30 && !seen; i++) {
      seen = (await adminPool.query('SELECT 1 FROM anvatrix.branches WHERE id = $1', [bId])).rows.length > 0;
      if (!seen) await new Promise((res) => setTimeout(res, 100));
    }
    assert.ok(seen, 'created branch became visible');
    await adminPool.query('UPDATE anvatrix.users SET branch_id = $1 WHERE id = $2', [bId, ids.empA]);
  });
  it('employee_count reflects the assignment', async () => {
    const r = await api('GET', `/v1/branches/${bId}`, { token: tokens.adminA });
    assert.equal(r.json.branch.employee_count, 1);
    assert.ok(r.json.employees.some((e) => e.id === ids.empA), 'employee surfaced in detail');
  });
  it('deactivate is BLOCKED while a user is assigned (409 branch_has_users)', async () => {
    const r = await api('DELETE', `/v1/branches/${bId}`, { token: tokens.adminA });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'branch_has_users');
    assert.equal(r.json.count, 1);
  });
  it('PATCH {is_active:false} is ALSO guarded (not just DELETE) → 409', async () => {
    const r = await api('PATCH', `/v1/branches/${bId}`, {
      token: tokens.adminA,
      body: { is_active: false },
    });
    assert.equal(r.status, 409, JSON.stringify(r.json));
    assert.equal(r.json.error, 'branch_has_users');
  });
  it('after reassigning the user away, deactivate succeeds', async () => {
    await adminPool.query('UPDATE anvatrix.users SET branch_id = NULL WHERE id = $1', [ids.empA]);
    const r = await api('DELETE', `/v1/branches/${bId}`, { token: tokens.adminA });
    assert.equal(r.status, 200);
  });
  it('reactivation via PATCH {is_active:true} is allowed (never guarded)', async () => {
    const r = await api('PATCH', `/v1/branches/${bId}`, {
      token: tokens.adminA,
      body: { is_active: true },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.branch.is_active, true);
  });
});

// ── T6: users list (manager-picker source) ───────────────────────────────────
describe('T6 GET /v1/users: lists + filters; agent forbidden', () => {
  it('admin lists tenant users (no secrets leaked)', async () => {
    const r = await api('GET', '/v1/users', { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.ok(r.json.data.length >= 4);
    const u = r.json.data[0];
    assert.ok(!('password_hash' in u) && !('totp_secret' in u), 'no sensitive columns');
  });
  it('filters by role', async () => {
    const r = await api('GET', '/v1/users?role=admin', { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.ok(r.json.data.every((u) => u.role === 'admin'));
  });
  it('agent (role=user) → 403', async () => {
    assert.equal((await api('GET', '/v1/users', { token: tokens.agentA })).status, 403);
  });
});

// ── T7: branch code (upper-cased, unique per tenant) ──────────────────────────
// (Requires the Sprint-6 `branches.code` migration — run `npm run migrate`.)
describe('T7 branch code: upper-cased + unique per tenant', () => {
  it('create with a lower-case code → stored UPPER-cased', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA,
      body: { name: 'ZZ6 Coded', code: 'blr-hq' },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.branch.code, 'BLR-HQ');
  });
  it('duplicate code within the tenant → 409 duplicate_code', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminA,
      body: { name: 'ZZ6 Coded Two', code: 'BLR-HQ' },
    });
    assert.equal(r.status, 409, JSON.stringify(r.json));
    assert.equal(r.json.error, 'duplicate_code');
  });
  it('another tenant can reuse the same code (unique is per-tenant)', async () => {
    const r = await api('POST', '/v1/branches', {
      token: tokens.adminB,
      body: { name: 'ZZ6 B Coded', code: 'BLR-HQ' },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
  });
});

// ── T8: geocode proxy (auth + short-query guards; no live Google call) ────────
describe('T8 geocode proxy guards', () => {
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/geocode?q=mumbai')).status, 401);
  });
  it('too-short query → 200 empty list (no key / Google call needed)', async () => {
    const r = await api('GET', '/v1/geocode?q=ab', { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(r.json.results, []);
  });
});
