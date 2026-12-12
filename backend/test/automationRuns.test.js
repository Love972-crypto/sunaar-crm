// ============================================================================
// Day 129 — automation_runs (per-event ops rollup) + the read API. Verifies the dispatcher writes a
// run row at each terminal outcome (processed / generation_cap / error), OMITS no-match + defer, makes
// BLOCKED sends visible (the primary goal), is exactly-once across a sequential retry, and that the
// admin read API (list / summary / drill) is keyset-paginated AND tenant-isolated.
//
// ISOLATION: fresh tenant per test + dispatcher.tick({tenantId}) (the D124 lesson). Live Neon; only
// `zz129run-` rows; FK-safe teardown. SELF-SKIPS if automation_runs is not migrated.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const dispatcher = require('../src/jobs/automationDispatcher');
const automationRate = require('../src/services/automationRate');
const actionExecutor = require('../src/services/actionExecutor');
const eventBus = require('../src/services/eventBus');
const { config } = require('../src/config');

const PREFIX = 'zz129run-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'automation_runs not migrated — run: node db/run-sql.js migrate-automation-runs.sql && npm run migrate:rls';
let server; let BASE; let ready = false;
let seq = 0;

async function newEnv() {
  seq += 1;
  const slug = `${PREFIX}${RUN}-${seq}`;
  const tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, 'ZZ129', `${slug}@zz129run.invalid`]
  )).rows[0].id;
  const admin = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,'admin','admin',$2,$3,$4) RETURNING id`,
    [tenant, `99${String(seq).padStart(8, '0')}`, `${slug}-a@zz129run.invalid`, FAKE_HASH]
  )).rows[0].id;
  const agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,'user','agent',$2,$3,$4) RETURNING id`,
    [tenant, `97${String(seq).padStart(8, '0')}`, `${slug}-ag@zz129run.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({ id: admin, tenant_id: tenant, branch_id: null, role: 'admin', name: 'admin', email: 'a@x', token_version: 1 });
  const agentToken = signAccessToken({ id: agent, tenant_id: tenant, branch_id: null, role: 'user', name: 'agent', email: 'ag@x', token_version: 1 });
  return { tenant, admin, agent, token, agentToken, slug };
}
async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  let json = null; if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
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
async function emitEvent(env, eventType, entityType, entityId, generation = 0) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, payload, generation)
     VALUES ($1, $2, $3, $4, '{}'::jsonb, $5) RETURNING id`,
    [env.tenant, eventType, entityType, entityId, generation]
  )).rows[0].id;
}
const drain = (env) => dispatcher.tick({ tenantId: env.tenant });
const runsOf = (env) => adminPool
  .query(`SELECT * FROM anvatrix.automation_runs WHERE tenant_id=$1 ORDER BY occurred_at`, [env.tenant])
  .then((r) => r.rows);

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['automation_runs', 'automation_action_log', 'automations', 'domain_events', 'tasks', 'notifications', 'customers', 'users']) {
    await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inZz}`, like);
  }
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  ready = !!(await adminPool.query(`SELECT to_regclass('anvatrix.automation_runs') AS t`)).rows[0].t;
  if (!ready) return;
  await sweep();
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  try { if (server) await new Promise((r) => server.close(r)); if (ready) await sweep(); }
  finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('dispatcher writes automation_runs', () => {
  it('a matched event → one processed run row with correct action counts', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'hot' } }] });
    const cid = await mkCustomer(env);
    await emitEvent(env, 'customer.created', 'customer', cid);
    await drain(env);

    const runs = await runsOf(env);
    assert.equal(runs.length, 1, 'exactly one run row');
    assert.equal(runs[0].outcome, 'processed');
    assert.equal(runs[0].matched_rule_count, 1);
    assert.equal(runs[0].actions_done, 1);
    assert.equal(runs[0].actions_blocked, 0);
    assert.ok(runs[0].latency_ms >= 0, 'latency computed');
  });

  it('a NO-MATCH event writes NO run row (table stays proportional to matched volume)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    // no rule for this event type
    await emitEvent(env, 'customer.created', 'customer', await mkCustomer(env));
    await drain(env);
    assert.equal((await runsOf(env)).length, 0);
  });

  it('a blocked send is VISIBLE: outcome=processed with actions_blocked=1 + last_error', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    // send_template to a customer with no approved template → canSendWhatsApp/template lookup blocks it.
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'send_template', params: { template_name: 'zz129_absent', language: 'en' } }] });
    const cid = await mkCustomer(env);
    await emitEvent(env, 'customer.created', 'customer', cid);
    await drain(env);

    const runs = await runsOf(env);
    assert.equal(runs.length, 1);
    assert.equal(runs[0].outcome, 'processed', 'a blocked send is still a processed run');
    assert.equal(runs[0].actions_blocked, 1, 'the blocked send surfaces as a blocked-action count');
    assert.equal(runs[0].actions_done, 0);
    assert.ok((runs[0].last_error || '').length > 0, 'the block reason surfaces in last_error');
  });

  it('a generation-capped event → outcome=generation_cap', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'x' } }] });
    // emit at the cap so processOne short-circuits before matching/executing
    await emitEvent(env, 'customer.created', 'customer', await mkCustomer(env), config.automation.maxGeneration);
    await drain(env);

    const runs = await runsOf(env);
    assert.equal(runs.length, 1);
    assert.equal(runs[0].outcome, 'generation_cap');
    assert.equal(runs[0].actions_done, 0);
  });

  it('a rate-DEFERRED event writes NO run row (defer is not terminal)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'x' } }] });
    await emitEvent(env, 'customer.created', 'customer', await mkCustomer(env));
    const orig = automationRate.checkRate;
    automationRate.checkRate = async () => ({ allowed: false, retryAfterMs: 60000 });
    try { await drain(env); } finally { automationRate.checkRate = orig; }
    assert.equal((await runsOf(env)).length, 0);
  });

  it('is exactly-once across a sequential retry (transient throw → re-run → COUNT=1)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'x' } }] });
    await emitEvent(env, 'customer.created', 'customer', await mkCustomer(env));
    const orig = actionExecutor.executeMatched;
    let calls = 0;
    actionExecutor.executeMatched = async (...a) => { calls += 1; if (calls === 1) throw new Error('transient'); return orig(...a); };
    try {
      await drain(env); // 1st: throws → bumpAttempt (attempts=1, stays pending), NO run row yet
      // The attempt-backoff (last_attempt_at < now() - attempts*1min) would block re-claim inside the
      // test window; fast-forward it so the retry actually runs this tick.
      await adminPool.query(`UPDATE anvatrix.domain_events SET last_attempt_at = now() - interval '5 minutes' WHERE tenant_id=$1`, [env.tenant]);
      await drain(env); // 2nd: succeeds → exactly one processed run row (no second row from the retry)
    } finally { actionExecutor.executeMatched = orig; }
    const runs = await runsOf(env);
    const evtState = (await adminPool.query(
      'SELECT status, attempts, last_error FROM anvatrix.domain_events WHERE tenant_id=$1', [env.tenant]
    )).rows;
    assert.equal(runs.length, 1,
      'exactly one run row despite the retry — event state: ' + JSON.stringify(evtState));
    assert.equal(runs[0].outcome, 'processed');
  });

  it('an error run row reflects committed phase-1 actions (error can co-exist with actions_done>0)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // DOCUMENTED SEMANTIC: phase-1 DB actions commit at-least-once and are NOT atomic with the terminal
    // flip. If a later action throws transiently until maxAttempts, the event sidelines to 'error' BUT a
    // phase-1 side-effect already happened — so the 'error' run row legitimately shows actions_done>0.
    // The dashboard's "error" therefore means "did not complete", NOT "nothing happened".
    const env = await newEnv();
    const ruleId = await rule(env, { eventType: 'customer.created',
      actions: [{ type: 'tag_add', params: { tag: 'x' } }, { type: 'webhook_call', params: { url: 'https://example.com/x' } }] });
    const evId = await emitEvent(env, 'customer.created', 'customer', await mkCustomer(env));
    const orig = actionExecutor.executeMatched;
    // Simulate phase-1 committing its 'done' log, then a transient phase-2 throw — on EVERY attempt.
    actionExecutor.executeMatched = async (event, _matched) => {
      await adminPool.query(
        `INSERT INTO anvatrix.automation_action_log (tenant_id, event_id, automation_id, action_index, action_type, status)
         VALUES ($1,$2,$3,0,'tag_add','done') ON CONFLICT DO NOTHING`,
        [env.tenant, event.id, ruleId]);
      throw new Error('transient webhook 503');
    };
    try {
      for (let i = 0; i < config.automation.maxAttempts; i += 1) {
        await drain(env);
        await adminPool.query(`UPDATE anvatrix.domain_events SET last_attempt_at = now() - interval '10 minutes' WHERE id=$1`, [evId]);
      }
    } finally { actionExecutor.executeMatched = orig; }

    const runs = await runsOf(env);
    assert.equal(runs.length, 1, 'the sidelined event produces exactly one error run row');
    assert.equal(runs[0].outcome, 'error');
    assert.equal(runs[0].actions_done, 1, 'the committed phase-1 action IS reflected — error != nothing happened');
  });

  it('does NOT re-send an external action stuck in "sending" (at-most-once after a crash)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Simulate a prior attempt that CRASHED between the WhatsApp send and the 'done' write: a 'sending'
    // row already exists. The dispatcher must NOT re-send (that would double-charge/spam) — claimExternal
    // flips it to 'blocked'/send_interrupted_uncertain and skips.
    const env = await newEnv();
    const ruleId = await rule(env, { eventType: 'customer.created', actions: [{ type: 'send_template', params: { template_name: 'zz129_x', language: 'en' } }] });
    const evId = await emitEvent(env, 'customer.created', 'customer', await mkCustomer(env));
    await adminPool.query(
      `INSERT INTO anvatrix.automation_action_log (tenant_id, event_id, automation_id, action_index, action_type, status)
       VALUES ($1,$2,$3,0,'send_template','sending')`,
      [env.tenant, evId, ruleId]);
    await drain(env);
    const { rows } = await adminPool.query(
      `SELECT status, last_error FROM anvatrix.automation_action_log
        WHERE tenant_id=$1 AND event_id=$2 AND automation_id=$3 AND action_index=0`,
      [env.tenant, evId, ruleId]);
    assert.equal(rows[0].status, 'blocked', 'a stuck-sending slot is NOT re-sent');
    assert.equal(rows[0].last_error, 'send_interrupted_uncertain');
  });
});

describe('automation_runs read API', () => {
  it('list + summary + drill, and another tenant cannot see them', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    const other = await newEnv();
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'hot' } }] });
    const cid = await mkCustomer(env);
    const evId = await emitEvent(env, 'customer.created', 'customer', cid);
    await drain(env);

    const list = await api('GET', '/v1/automations/runs', { token: env.token });
    assert.equal(list.status, 200);
    assert.equal(list.json.data.length, 1);
    assert.equal(list.json.data[0].outcome, 'processed');
    assert.ok('next_cursor' in list.json);

    const catalogue = await api('GET', '/v1/automations/runs/event-types', { token: env.token });
    assert.equal(catalogue.status, 200);
    assert.deepEqual(catalogue.json.event_types, [...eventBus.DOMAIN_EVENT_TYPES],
      'the Event filter uses the complete authoritative trigger catalogue');

    const page = await api('GET', '/v1/automations/runs?page=1&limit=1', { token: env.token });
    assert.equal(page.status, 200);
    assert.equal(page.json.page, 1);
    assert.equal(page.json.limit, 1);
    assert.equal(page.json.total, 1);
    assert.equal(page.json.data.length, 1);
    const beyond = await api('GET', '/v1/automations/runs?page=2&limit=1', { token: env.token });
    assert.equal(beyond.json.total, 1, 'an empty page preserves the exact total');
    assert.equal(beyond.json.data.length, 0);
    const filteredPage = await api(
      'GET',
      '/v1/automations/runs?page=1&limit=1&outcome=processed',
      { token: env.token }
    );
    assert.equal(filteredPage.json.total, 1);
    assert.equal(filteredPage.json.data[0].outcome, 'processed');

    const summary = await api('GET', '/v1/automations/runs/summary?hours=24', { token: env.token });
    assert.equal(summary.status, 200);
    assert.equal(summary.json.total, 1);
    assert.equal(summary.json.by_outcome.processed, 1);
    assert.equal(summary.json.actions.done, 1);

    const drill = await api('GET', `/v1/automations/runs/${evId}/actions`, { token: env.token });
    assert.equal(drill.status, 200);
    assert.equal(drill.json.actions.length, 1);
    assert.equal(drill.json.actions[0].action_type, 'tag_add');
    assert.equal(drill.json.actions[0].status, 'done');

    // Tenant isolation: `other` sees zero runs and an empty drill on env's event.
    const otherList = await api('GET', '/v1/automations/runs', { token: other.token });
    assert.equal(otherList.json.data.length, 0, 'RLS isolates run history per tenant');
    const otherPage = await api('GET', '/v1/automations/runs?page=1&limit=1', { token: other.token });
    assert.equal(otherPage.json.total, 0, 'RLS also scopes the exact count');
    assert.equal(otherPage.json.data.length, 0);
    const otherDrill = await api('GET', `/v1/automations/runs/${evId}/actions`, { token: other.token });
    assert.equal(otherDrill.json.actions.length, 0, 'RLS isolates the action drill per tenant');
  });

  it('filters exact COUNT, rows and compact cursors by visible outcome precedence, Event and Occurred', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    const rows = [
      {
        eventType: 'customer.created', outcome: 'processed', failed: 0, blocked: 0,
        at: '2026-07-01T09:00:00.000Z',
      },
      {
        eventType: 'customer.birthday', outcome: 'processed', failed: 0, blocked: 1,
        at: '2026-07-02T09:00:00.000Z',
      },
      {
        eventType: 'task.completed', outcome: 'processed', failed: 1, blocked: 1,
        at: '2026-07-03T09:00:00.000Z',
      },
      {
        eventType: 'customer.stage_changed', outcome: 'generation_cap', failed: 0, blocked: 0,
        at: '2026-07-04T09:00:00.000Z',
      },
      {
        eventType: 'task.created', outcome: 'error', failed: 0, blocked: 5,
        at: '2026-07-05T09:00:00.000Z',
      },
    ];
    for (const row of rows) {
      await adminPool.query(
        `INSERT INTO anvatrix.automation_runs
           (tenant_id, event_id, event_type, outcome, matched_rule_count,
            actions_done, actions_failed, actions_blocked, actions_skipped,
            occurred_at, processed_at)
         VALUES ($1,$2,$3,$4,1,0,$5,$6,0,$7,$7)`,
        [env.tenant, randomUUID(), row.eventType, row.outcome, row.failed, row.blocked, row.at]
      );
    }

    const expectedTotals = { processed: 1, blocked: 1, failed: 2, guard_stopped: 1 };
    for (const [state, total] of Object.entries(expectedTotals)) {
      const page = await api(
        'GET',
        `/v1/automations/runs?page=1&limit=50&outcome_state=${state}`,
        { token: env.token }
      );
      assert.equal(page.status, 200);
      assert.equal(page.json.total, total, `${state} exact total`);
      assert.equal(page.json.data.length, total, `${state} rows use the same predicate as COUNT`);
    }

    const eventPage = await api(
      'GET',
      '/v1/automations/runs?page=1&limit=50&event_type=customer.birthday',
      { token: env.token }
    );
    assert.equal(eventPage.json.total, 1);
    assert.equal(eventPage.json.data[0].event_type, 'customer.birthday');

    const from = encodeURIComponent('2026-07-02T00:00:00.000Z');
    const to = encodeURIComponent('2026-07-03T23:59:59.999Z');
    const datePage = await api(
      'GET',
      `/v1/automations/runs?page=1&limit=50&from=${from}&to=${to}`,
      { token: env.token }
    );
    assert.equal(datePage.json.total, 2);
    assert.equal(datePage.json.data.length, 2);

    const firstFailed = await api(
      'GET',
      '/v1/automations/runs?limit=1&outcome_state=failed',
      { token: env.token }
    );
    assert.equal(firstFailed.status, 200);
    assert.equal(firstFailed.json.data.length, 1);
    assert.ok(firstFailed.json.next_cursor);
    const secondFailed = await api(
      'GET',
      `/v1/automations/runs?limit=1&outcome_state=failed&cursor=${encodeURIComponent(firstFailed.json.next_cursor)}`,
      { token: env.token }
    );
    assert.equal(secondFailed.json.data.length, 1);
    assert.notEqual(secondFailed.json.data[0].id, firstFailed.json.data[0].id);
    assert.equal(secondFailed.json.next_cursor, null);

    const invalidQueries = [
      'event_type=not.a.real.event',
      'outcome_state=needs_attention',
      'from=not-a-date',
      `from=${encodeURIComponent('2026-07-03T00:00:00.000Z')}&to=${encodeURIComponent('2026-07-02T00:00:00.000Z')}`,
      'cursor=not-a-valid-cursor',
      'page=1&cursor=not-a-valid-cursor',
      'limit=201',
      'unknown_filter=x',
    ];
    for (const query of invalidQueries) {
      const invalid = await api('GET', `/v1/automations/runs?${query}`, { token: env.token });
      assert.equal(invalid.status, 400, `invalid query must fail closed: ${query}`);
      assert.equal(invalid.json.error, 'invalid_query');
    }
  });

  it('rejects an authenticated non-admin (403) and an unauthenticated caller (401)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const env = await newEnv();
    // Unauthenticated → 401.
    assert.equal((await api('GET', '/v1/automations/runs', {})).status, 401);
    // Authenticated AGENT (non-admin) → 403 on ALL three runs endpoints (they expose a tenant's full
    // run history + last_error drill, so the admin boundary must be proven, not assumed from the decl).
    const drill = '/v1/automations/runs/00000000-0000-0000-0000-000000000000/actions';
    for (const p of [
      '/v1/automations/runs',
      '/v1/automations/runs/summary',
      '/v1/automations/runs/event-types',
      drill,
    ]) {
      assert.equal((await api('GET', p, { token: env.agentToken })).status, 403, `agent must get 403 on ${p}`);
    }
  });
});
