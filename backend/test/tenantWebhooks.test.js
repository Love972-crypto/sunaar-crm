// ============================================================================
// Day 131/136/138 — Outbound tenant webhook ADMIN API (Sprint 27/28). Route-level coverage for
// routes/tenantWebhooks.js: subscription CRUD + validation + SSRF screen + secret rotation + test
// ping, the delivery ledger list/detail/replay, and the Anvatrix-Api-Version downgrade on the
// subscription shape. Live Neon DB, ONLY `zz131wh-` rows, FK-safe teardown. SELF-SKIPS if the
// tenant_webhooks table is not migrated.
// ============================================================================
const { describe, it, before, beforeEach, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { encrypt } = require('../src/services/encrypt');

const PREFIX = 'zz131wh-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.tenant_webhooks not migrated — run: node db/run-sql.js migrate-tenant-webhooks.sql && node db/run-sql.js migrate-webhook-deliveries.sql && npm run migrate:rls';

let server; let BASE; let tableReady = false;
const ids = { tenant: null, admin: null, agent: null };
const tokens = {};

async function api(method, path, { token, body, version } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  if (version) h['anvatrix-api-version'] = version;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({ id: u.id, tenant_id: ids.tenant, branch_id: null, role: u.role, name: u.name, email: u.email, token_version: 1 });
}

// Create a subscription DIRECTLY on adminPool (autocommit → immediately visible), so a follow-up
// adminPool insertDelivery never races the async tenantContext COMMIT of an API create.
async function mkSubDirect({ url = 'https://example.com/webhook', eventTypes = ['customer.created'], active = true } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenant_webhooks (tenant_id, name, webhook_url, secret_enc, event_types, is_active, created_at)
     VALUES ($1, 'direct', $2, $3, $4, $5, now() - interval '1 hour') RETURNING id`,
    [ids.tenant, url, encrypt('whsec_direct'), eventTypes, active]
  )).rows[0].id;
}

async function insertDelivery(webhookId, { eventId = null, eventType = 'customer.created', status = 'pending', retry = 0, payload = {} } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.webhook_deliveries
       (tenant_id, tenant_webhook_id, event_id, event_type, payload, status, retry_count, next_attempt_at)
     VALUES ($1, $2, $3, $4, $5::jsonb, $6, $7, now()) RETURNING id`,
    [ids.tenant, webhookId, eventId, eventType, JSON.stringify(payload), status, retry]
  )).rows[0].id;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) {
    await adminPool.query(`DELETE FROM anvatrix.webhook_deliveries WHERE ${inZz}`, like);
    await adminPool.query(`DELETE FROM anvatrix.tenant_webhooks WHERE ${inZz}`, like);
  }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.tenant_webhooks') AS t`)).rows[0].t;
  if (!tableReady) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ131 Webhooks', `${SLUG}@zz131wh.invalid`]
  )).rows[0].id;
  const mkUser = async (role, label, mobile) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz131wh.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = await mkUser('admin', 'admin', '9730000001');
  ids.agent = await mkUser('user', 'agent', '9730000002');
  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'admin', email: 'a@x' });
  tokens.agent = mint({ id: ids.agent, role: 'user', name: 'agent', email: 'g@x' });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

