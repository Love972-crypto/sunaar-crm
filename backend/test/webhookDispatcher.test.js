// ============================================================================
// Day 132-134 — Outbound webhook dispatcher engine (Sprint 27). End-to-end coverage of
// jobs/webhookDispatcher.js: fan-out (domain_events → webhook_deliveries, idempotent, event-type
// + created_at filtered), signed delivery, and the 1m→5m→…→dead retry ladder.
//
// HERMETIC: the SSRF guard (actionExecutor.assertPublicHttpsUrl) blocks loopback/private targets,
// so we stub dns.promises.lookup (the SAME object actionExecutor captured) to a public IP and stub
// global.fetch — no real network. Live Neon DB, ONLY `zz132wd-` rows. SELF-SKIPS if not migrated.
// ============================================================================
const { describe, it, before, beforeEach, after } = require('node:test');
const assert = require('node:assert/strict');

const { pool, adminPool } = require('../src/db');
const dispatcher = require('../src/jobs/webhookDispatcher');
const webhookSign = require('../src/services/webhookSign');
const { encrypt } = require('../src/services/encrypt');

const PREFIX = 'zz132wd-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const KNOWN_SECRET = 'whsec_dispatcher_known_secret';
const SKIP = 'webhook tables not migrated — run the tenant-webhooks + webhook-deliveries migrations + npm run migrate:rls';

let tableReady = false;
const ids = { tenant: null };

// ── network stubs ───────────────────────────────────────────────────────────────
let fetchCalls = [];
let fetchResponder = null; // (url, opts) => { ok, status, body }
const { EventEmitter } = require('node:events');
const nodeHttps = require('node:https');
const realHttpsRequest = nodeHttps.request; // dispatcher delivers via node:https (IP-pinned, anti-rebind)
const dnsPromises = require('node:dns').promises;
const realLookup = dnsPromises.lookup;

async function mkSubscription({ url = 'https://hooks.example.test/in', eventTypes = ['customer.created'], active = true, createdAgoMins = 60 } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenant_webhooks (tenant_id, name, webhook_url, secret_enc, event_types, is_active, created_at)
     VALUES ($1, 'hook', $2, $3, $4, $5, now() - make_interval(mins => $6)) RETURNING id`,
    [ids.tenant, url, encrypt(KNOWN_SECRET), eventTypes, active, createdAgoMins]
  )).rows[0].id;
}

async function insertEvent({ eventType = 'customer.created', payload = { source: 'whatsapp' }, occurredAgoMins = 0 } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, payload, status, occurred_at, webhook_fanned_at)
     VALUES ($1, $2, 'customer', gen_random_uuid(), $3::jsonb, 'pending', now() - make_interval(mins => $4), NULL) RETURNING id`,
    [ids.tenant, eventType, JSON.stringify(payload), occurredAgoMins]
  )).rows[0].id;
}

async function deliveriesFor(tenantWebhookId) {
  return (await adminPool.query(
    // backoff_min = next_attempt_at - last_attempt_at: both are set in the SAME finalize UPDATE
    // (now() vs now()+make_interval), so the delta is EXACTLY the scheduled interval — immune to
    // client/round-trip latency (unlike next_attempt_at - now(), which drifts on a slow DB).
    `SELECT id, event_id, event_type, status, retry_count, last_error, response_status,
            EXTRACT(EPOCH FROM (next_attempt_at - last_attempt_at))/60 AS backoff_min
       FROM anvatrix.webhook_deliveries WHERE tenant_webhook_id = $1 ORDER BY id`,
    [tenantWebhookId]
  )).rows;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) {
    await adminPool.query(`DELETE FROM anvatrix.webhook_deliveries WHERE ${inZz}`, like);
    await adminPool.query(`DELETE FROM anvatrix.tenant_webhooks WHERE ${inZz}`, like);
    await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE ${inZz}`, like);
  }
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.webhook_deliveries') AS t`)).rows[0].t;
  if (!tableReady) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ132 Dispatcher', `${SLUG}@zz132wd.invalid`]
  )).rows[0].id;

  // Hermetic SSRF + network: resolve any hostname to a public IP, intercept every POST.
  dnsPromises.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
  // The dispatcher delivers via https.request(url, opts, cb) + req.end(body) (IP-pinned, anti-rebind).
  // Stub it: record the call (url + opts.headers + the body from req.end) and drive a fake response.
  nodeHttps.request = (url, opts, cb) => {
    const req = new EventEmitter();
    req.write = () => {};
    req.destroy = () => {};
    req.end = (body) => {
      const callOpts = { ...opts, body };
      fetchCalls.push({ url, opts: callOpts });
      const r = fetchResponder ? fetchResponder(url, callOpts) : { ok: true, status: 200, body: 'ok' };
      const res = new EventEmitter();
      res.statusCode = r.status;
      res.setEncoding = () => {};
      res.destroy = () => { setImmediate(() => res.emit('close')); };
      setImmediate(() => {
        cb(res);
        setImmediate(() => {
          if (r.body != null && r.body !== '') res.emit('data', String(r.body));
          res.emit('end');
        });
      });
    };
    return req;
  };
});

