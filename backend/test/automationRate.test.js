// ============================================================================
// Day 128 — per-tenant automation EXECUTION rate limit (§7.12.2: 100 exec/min/tenant). Two layers:
//
//  (1) checkRate() UNIT tests — pure, no DB. The suite-wide isTest bypass is skipped ONLY when an
//      explicit {limit} is passed, so these exercise the REAL sliding-window counting path while the
//      rest of the suite (which calls checkRate(tenantId) with no opts) stays unthrottled.
//
//  (2) dispatcher DEFER path (DB) — we STUB checkRate to deny (under isTest the live counter is
//      bypassed, so emitting 101 real events would assert nothing). A denied event must stay 'pending'
//      with attempts UNCHANGED (a deferral is not a failure → never dead-letters a legitimate event),
//      stamp a FUTURE last_attempt_at, and become processable once the gate allows again. A throttled
//      tenant's SECOND event is skipped for the rest of the sweep (fairness, no hot-loop).
//
// ISOLATION: a fresh tenant per test + dispatcher.tick({tenantId}) (disjoint, never a global drain —
// the D124 cross-test-race lesson). Live Neon; only `zz128rate-` rows; FK-safe teardown.
// ============================================================================

const { describe, it, before, after, afterEach } = require('node:test');
const assert = require('node:assert/strict');

const { pool, adminPool } = require('../src/db');
const dispatcher = require('../src/jobs/automationDispatcher');
const automationRate = require('../src/services/automationRate');

const PREFIX = 'zz128rate-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'automation_action_log not migrated — run: node db/run-sql.js migrate-automation-action-log.sql && npm run migrate:rls';
let tableReady = false;
let seq = 0;

async function newEnv() {
  seq += 1;
  const slug = `${PREFIX}${RUN}-${seq}`;
  const tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, 'ZZ128', `${slug}@zz128rate.invalid`]
  )).rows[0].id;
  return { tenant, slug };
}
async function mkCustomer(env) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, phone_e164)
     VALUES ($1, $2, 'lead', $3) RETURNING id`,
    [env.tenant, `${PREFIX}c`, `+9199${Math.floor(Math.random() * 100000000)}`]
  )).rows[0].id;
}
async function rule(env, { eventType, actions, priority = 100 }) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.automations (tenant_id, name, enabled, trigger, actions, priority)
     VALUES ($1, $2, TRUE, $3::jsonb, $4::jsonb, $5) RETURNING id`,
    [env.tenant, `${PREFIX}r`, JSON.stringify({ event_type: eventType }), JSON.stringify(actions), priority]
  )).rows[0].id;
}
async function emitEvent(env, eventType, entityType, entityId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, payload, generation)
     VALUES ($1, $2, $3, $4, '{}'::jsonb, 0) RETURNING id`,
    [env.tenant, eventType, entityType, entityId]
  )).rows[0].id;
}
const eventRow = (id) => adminPool
  .query(`SELECT status, attempts, last_attempt_at, (last_attempt_at > now()) AS deferred_future FROM anvatrix.domain_events WHERE id=$1`, [id])
  .then((r) => r.rows[0]);
const customerTags = (id) => adminPool.query(`SELECT tags FROM anvatrix.customers WHERE id=$1`, [id]).then((r) => r.rows[0].tags);

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['automation_action_log', 'automations', 'domain_events', 'tasks', 'notifications', 'customers', 'users']) {
    if (['automation_action_log', 'automations', 'domain_events'].includes(t) && !tableReady) continue;
    await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inZz}`, like);
  }
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

