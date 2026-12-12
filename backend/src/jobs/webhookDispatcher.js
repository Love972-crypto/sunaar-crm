'use strict';
// ============================================================================
// Webhook dispatcher (Day 132-134 · Sprint 27 · W27) — the consumer side of outbound tenant
// webhooks. Two phases per tick, both CROSS-TENANT on adminPool (platform_all_ policy):
//
//   FAN-OUT  — claim the oldest domain_events row WHERE webhook_fanned_at IS NULL
//              (FOR UPDATE SKIP LOCKED), INSERT one webhook_deliveries row per ACTIVE
//              subscription that subscribes to the event type AND existed when the event
//              occurred, then stamp webhook_fanned_at — ALL IN ONE TXN. Atomic: the event is
//              marked fanned IFF its deliveries exist. Idempotent via the unique
//              (tenant_webhook_id, event_id) fence, so a re-run never double-fans.
//
//   DELIVER  — claim the oldest DUE delivery (status pending/retry & next_attempt_at<=now, OR a
//              stale 'delivering' lease from a crashed attempt), mark 'delivering' + COMMIT to
//              RELEASE the row lock (the POST never holds a lock/connection across the network —
//              same rule as actionExecutor's external phase), sign + POST OUTSIDE any txn, then
//              finalize: delivered / retry(backoff) / dead.
//
// RETRY (Day 134): config.webhooks.backoffMinutes — attempt N fails → next_attempt_at = now +
// backoff[N-1]; once attempts exceed the ladder → 'dead'. Default 1m→5m→30m→2h→6h→24h→dead.
//
// INTERVAL-ONLY (no LISTEN): outbound delivery is not latency-critical and the bus LISTEN socket
// is owned by jobs/automationDispatcher.js (eventBus.startListener takes a single callback). The
// catch-up interval bounds worst-case fan-out latency to sweepIntervalMs. The two dispatchers
// claim DIFFERENT predicates on domain_events (status vs webhook_fanned_at) under SKIP LOCKED, so
// they never contend. Started in server.start() only, so test requires never spin a timer.
const https = require('node:https');
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const { decrypt } = require('../services/encrypt');
const webhookSign = require('../services/webhookSign');
const { assertPublicHttpsUrl, safeLookup } = require('../services/actionExecutor');

const WH = config.webhooks;

let timer = null;
let running = false; // in-process overlap guard (set synchronously at tick() start)
let active = null; // the in-flight tick() promise, so stop() can await it

// ── FAN-OUT ──────────────────────────────────────────────────────────────────────
// Claim one unfanned domain event; insert a delivery per matching active subscription; mark fanned.
// Returns 'handled' | 'empty' | 'error'. Pass { tenantId } to scope to one tenant (tests only).
async function fanOutOne({ tenantId } = {}) {
  const client = await adminPool.connect();
  let row = null;
  try {
    await client.query('BEGIN');
    const params = [];
    let tClause = '';
    if (tenantId) { params.push(tenantId); tClause = ` AND tenant_id = $${params.length}`; }
    const { rows } = await client.query(
      `SELECT id, tenant_id, event_type, payload, occurred_at
         FROM anvatrix.domain_events
        WHERE webhook_fanned_at IS NULL${tClause}
        ORDER BY occurred_at, id
        LIMIT 1
        FOR UPDATE SKIP LOCKED`,
      params
    );
    if (rows.length === 0) { await client.query('ROLLBACK'); return 'empty'; }
    row = rows[0];
    // One delivery per ACTIVE subscription that (a) subscribes to this event type and (b) already
    // existed when the event occurred — a subscription never receives events from before it was
    // created. ON CONFLICT makes a re-run a no-op (exactly-once fan-out per (subscription, event)).
    await client.query(
      `INSERT INTO anvatrix.webhook_deliveries
         (tenant_id, tenant_webhook_id, event_id, event_type, payload, next_attempt_at)
       SELECT w.tenant_id, w.id, $1, $2, $3::jsonb, now()
         FROM anvatrix.tenant_webhooks w
        WHERE w.tenant_id = $4 AND w.is_active = TRUE
          AND w.created_at <= $5
          AND $2 = ANY (w.event_types)
       ON CONFLICT (tenant_webhook_id, event_id) DO NOTHING`,
      [row.id, row.event_type, JSON.stringify(row.payload || {}), row.tenant_id, row.occurred_at]
    );
    await client.query(`UPDATE anvatrix.domain_events SET webhook_fanned_at = now() WHERE id = $1`, [row.id]);
    await client.query('COMMIT');
    return 'handled';
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, eventId: row && row.id }, '[webhook] fan-out failed');
    return 'error';
  } finally {
    client.release();
  }
}

