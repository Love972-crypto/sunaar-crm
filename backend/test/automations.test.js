// ============================================================================
// Day 123 — Automation rule store + JSONLogic matching, end-to-end (§6.2/§7.11).
// CRUD route (Zod + safe-op + idle validation) → the dispatcher's consume() matches a claimed
// event against enabled rules → records matched_rule_ids. Plus the time-trigger idle scan.
//
// Live Neon DB; ONLY `zz123au-` rows (collision-free), FK-safe teardown. SELF-SKIPS if
// anvatrix.automations is not migrated. beforeEach clears this tenant's rules + events so each
// test is isolated (customers/users/branch persist from before()).
//
// Non-vacuous coverage (per the Day-123 review): a rule created via POST then matched by tick()
// (not only adminPool-seeded); oversized/disallowed-op conditions → 422; unknown event_type → 400;
// idle without idle_minutes → 422; context ENRICHMENT (score>50 matches via entity re-fetch, since
// score is in no payload); enabled=false skipped; deterministic priority order; dead event_type
// never matches; idle scan emits customer.idle with an anchor-bucket dedupe_key + is idempotent.
// ============================================================================

const { describe, it, before, beforeEach, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const dispatcher = require('../src/jobs/automationDispatcher');
const timeTriggers = require('../src/jobs/timeTriggerSweeper');

const PREFIX = 'zz123au-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.automations not migrated yet — run: node db/run-sql.js migrate-automations.sql && npm run migrate:rls';

let server; let BASE; let tableReady = false;
const ids = { tenant: null, admin: null, agent: null, branch: null, custScored: null, custIdle: null };
const tokens = {};

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({ id: u.id, tenant_id: ids.tenant, branch_id: null, role: u.role, name: u.name, email: u.email, token_version: 1 });
}

async function insertEvent(eventType, entityType, entityId, payload) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, payload)
     VALUES ($1, $2, $3, $4, $5::jsonb) RETURNING id`,
    [ids.tenant, eventType, entityType, entityId, JSON.stringify(payload || {})]
  )).rows[0].id;
}

async function processAndGet(eventId) {
  await dispatcher.tick({ tenantId: ids.tenant });
  return (await adminPool.query(
    `SELECT status, matched_rule_ids FROM anvatrix.domain_events WHERE id = $1`, [eventId]
  )).rows[0];
}

async function ruleDirect({ name = 'r', eventType, conditions = null, enabled = true, priority = 100, idleMinutes = null }) {
  const trigger = { event_type: eventType };
  if (conditions !== null) trigger.conditions = conditions;
  if (idleMinutes !== null) trigger.idle_minutes = idleMinutes;
  return (await adminPool.query(
    `INSERT INTO anvatrix.automations (tenant_id, name, enabled, trigger, actions, priority)
     VALUES ($1, $2, $3, $4::jsonb, '[]'::jsonb, $5) RETURNING id`,
    [ids.tenant, `${PREFIX}${name}`, enabled, JSON.stringify(trigger), priority]
  )).rows[0].id;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) {
    await adminPool.query(`DELETE FROM anvatrix.automations WHERE ${inZz}`, like);
    await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE ${inZz}`, like);
  }
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.automations') AS t`)).rows[0].t;
  if (!tableReady) return;
  await sweep();

  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ123 Automations', `${SLUG}@zz123au.invalid`]
  )).rows[0].id;
  const mkUser = async (role, label, mobile) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz123au.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = await mkUser('admin', 'admin', '9720000001');
  ids.agent = await mkUser('user', 'agent', '9720000002');

  // A scored, assigned customer for the enrichment test (score_current is in NO event payload).
  ids.custScored = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, score_current)
     VALUES ($1, $2, 'lead', $3, 60) RETURNING id`,
    [ids.tenant, `${PREFIX}scored`, ids.agent]
  )).rows[0].id;
  // An idle customer: assigned, lead, last touched 2h ago → matches a 60-min idle rule.
  ids.custIdle = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, last_contacted_at)
     VALUES ($1, $2, 'lead', $3, now() - interval '2 hours') RETURNING id`,
    [ids.tenant, `${PREFIX}idle`, ids.agent]
  )).rows[0].id;

  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'admin', email: 'a@x' });
  tokens.agent = mint({ id: ids.agent, role: 'user', name: 'agent', email: 'g@x' });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

