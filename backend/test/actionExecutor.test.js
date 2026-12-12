// ============================================================================
// Day 124 — Action library, end-to-end (§7.11). A matched rule's actions EXECUTE (idempotent,
// retried) when the dispatcher drains the event. Covers per-type CRUD validation (incl. SSRF +
// trigger/action compatibility), the DB actions (tag_add/move_stage/create_task/assign_lead/
// escalate), the generation-based anti-loop cap, and consent-blocked send_template.
//
// ISOLATION: each test gets its OWN tenant (newEnv) so dispatcher.tick({tenantId}) is fully
// disjoint — the cross-tenant dispatcher + cascading child events can't let one test's rules/events
// interfere with another's, regardless of runner concurrency. Live Neon DB; ONLY `zz124ax-` rows
// (collision-free), FK-safe teardown. SELF-SKIPS if automation_action_log is not migrated. External
// sends are NOT exercised against real providers — only the consent-BLOCKED path + SSRF rejection.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const dispatcher = require('../src/jobs/automationDispatcher');
const { config } = require('../src/config');

const PREFIX = 'zz124ax-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'automation_action_log not migrated — run: node db/run-sql.js migrate-automation-action-log.sql && npm run migrate:rls';

let server; let BASE; let tableReady = false;
let seq = 0;

// A fresh, isolated tenant (+ agent + super_admin fallback) per test.
async function newEnv() {
  seq += 1;
  const slug = `${PREFIX}${RUN}-${seq}`;
  const tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, 'ZZ124', `${slug}@zz124ax.invalid`]
  )).rows[0].id;
  const mkUser = async (role, label, mob) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash) VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [tenant, role, label, mob, `${slug}-${label}@zz124ax.invalid`, FAKE_HASH]
  )).rows[0].id;
  const agent = await mkUser('user', 'agent', `97${String(seq).padStart(8, '0')}`);
  const superAdmin = await mkUser('super_admin', 'owner', `98${String(seq).padStart(8, '0')}`);
  const admin = await mkUser('admin', 'admin', `99${String(seq).padStart(8, '0')}`);
  const token = signAccessToken({ id: admin, tenant_id: tenant, branch_id: null, role: 'admin', name: 'admin', email: 'a@x', token_version: 1 });
  return { tenant, agent, superAdmin, admin, token };
}

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  let json = null; if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function mkCustomer(env, { lifecycle = 'lead', assigned = null, doNotContact = false } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, do_not_contact, phone_e164)
     VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
    [env.tenant, `${PREFIX}c`, lifecycle, assigned, doNotContact, `+9199${Math.floor(Math.random() * 100000000)}`]
  )).rows[0].id;
}
async function rule(env, { eventType, actions, conditions = null, priority = 100, idleMinutes = null }) {
  const trigger = { event_type: eventType };
  if (conditions !== null) trigger.conditions = conditions;
  if (idleMinutes !== null) trigger.idle_minutes = idleMinutes;
  return (await adminPool.query(
    `INSERT INTO anvatrix.automations (tenant_id, name, enabled, trigger, actions, priority)
     VALUES ($1, $2, TRUE, $3::jsonb, $4::jsonb, $5) RETURNING id`,
    [env.tenant, `${PREFIX}r`, JSON.stringify(trigger), JSON.stringify(actions), priority]
  )).rows[0].id;
}
async function emitEvent(env, eventType, entityType, entityId, payload, generation = 0) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, payload, generation)
     VALUES ($1, $2, $3, $4, $5::jsonb, $6) RETURNING id`,
    [env.tenant, eventType, entityType, entityId, JSON.stringify(payload || {}), generation]
  )).rows[0].id;
}
const drain = (env) => dispatcher.tick({ tenantId: env.tenant });
const customer = (id) => adminPool.query(`SELECT lifecycle_stage, assigned_agent_id, tags FROM anvatrix.customers WHERE id=$1`, [id]).then((r) => r.rows[0]);
const actionLog = (env, eventId) => adminPool.query(`SELECT action_type, status FROM anvatrix.automation_action_log WHERE tenant_id=$1 AND event_id=$2 ORDER BY action_index`, [env.tenant, eventId]).then((r) => r.rows);

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['automation_action_log', 'automations', 'domain_events', 'tasks', 'notifications', 'customers', 'users']) {
    if (['automation_action_log', 'automations', 'domain_events'].includes(t) && !tableReady) continue;
    await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inZz}`, like);
  }
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.automation_action_log') AS t`)).rows[0].t;
  if (!tableReady) return;
  await sweep();
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (server) await new Promise((r) => server.close(r)); if (tableReady) await sweep(); }
  finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('action validation (CRUD)', () => {
  it('accepts a valid multi-action rule (201)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const r = await api('POST', '/v1/automations', { token: env.token, body: {
      name: 'multi', trigger: { event_type: 'customer.created' },
      actions: [{ type: 'tag_add', params: { tag: 'new' } }, { type: 'create_task', params: { title: 'Call' } }],
    } });
    assert.equal(r.status, 201);
  });
  it('rejects an unknown action type (400)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const r = await api('POST', '/v1/automations', { token: env.token, body: {
      name: 'x', trigger: { event_type: 'customer.created' }, actions: [{ type: 'launch_missiles', params: {} }] } });
    assert.equal(r.status, 400);
  });
  it('rejects a non-https / private webhook URL (422)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const http = await api('POST', '/v1/automations', { token: env.token, body: {
      name: 'w1', trigger: { event_type: 'customer.created' }, actions: [{ type: 'webhook_call', params: { url: 'http://example.com/hook' } }] } });
    assert.equal(http.status, 422);
    const priv = await api('POST', '/v1/automations', { token: env.token, body: {
      name: 'w2', trigger: { event_type: 'customer.created' }, actions: [{ type: 'webhook_call', params: { url: 'https://169.254.169.254/latest/meta-data' } }] } });
    assert.equal(priv.status, 422);
    assert.match(String(priv.json.error), /private_address/);
  });
  it('rejects send_template on an attendance trigger (422 incompatible)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const r = await api('POST', '/v1/automations', { token: env.token, body: {
      name: 'att', trigger: { event_type: 'attendance.punched_in' },
      actions: [{ type: 'send_template', params: { template_name: 'welcome', language: 'en' } }] } });
    assert.equal(r.status, 422);
    assert.match(String(r.json.error), /incompatible_with_attendance/);
  });
});

