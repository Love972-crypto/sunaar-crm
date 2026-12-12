// ============================================================================
// Day 121 — Domain-event bus (§7.11), end-to-end + unit. The FOUNDATION of the
// Workflow Automation engine: route mutations append to anvatrix.domain_events
// (atomic, after every 4xx guard), the dispatcher drains pending rows via FOR
// UPDATE SKIP LOCKED, and the persisted row — NOT the fire-and-forget NOTIFY — is
// the durability layer.
//
// Runs against the LIVE Neon DB, safe by construction: ONLY creates rows under the
// `zzaetest-` prefix (disjoint from zztest-/zz2test-/zz3test-/zz9test- — files run in
// PARALLEL), FK-safe teardown. SELF-SKIPS if anvatrix.domain_events is not migrated yet
// (run: node db/run-sql.js migrate-domain-events.sql && npm run migrate:rls).
//
// The three review-mandated, NON-VACUOUS tests are here:
//   (a) a 4xx/404 on a hooked route leaves ZERO domain_events rows (proves the emit is
//       placed AFTER every guard — tenantContext COMMITs on status < 500);
//   (b) two concurrent processOne() on ONE pending row → exactly one 'handled' (proves
//       SKIP LOCKED is the multi-instance arbiter — no double-fire);
//   (c) a pending row inserted WITHOUT a NOTIFY is still drained by a sweep (proves the
//       ledger, not the NOTIFY, is the at-least-once durability layer).
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server'); // require.main !== module → no auto-listen, no dispatcher/listener
const { pool, adminPool, withTenant } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const eventBus = require('../src/services/eventBus');
const dispatcher = require('../src/jobs/automationDispatcher');

const PREFIX = 'zzaetest-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.domain_events not migrated yet — run: node db/run-sql.js migrate-domain-events.sql && npm run migrate:rls';