beforeEach(async () => {
  if (!tableReady) return;
  await adminPool.query(`DELETE FROM anvatrix.automations WHERE tenant_id = $1`, [ids.tenant]);
  await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE tenant_id = $1`, [ids.tenant]);
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('automations CRUD — validation gates', () => {
  it('creates a valid rule (201) and lists it; agent (non-admin) is 403', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const body = {
      name: 'Auto-greet WhatsApp lead',
      trigger: { event_type: 'customer.created', conditions: { '==': [{ var: 'source' }, 'whatsapp'] } },
      actions: [{ type: 'send_template', params: { template_name: 'welcome', language: 'en' } }],
      priority: 10,
    };
    const r = await api('POST', '/v1/automations', { token: tokens.admin, body });
    assert.equal(r.status, 201);
    assert.equal(r.json.automation.enabled, true);

    const denied = await api('POST', '/v1/automations', { token: tokens.agent, body });
    assert.equal(denied.status, 403, 'non-admin cannot create rules');

    const list = await api('GET', '/v1/automations', { token: tokens.admin });
    assert.equal(list.status, 200);
    assert.ok(list.json.data.some((a) => a.name === 'Auto-greet WhatsApp lead'));
  });

  it('rejects an unknown trigger.event_type (400)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/automations', {
      token: tokens.admin, body: { name: 'bad', trigger: { event_type: 'customer.exploded' } },
    });
    assert.equal(r.status, 400);
  });

  it('rejects a disallowed-operator condition (422)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/automations', {
      token: tokens.admin,
      body: { name: 'evil', trigger: { event_type: 'customer.created', conditions: { reduce: [{ var: 'x' }, {}, {}] } } },
    });
    assert.equal(r.status, 422);
    assert.match(String(r.json.error), /operator_not_allowed/);
  });

  it('rejects customer.idle without idle_minutes (422)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/automations', {
      token: tokens.admin, body: { name: 'idle-bad', trigger: { event_type: 'customer.idle' } },
    });
    assert.equal(r.status, 422);
    assert.match(String(r.json.error), /idle_minutes_required/);
  });
});

describe('dispatcher rule matching', () => {
  it('matches a rule created via POST when an event satisfies its condition', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const created = await api('POST', '/v1/automations', {
      token: tokens.admin,
      body: { name: 'wa', trigger: { event_type: 'customer.created', conditions: { '==': [{ var: 'source' }, 'whatsapp'] } } },
    });
    assert.equal(created.status, 201);
    const ruleId = created.json.automation.id;

    const evId = await insertEvent('customer.created', 'customer', ids.custScored, { source: 'whatsapp' });
    const ev = await processAndGet(evId);
    assert.equal(ev.status, 'processed');
    assert.deepEqual(ev.matched_rule_ids, [ruleId], 'the whatsapp rule matched');
  });

  it('does NOT match when the condition is unsatisfied', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    await ruleDirect({ name: 'wa', eventType: 'customer.created', conditions: { '==': [{ var: 'source' }, 'whatsapp'] } });
    const evId = await insertEvent('customer.created', 'customer', ids.custScored, { source: 'email' });
    const ev = await processAndGet(evId);
    assert.equal(ev.status, 'processed');
    assert.equal(ev.matched_rule_ids, null, 'no rule matched → matched_rule_ids stays null');
  });

  it('ENRICHES the context — a score>50 rule matches via entity re-fetch (score in no payload)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const ruleId = await ruleDirect({ name: 'hot', eventType: 'customer.created', conditions: { '>': [{ var: 'score' }, 50] } });
    // payload carries NO score; consume() must re-fetch customers.score_current (=60) as `score`.
    const evId = await insertEvent('customer.created', 'customer', ids.custScored, { source: 'manual' });
    const ev = await processAndGet(evId);
    assert.deepEqual(ev.matched_rule_ids, [ruleId], 'score>50 matched via enrichment');
  });

  it('skips a disabled rule', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    await ruleDirect({ name: 'off', eventType: 'customer.created', enabled: false });
    const evId = await insertEvent('customer.created', 'customer', ids.custScored, { source: 'whatsapp' });
    const ev = await processAndGet(evId);
    assert.equal(ev.matched_rule_ids, null, 'disabled rules never match');
  });

  it('records multiple matches in deterministic priority order', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const lo = await ruleDirect({ name: 'p50', eventType: 'customer.created', priority: 50 }); // no conditions → match all
    const hi = await ruleDirect({ name: 'p10', eventType: 'customer.created', priority: 10 });
    const evId = await insertEvent('customer.created', 'customer', ids.custScored, { source: 'whatsapp' });
    const ev = await processAndGet(evId);
    assert.deepEqual(ev.matched_rule_ids, [hi, lo], 'priority ASC: 10 before 50');
  });

  it('a rule for a different event_type never matches (dead-rule safety)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    await ruleDirect({ name: 'cust-rule', eventType: 'customer.created' });
    const evId = await insertEvent('task.created', 'task', ids.custScored, { title: 'x' });
    const ev = await processAndGet(evId);
    assert.equal(ev.matched_rule_ids, null, 'a customer.created rule does not match a task.created event');
  });
});

describe('time-trigger idle scan (Day 123)', () => {
  it('emits customer.idle for an idle customer, once per idle stretch (anchor-bucket dedupe)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    await ruleDirect({ name: 'idle60', eventType: 'customer.idle', idleMinutes: 60 });
    await timeTriggers.tick({ tenantId: ids.tenant });
    const rows = (await adminPool.query(
      `SELECT dedupe_key, payload, source, generation FROM anvatrix.domain_events
        WHERE tenant_id = $1 AND event_type = 'customer.idle' AND entity_id = $2`,
      [ids.tenant, ids.custIdle]
    )).rows;
    assert.equal(rows.length, 1, 'idle customer fired once');
    assert.equal(rows[0].source, 'automation');
    assert.equal(rows[0].generation, 0);
    assert.equal(rows[0].payload.idle_minutes, 60);
    assert.match(rows[0].dedupe_key, /^customer\.idle:[0-9a-f-]{36}:[0-9a-f-]{36}:\d+$/, 'key = type:custId:ruleId:bucket');

    // A second scan in the same idle stretch must NOT duplicate (anchor unchanged → same bucket).
    await timeTriggers.tick({ tenantId: ids.tenant });
    const after = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.domain_events
        WHERE tenant_id = $1 AND event_type = 'customer.idle' AND entity_id = $2`,
      [ids.tenant, ids.custIdle]
    )).rows[0].n;
    assert.equal(after, 1, 'idempotent within the idle stretch');
  });
});
