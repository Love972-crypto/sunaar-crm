// ============================================================================
// Day-18 SLA sweeper + backward-stage-reason tests (apptask Day 18).
// ============================================================================
// Runs against the LIVE Neon DB, safe by construction: ONLY creates rows under the
// `zz4test-` prefix (disjoint from sprint1 `zztest-`, sprint2 `zz2test-`, reminders
// `zz3test-` — files run in PARALLEL, a shared prefix would let suites delete each
// other's fixtures), FK-safe teardown, and EVERY sweeper.tick() is tenant-scoped so
// it can never touch a real tenant's rows on the shared DB.
//
// SELF-SKIPS until the customers.sla_alert_at column exists (so `npm test` stays
// green BEFORE the Day-18 migration is run). After `npm run migrate` the suite
// activates automatically.
//
// Deterministic (no wall-clock sleep): a breach is forced by back-dating
// stage_entered_at, not by waiting.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server'); // require.main !== module → no auto-listen
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const sweeper = require('../src/jobs/slaSweeper');

const PREFIX = 'zz4test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'customers.sla_alert_at not migrated yet — run: npm run migrate';

let columnReady = false;
let server;
let BASE;
const ids = { tenant: null, agent: null, admin: null };
const tokens = {};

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

// Poll `fn()` until it returns a truthy value (or time out). tenantContext COMMITs
// the request txn on the response's `finish` event — i.e. AFTER the HTTP 200 is
// received — so a read issued the instant a PATCH returns can race the commit and
// miss the just-written row. This waits for the commit to land WITHOUT a fixed
// sleep (returns as soon as the row is visible). Pure test-side; the app is fine.
async function eventually(fn, { tries = 40, gapMs = 25 } = {}) {
  for (let i = 0; i < tries; i++) {
    const v = await fn();
    if (v) return v;
    await new Promise((r) => setTimeout(r, gapMs));
  }
  return null;
}

