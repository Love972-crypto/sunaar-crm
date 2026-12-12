// ============================================================================
// Day 93 — sync reliability monitoring (heartbeat + admin "sync health" view).
// Mirrors calls.test.js conventions: zz-prefixed throwaway tenants, an out-of-band
// adminPool for setup/asserts, and a real listening server. Skips cleanly when the
// call_sync_heartbeats table hasn't been migrated yet (owner-hand migration).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz93hb-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const SLUG2 = `${PREFIX}${RUN}b`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {
  tenant: null,
  tenant2: null,
  admin: null,
  agentOk: null,
  agentStale: null,
  agentNever: null,
  agentHrOnly: null, // is_crm_user = FALSE → must be excluded
  otherTenantAgent: null,
};
let server;
let BASE;
let ready = false;

async function api(method, path, { token, body } = {}) {
  const headers = {};
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) {
    try { json = JSON.parse(text); } catch { json = text; }
  }
  return { status: res.status, json };
}

async function eventually(fn, { tries = 40, delayMs = 50 } = {}) {
  let last = null;
  for (let i = 0; i < tries; i += 1) {
    last = await fn();
    if (last) return last;
    await new Promise((r) => setTimeout(r, delayMs));
  }
  return last;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.call_sync_heartbeats WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

function mint(tenantId, id, role) {
  return signAccessToken({
    id,
    tenant_id: tenantId,
    branch_id: null,
    role,
    name: role,
    email: `${role}-${id}@${SLUG}.invalid`,
    token_version: 1,
  });
}

async function newTenant(slug, name) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1, $2, $3) RETURNING id`,
    [slug, name, `${slug}@zztest.invalid`]
  )).rows[0].id;
}

async function newUser(tenantId, role, name, mobile, { crm = true } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user, is_active)
     VALUES ($1, $2, $3, $4, $5, $6, $7, TRUE) RETURNING id`,
    [tenantId, role, name, mobile, `${mobile}@${SLUG}.invalid`, FAKE_HASH, crm]
  )).rows[0].id;
}

