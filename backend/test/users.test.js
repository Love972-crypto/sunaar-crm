// ============================================================================
// Sprint 6 / Day 27 — User management integration tests (§7.1/§7.13).
// ============================================================================
// Drives the REAL Express app over HTTP, so every request flows the true chain:
// authRequired → tenantContext (RLS) → requireRole (RBAC) → handler.
//
// Safe-by-construction against live Neon: creates ONLY rows under the disjoint
// `zz7test-` prefix and tears them down FK-safe. `node --test` runs files in
// PARALLEL, so this prefix must NOT overlap zztest-/zz2test-/zz6test-.
//
// Covers:
//   T1  list       — GET /v1/users returns branch_name + is_email_verified; agent → 403
//   T2  detail     — GET /v1/users/:id (+branch_name); bad uuid 400; cross-tenant 404; agent 403
//   T3  edit       — PATCH rename / assign branch / super_admin grants admin / deactivate
//   T4  guards     — admin≠grant-admin, admin≠touch-owner, self-role, self-deactivate,
//                    invalid branch, duplicate mobile, agent/bm → 403
//   T5  resend     — unverified → ok(+link when SMTP off); already-verified → 409; agent → 403
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken, signDeviceSyncToken } = require('../src/middleware/auth');

const PREFIX = 'zz7test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {
  tenantA: null, tenantB: null, branchA: null,
  superA: null, superA2: null, adminA: null, bmA: null, agentA: null,
  targetA: null, pendingA: null, verifiedA: null, inactiveA: null, sessionA: null, adminB: null,
};
const tokens = {};
let server;
let BASE;
let mobileReliabilityReady = false;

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

