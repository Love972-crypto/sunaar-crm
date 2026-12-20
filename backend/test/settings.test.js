// ============================================================================
// Sprint 6 / Day 28 — Workspace + profile settings integration tests (§7.8).
// ============================================================================
// Drives the REAL Express app over HTTP: authRequired → tenantContext → (requireRole)
// → handler. Safe against live Neon — only `zz8test-` rows; FK-safe teardown. Prefix
// must NOT overlap zztest-/zz2test-/zz6test-/zz7test- (node --test runs files parallel).
//
// Covers:
//   T1 GET  /v1/settings  — any member reads (name/industry/plan/tz/working_days); 401 no-token
//   T2 PATCH /v1/settings — admin edits name+tz+working_days (deduped/sorted); agent 403; empty 400
//   T3 PATCH /auth/me     — a user edits OWN name/mobile; duplicate mobile → 409

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { pushAllowed } = require('../src/services/notifyPrefs');

const PREFIX = 'zz8test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenantA: null, superA: null, adminA: null, agentA: null };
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
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mintToken(u) {
  return signAccessToken({
    id: u.id, tenant_id: u.tenantId, branch_id: null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

// tenantContext COMMITs the request txn on the response 'finish' event — AFTER the PUT
// returns. A pushAllowed()/adminPool read issued immediately after can beat the COMMIT and
// see the pre-write prefs. Poll until the expected state is visible (no fixed sleep).
// (commit-race; mirrors slaSweeper.test.js.)
async function eventually(fn, { tries = 40, gapMs = 25 } = {}) {
  for (let i = 0; i < tries; i += 1) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    await new Promise((r) => setTimeout(r, gapMs)); // eslint-disable-line no-await-in-loop
  }
  return null;
}

// Poll pushAllowed() until it equals `expected` (rides out the deferred COMMIT above).
async function expectPush(userId, eventType, expected) {
  const hit = await eventually(async () => {
    const v = await pushAllowed(adminPool, ids.tenantA, userId, eventType);
    return v === expected ? { v } : null;
  });
  return hit !== null;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.notification_preferences WHERE ${inZz}`, like);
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
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry)
     VALUES ($1,$2,$3,$4) RETURNING id`,
    [SLUG_A, 'ZZ8 Tenant A', `${SLUG_A}@zz8test.invalid`, 'real_estate']
  )).rows[0].id;

  const mkUser = async (role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
       VALUES ($1,$2,$3,$4,$5,$6,TRUE) RETURNING id`,
      [ids.tenantA, role, label, mobile, `${PREFIX}${RUN}-${label}@zz8test.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.superA = await mkUser('super_admin', 'superA', '9800000001');
  ids.adminA = await mkUser('admin', 'adminA', '9800000002');
  ids.agentA = await mkUser('user', 'agentA', '9800000003');

  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.agentA = mintToken({ id: ids.agentA, tenantId: ids.tenantA, role: 'user', name: 'agentA', email: 'ag@x' });
  tokens.superA = mintToken({ id: ids.superA, tenantId: ids.tenantA, role: 'super_admin', name: 'superA', email: 's@x' });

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

// ── T1: read ─────────────────────────────────────────────────────────────────
describe('T1 GET /v1/settings', () => {
  it('admin reads workspace settings (with defaults)', async () => {
    const r = await api('GET', '/v1/settings', { token: tokens.adminA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.tenant.name, 'ZZ8 Tenant A');
    assert.equal(r.json.tenant.industry, 'real_estate');
    assert.equal(r.json.tenant.plan, 'free'); // column default
    assert.equal(r.json.tenant.timezone, 'Asia/Kolkata'); // settings default
    assert.deepEqual(r.json.tenant.working_days, [1, 2, 3, 4, 5, 6]); // default
    assert.equal(r.json.tenant.recording_disclosure_required, false);
    assert.equal(r.json.tenant.recording_disclosure_configured, false);
    assert.equal(typeof r.json.tenant.recording_disclosure_default_text, 'string');
    assert.equal(r.json.tenant.recording_disclosure.min_recording_duration_ms, 3000);
  });
  it('a plain member can also READ settings', async () => {
    assert.equal((await api('GET', '/v1/settings', { token: tokens.agentA })).status, 200);
  });
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/settings')).status, 401);
  });
});

// ── T2: write ──────────────────────────────────────────────────────────────────
describe('T2 PATCH /v1/settings', () => {
  it('admin updates name + timezone + working_days (deduped + sorted)', async () => {
    const r = await api('PATCH', '/v1/settings', {
      token: tokens.adminA,
      body: { name: 'ZZ8 Renamed', timezone: 'Asia/Dubai', working_days: [5, 1, 1, 3] },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.tenant.name, 'ZZ8 Renamed');
    assert.equal(r.json.tenant.timezone, 'Asia/Dubai');
    assert.deepEqual(r.json.tenant.working_days, [1, 3, 5], 'deduped + sorted');
    // persisted
    const g = await api('GET', '/v1/settings', { token: tokens.adminA });
    assert.equal(g.json.tenant.name, 'ZZ8 Renamed');
    assert.deepEqual(g.json.tenant.working_days, [1, 3, 5]);
  });
  it('industry/plan are NOT writable (strict schema rejects them)', async () => {
    const r = await api('PATCH', '/v1/settings', {
      token: tokens.adminA, body: { industry: 'jewellery' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('empty body → 400 empty_update', async () => {
    const r = await api('PATCH', '/v1/settings', { token: tokens.adminA, body: {} });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'empty_update');
  });
  it('empty working_days → 400 (a workspace needs ≥1 working day)', async () => {
    const r = await api('PATCH', '/v1/settings', {
      token: tokens.adminA, body: { working_days: [] },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('a plain member CANNOT write → 403', async () => {
    const r = await api('PATCH', '/v1/settings', {
      token: tokens.agentA, body: { name: 'nope' },
    });
    assert.equal(r.status, 403);
  });
  it('admin saves recording disclosure settings and regulated industries stay required', async () => {
    const original = await adminPool.query(
      `SELECT industry, settings FROM anvatrix.tenants WHERE id = $1`,
      [ids.tenantA]
    );
    try {
      const r = await api('PATCH', '/v1/settings', {
        token: tokens.adminA,
        body: {
          recording_disclosure_required: true,
          recording_disclosure_preamble:
            'This call may be recorded for quality and record keeping.',
        },
      });
      assert.equal(r.status, 200, JSON.stringify(r.json));
      assert.equal(r.json.tenant.recording_disclosure_required, true);
      assert.equal(r.json.tenant.recording_disclosure_configured, true);
      assert.equal(
        r.json.tenant.recording_disclosure.preamble,
        'This call may be recorded for quality and record keeping.'
      );

      await adminPool.query(
        `UPDATE anvatrix.tenants
            SET industry = 'insurance',
                settings = settings || $2::jsonb
          WHERE id = $1`,
        [
          ids.tenantA,
          JSON.stringify({
            recording_disclosure_required: false,
            recording_disclosure_preamble: null,
          }),
        ]
      );
      const required = await api('GET', '/v1/settings', { token: tokens.adminA });
      assert.equal(required.status, 200, JSON.stringify(required.json));
      assert.equal(required.json.tenant.recording_disclosure_required, true);
      assert.equal(required.json.tenant.recording_disclosure_configured, false);
    } finally {
      await adminPool.query(
        `UPDATE anvatrix.tenants SET industry = $2, settings = $3 WHERE id = $1`,
        [ids.tenantA, original.rows[0].industry, original.rows[0].settings]
      );
    }
  });
  it('office_sim_filtering_enabled: default ON for a normal tenant; admin toggles + resets', async () => {
    // No setting yet → industry default. real_estate is NOT regulated → ON.
    const g0 = await api('GET', '/v1/settings', { token: tokens.adminA });
    assert.equal(g0.json.tenant.office_sim_filtering_enabled, true);
    assert.equal(g0.json.tenant.office_sim_regulated, false);
    // Admin turns it OFF (explicit choice wins).
    const off = await api('PATCH', '/v1/settings', {
      token: tokens.adminA, body: { office_sim_filtering_enabled: false },
    });
    assert.equal(off.status, 200, JSON.stringify(off.json));
    assert.equal(off.json.tenant.office_sim_filtering_enabled, false);
    // null → reset to the industry default (ON for a normal tenant).
    const reset = await api('PATCH', '/v1/settings', {
      token: tokens.adminA, body: { office_sim_filtering_enabled: null },
    });
    assert.equal(reset.status, 200, JSON.stringify(reset.json));
    assert.equal(reset.json.tenant.office_sim_filtering_enabled, true);
  });
  it('a plain member CANNOT toggle office-sim filtering → 403', async () => {
    const r = await api('PATCH', '/v1/settings', {
      token: tokens.agentA, body: { office_sim_filtering_enabled: false },
    });
    assert.equal(r.status, 403);
  });
  // Owner menu preference — hide the HR module from the super_admin's own navigation.
  it('hr_hidden_for_owner: default OFF; only the owner toggles it; admin/member 403', async () => {
    const g0 = await api('GET', '/v1/settings', { token: tokens.adminA });
    assert.equal(g0.json.tenant.hr_hidden_for_owner, false, 'default keeps HR visible');

    for (const token of [tokens.adminA, tokens.agentA]) {
      const denied = await api('PATCH', '/v1/settings', { token, body: { hr_hidden_for_owner: true } });
      assert.equal(denied.status, 403);
    }
    const still = await api('GET', '/v1/settings', { token: tokens.superA });
    assert.equal(still.json.tenant.hr_hidden_for_owner, false, 'a refused write changes nothing');

    const on = await api('PATCH', '/v1/settings', { token: tokens.superA, body: { hr_hidden_for_owner: true } });
    assert.equal(on.status, 200, JSON.stringify(on.json));
    assert.equal(on.json.tenant.hr_hidden_for_owner, true);
    // Every member reads the flag (the app needs it), and other settings are untouched.
    const seen = await api('GET', '/v1/settings', { token: tokens.agentA });
    assert.equal(seen.json.tenant.hr_hidden_for_owner, true);
    assert.equal(seen.json.tenant.office_sim_filtering_enabled, g0.json.tenant.office_sim_filtering_enabled);

    const bad = await api('PATCH', '/v1/settings', { token: tokens.superA, body: { hr_hidden_for_owner: null } });
    assert.equal(bad.status, 400, 'null is not a valid value');

    const off = await api('PATCH', '/v1/settings', { token: tokens.superA, body: { hr_hidden_for_owner: false } });
    assert.equal(off.status, 200, JSON.stringify(off.json));
    assert.equal(off.json.tenant.hr_hidden_for_owner, false);
  });
  // Day 142 (DPDP §13.3) — the published Grievance Officer surfaces in GET and is admin-editable
  // (email lowercased); a plain member cannot edit it.
  it('grievance officer: null until set, admin edits (email lowercased), member 403', async () => {
    const g0 = await api('GET', '/v1/settings', { token: tokens.adminA });
    assert.equal(g0.json.tenant.grievance_officer_name, null, 'seeded tenant has no officer yet');
    assert.equal(g0.json.tenant.grievance_officer_email, null);

    const denied = await api('PATCH', '/v1/settings', {
      token: tokens.agentA, body: { grievance_officer_name: 'nope', grievance_officer_email: 'a@b.com' },
    });
    assert.equal(denied.status, 403);

    const set = await api('PATCH', '/v1/settings', {
      token: tokens.adminA,
      body: { grievance_officer_name: 'Priya Sharma', grievance_officer_email: 'Priya.Sharma@Example.COM' },
    });
    assert.equal(set.status, 200, JSON.stringify(set.json));
    assert.equal(set.json.tenant.grievance_officer_name, 'Priya Sharma');
    assert.equal(set.json.tenant.grievance_officer_email, 'priya.sharma@example.com', 'email lowercased');

    const g1 = await api('GET', '/v1/settings', { token: tokens.adminA });
    assert.equal(g1.json.tenant.grievance_officer_email, 'priya.sharma@example.com', 'persisted');
  });
});

// ── T3: self-profile ─────────────────────────────────────────────────────────
describe('T3 PATCH /auth/me', () => {
  it('a user edits their OWN name + mobile', async () => {
    const r = await api('PATCH', '/auth/me', {
      token: tokens.agentA, body: { name: 'Agent Renamed', mobile: '9800009999' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.name, 'Agent Renamed');
    assert.equal(r.json.user.mobile, '9800009999');
  });
  it('mobile collision with another user → 409 duplicate', async () => {
    const r = await api('PATCH', '/auth/me', {
      token: tokens.agentA, body: { mobile: '9800000002' }, // adminA's mobile
    });
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'duplicate');
    assert.equal(r.json.field, 'mobile');
  });
  it('empty body → 400 empty_update', async () => {
    const r = await api('PATCH', '/auth/me', { token: tokens.agentA, body: {} });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'empty_update');
  });
  it('no token → 401', async () => {
    assert.equal((await api('PATCH', '/auth/me', { body: { name: 'x' } })).status, 401);
  });
  it('persists office_sim_label + office_sim_status (privacy mirror) and returns them', async () => {
    const r = await api('PATCH', '/auth/me', {
      token: tokens.agentA,
      body: { office_sim_label: 'Airtel · SIM 1 · ••3344', office_sim_status: 'selected_present' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.office_sim_label, 'Airtel · SIM 1 · ••3344');
    assert.equal(r.json.user.office_sim_status, 'selected_present');
    // persisted — GET /auth/me reflects it via publicUser()
    const me = await api('GET', '/auth/me', { token: tokens.agentA });
    assert.equal(me.json.user.office_sim_status, 'selected_present');
  });
  it('office_sim_label = null clears it', async () => {
    const r = await api('PATCH', '/auth/me', {
      token: tokens.agentA, body: { office_sim_label: null },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.user.office_sim_label, null);
  });
  it('over-long office_sim_label → 400', async () => {
    const r = await api('PATCH', '/auth/me', {
      token: tokens.agentA, body: { office_sim_label: 'x'.repeat(121) },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('unknown office_sim_status value → 400 (strict enum)', async () => {
    const r = await api('PATCH', '/auth/me', {
      token: tokens.agentA, body: { office_sim_status: 'bogus' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
});

// ── T4: notification preferences + push gating (Day-28 T3/T4) ──────────────────
// REQUIRES the notification_preferences migration (npm run migrate).
describe('T4 notification preferences', () => {
  it('GET defaults (no row) → empty muted + quiet off', async () => {
    const r = await api('GET', '/v1/settings/notifications', { token: tokens.agentA });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(r.json.notifications.muted_push_events, []);
    assert.equal(r.json.notifications.quiet_hours_enabled, false);
  });
  it('PUT mutes an event → persisted + push gated for it (others still allowed)', async () => {
    const r = await api('PUT', '/v1/settings/notifications', {
      token: tokens.agentA,
      body: { muted_push_events: ['task.due_1h'], quiet_hours_enabled: false, quiet_start: null, quiet_end: null },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.deepEqual(r.json.notifications.muted_push_events, ['task.due_1h']);
    assert.ok(await expectPush(ids.agentA, 'task.due_1h', false), 'muted → no push');
    assert.ok(await expectPush(ids.agentA, 'customer.sla_breach', true), 'other event → push');
  });
  it('quiet hours covering all day → push gated for ALL events', async () => {
    const r = await api('PUT', '/v1/settings/notifications', {
      token: tokens.agentA,
      body: { muted_push_events: [], quiet_hours_enabled: true, quiet_start: '00:00', quiet_end: '23:59' },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(await expectPush(ids.agentA, 'task.due_now', false), 'in quiet hours → push gated');
  });
  it('a user with NO prefs row → push allowed (default-on)', async () => {
    assert.equal(await pushAllowed(adminPool, ids.tenantA, ids.adminA, 'task.due_now'), true);
  });
  it('quiet hours enabled but no times → 400', async () => {
    const r = await api('PUT', '/v1/settings/notifications', {
      token: tokens.agentA, body: { muted_push_events: [], quiet_hours_enabled: true },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/settings/notifications')).status, 401);
  });
});