// ── DELIVER ──────────────────────────────────────────────────────────────────────
// The signed JSON body we POST + sign. Derived only from stored columns so a replay reproduces it.
function buildBody(job) {
  return JSON.stringify({
    id: String(job.id),
    type: job.event_type,
    created_at: new Date(job.created_at).toISOString(),
    data: job.payload || {},
  });
}

// Perform ONE signed POST. Returns an outcome: { ok, status?, response?, error?, terminal? }.
// terminal=true means a retry can never succeed (→ straight to 'dead'). Network/timeout/non-2xx
// are retriable (terminal=false). Runs OUTSIDE any DB txn.
async function attemptPost(job) {
  let secret;
  try {
    secret = decrypt(job.secret_enc);
  } catch {
    return { ok: false, terminal: true, error: 'secret_decrypt_failed' }; // unfixable without a rotation
  }
  // Re-screen at delivery time: DNS may have re-bound to a private/loopback target since write.
  try {
    await assertPublicHttpsUrl(job.webhook_url);
  } catch (e) {
    // A permanent URL-level fault can never succeed on retry → terminal (don't burn the 37h ladder).
    // A DNS failure / private-resolve is transient (DNS may recover / rebind back) → retriable.
    const terminal = e.message === 'webhook_must_be_https'
      || e.message === 'webhook_private_address_blocked'
      || e.message === 'invalid_url';
    return { ok: false, terminal, error: e.message };
  }
  const body = buildBody(job);
  const sigHeader = webhookSign.signature(secret, body);
  const headers = {
    'content-type': 'application/json',
    [webhookSign.HEADER]: sigHeader,
    'user-agent': 'Anvatrix-Webhooks/1.0',
    'x-anvatrix-event': job.event_type,
    'x-anvatrix-delivery': String(job.id),
  };
  // Deliver via node:https with the validated IP PINNED (lookup: safeLookup) so a DNS rebind between the
  // assertPublicHttpsUrl screen above and the connect can't swap in a private/metadata target. Global
  // fetch (undici) re-resolves at connect time and honors no per-request lookup, so it was unsafe here —
  // same anti-rebinding pinning actionExecutor.actWebhookCall uses. node:https does NOT auto-follow
  // redirects, so a 3xx stays a (retriable) non-2xx — no redirect-to-internal either.
  const cap = WH.maxResponseBytes > 0 ? WH.maxResponseBytes : 0;
  return await new Promise((resolve) => {
    let settled = false;
    const done = (v) => { if (!settled) { settled = true; resolve(v); } };
    let req;
    try {
      req = https.request(job.webhook_url, { method: 'POST', headers, lookup: safeLookup, timeout: WH.deliverTimeoutMs }, (res) => {
        const code = res.statusCode || 0;
        let buf = '';
        let over = false;
        res.setEncoding('utf8');
        res.on('data', (chunk) => {
          if (over) return;
          buf += chunk;
          if (cap && buf.length >= cap) { buf = buf.slice(0, cap); over = true; res.destroy(); }
        });
        const respond = () => ((code >= 200 && code < 300)
          ? done({ ok: true, status: code, response: buf })
          : done({ ok: false, terminal: false, status: code, response: buf, error: `http_${code}` }));
        res.on('end', respond);
        res.on('close', respond); // fires after res.destroy() once the response is capped
        res.on('error', () => done({ ok: false, terminal: false, status: code, response: buf, error: `http_${code || 'read'}` }));
      });
    } catch (e) {
      return done({ ok: false, terminal: false, error: (e && e.message) || 'request_failed' });
    }
    req.on('timeout', () => { req.destroy(); done({ ok: false, terminal: false, error: 'timeout' }); });
    req.on('error', (e) => done({ ok: false, terminal: false, error: (e && e.message) || 'request_failed' }));
    req.end(body);
  });
}