// tenantContext COMMITs the request txn on the response 'finish' event — i.e. AFTER the
// client receives the 2xx. A direct adminPool read issued right after an awaited HTTP
// mutation can therefore run BEFORE the COMMIT lands and miss the just-written change.
// This polls until the expected row is visible WITHOUT a fixed sleep (returns as soon as
// fn() is truthy). Pure test-side timing fix — the app is correct; no real client re-reads
// the DB this fast. Mirrors the slaSweeper.test.js helper (commit-race).
async function eventually(fn, { tries = 40, gapMs = 25 } = {}) {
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
  await adminPool.query(`DELETE FROM anvatrix.refresh_tokens WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.email_verification_tokens WHERE ${inZz}`, like);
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
  const mobileTables = (await adminPool.query(
    `SELECT to_regclass('anvatrix.mobile_device_credentials') AS credentials,
            to_regclass('anvatrix.mobile_pipeline_health') AS health`
  )).rows[0];
  mobileReliabilityReady = mobileTables.credentials != null && mobileTables.health != null;
  await sweep();

  ids.tenantA = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_A, 'ZZ7 Tenant A', `${SLUG_A}@zz7test.invalid`]
  )).rows[0].id;
  ids.tenantB = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_B, 'ZZ7 Tenant B', `${SLUG_B}@zz7test.invalid`]
  )).rows[0].id;

  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, 'ZZ7 HQ', 'ZZ7HQ']
  )).rows[0].id;

  const mkUser = async (tenantId, role, label, mobile, verified = false) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id`,
      [tenantId, role, label, mobile, `${PREFIX}${RUN}-${label}@zz7test.invalid`, FAKE_HASH, verified]
    )).rows[0].id;

  ids.superA = await mkUser(ids.tenantA, 'super_admin', 'superA', '9700000001', true);
  ids.superA2 = await mkUser(ids.tenantA, 'super_admin', 'superA2', '9700000009', true);
  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA', '9700000002', true);
  ids.bmA = await mkUser(ids.tenantA, 'manager', 'bmA', '9700000003', true);
  ids.agentA = await mkUser(ids.tenantA, 'user', 'agentA', '9700000004', true);
  ids.targetA = await mkUser(ids.tenantA, 'user', 'targetA', '9700000005', true);
  ids.pendingA = await mkUser(ids.tenantA, 'user', 'pendingA', '9700000006', false);
  ids.verifiedA = await mkUser(ids.tenantA, 'user', 'verifiedA', '9700000007', true);
  ids.inactiveA = await mkUser(ids.tenantA, 'user', 'inactiveA', '9700000011', true);
  ids.sessionA = await mkUser(ids.tenantA, 'user', 'sessionA', '9700000010', true);
  ids.adminB = await mkUser(ids.tenantB, 'admin', 'adminB', '9700000008', true);

  await adminPool.query(
    `UPDATE anvatrix.users
        SET emp_code = CASE WHEN id = $1 THEN $3 ELSE $4 END,
            is_active = CASE WHEN id = $2 THEN FALSE ELSE is_active END
      WHERE id IN ($1, $2)`,
    [ids.pendingA, ids.inactiveA, `EMP-PENDING-${RUN}`, `EMP-INACTIVE-${RUN}`]
  );

  tokens.superA = mintToken({ id: ids.superA, tenantId: ids.tenantA, role: 'super_admin', name: 'superA', email: 's@x' });
  tokens.superA2 = mintToken({ id: ids.superA2, tenantId: ids.tenantA, role: 'super_admin', name: 'superA2', email: 's2@x' });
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

// ── T1: list ─────────────────────────────────────────────────────────────────
describe('T1 GET /v1/users: lists with branch_name + verified flag', () => {
  it('admin lists tenant users (no secrets; carries new fields)', async () => {
    const r = await api('GET', '/v1/users', { token: tokens.adminA });
    assert.equal(r.status, 200);
    assert.ok(Array.isArray(r.json.data) && r.json.data.length >= 8);
    const u = r.json.data[0];
    assert.ok(!('password_hash' in u) && !('token_version' in u), 'no sensitive columns');
    assert.ok('branch_name' in u, 'branch_name joined');
    assert.ok('is_email_verified' in u, 'verified flag present');
  });
  it('agent (role=user) → 403', async () => {
    assert.equal((await api('GET', '/v1/users', { token: tokens.agentA })).status, 403);
  });
  it('search includes employee code', async () => {
    const r = await api('GET', `/v1/users?search=${encodeURIComponent(`EMP-PENDING-${RUN}`)}`, {
      token: tokens.adminA,
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.total, 1);
    assert.deepEqual(r.json.data.map((user) => user.id), [ids.pendingA]);
  });
  it('per-column identity funnels narrow one atomic column each (16-Jul-2026)', async () => {
    // emp_code is a case-insensitive contains-match on ONLY the code column.
    const byCode = await api(
      'GET',
      `/v1/users?emp_code=${encodeURIComponent(`emp-pending-${RUN}`)}`,
      { token: tokens.adminA }
    );
    assert.equal(byCode.status, 200, JSON.stringify(byCode.json));
    assert.deepEqual(byCode.json.data.map((user) => user.id), [ids.pendingA]);

    const byName = await api('GET', '/v1/users?name=verifiedA', { token: tokens.adminA });
    assert.equal(byName.status, 200, JSON.stringify(byName.json));
    assert.deepEqual(byName.json.data.map((user) => user.id), [ids.verifiedA]);

    const byEmail = await api(
      'GET',
      `/v1/users?email=${encodeURIComponent(`${RUN}-targetA@`)}`,
      { token: tokens.adminA }
    );
    assert.equal(byEmail.status, 200, JSON.stringify(byEmail.json));
    assert.deepEqual(byEmail.json.data.map((user) => user.id), [ids.targetA]);

    const byMobile = await api('GET', '/v1/users?mobile=9700000007', { token: tokens.adminA });
    assert.equal(byMobile.status, 200, JSON.stringify(byMobile.json));
    assert.deepEqual(byMobile.json.data.map((user) => user.id), [ids.verifiedA]);

    // Column predicates AND together — a matching code plus a non-matching
    // email yields the honest zero-result envelope, never a widened set.
    const combo = await api(
      'GET',
      `/v1/users?emp_code=${encodeURIComponent(`EMP-PENDING-${RUN}`)}&email=no-such-user`,
      { token: tokens.adminA }
    );
    assert.equal(combo.status, 200, JSON.stringify(combo.json));
    assert.equal(combo.json.total, 0);
    assert.deepEqual(combo.json.data, []);
  });
  it('status applies honest active, pending and inactive scopes before exact paging/count', async () => {
    const active = await api(
      'GET',
      '/v1/users?role=user&status=active&exclude_owner=true&page=2&limit=1',
      { token: tokens.adminA }
    );
    assert.equal(active.status, 200, JSON.stringify(active.json));
    assert.equal(active.json.page, 2);
    assert.equal(active.json.limit, 1);
    assert.ok(active.json.total > 1);
    assert.equal(active.json.data.length, 1);
    assert.ok(active.json.data.every((user) => user.is_active && user.is_email_verified));

    const pending = await api('GET', '/v1/users?role=user&status=pending', {
      token: tokens.adminA,
    });
    assert.equal(pending.status, 200, JSON.stringify(pending.json));
    assert.equal(pending.json.total, 1);
    assert.deepEqual(pending.json.data.map((user) => user.id), [ids.pendingA]);

    const inactive = await api('GET', '/v1/users?role=user&status=inactive', {
      token: tokens.adminA,
    });
    assert.equal(inactive.status, 200, JSON.stringify(inactive.json));
    assert.equal(inactive.json.total, 1);
    assert.deepEqual(inactive.json.data.map((user) => user.id), [ids.inactiveA]);
  });
  it('rejects an unknown three-state status', async () => {
    const r = await api('GET', '/v1/users?status=disabled', { token: tokens.adminA });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_query');
  });
});

// ── T2: detail ─────────────────────────────────────────────────────────────────
describe('T2 GET /v1/users/:id', () => {
  it('admin gets a user (+ null branch_name)', async () => {
    const r = await api('GET', `/v1/users/${ids.targetA}`, { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.id, ids.targetA);
    assert.equal(r.json.user.branch_name, null, 'no branch assigned yet');
    assert.equal(typeof r.json.user.is_email_verified, 'boolean');
  });
  it('malformed id → 400 invalid_id (not a 500 from ::uuid)', async () => {
    const r = await api('GET', '/v1/users/not-a-uuid', { token: tokens.adminA });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });
  it('cross-tenant read → 404', async () => {
    const r = await api('GET', `/v1/users/${ids.targetA}`, { token: tokens.adminB });
    assert.equal(r.status, 404);
  });
  it('agent → 403', async () => {
    assert.equal((await api('GET', `/v1/users/${ids.targetA}`, { token: tokens.agentA })).status, 403);
  });
});

// ── T3: edit (happy paths) ─────────────────────────────────────────────────────
describe('T3 PATCH /v1/users/:id edits', () => {
  it('admin renames a user', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.adminA, body: { name: 'Target Renamed' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.name, 'Target Renamed');
  });
  it('admin assigns a branch (branch_name resolves)', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.adminA, body: { branch_id: ids.branchA },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.branch_id, ids.branchA);
    assert.equal(r.json.user.branch_name, 'ZZ7 HQ');
  });
  it('admin toggles is_crm_user + deactivates a user', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.adminA, body: { is_crm_user: true, is_active: false },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.is_crm_user, true);
    assert.equal(r.json.user.is_active, false);
    assert.equal(r.json.warnings.outstanding_assets.code, 'outstanding_return_required_assets');
    assert.equal(Number.isInteger(r.json.warnings.outstanding_assets.count), true);
    assert.equal(r.json.warnings.outstanding_assets.blocking, false);
    assert.equal(typeof r.json.warnings.outstanding_assets.check_completed, 'boolean');
    // reactivate for later tests
    await api('PATCH', `/v1/users/${ids.targetA}`, { token: tokens.adminA, body: { is_active: true } });
  });
  it('super_admin can GRANT the admin role', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.superA, body: { role: 'admin' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.role, 'admin');
    // revert
    await api('PATCH', `/v1/users/${ids.targetA}`, { token: tokens.superA, body: { role: 'user' } });
  });
  it('empty body → 400 empty_update', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, { token: tokens.adminA, body: {} });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'empty_update');
  });
});

// ── T4: RBAC + integrity guards ─────────────────────────────────────────────────
describe('T4 PATCH guards', () => {
  it('admin CANNOT grant the admin role → 403 forbidden_role', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.adminA, body: { role: 'admin' },
    });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'forbidden_role');
  });
  it('admin CANNOT modify a super_admin → 403 forbidden_target', async () => {
    const r = await api('PATCH', `/v1/users/${ids.superA}`, {
      token: tokens.adminA, body: { name: 'hijack' },
    });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'forbidden_target');
  });
  it('you cannot change your OWN role → 403 cannot_change_own_role', async () => {
    const r = await api('PATCH', `/v1/users/${ids.adminA}`, {
      token: tokens.adminA, body: { role: 'user' },
    });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'cannot_change_own_role');
  });
  it('you cannot deactivate YOURSELF → 403 cannot_deactivate_self', async () => {
    const r = await api('PATCH', `/v1/users/${ids.adminA}`, {
      token: tokens.adminA, body: { is_active: false },
    });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'cannot_deactivate_self');
  });
  it('an invalid / cross-tenant branch → 400 invalid_branch', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.adminA, body: { branch_id: '00000000-0000-0000-0000-000000000000' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_branch');
  });
  it('duplicate mobile within the tenant → 409 duplicate', async () => {
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.adminA, body: { mobile: '9700000002' }, // adminA's mobile
    });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'duplicate');
    assert.equal(r.json.field, 'mobile');
  });
  it('manager + agent CANNOT edit → 403', async () => {
    assert.equal((await api('PATCH', `/v1/users/${ids.targetA}`, { token: tokens.bmA, body: { name: 'x' } })).status, 403);
    assert.equal((await api('PATCH', `/v1/users/${ids.targetA}`, { token: tokens.agentA, body: { name: 'x' } })).status, 403);
  });
  it('malformed id → 400 invalid_id', async () => {
    const r = await api('PATCH', '/v1/users/nope', { token: tokens.adminA, body: { name: 'x' } });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });
  it('a super_admin CAN demote ANOTHER super_admin (owner not orphaned)', async () => {
    // The dedicated "last super_admin" guard was removed on the basis that only
    // another super_admin can demote one, always leaving >=1 active owner. Lock it in.
    const r = await api('PATCH', `/v1/users/${ids.superA2}`, {
      token: tokens.superA, body: { role: 'user' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.role, 'user');
    const owners = await adminPool.query(
      `SELECT COUNT(*)::int AS n FROM anvatrix.users
        WHERE tenant_id = $1 AND role = 'super_admin' AND is_active`,
      [ids.tenantA]
    );
    assert.ok(owners.rows[0].n >= 1, 'tenant keeps at least one active super_admin');
  });
});

// ── T5: resend-invite ───────────────────────────────────────────────────────────
describe('T5 POST /v1/users/:id/resend-invite', () => {
  it('unverified user → ok (link returned when SMTP is off in tests)', async () => {
    const r = await api('POST', `/v1/users/${ids.pendingA}/resend-invite`, { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.ok, true);
    // SMTP is not configured under test → emailed:false + a usable link.
    if (!r.json.emailed) assert.match(r.json.verification_link || '', /\/auth\/verify\?token=/);
  });
  it('already-verified user → 409 already_verified', async () => {
    const r = await api('POST', `/v1/users/${ids.verifiedA}/resend-invite`, { token: tokens.adminA });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'already_verified');
  });
  it('agent → 403', async () => {
    assert.equal((await api('POST', `/v1/users/${ids.pendingA}/resend-invite`, { token: tokens.agentA })).status, 403);
  });
  it('malformed id → 400 invalid_id', async () => {
    const r = await api('POST', '/v1/users/xyz/resend-invite', { token: tokens.adminA });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });
});

// ── T6: session termination on deactivate / role change ───────────────────────
describe('T6 PATCH ends sessions (revoke refresh tokens + bump token_version)', () => {
  it('deactivating a user revokes their live refresh tokens', async () => {
    await adminPool.query(
      `INSERT INTO anvatrix.refresh_tokens (tenant_id, user_id, user_type, token_hash, expires_at)
       VALUES ($1, $2, 'tenant', $3, now() + interval '30 days')`,
      [ids.tenantA, ids.sessionA, `zz7-rt-${RUN}-sess`]
    );
    const r = await api('PATCH', `/v1/users/${ids.sessionA}`, {
      token: tokens.adminA, body: { is_active: false },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    // Poll past tenantContext's deferred COMMIT instead of racing it (see eventually()).
    const row = await eventually(async () => {
      const t = await adminPool.query(
        `SELECT revoked_at, revoked_reason FROM anvatrix.refresh_tokens WHERE user_id = $1`,
        [ids.sessionA]
      );
      return t.rows[0] && t.rows[0].revoked_at !== null ? t.rows[0] : null;
    });
    assert.ok(row, 'refresh token revoked on deactivate');
    assert.equal(row.revoked_reason, 'user_deactivated');
  });
  it('a role change bumps token_version (forces stale JWTs to re-auth)', async () => {
    const beforeV = (await adminPool.query(
      `SELECT token_version FROM anvatrix.users WHERE id = $1`, [ids.targetA])).rows[0].token_version;
    const r = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.superA, body: { role: 'manager' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    // Poll until the token_version bump lands (deferred COMMIT — see eventually()).
    const afterRow = await eventually(async () => {
      const a = await adminPool.query(
        `SELECT token_version FROM anvatrix.users WHERE id = $1`, [ids.targetA]);
      return a.rows[0] && a.rows[0].token_version === beforeV + 1 ? a.rows[0] : null;
    });
    assert.ok(afterRow, 'token_version bumped after role change');
    assert.equal(afterRow.token_version, beforeV + 1);
    await api('PATCH', `/v1/users/${ids.targetA}`,
      { token: tokens.superA, body: { role: 'user' } }); // revert
  });

  it('removing CRM access ends sessions and revokes the installation credential', async (t) => {
    await adminPool.query(
      `UPDATE anvatrix.users SET is_crm_user=TRUE, is_active=TRUE WHERE id=$1`,
      [ids.targetA]
    );
    const beforeV = Number((await adminPool.query(
      `SELECT token_version FROM anvatrix.users WHERE id=$1`,
      [ids.targetA]
    )).rows[0].token_version);
    const refreshHash = `zz7-rt-${RUN}-crm-remove`;
    await adminPool.query(
      `INSERT INTO anvatrix.refresh_tokens
         (tenant_id, user_id, user_type, token_hash, expires_at)
       VALUES ($1,$2,'tenant',$3,now() + interval '30 days')`,
      [ids.tenantA, ids.targetA, refreshHash]
    );
    const deviceInstallId = `zz7-crm-${RUN}`;
    let deviceToken = null;
    if (mobileReliabilityReady) {
      await adminPool.query(
        `INSERT INTO anvatrix.mobile_device_credentials
           (tenant_id,user_id,device_install_id,credential_hash,token_version,
            capabilities,status,expires_at)
         VALUES ($1,$2,$3,$4,$5,ARRAY['call_metadata','recording_upload']::text[],
                 'active',now() + interval '30 days')`,
        [ids.tenantA, ids.targetA, deviceInstallId, 'a'.repeat(64), beforeV]
      );
      await adminPool.query(
        `INSERT INTO anvatrix.mobile_pipeline_health
           (tenant_id,user_id,device_install_id,pipeline,status_code,
            alert_state,degraded_since,heartbeat_at)
         VALUES ($1,$2,$3,'call_metadata','network_unavailable',
                 'degraded',now() - interval '25 hours',now() - interval '25 hours')`,
        [ids.tenantA, ids.targetA, deviceInstallId]
      );
      deviceToken = signDeviceSyncToken({
        id: ids.targetA,
        tenant_id: ids.tenantA,
        branch_id: null,
        role: 'user',
        token_version: beforeV,
      }, { deviceInstallId });
    }

    const response = await api('PATCH', `/v1/users/${ids.targetA}`, {
      token: tokens.adminA,
      body: { is_crm_user: false },
    });
    assert.equal(response.status, 200, JSON.stringify(response.json));
    assert.equal(response.json.user.is_crm_user, false);

    const user = await eventually(async () => {
      const row = (await adminPool.query(
        `SELECT is_crm_user, token_version FROM anvatrix.users WHERE id=$1`,
        [ids.targetA]
      )).rows[0];
      return row && row.is_crm_user === false && Number(row.token_version) === beforeV + 1
        ? row
        : null;
    });
    assert.ok(user, 'CRM removal bumps token_version in the same committed update');

    const refresh = (await adminPool.query(
      `SELECT revoked_at, revoked_reason FROM anvatrix.refresh_tokens WHERE token_hash=$1`,
      [refreshHash]
    )).rows[0];
    assert.ok(refresh.revoked_at, 'live refresh token is revoked');
    assert.equal(refresh.revoked_reason, 'crm_access_removed');

    if (!mobileReliabilityReady) {
      t.diagnostic('mobile reliability migration not applied; credential assertion deferred');
      return;
    }
    const credential = (await adminPool.query(
      `SELECT status, revoke_reason, revoked_at,
              previous_credential_hash, previous_valid_until
         FROM anvatrix.mobile_device_credentials
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3`,
      [ids.tenantA, ids.targetA, deviceInstallId]
    )).rows[0];
    assert.equal(credential.status, 'revoked');
    assert.equal(credential.revoke_reason, 'crm_access_removed');
    assert.ok(credential.revoked_at);
    assert.equal(credential.previous_credential_hash, null);
    assert.equal(credential.previous_valid_until, null);
    const health = (await adminPool.query(
      `SELECT status_code FROM anvatrix.mobile_pipeline_health
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
          AND pipeline='call_metadata'`,
      [ids.tenantA, ids.targetA, deviceInstallId]
    )).rows[0];
    assert.equal(
      health.status_code,
      'paused',
      'policy removal is alert-suppressed rather than reported as an outage',
    );
    const stalePurposeToken = await api(
      'GET',
      '/v1/calls/00000000-0000-4000-8000-000000000001/recording/status',
      { token: deviceToken }
    );
    assert.equal(stalePurposeToken.status, 401, JSON.stringify(stalePurposeToken.json));
    assert.equal(stalePurposeToken.json.error, 'token_revoked');
  });
});