// ── (1) checkRate counting — real path via explicit {limit, now} ─────────────
describe('automationRate.checkRate (unit, injected limit + clock)', () => {
  afterEach(() => automationRate._resetForTest());

  it('allows up to the limit, then denies with a positive retryAfterMs', async () => {
    const now = 60000 * 1000; // arbitrary fixed clock
    for (let i = 0; i < 3; i += 1) {
      assert.equal((await automationRate.checkRate('A', { limit: 3, now })).allowed, true, `call ${i + 1}`);
    }
    const denied = await automationRate.checkRate('A', { limit: 3, now });
    assert.equal(denied.allowed, false);
    assert.ok(denied.retryAfterMs > 0 && denied.retryAfterMs <= 60000, 'retryAfterMs within the window');
  });

  it('isolates tenants (one over-limit tenant does not block another)', async () => {
    const now = 60000 * 2000;
    assert.equal((await automationRate.checkRate('A', { limit: 1, now })).allowed, true);
    assert.equal((await automationRate.checkRate('A', { limit: 1, now })).allowed, false);
    assert.equal((await automationRate.checkRate('B', { limit: 1, now })).allowed, true);
  });

  it('slides: budget frees as the rolling window advances', async () => {
    const now = 60000 * 3000;
    assert.equal((await automationRate.checkRate('A', { limit: 1, now })).allowed, true);
    assert.equal((await automationRate.checkRate('A', { limit: 1, now })).allowed, false);
    // Two full minutes on, the prior bucket is entirely outside the 60s window → allowed again.
    assert.equal((await automationRate.checkRate('A', { limit: 1, now: now + 120000 })).allowed, true);
  });

  it('bypasses (always allows) under isTest when no explicit limit is passed', async () => {
    for (let i = 0; i < 50; i += 1) {
      assert.equal((await automationRate.checkRate('flood')).allowed, true);
    }
  });
});

// ── (2) dispatcher defers a denied tenant (DB) ───────────────────────────────
describe('dispatcher defers a rate-limited event', () => {
  before(async () => {
    tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.automation_action_log') AS t`)).rows[0].t;
    if (tableReady) await sweep();
  });
  after(async () => {
    try { if (tableReady) await sweep(); } finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
  });

  // Run `fn` with checkRate forced to `result` (restored after). The dispatcher reads the same cached
  // module object, so reassigning the property redirects its call.
  async function withGate(result, fn) {
    const orig = automationRate.checkRate;
    automationRate.checkRate = async () => result;
    try { return await fn(); } finally { automationRate.checkRate = orig; }
  }

  it('a denied event stays pending, burns NO attempt, and stamps a future last_attempt_at', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'hot' } }] });
    const cid = await mkCustomer(env);
    const ev = await emitEvent(env, 'customer.created', 'customer', cid);

    await withGate({ allowed: false, retryAfterMs: 60000 }, () => dispatcher.tick({ tenantId: env.tenant }));

    const row = await eventRow(ev);
    assert.equal(row.status, 'pending', 'deferred — must NOT be marked processed');
    assert.equal(row.attempts, 0, 'a deferral must not count as a failed attempt');
    assert.equal(row.deferred_future, true, 'last_attempt_at stamped into the future so it is not re-claimed this window');
    assert.ok(!((await customerTags(cid)) || []).includes('hot'), 'no action ran while deferred');
  });

  it('becomes processable once the gate allows again (recovers, not a dead-end)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'hot' } }] });
    const cid = await mkCustomer(env);
    const ev = await emitEvent(env, 'customer.created', 'customer', cid);

    await withGate({ allowed: false, retryAfterMs: 60000 }, () => dispatcher.tick({ tenantId: env.tenant }));
    assert.equal((await eventRow(ev)).status, 'pending');

    // Simulate the rate window passing (so the future last_attempt_at is now in the past) and let the
    // real (isTest-bypassed → allow) gate run it.
    await adminPool.query(`UPDATE anvatrix.domain_events SET last_attempt_at = now() - interval '2 minutes' WHERE id=$1`, [ev]);
    await dispatcher.tick({ tenantId: env.tenant });

    const row = await eventRow(ev);
    assert.equal(row.status, 'processed', 'runs once the tenant is back under budget');
    assert.equal(row.attempts, 1, 'one successful attempt');
    assert.deepEqual(await customerTags(cid), ['hot'], 'the deferred action eventually ran exactly once');
  });

  it('skips a throttled tenant’s remaining events in the same sweep (fairness / no hot-loop)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'hot' } }] });
    const c1 = await mkCustomer(env); const c2 = await mkCustomer(env);
    const e1 = await emitEvent(env, 'customer.created', 'customer', c1);
    const e2 = await emitEvent(env, 'customer.created', 'customer', c2);

    await withGate({ allowed: false, retryAfterMs: 60000 }, () => dispatcher.tick({ tenantId: env.tenant }));

    // First defers (future last_attempt_at); the tenant is then in the per-tick throttled set, so its
    // second event is NOT claimed/churned this sweep — both remain pending, neither burned an attempt.
    const r1 = await eventRow(e1); const r2 = await eventRow(e2);
    assert.equal(r1.status, 'pending'); assert.equal(r2.status, 'pending');
    assert.equal(r1.attempts, 0); assert.equal(r2.attempts, 0);
  });
});