function mint(u) {
  return signAccessToken({
    id: u.id,
    tenant_id: ids.tenant,
    branch_id: null,
    role: u.role,
    name: u.name,
    email: u.email,
    token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.customer_stage_transitions WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  columnReady = (await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'anvatrix' AND table_name = 'customers' AND column_name = 'sla_alert_at'`
  )).rowCount > 0;
  if (!columnReady) return;

  // RLS preflight — the PATCH cases go through the anvatrix_app pool.
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app') {
    throw new Error(`RLS role not active (app pool=${appUser}); need ANVATRIX_APP_DB_* in backend/.env`);
  }

  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [SLUG, 'ZZ4 SLA', `${SLUG}@zz4test.invalid`]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'user', $2, $3, $4, $5) RETURNING id`,
    [ids.tenant, 'ZZ4 Agent', '9400000001', `${SLUG}-a@zz4test.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'admin', $2, $3, $4, $5) RETURNING id`,
    [ids.tenant, 'ZZ4 Admin', '9400000002', `${SLUG}-m@zz4test.invalid`, FAKE_HASH]
  )).rows[0].id;
  tokens.agent = mint({ id: ids.agent, role: 'user', name: 'ZZ4 Agent', email: `${SLUG}-a@zz4test.invalid` });
  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'ZZ4 Admin', email: `${SLUG}-m@zz4test.invalid` });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (columnReady) await sweep();
  } finally {
    if (server) await new Promise((r) => server.close(r));
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// Create a lead via adminPool with a back-dated dwell so it's already SLA-breached.
async function makeBreachedLead(name, ageInterval = '25 hours') {
  return (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, stage_entered_at)
     VALUES ($1, $2, 'lead', $3, now() - interval '${ageInterval}') RETURNING id`,
    [ids.tenant, name, ids.agent]
  )).rows[0].id;
}

describe('SLA breach sweeper', () => {
  it('breach: notifies agent + admin, stamps sla_alert_at', async (t) => {
    if (!columnReady) return t.skip(SKIP);
    const cid = await makeBreachedLead('ZZ4 overdue');
    const processed = await sweeper.tick({ tenantId: ids.tenant });
    assert.ok(processed >= 1, 'sweeper should process the breached lead');

    const flag = (await adminPool.query(
      `SELECT sla_alert_at FROM anvatrix.customers WHERE id = $1`, [cid]
    )).rows[0];
    assert.ok(flag.sla_alert_at, 'sla_alert_at must be stamped');

    const n = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.notifications
        WHERE event_type = 'customer.sla_breach' AND user_id = ANY($1::uuid[])`,
      [[ids.agent, ids.admin]]
    )).rows[0].n;
    assert.equal(n, 2, 'one notification per recipient (agent + admin)');
  });

  it('fresh: a within-SLA lead is not alerted', async (t) => {
    if (!columnReady) return t.skip(SKIP);
    const cid = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, stage_entered_at)
       VALUES ($1, 'ZZ4 fresh', 'lead', $2, now()) RETURNING id`,
      [ids.tenant, ids.agent]
    )).rows[0].id;
    await sweeper.tick({ tenantId: ids.tenant });
    const flag = (await adminPool.query(
      `SELECT sla_alert_at FROM anvatrix.customers WHERE id = $1`, [cid]
    )).rows[0];
    assert.equal(flag.sla_alert_at, null, 'fresh lead must not be alerted');
  });

  it('dedupe: a second tick does not re-notify', async (t) => {
    if (!columnReady) return t.skip(SKIP);
    const cid = await makeBreachedLead('ZZ4 dedupe');
    await sweeper.tick({ tenantId: ids.tenant });
    const before = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.notifications WHERE payload->>'customer_id' = $1`, [cid]
    )).rows[0].n;
    await sweeper.tick({ tenantId: ids.tenant });
    const after = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.notifications WHERE payload->>'customer_id' = $1`, [cid]
    )).rows[0].n;
    assert.equal(after, before, 'a second tick must not write more notifications');
  });

  it('reset on stage change: PATCH forward clears sla_alert_at + advances stage', async (t) => {
    if (!columnReady) return t.skip(SKIP);
    const cid = await makeBreachedLead('ZZ4 reset');
    await sweeper.tick({ tenantId: ids.tenant }); // arms sla_alert_at
    const r = await api('PATCH', `/v1/customers/${cid}`, {
      token: tokens.admin,
      body: { lifecycle_stage: 'opportunity' },
    });
    assert.equal(r.status, 200);
    // Wait for the request txn to commit (finish-event), then assert the reset.
    const row = await eventually(async () => {
      const q = (await adminPool.query(
        `SELECT sla_alert_at, lifecycle_stage FROM anvatrix.customers WHERE id = $1`, [cid]
      )).rows[0];
      return q.lifecycle_stage === 'opportunity' ? q : null;
    });
    assert.ok(row, 'PATCH should have committed the stage change');
    assert.equal(row.sla_alert_at, null, 'stage change must reset the SLA flag');
    assert.equal(row.lifecycle_stage, 'opportunity');
  });
});

describe('backward-stage reason rule (PATCH)', () => {
  it('backward move WITHOUT reason → 400', async (t) => {
    if (!columnReady) return t.skip(SKIP);
    const cid = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, stage_entered_at)
       VALUES ($1, 'ZZ4 bwd', 'opportunity', $2, now()) RETURNING id`,
      [ids.tenant, ids.agent]
    )).rows[0].id;
    const r = await api('PATCH', `/v1/customers/${cid}`, {
      token: tokens.admin,
      body: { lifecycle_stage: 'lead' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'stage_change_reason_required');
  });

  it('backward move WITH reason → 200 + lifecycle history row', async (t) => {
    if (!columnReady) return t.skip(SKIP);
    const cid = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, stage_entered_at)
       VALUES ($1, 'ZZ4 bwd-ok', 'opportunity', $2, now() - interval '1 hour') RETURNING id`,
      [ids.tenant, ids.agent]
    )).rows[0].id;
    const r = await api('PATCH', `/v1/customers/${cid}`, {
      token: tokens.admin,
      body: { lifecycle_stage: 'lead', stage_change_reason: 'Re-qualifying' },
    });
    assert.equal(r.status, 200);
    assert.equal(r.json.customer.lifecycle_stage, 'lead');
    // The history row is written inside the request txn, which commits on the
    // response's `finish` event — poll until it's visible (avoids the commit race).
    const h = await eventually(async () => (await adminPool.query(
      `SELECT from_lifecycle, to_lifecycle, reason FROM anvatrix.customer_stage_transitions
        WHERE customer_id = $1 ORDER BY changed_at DESC LIMIT 1`, [cid]
    )).rows[0]);
    assert.ok(h, 'lifecycle history row should be written');
    assert.equal(h.from_lifecycle, 'opportunity');
    assert.equal(h.to_lifecycle, 'lead');
    assert.equal(h.reason, 'Re-qualifying');
  });

  it('forward move needs no reason → 200', async (t) => {
    if (!columnReady) return t.skip(SKIP);
    const cid = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, stage_entered_at)
       VALUES ($1, 'ZZ4 fwd', 'lead', $2, now()) RETURNING id`,
      [ids.tenant, ids.agent]
    )).rows[0].id;
    const r = await api('PATCH', `/v1/customers/${cid}`, {
      token: tokens.admin,
      body: { lifecycle_stage: 'opportunity' },
    });
    assert.equal(r.status, 200);
  });
});