// Record the outcome: delivered, or schedule a backoff retry, or sideline to 'dead'.
async function finalize(job, outcome) {
  const trunc = (s, n) => (s == null ? null : String(s).slice(0, n));
  try {
    if (outcome.ok) {
      await adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET status = 'delivered', retry_count = retry_count + 1, response_status = $2,
                response_body = $3, last_error = NULL, delivered_at = now(), last_attempt_at = now(),
                updated_at = now()
          WHERE id = $1`,
        [job.id, outcome.status || null, trunc(outcome.response, WH.maxResponseBytes || 2000)]
      );
      await adminPool.query(
        `UPDATE anvatrix.tenant_webhooks SET last_delivery_at = now(), updated_at = now() WHERE id = $1`,
        [job.tenant_webhook_id]
      ).catch(() => {});
      return;
    }
    const attemptsAfter = (Number(job.retry_count) || 0) + 1;
    const ladder = WH.backoffMinutes;
    const dead = outcome.terminal === true || attemptsAfter > ladder.length;
    if (dead) {
      await adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET status = 'dead', retry_count = $2, response_status = $3, response_body = $4,
                last_error = $5, last_attempt_at = now(), updated_at = now()
          WHERE id = $1`,
        [job.id, attemptsAfter, outcome.status || null, trunc(outcome.response, WH.maxResponseBytes || 2000),
          trunc(outcome.error, 1000)]
      );
    } else {
      const minutes = ladder[attemptsAfter - 1];
      await adminPool.query(
        `UPDATE anvatrix.webhook_deliveries
            SET status = 'retry', retry_count = $2, response_status = $3, response_body = $4,
                last_error = $5, next_attempt_at = now() + make_interval(mins => $6),
                last_attempt_at = now(), updated_at = now()
          WHERE id = $1`,
        [job.id, attemptsAfter, outcome.status || null, trunc(outcome.response, WH.maxResponseBytes || 2000),
          trunc(outcome.error, 1000), minutes]
      );
    }
  } catch (e) {
    // Leave the row 'delivering'; the stale-lease reclaim (leaseMs) re-attempts it.
    logger.error({ err: e.message, deliveryId: job.id }, '[webhook] finalize failed');
  }
}

// Claim + lease ONE due delivery, POST it outside the txn, finalize. Returns 'handled'|'empty'|'error'.
async function deliverOne({ tenantId } = {}) {
  const client = await adminPool.connect();
  let job = null;
  try {
    await client.query('BEGIN');
    const params = [new Date(Date.now() - WH.leaseMs)];
    let tClause = '';
    if (tenantId) { params.push(tenantId); tClause = ` AND d.tenant_id = $${params.length}`; }
    const { rows } = await client.query(
      `SELECT d.id, d.tenant_id, d.tenant_webhook_id, d.event_id, d.event_type, d.payload,
              d.retry_count, d.created_at, w.webhook_url, w.secret_enc
         FROM anvatrix.webhook_deliveries d
         JOIN anvatrix.tenant_webhooks w ON w.id = d.tenant_webhook_id AND w.tenant_id = d.tenant_id
        WHERE w.is_active = TRUE${tClause}
          AND ( (d.status IN ('pending', 'retry') AND d.next_attempt_at <= now())
                OR (d.status = 'delivering' AND d.last_attempt_at < $1) )
        ORDER BY d.next_attempt_at, d.id
        LIMIT 1
        FOR UPDATE SKIP LOCKED`,
      params
    );
    if (rows.length === 0) { await client.query('ROLLBACK'); client.release(); return 'empty'; }
    job = rows[0];
    // Lease it (mark in-flight) + COMMIT so the row lock is released before the network call.
    await client.query(
      `UPDATE anvatrix.webhook_deliveries SET status = 'delivering', last_attempt_at = now(), updated_at = now()
        WHERE id = $1`,
      [job.id]
    );
    await client.query('COMMIT');
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    client.release();
    logger.error({ err: e.message }, '[webhook] deliver claim failed');
    return 'error';
  }
  client.release();

  const outcome = await attemptPost(job);
  await finalize(job, outcome);
  return 'handled';
}

// One sweep: fan out new events, then drain due deliveries. Pass { tenantId } to scope (tests).
async function tick(opts = {}) {
  if (running) return { fanned: 0, delivered: 0 };
  running = true;
  let fanned = 0;
  let delivered = 0;
  try {
    for (let i = 0; i < WH.fanoutBatchLimit; i += 1) {
      const o = await fanOutOne(opts);
      if (o === 'empty' || o === 'error') break; // 'error' → stop (oldest re-claims next tick; avoid spin)
      fanned += 1;
    }
    for (let i = 0; i < WH.deliverBatchLimit; i += 1) {
      const o = await deliverOne(opts);
      if (o === 'empty' || o === 'error') break;
      delivered += 1;
    }
  } finally {
    running = false;
  }
  return { fanned, delivered };
}

// Kick a drain if one isn't running; track the promise so stop() can await it.
function kick() {
  if (running) return;
  active = tick().catch((e) => logger.error({ err: e.message }, '[webhook] tick crash'));
  active.finally(() => { active = null; });
}

function start() {
  if (timer || !WH.dispatcherEnabled) {
    if (!WH.dispatcherEnabled) logger.info('[webhook] dispatcher disabled by config (WEBHOOK_DISPATCHER_ENABLED)');
    return;
  }
  timer = setInterval(() => { if (running) return; kick(); }, WH.sweepIntervalMs);
  if (timer.unref) timer.unref();
  logger.info({ everyMs: WH.sweepIntervalMs }, '[webhook] dispatcher started');
}

async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  const inFlight = active;
  if (inFlight) { try { await inFlight; } catch { /* already logged by kick's .catch */ } }
  running = false;
}

module.exports = { tick, fanOutOne, deliverOne, attemptPost, buildBody, kick, start, stop };