// Insert a heartbeat with an explicit age so the 60-minute staleness classification is deterministic.
async function seedHeartbeat(tenantId, agentId, { agoHours = 0, status = 'ok' } = {}) {
  await adminPool.query(
    `INSERT INTO anvatrix.call_sync_heartbeats
       (tenant_id, agent_user_id, device_install_id, last_seen_at, last_success_at, last_status)
     VALUES ($1, $2, $3, now() - ($4 * interval '1 hour'), now() - ($4 * interval '1 hour'), $5)`,
    [tenantId, agentId, `dev-${RUN}-${agentId.slice(0, 6)}`, agoHours, status]
  );
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.call_sync_heartbeats') AS t")).rows[0].t != null;
  if (!ready) return;
  await sweep();

  ids.tenant = await newTenant(SLUG, 'ZZ93 Sync');
  ids.tenant2 = await newTenant(SLUG2, 'ZZ93 Other');

  ids.admin = await newUser(ids.tenant, 'admin', 'ZZ93 Admin', '9893000001');
  ids.agentOk = await newUser(ids.tenant, 'user', 'ZZ93 Ok Agent', '9893000002');
  // Employee identity — a stable employee code so the sync-health identity field is assertable.
  await adminPool.query(`UPDATE anvatrix.users SET emp_code = 'ZZ93-OK1' WHERE id = $1`, [ids.agentOk]);
  ids.agentStale = await newUser(ids.tenant, 'user', 'ZZ93 Stale Agent', '9893000003');
  ids.agentNever = await newUser(ids.tenant, 'user', 'ZZ93 Never Agent', '9893000004');
  ids.agentHrOnly = await newUser(ids.tenant, 'user', 'ZZ93 HR Only', '9893000005', { crm: false });
  ids.otherTenantAgent = await newUser(ids.tenant2, 'user', 'ZZ93 Other Tenant', '9893000006');

  // Classification fixtures: ok = synced 15m ago, stale = 2h ago, never = no row.
  await seedHeartbeat(ids.tenant, ids.agentOk, { agoHours: 0.25 });
  await seedHeartbeat(ids.tenant, ids.agentStale, { agoHours: 2 });
  // The other tenant's agent has a fresh heartbeat — it must stay invisible (RLS).
  await seedHeartbeat(ids.tenant2, ids.otherTenantAgent, { agoHours: 1 });

  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('Day93 sync reliability monitoring', () => {
  it('classifies agents ok/stale/never, excludes HR-only + other tenants', async (t) => {
    if (!ready) return t.skip('call_sync_heartbeats not migrated - run db/migrate-call-sync-heartbeats.sql');

    const adminTok = mint(ids.tenant, ids.admin, 'admin');
    const res = await api('GET', '/v1/calls/sync-health', { token: adminTok });
    assert.equal(res.status, 200);
    assert.equal(res.json.ok, true);
    assert.equal(res.json.stale_hours, 1);

    const byId = Object.fromEntries(res.json.agents.map((a) => [a.user_id, a]));
    // The three CRM agents appear with the correct classification.
    assert.equal(byId[ids.agentOk]?.sync_state, 'ok');
    assert.equal(byId[ids.agentStale]?.sync_state, 'stale');
    assert.equal(byId[ids.agentNever]?.sync_state, 'never');
    assert.equal(byId[ids.agentNever]?.last_seen_at, null);
    // Employee identity — the roster row carries the agent's stable employee code (additive;
    // null when the tenant never assigned one, never dropped).
    assert.equal(byId[ids.agentOk]?.emp_code, 'ZZ93-OK1');
    assert.equal(byId[ids.agentNever]?.emp_code, null);
    // The admin themselves is a CRM user → also listed (with no heartbeat → never).
    assert.ok(byId[ids.admin], 'admin (is_crm_user) should appear');
    // HR-only (is_crm_user=false) and the other tenant's agent must NOT appear.
    assert.equal(byId[ids.agentHrOnly], undefined, 'HR-only user must be excluded');
    assert.equal(byId[ids.otherTenantAgent], undefined, 'other-tenant agent must be RLS-isolated');

    // Summary counts reconcile with the visible rows.
    const s = res.json.summary;
    assert.equal(s.total, res.json.agents.length);
    assert.equal(s.ok + s.stale + s.never, s.total);
    assert.equal(s.ok, res.json.agents.filter((a) => a.sync_state === 'ok').length);
  });

  it('forbids a plain agent from the admin view', async (t) => {
    if (!ready) return t.skip('not migrated');
    const agentTok = mint(ids.tenant, ids.agentOk, 'user');
    const res = await api('GET', '/v1/calls/sync-health', { token: agentTok });
    assert.equal(res.status, 403);
    assert.equal(res.json.error, 'forbidden');
  });

  it('records a heartbeat and flips never → ok', async (t) => {
    if (!ready) return t.skip('not migrated');
    const neverTok = mint(ids.tenant, ids.agentNever, 'user');
    const hb = await api('POST', '/v1/calls/heartbeat', {
      token: neverTok,
      body: { device_install_id: `flutter-${RUN}-never`, status: 'ok', platform: 'android' },
    });
    assert.equal(hb.status, 200);
    assert.equal(hb.json.ok, true);

    // The server stamped last_seen_at = now() → the admin view now shows this agent as ok.
    const adminTok = mint(ids.tenant, ids.admin, 'admin');
    const flipped = await eventually(async () => {
      const res = await api('GET', '/v1/calls/sync-health', { token: adminTok });
      const row = res.json.agents.find((a) => a.user_id === ids.agentNever);
      return row && row.sync_state === 'ok' ? row : null;
    });
    assert.ok(flipped, 'never-synced agent should flip to ok after a heartbeat');
  });

  it('returns the caller’s own sync status (server-confirmed count)', async (t) => {
    if (!ready) return t.skip('not migrated');
    const okTok = mint(ids.tenant, ids.agentOk, 'user');
    const res = await api('GET', '/v1/calls/sync-status', { token: okTok });
    assert.equal(res.status, 200);
    assert.equal(res.json.ok, true);
    assert.equal(typeof res.json.synced_call_count, 'number');
    assert.ok(res.json.last_seen_at, 'ok agent has a heartbeat last_seen_at');
  });

  it('rejects an unauthenticated heartbeat', async (t) => {
    if (!ready) return t.skip('not migrated');
    const res = await api('POST', '/v1/calls/heartbeat', {
      body: { device_install_id: `flutter-${RUN}-noauth` },
    });
    assert.equal(res.status, 401);
  });
});