let server;
let BASE;
let tableReady = false;
const ids = { tenant: null, admin: null, agentB: null, lead: null };
const tokens = {};

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({
    id: u.id, tenant_id: ids.tenant, branch_id: null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

// Count this tenant's domain_events (optionally by type / entity). adminPool — cross-tenant
// read scoped by an explicit tenant_id, never touching another tenant's rows.
async function countEvents({ eventType = null, entityId = null } = {}) {
  const params = [ids.tenant];
  let sql = `SELECT count(*)::int n FROM anvatrix.domain_events WHERE tenant_id = $1`;
  if (eventType) { params.push(eventType); sql += ` AND event_type = $${params.length}`; }
  if (entityId) { params.push(entityId); sql += ` AND entity_id = $${params.length}`; }
  return (await adminPool.query(sql, params)).rows[0].n;
}

// The domain_events row is INSERTed in the request txn and COMMITs on the response
// 'finish' event, so it may land a tick AFTER fetch() resolves — poll for it.
async function eventually(fn, ms = 3000) {
  const t0 = Date.now();
  for (;;) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    if (Date.now() - t0 > ms) return v;
    await new Promise((r) => setTimeout(r, 50)); // eslint-disable-line no-await-in-loop
  }
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tasks WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.domain_events') AS t`)).rows[0].t;
  if (!tableReady) return; // tests self-skip

  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app') {
    throw new Error(`RLS role not active (app pool=${appUser}); need ANVATRIX_APP_DB_* in backend/.env`);
  }
  await sweep();

  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZAE Automation', `${SLUG}@zzaetest.invalid`]
  )).rows[0].id;

  const mkUser = async (role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
       VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
      [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zzaetest.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.admin = await mkUser('admin', 'admin', '9710000001');
  ids.agentB = await mkUser('user', 'agentB', '9710000002');

  ids.lead = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id)
     VALUES ($1, 'ZZAE Lead', 'lead', $2) RETURNING id`,
    [ids.tenant, ids.admin]
  )).rows[0].id;

  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'admin', email: 'admin@x' });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// ── eventBus.emit() contract (DB-level, via a tenant txn) ────────────────────────
describe('eventBus.emit() — ledger write contract', () => {
  it('inserts a pending human/gen-0 row and queues exactly one post-commit NOTIFY', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const entityId = ids.lead;
    let afterCommitLen = -1;
    let eventId = null;
    await withTenant({ tenantId: ids.tenant, userId: ids.admin, role: 'admin' }, async (db) => {
      const req = { db, afterCommit: [], auth: { tenantId: ids.tenant, userId: ids.admin } };
      eventId = await eventBus.emit(req, {
        eventType: 'customer.created', entityType: 'customer', entityId, payload: { source: 'manual' },
      });
      afterCommitLen = req.afterCommit.length;
    });
    assert.ok(eventId, 'emit returns the new event id');
    assert.equal(afterCommitLen, 1, 'exactly one NOTIFY queued on req.afterCommit');
    const row = (await adminPool.query(
      `SELECT event_type, entity_type, source, generation, status, actor_user_id
         FROM anvatrix.domain_events WHERE id = $1`, [eventId]
    )).rows[0];
    assert.equal(row.event_type, 'customer.created');
    assert.equal(row.entity_type, 'customer');
    assert.equal(row.source, 'human');
    assert.equal(row.generation, 0);
    assert.equal(row.status, 'pending');
    assert.equal(row.actor_user_id, ids.admin, 'actor is the request user');
  });

  it('is a no-op for an unknown event type (returns null, writes nothing)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const before = await countEvents();
    let result = 'unset';
    await withTenant({ tenantId: ids.tenant, userId: ids.admin, role: 'admin' }, async (db) => {
      const req = { db, afterCommit: [], auth: { tenantId: ids.tenant, userId: ids.admin } };
      result = await eventBus.emit(req, { eventType: 'customer.exploded', entityType: 'customer', entityId: ids.lead });
      assert.equal(req.afterCommit.length, 0, 'no NOTIFY queued for an unknown type');
    });
    assert.equal(result, null, 'unknown type returns null');
    assert.equal(await countEvents(), before, 'no row written for an unknown type');
  });

  it('dedupe_key drops a duplicate emit (second returns null, one row persists)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const dedupeKey = `zzae-dedupe-${RUN}`;
    let id1 = null; let id2 = 'unset'; let afterCommitLen = -1;
    await withTenant({ tenantId: ids.tenant, userId: ids.admin, role: 'admin' }, async (db) => {
      const req = { db, afterCommit: [], auth: { tenantId: ids.tenant, userId: ids.admin } };
      id1 = await eventBus.emit(req, { eventType: 'task.completed', entityType: 'task', entityId: ids.lead, dedupeKey });
      id2 = await eventBus.emit(req, { eventType: 'task.completed', entityType: 'task', entityId: ids.lead, dedupeKey });
      afterCommitLen = req.afterCommit.length;
    });
    assert.ok(id1, 'first emit inserts');
    assert.equal(id2, null, 'second emit with the same dedupe_key is dropped');
    assert.equal(afterCommitLen, 1, 'only the first emit queues a NOTIFY');
    const n = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.domain_events WHERE tenant_id = $1 AND dedupe_key = $2`,
      [ids.tenant, dedupeKey]
    )).rows[0].n;
    assert.equal(n, 1, 'exactly one row for the dedupe_key');
  });
});

// ── dispatcher: at-least-once + SKIP-LOCKED single-claim ─────────────────────────
describe('automationDispatcher — durability + concurrency', () => {
  // (c) The ledger, not the NOTIFY, is the durability layer.
  it('drains a pending row that NEVER got a NOTIFY (at-least-once via catch-up)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const id = (await adminPool.query(
      `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, payload)
       VALUES ($1, 'customer.created', 'customer', $2, '{}'::jsonb) RETURNING id`,
      [ids.tenant, ids.lead]
    )).rows[0].id;
    // No pg_notify fired — the sweep alone must claim + process it.
    const processed = await dispatcher.tick({ tenantId: ids.tenant });
    assert.ok(processed >= 1, 'tick processed at least the un-notified row');
    const status = (await adminPool.query(
      `SELECT status, processed_at FROM anvatrix.domain_events WHERE id = $1`, [id]
    )).rows[0];
    assert.equal(status.status, 'processed');
    assert.ok(status.processed_at, 'processed_at stamped');
  });

  // (b) SKIP LOCKED is the multi-instance arbiter: two workers, one row, one winner.
  it('two concurrent processOne() on ONE pending row → exactly one handled', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    await adminPool.query(
      `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, payload)
       VALUES ($1, 'task.created', 'task', $2, '{}'::jsonb)`,
      [ids.tenant, ids.lead]
    );
    const [a, b] = await Promise.all([
      dispatcher.processOne({ tenantId: ids.tenant }),
      dispatcher.processOne({ tenantId: ids.tenant }),
    ]);
    const outcomes = [a, b].sort();
    assert.equal(outcomes.filter((o) => o === 'handled').length, 1, 'exactly one worker handles the row');
    assert.ok(outcomes.includes('empty'), 'the other worker finds nothing claimable (SKIP LOCKED)');
  });
});