beforeEach(async () => {
  if (!tableReady) return;
  await adminPool.query(`DELETE FROM anvatrix.webhook_deliveries WHERE tenant_id = $1`, [ids.tenant]);
  await adminPool.query(`DELETE FROM anvatrix.tenant_webhooks WHERE tenant_id = $1`, [ids.tenant]);
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

const validBody = { name: 'My hook', webhook_url: 'https://example.com/webhook', event_types: ['customer.created', 'task.completed'] };

describe('webhook-subscriptions — CRUD + validation', () => {
  it('creates a subscription (201) returning the secret ONCE; agent is 403; list hides the secret', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: validBody });
    assert.equal(r.status, 201);
    assert.match(r.json.signing_secret, /^whsec_/);
    assert.equal(r.json.subscription.has_secret, true);
    assert.equal(r.json.subscription.signing_secret, undefined, 'the subscription object never carries the secret');
    assert.deepEqual(r.json.subscription.event_types, ['customer.created', 'task.completed']);

    const denied = await api('POST', '/v1/webhook-subscriptions', { token: tokens.agent, body: validBody });
    assert.equal(denied.status, 403);

    const list = await api('GET', '/v1/webhook-subscriptions', { token: tokens.admin });
    assert.equal(list.status, 200);
    assert.equal(list.json.data.length, 1);
    assert.equal(list.json.data[0].has_secret, true);
    assert.ok(!('secret_enc' in list.json.data[0]) && !('signing_secret' in list.json.data[0]));
    assert.ok(Array.isArray(list.json.event_types) && list.json.event_types.includes('customer.created'), 'catalog of subscribable types returned');
  });

  it('rejects a non-https URL (422)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: { ...validBody, webhook_url: 'http://example.com/x' } });
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'webhook_must_be_https');
  });

  it('rejects a private-IP URL (422 SSRF screen)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: { ...validBody, webhook_url: 'https://10.0.0.1/x' } });
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'webhook_private_address_blocked');
  });

  it('rejects IPv6-embedded IPv4 SSRF bypasses to cloud metadata (422)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    // The URL parser normalizes these embedded-IPv4 forms to hex (::ffff:a9fe:a9fe / ::a9fe:a9fe); the
    // screen must canonicalize the embedded IPv4 and block it (else: full-read SSRF to the metadata svc).
    for (const url of [
      'https://[0:0:0:0:0:ffff:169.254.169.254]/latest/meta-data/', // IPv4-mapped (::ffff:)
      'https://[::169.254.169.254]/latest/meta-data/', // IPv4-compatible (::/96)
    ]) {
      const r = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: { ...validBody, webhook_url: url } });
      assert.equal(r.status, 422, `expected 422 for ${url}`);
      assert.equal(r.json.error, 'webhook_private_address_blocked', `expected blocked for ${url}`);
    }
  });

  it('rejects an unknown event_type (400) and an empty event_types[] (400)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const bad = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: { ...validBody, event_types: ['customer.exploded'] } });
    assert.equal(bad.status, 400);
    const empty = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: { ...validBody, event_types: [] } });
    assert.equal(empty.status, 400);
  });

  it('patches event_types + is_active, then rotates the secret (new ≠ old)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const created = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: validBody });
    const id = created.json.subscription.id;
    const secret1 = created.json.signing_secret;

    const patched = await api('PATCH', `/v1/webhook-subscriptions/${id}`, { token: tokens.admin, body: { event_types: ['customer.assigned'], is_active: false } });
    assert.equal(patched.status, 200);
    assert.deepEqual(patched.json.subscription.event_types, ['customer.assigned']);
    assert.equal(patched.json.subscription.is_active, false);

    const rotated = await api('POST', `/v1/webhook-subscriptions/${id}/rotate`, { token: tokens.admin });
    assert.equal(rotated.status, 200);
    assert.match(rotated.json.signing_secret, /^whsec_/);
    assert.notEqual(rotated.json.signing_secret, secret1, 'rotation yields a fresh secret');
  });

  it('queues a test ping (202) → a webhook_deliveries row with event_id NULL', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const created = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: validBody });
    const id = created.json.subscription.id;
    const ping = await api('POST', `/v1/webhook-subscriptions/${id}/test`, { token: tokens.admin });
    assert.equal(ping.status, 202);
    assert.ok(ping.json.delivery_id);
    // Assert via the API (API-then-API) so we never race the test-ping's async COMMIT.
    const list = await api('GET', '/v1/webhook-deliveries', { token: tokens.admin });
    const testDelivery = list.json.data.find((d) => d.event_type === 'webhook.test');
    assert.ok(testDelivery, 'the test ping is queued as a delivery');
    assert.equal(testDelivery.event_id, null);
    assert.equal(testDelivery.status, 'pending');
  });

  it('deletes a subscription (204)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const created = await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: validBody });
    const del = await api('DELETE', `/v1/webhook-subscriptions/${created.json.subscription.id}`, { token: tokens.admin });
    assert.equal(del.status, 204);
    const list = await api('GET', '/v1/webhook-subscriptions', { token: tokens.admin });
    assert.equal(list.json.data.length, 0);
  });
});