describe('action execution', () => {
  it('tag_add adds the tag (idempotent on a repeat event)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const cust = await mkCustomer(env);
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'hot' } }] });
    const e1 = await emitEvent(env, 'customer.created', 'customer', cust, { source: 'manual' });
    await drain(env);
    assert.deepEqual((await customer(cust)).tags, ['hot']);
    assert.deepEqual(await actionLog(env, e1), [{ action_type: 'tag_add', status: 'done' }]);
    await emitEvent(env, 'customer.created', 'customer', cust, { source: 'manual' });
    await drain(env);
    assert.deepEqual((await customer(cust)).tags, ['hot'], 'tag stays a set on a repeat event');
  });

  it('move_stage moves lifecycle AND emits a child stage_changed at generation+1', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const cust = await mkCustomer(env, { lifecycle: 'lead' });
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'move_stage', params: { lifecycle_stage: 'opportunity' } }] });
    await emitEvent(env, 'customer.created', 'customer', cust, {});
    await drain(env);
    assert.equal((await customer(cust)).lifecycle_stage, 'opportunity');
    const child = (await adminPool.query(
      `SELECT generation, payload FROM anvatrix.domain_events
        WHERE tenant_id=$1 AND entity_id=$2 AND event_type='customer.stage_changed' AND source='automation'`,
      [env.tenant, cust])).rows;
    assert.equal(child.length, 1, 'a child stage_changed was emitted');
    assert.equal(child[0].generation, 1, 'child is generation 1 (anti-loop)');
    assert.equal(child[0].payload.to, 'opportunity');
  });

  it('create_task inserts a task for the customer', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const cust = await mkCustomer(env);
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'create_task', params: { title: 'Welcome call', due_in_minutes: 60 } }] });
    await emitEvent(env, 'customer.created', 'customer', cust, {});
    await drain(env);
    const tasks = (await adminPool.query(`SELECT title FROM anvatrix.tasks WHERE tenant_id=$1 AND customer_id=$2`, [env.tenant, cust])).rows;
    assert.equal(tasks.length, 1);
    assert.equal(tasks[0].title, 'Welcome call');
  });

  it('assign_lead assigns an unassigned lead (and only_if_unassigned skips an assigned one)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const unassigned = await mkCustomer(env, { assigned: null });
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'assign_lead', params: {} }] });
    await emitEvent(env, 'customer.created', 'customer', unassigned, {});
    await drain(env);
    assert.ok((await customer(unassigned)).assigned_agent_id, 'an unassigned lead got an owner (super_admin fallback)');

    const assigned = await mkCustomer(env, { assigned: env.agent });
    const e = await emitEvent(env, 'customer.created', 'customer', assigned, {});
    await drain(env);
    assert.equal((await customer(assigned)).assigned_agent_id, env.agent, 'an already-assigned lead is untouched');
    assert.deepEqual(await actionLog(env, e), [{ action_type: 'assign_lead', status: 'skipped' }]);
  });

  it('escalate writes an automation.escalation notification to the assigned agent', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const cust = await mkCustomer(env, { assigned: env.agent });
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'escalate', params: { note: 'VIP lead' } }] });
    await emitEvent(env, 'customer.created', 'customer', cust, {});
    await drain(env);
    const n = (await adminPool.query(
      `SELECT title, body FROM anvatrix.notifications WHERE tenant_id=$1 AND user_id=$2 AND event_type='automation.escalation'`,
      [env.tenant, env.agent])).rows;
    assert.equal(n.length, 1);
    assert.equal(n[0].body, 'VIP lead');
  });

  it('send_template is BLOCKED for a do_not_contact customer (no send; logged blocked)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const cust = await mkCustomer(env, { doNotContact: true });
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'send_template', params: { template_name: 'welcome', language: 'en' } }] });
    const e = await emitEvent(env, 'customer.created', 'customer', cust, {});
    await drain(env);
    const log = await actionLog(env, e);
    assert.equal(log.length, 1);
    assert.equal(log[0].action_type, 'send_template');
    assert.equal(log[0].status, 'blocked', 'consent gate blocked the send → no WhatsApp dispatched');
  });
});

describe('anti-loop generation cap', () => {
  it('does NOT execute actions for an event at the generation cap', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const env = await newEnv();
    const cust = await mkCustomer(env);
    await rule(env, { eventType: 'customer.created', actions: [{ type: 'tag_add', params: { tag: 'capped' } }] });
    const e = await emitEvent(env, 'customer.created', 'customer', cust, {}, config.automation.maxGeneration);
    await drain(env);
    const ev = (await adminPool.query(`SELECT status, last_error, matched_rule_ids FROM anvatrix.domain_events WHERE id=$1`, [e])).rows[0];
    assert.equal(ev.status, 'processed');
    assert.equal(ev.last_error, 'generation_cap');
    assert.equal(ev.matched_rule_ids, null, 'capped before matching');
    assert.deepEqual((await customer(cust)).tags, [], 'the tag_add action did NOT run');
    assert.deepEqual(await actionLog(env, e), [], 'no action log rows for a capped event');
  });
});