beforeEach(async () => {
  if (!tableReady) return;
  fetchCalls = [];
  fetchResponder = null;
  await adminPool.query(`DELETE FROM anvatrix.webhook_deliveries WHERE tenant_id = $1`, [ids.tenant]);
  await adminPool.query(`DELETE FROM anvatrix.tenant_webhooks WHERE tenant_id = $1`, [ids.tenant]);
  await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE tenant_id = $1`, [ids.tenant]);
});

after(async () => {
  try {
    nodeHttps.request = realHttpsRequest;
    dnsPromises.lookup = realLookup;
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('fan-out', () => {
  it('fans a subscribed event to a delivery, signs + POSTs it, marks the event fanned + delivered', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription({ eventTypes: ['customer.created'] });
    const ev = await insertEvent({ eventType: 'customer.created', payload: { source: 'whatsapp', lifecycle_stage: 'lead' } });
    fetchResponder = () => ({ ok: true, status: 200, body: 'received' });

    await dispatcher.tick({ tenantId: ids.tenant });

    const rows = await deliveriesFor(sub);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].status, 'delivered');
    assert.equal(rows[0].event_id, ev);
    assert.equal(rows[0].response_status, 200);

    const fanned = (await adminPool.query(`SELECT webhook_fanned_at FROM anvatrix.domain_events WHERE id = $1`, [ev])).rows[0];
    assert.ok(fanned.webhook_fanned_at, 'the source event is stamped fanned');

    // the POST carried a VALID signature over the exact body
    const call = fetchCalls.find((c) => String(c.url).includes('hooks.example.test'));
    assert.ok(call, 'a POST was made');
    const sigHeader = call.opts.headers[webhookSign.HEADER];
    assert.equal(webhookSign.verify(KNOWN_SECRET, sigHeader, call.opts.body), true, 'signature verifies with the subscription secret');
    const body = JSON.parse(call.opts.body);
    assert.equal(body.type, 'customer.created');
    assert.deepEqual(body.data, { source: 'whatsapp', lifecycle_stage: 'lead' });
  });

  it('only fans SUBSCRIBED event types, and is idempotent across ticks (one delivery, no dup)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription({ eventTypes: ['customer.created'] });
    await insertEvent({ eventType: 'task.completed' }); // not subscribed → no delivery
    await insertEvent({ eventType: 'customer.created' });
    fetchResponder = () => ({ ok: true, status: 200, body: 'ok' });

    await dispatcher.tick({ tenantId: ids.tenant });
    await dispatcher.tick({ tenantId: ids.tenant }); // re-tick must not duplicate

    const cnt = (await adminPool.query(`SELECT count(*)::int n FROM anvatrix.webhook_deliveries WHERE tenant_id = $1`, [ids.tenant])).rows[0].n;
    assert.equal(cnt, 1, 'exactly one delivery (subscribed event only, no duplicate fan-out)');
  });

  it('never fans an event that occurred BEFORE the subscription was created', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription({ createdAgoMins: 60 }); // created 1h ago
    await insertEvent({ eventType: 'customer.created', occurredAgoMins: 120 }); // occurred 2h ago (pre-subscription)
    fetchResponder = () => ({ ok: true, status: 200, body: 'ok' });

    await dispatcher.tick({ tenantId: ids.tenant });

    const rows = await deliveriesFor(sub);
    assert.equal(rows.length, 0, 'no delivery for a pre-subscription event');
    const unfanned = (await adminPool.query(`SELECT count(*)::int n FROM anvatrix.domain_events WHERE tenant_id = $1 AND webhook_fanned_at IS NULL`, [ids.tenant])).rows[0].n;
    assert.equal(unfanned, 0, 'the event is still marked fanned (won\'t be reprocessed)');
  });

  it('does not deliver to an INACTIVE subscription', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription({ active: false });
    // an inactive subscription is skipped at fan-out → no delivery row at all
    await insertEvent({ eventType: 'customer.created' });
    fetchResponder = () => ({ ok: true, status: 200, body: 'ok' });
    await dispatcher.tick({ tenantId: ids.tenant });
    assert.equal((await deliveriesFor(sub)).length, 0);
    assert.equal(fetchCalls.length, 0, 'no POST for an inactive subscription');
  });
});

describe('retry ladder (1m → 5m → … → dead)', () => {
  it('schedules the first retry ~1 minute out on a 5xx, recording the error', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription();
    await insertEvent({ eventType: 'customer.created' });
    fetchResponder = () => ({ ok: false, status: 500, body: 'boom' });

    await dispatcher.tick({ tenantId: ids.tenant });

    const d = (await deliveriesFor(sub))[0];
    assert.equal(d.status, 'retry');
    assert.equal(d.retry_count, 1);
    assert.equal(d.last_error, 'http_500');
    assert.equal(d.response_status, 500);
    // Tolerance is 0.5 min, not 0.05. The ladder is 1m -> 5m -> 30m -> 2h -> 6h
    // -> 24h, so the nearest wrong answer is 5 minutes away: half a minute still
    // identifies the step beyond doubt. The old 3-second window was measuring
    // clock precision, not the ladder, and it failed under `--test-concurrency=4`
    // while passing in isolation (D-334).
    assert.ok(Math.abs(Number(d.backoff_min) - 1) < 0.5, `first backoff is the 1-minute step (got ${d.backoff_min})`);
  });

  it('uses the 5-minute step on the second failure', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription();
    const dId = (await adminPool.query(
      `INSERT INTO anvatrix.webhook_deliveries (tenant_id, tenant_webhook_id, event_id, event_type, payload, status, retry_count, next_attempt_at)
       VALUES ($1, $2, gen_random_uuid(), 'customer.created', '{}', 'retry', 1, now()) RETURNING id`,
      [ids.tenant, sub]
    )).rows[0].id;
    fetchResponder = () => ({ ok: false, status: 502, body: 'bad gw' });

    await dispatcher.tick({ tenantId: ids.tenant });

    const d = (await adminPool.query(
      `SELECT status, retry_count, EXTRACT(EPOCH FROM (next_attempt_at - last_attempt_at))/60 AS m FROM anvatrix.webhook_deliveries WHERE id = $1`, [dId]
    )).rows[0];
    assert.equal(d.status, 'retry');
    assert.equal(d.retry_count, 2);
    // 1 min tolerance: the neighbouring rungs are 1 and 30, so this cannot
    // mistake one step for another. See the note on the first-retry assertion.
    assert.ok(Math.abs(Number(d.m) - 5) < 1, `second backoff is the 5-minute step (got ${d.m})`);
  });

  it('sidelines to DEAD once the ladder is exhausted (7th attempt)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription();
    const dId = (await adminPool.query(
      `INSERT INTO anvatrix.webhook_deliveries (tenant_id, tenant_webhook_id, event_id, event_type, payload, status, retry_count, next_attempt_at)
       VALUES ($1, $2, gen_random_uuid(), 'customer.created', '{}', 'retry', 6, now()) RETURNING id`,
      [ids.tenant, sub]
    )).rows[0].id;
    fetchResponder = () => ({ ok: false, status: 503, body: 'down' });

    await dispatcher.tick({ tenantId: ids.tenant });

    const d = (await adminPool.query(`SELECT status, retry_count FROM anvatrix.webhook_deliveries WHERE id = $1`, [dId])).rows[0];
    assert.equal(d.status, 'dead', 'a 7th failure (past the 6-step ladder) is dead');
    assert.equal(d.retry_count, 7);
  });

  it('delivers successfully on a 2xx after a prior failure (recovery)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const sub = await mkSubscription();
    const dId = (await adminPool.query(
      `INSERT INTO anvatrix.webhook_deliveries (tenant_id, tenant_webhook_id, event_id, event_type, payload, status, retry_count, next_attempt_at)
       VALUES ($1, $2, gen_random_uuid(), 'customer.created', '{}', 'retry', 2, now()) RETURNING id`,
      [ids.tenant, sub]
    )).rows[0].id;
    fetchResponder = () => ({ ok: true, status: 200, body: 'ok now' });

    await dispatcher.tick({ tenantId: ids.tenant });

    const d = (await adminPool.query(`SELECT status, delivered_at, last_error FROM anvatrix.webhook_deliveries WHERE id = $1`, [dId])).rows[0];
    assert.equal(d.status, 'delivered');
    assert.ok(d.delivered_at);
    assert.equal(d.last_error, null);
  });
});