describe('webhook-subscriptions — API version negotiation (Day 138)', () => {
  it('LATEST (no header) returns event_types[]; 2026-06-01 returns a single event_type', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    await api('POST', '/v1/webhook-subscriptions', { token: tokens.admin, body: validBody });

    const latest = await api('GET', '/v1/webhook-subscriptions', { token: tokens.admin });
    assert.deepEqual(latest.json.data[0].event_types, ['customer.created', 'task.completed']);
    assert.equal(latest.json.data[0].event_type, undefined);

    const old = await api('GET', '/v1/webhook-subscriptions', { token: tokens.admin, version: '2026-06-01' });
    assert.equal(old.status, 200);
    assert.equal(old.json.data[0].event_type, 'customer.created');
    assert.equal(old.json.data[0].event_types, undefined, 'array field removed for the old version');
  });

  it('rejects an unpublished version header (400)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('GET', '/v1/webhook-subscriptions', { token: tokens.admin, version: '2020-01-01' });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'unsupported_api_version');
  });
});

describe('webhook-deliveries — list / detail / replay (Day 136)', () => {
  it('returns the authoritative delivery event catalog', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const options = await api('GET', '/v1/webhook-deliveries/filter-options', { token: tokens.admin });
    assert.equal(options.status, 200);
    assert.ok(options.json.event_types.includes('customer.created'));
    assert.ok(options.json.event_types.includes('webhook.test'));
  });

  it('strictly rejects invalid delivery filter and paging values', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const invalidQueries = [
      'status=unknown',
      'event_type=customer.exploded',
      'http_status=600',
      'error_state=maybe',
      'created_from=2026-02-30',
      'created_from=2026-07-12&created_to=2026-07-01',
      'webhook_id=not-a-uuid',
      'before=cursor',
      'before=9999999999999999999',
      'page=0',
      'limit=201',
      'page=1&before=10',
      'unexpected=true',
    ];
    for (const query of invalidQueries) {
      const result = await api('GET', `/v1/webhook-deliveries?${query}`, { token: tokens.admin });
      assert.equal(result.status, 400, `expected invalid_query for ${query}`);
      assert.equal(result.json.error, 'invalid_query');
    }
  });

  it('applies subscription, event, status, HTTP, IST date and error filters before cursor/page rows and exact count', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const webhookId = await mkSubDirect();
    const otherWebhookId = await mkSubDirect();
    const matchingId = await insertDelivery(webhookId, { eventType: 'customer.created', status: 'dead' });
    const successId = await insertDelivery(webhookId, { eventType: 'customer.created', status: 'delivered' });
    const outsideDateId = await insertDelivery(webhookId, { eventType: 'customer.created', status: 'dead' });
    const otherSubscriptionId = await insertDelivery(otherWebhookId, { eventType: 'customer.created', status: 'dead' });
    const noResponseId = await insertDelivery(webhookId, { eventType: 'webhook.test', status: 'pending' });
    await Promise.all([
      adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET response_status = 503, last_error = 'upstream timeout', created_at = '2026-07-10T06:30:00Z'
          WHERE id = $1`,
        [matchingId]
      ),
      adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET response_status = 204, last_error = NULL, created_at = '2026-07-10T07:30:00Z'
          WHERE id = $1`,
        [successId]
      ),
      adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET response_status = 503, last_error = 'outside date', created_at = '2026-07-09T06:30:00Z'
          WHERE id = $1`,
        [outsideDateId]
      ),
      adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET response_status = 503, last_error = 'other subscription', created_at = '2026-07-10T06:30:00Z'
          WHERE id = $1`,
        [otherSubscriptionId]
      ),
      adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET response_status = NULL, last_error = NULL, created_at = '2026-07-10T08:30:00Z'
          WHERE id = $1`,
        [noResponseId]
      ),
    ]);

    const scope = new URLSearchParams({
      webhook_id: String(webhookId),
      event_type: 'customer.created',
      status: 'dead',
      http_status: '5xx',
      created_from: '2026-07-10',
      created_to: '2026-07-10',
      error_state: 'has_error',
    }).toString();
    const cursor = await api('GET', `/v1/webhook-deliveries?${scope}&limit=50`, { token: tokens.admin });
    assert.equal(cursor.status, 200);
    assert.deepEqual(cursor.json.data.map((row) => row.id), [String(matchingId)]);

    const page = await api('GET', `/v1/webhook-deliveries?${scope}&page=1&limit=50`, { token: tokens.admin });
    assert.equal(page.status, 200);
    assert.equal(page.json.total, 1);
    assert.deepEqual(page.json.data.map((row) => row.id), [String(matchingId)]);

    const storedNoResponse = (await adminPool.query(
      `SELECT tenant_webhook_id, event_type, response_status, last_error
         FROM anvatrix.webhook_deliveries WHERE id = $1`,
      [noResponseId]
    )).rows[0];
    assert.equal(String(storedNoResponse.tenant_webhook_id), String(webhookId));
    assert.equal(storedNoResponse.event_type, 'webhook.test');
    assert.equal(storedNoResponse.response_status, null);
    assert.equal(storedNoResponse.last_error, null);

    const noResponseScope = new URLSearchParams({
      webhook_id: String(webhookId),
      event_type: 'webhook.test',
      http_status: 'none',
      error_state: 'no_error',
      page: '1',
      limit: '50',
    }).toString();
    const noResponse = await api(
      'GET',
      `/v1/webhook-deliveries?${noResponseScope}`,
      { token: tokens.admin }
    );
    assert.equal(noResponse.status, 200);
    assert.equal(noResponse.json.total, 1);
    assert.equal(noResponse.json.data[0].id, String(noResponseId));
  });

  it('lists deliveries, filters by status, and reconstructs the signed request body in detail', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const webhookId = await mkSubDirect();
    const dliv = await insertDelivery(webhookId, { eventType: 'customer.created', status: 'delivered', payload: { lifecycle_stage: 'lead' } });
    const deadDelivery = await insertDelivery(webhookId, { eventType: 'task.completed', status: 'dead' });

    const all = await api('GET', '/v1/webhook-deliveries', { token: tokens.admin });
    assert.equal(all.status, 200);
    assert.equal(all.json.data.length, 2);
    assert.ok('next_before' in all.json, 'the legacy cursor response remains unchanged');

    const dead = await api('GET', '/v1/webhook-deliveries?status=dead', { token: tokens.admin });
    assert.equal(dead.json.data.length, 1);
    assert.equal(dead.json.data[0].status, 'dead');

    const p1 = await api('GET', '/v1/webhook-deliveries?page=1&limit=1', { token: tokens.admin });
    assert.equal(p1.status, 200);
    assert.equal(p1.json.page, 1);
    assert.equal(p1.json.limit, 1);
    assert.equal(p1.json.total, 2);
    assert.equal(p1.json.data.length, 1);
    assert.equal(p1.json.data[0].id, String(deadDelivery));
    const p2 = await api('GET', '/v1/webhook-deliveries?page=2&limit=1', { token: tokens.admin });
    assert.equal(p2.json.total, 2);
    assert.equal(p2.json.data.length, 1);
    assert.notEqual(p2.json.data[0].id, p1.json.data[0].id);
    const deadPage = await api('GET', '/v1/webhook-deliveries?page=1&limit=1&status=dead', { token: tokens.admin });
    assert.equal(deadPage.json.total, 1);
    assert.equal(deadPage.json.data.length, 1);
    assert.equal(deadPage.json.data[0].status, 'dead');

    const detail = await api('GET', `/v1/webhook-deliveries/${dliv}`, { token: tokens.admin });
    assert.equal(detail.status, 200);
    const reqBody = JSON.parse(detail.json.delivery.request_body);
    assert.equal(reqBody.type, 'customer.created');
    assert.deepEqual(reqBody.data, { lifecycle_stage: 'lead' });
    assert.equal(String(reqBody.id), String(dliv));
  });

  it('replays a dead delivery → resets to pending with retry_count 0', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const webhookId = await mkSubDirect();
    const dliv = await insertDelivery(webhookId, { status: 'dead', retry: 7 });
    const replay = await api('POST', `/v1/webhook-deliveries/${dliv}/replay`, { token: tokens.admin });
    assert.equal(replay.status, 200);
    assert.equal(replay.json.status, 'pending');
    // Confirm via the API (API-then-API) to avoid racing the replay's COMMIT.
    const detail = await api('GET', `/v1/webhook-deliveries/${dliv}`, { token: tokens.admin });
    assert.equal(detail.json.delivery.status, 'pending');
    assert.equal(detail.json.delivery.retry_count, 0);
  });

  it('agent (non-admin) cannot read the delivery ledger (403)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('GET', '/v1/webhook-deliveries', { token: tokens.agent });
    assert.equal(r.status, 403);
  });
});