// ── route-level: 4xx leaves ZERO rows; happy paths DO emit ───────────────────────
describe('emit hook-points — placed after every 4xx guard', () => {
  it('POST /v1/customers with an invalid body (400) writes NO customer.created', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const before = await countEvents({ eventType: 'customer.created' });
    const r = await api('POST', '/v1/customers', { token: tokens.admin, body: { name: '' } });
    assert.equal(r.status, 400, 'empty name is rejected');
    await new Promise((res) => setTimeout(res, 300)); // let any erroneous afterCommit land
    assert.equal(await countEvents({ eventType: 'customer.created' }), before, 'no phantom event on a 400');
  });

  it('a successful POST /v1/customers emits exactly one customer.created', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/customers', {
      token: tokens.admin, body: { name: 'ZZAE Created', source: { source: 'whatsapp' } },
    });
    assert.equal(r.status, 201);
    const newId = r.json.customer.id;
    const row = await eventually(async () => {
      const x = (await adminPool.query(
        `SELECT event_type, payload FROM anvatrix.domain_events
          WHERE tenant_id = $1 AND entity_id = $2 AND event_type = 'customer.created'`,
        [ids.tenant, newId]
      )).rows;
      return x.length ? x : null;
    });
    assert.equal(row.length, 1, 'exactly one customer.created for the new lead');
    assert.equal(row[0].payload.source, 'whatsapp', 'payload carries the lead source for future conditions');
  });

  it('PATCH /v1/tasks/:bogus (404) writes NO task.completed', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const before = await countEvents({ eventType: 'task.completed' });
    const bogus = '00000000-0000-4000-8000-000000000000';
    const r = await api('PATCH', `/v1/tasks/${bogus}`, { token: tokens.admin, body: { status: 'completed' } });
    assert.equal(r.status, 404);
    await new Promise((res) => setTimeout(res, 300));
    assert.equal(await countEvents({ eventType: 'task.completed' }), before, 'no phantom task.completed on a 404');
  });

  it('PATCH /v1/customers/:id (name only) fires no stage_changed / assigned', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const beforeStage = await countEvents({ eventType: 'customer.stage_changed', entityId: ids.lead });
    const beforeAssign = await countEvents({ eventType: 'customer.assigned', entityId: ids.lead });
    const r = await api('PATCH', `/v1/customers/${ids.lead}`, { token: tokens.admin, body: { name: 'ZZAE Renamed' } });
    assert.equal(r.status, 200);
    await new Promise((res) => setTimeout(res, 300));
    assert.equal(await countEvents({ eventType: 'customer.stage_changed', entityId: ids.lead }), beforeStage, 'no spurious stage_changed');
    assert.equal(await countEvents({ eventType: 'customer.assigned', entityId: ids.lead }), beforeAssign, 'no spurious assigned');
  });

  it('PATCH /v1/customers/:id changing lifecycle_stage emits customer.stage_changed', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('PATCH', `/v1/customers/${ids.lead}`, {
      token: tokens.admin, body: { lifecycle_stage: 'opportunity' },
    });
    assert.equal(r.status, 200);
    const rows = await eventually(async () => {
      const x = (await adminPool.query(
        `SELECT payload FROM anvatrix.domain_events
          WHERE tenant_id = $1 AND entity_id = $2 AND event_type = 'customer.stage_changed'`,
        [ids.tenant, ids.lead]
      )).rows;
      return x.length ? x : null;
    });
    assert.ok(rows && rows.length >= 1, 'a lifecycle move emits customer.stage_changed');
    assert.equal(rows[0].payload.kind, 'lifecycle', 'payload marks it a lifecycle move');
    assert.equal(rows[0].payload.to, 'opportunity');
  });
});
