'use strict';

// ============================================================================
// Domain-event bus (Day 121 · Finalblueprint §7.11) — the FOUNDATION of the
// Workflow Automation engine. This is a SEPARATE concern from realtime.js: that
// fans tiny "resource changed" pings to SSE browser clients (invalidate-and-
// refetch); THIS turns durable domain facts (customer.created, task.completed, …)
// into triggers a future rule engine (Day 123) + action library (Day 124) act on.
//
// Design (validated by the Day-121 plan review):
//   • Every in-scope route mutation appends ONE row to anvatrix.domain_events on
//     req.db — INSIDE the same tenant txn, so the event is ATOMIC with the mutation
//     (commits together; rolls back together). See emit().
//   • AFTER the txn commits, a tiny {t: tenantId, e: eventId} is pg_notify'd on a
//     DEDICATED channel ('anvatrix_events', NOT realtime's 'anvatrix_rt'). ~80 bytes,
//     far under §7.11's 8000B NOTIFY ceiling. The consumer ALWAYS re-fetches the full
//     row by e — it never trusts/parses the payload, never carries the JSONB.
//   • NOTIFY is fire-and-forget, so it is NOT the durability layer: the persisted row
//     is. jobs/automationDispatcher.js drains status='pending' via FOR UPDATE SKIP
//     LOCKED on an interval; the NOTIFY is just a low-latency WAKE-UP for that drain.
//     An event emitted while the listener is down is caught up on the next sweep.
//   • NO COALESCING (unlike realtime.emit): each domain event is a distinct durable
//     fact — collapsing two emits within a window would silently DROP a trigger.
//   • Multi-instance safe: every instance LISTENs, so a NOTIFY hits all of them, but
//     the SKIP-LOCKED claim in the dispatcher is the SOLE arbiter — the listener here
//     only wakes the drain, it never processes a row itself.
//
// PER-INSTANCE PERSISTENT CONNECTIONS after this lands = 4: pool (anvatrix_app),
// adminPool (anvatrix_platform_app), realtime.js LISTEN client, and THIS LISTEN client.
// The two LISTEN clients are dedicated DIRECT (non-pooler) sessions — Neon's -pooler
// endpoint SILENTLY DROPS LISTEN, so _listenConfig() forces the direct host.

const { Client } = require('pg');
const { config } = require('../config');
const { adminPool } = require('../db');
const logger = require('../logger');

// Dedicated channel — NEVER 'anvatrix_rt' (realtime.js). If the two ever shared a
// channel, realtime's listener would try to parse our {t,e} as its {t,r} and fan a
// malformed change-frame to every SSE client, and our consumer would never fire.
const CHANNEL = 'anvatrix_events';

// The SINGLE source of truth for valid bus trigger strings (the migration leaves
// event_type as free TEXT; this set is the gate). DOMAIN triggers — intentionally
// DISTINCT from the frozen NOTIFICATION catalogue in eventTypes.js (e.g. the domain
// trigger 'customer.assigned' is NOT the notification 'lead.assigned'). Days 122/123/
// 124 extend THIS set (e.g. customer.idle, customer.birthday) with no migration.
// payment.* is intentionally ABSENT — no per-tenant payment producer exists (see the
// migrate-domain-events.sql header); a future real payment domain adds its string here.
const DOMAIN_EVENT_TYPES = new Set([
  'customer.created',
  'customer.stage_changed', // lifecycle move AND pipeline-stage move (payload.kind disambiguates)
  'customer.assigned',
  'task.created',
  'task.completed',
  'attendance.punched_in',
  'attendance.punched_out',
  // Day 122 — time-based triggers emitted by jobs/timeTriggerSweeper.js (a clock crossing, no
  // route mutation). DISTINCT from the eventTypes.js notification catalogue's customer.birthday/
  // customer.anniversary (producer:false) — those are notification specs, these are bus triggers.
  // customer.idle is reserved here but NOT emitted until Day 123 (needs the automations table for
  // a per-rule idle threshold).
  'customer.birthday',
  'customer.anniversary',
  'customer.idle',
  // Day 147 — DPDP §12 right-to-erasure audit. Emitted by jobs/erasureSweeper.js after a customer is
  // hard-deleted. A first-class, documented type so it shows in the audit log AND tenants may subscribe
  // an outbound webhook / automation to it (e.g. to propagate the erasure to their own downstream systems).
  'customer.erased',
  // Day 143 hardening — DPDP §9 parental consent verified. Emitted by routes/parentalConsent.js verify so
  // WHO recorded a child's parental consent (and when) is accountable in the audit log — a guardian-email
  // forgery by an agent is then at least traceable. Also subscribable by automations/webhooks.
  'customer.parental_consent_verified',
  // Day 182 — SCIM 2.0 provisioning. Emitted by routes/scim.js via insertEvent on adminPool (NOT the
  // request-path emit — the IdP call has no session/req.db). actorUserId is NULL (a machine token, not a
  // person); payload carries { scim_external_id, email }. Surfaces in /v1/audit-log so an admin can see
  // exactly which users their IdP auto-created / deactivated.
  'user.scim_provisioned',
  'user.scim_updated',
  'user.scim_deprovisioned',
  // Asset custody and stock facts. Payloads are deliberately identifier/status
  // only; serials, schema values, attachments and recovery amounts never enter
  // the general automation/audit event stream.
  'asset.schema_published',
  'asset.created',
  'asset.stock_adjusted',
  'asset.repair_completed',
  'asset.retired',
  'asset.issued',
  'asset.acknowledged',
  'asset.returned',
  'asset.transferred',
  'asset.replaced',
  'asset.request_created',
  'asset.request_cancelled',
  'asset.request_decided',
  'asset.request_fulfilled',
  'asset.recovery_proposed',
  'asset.recovery_employee_responded',
  'asset.recovery_decided',
  // 23-Dec-2026 — ERP link. An admin put a showroom bill on a CRM person's account by hand, took
  // one off, or cancelled a typed-in conversion. Payload: the bill key / conversion id and the
  // reason typed; never the customer's name or mobile.
  'erp_bill.credited',
  'erp_bill.removed',
  'conversion.voided',
]);

function isKnownEventType(eventType) {
  return DOMAIN_EVENT_TYPES.has(eventType);
}

// ── Post-commit NOTIFY (tiny payload; consumer re-fetches by id) ─────────────────
// Best-effort on adminPool: a dropped NOTIFY is harmless — the catch-up sweeper still
// drains the persisted row. NEVER call this inside the open mutation txn (the consumer
// would race the commit and re-fetch 0 rows); it is registered on req.afterCommit.
function notify(tenantId, eventId) {
  return adminPool
    .query('SELECT pg_notify($1, $2)', [CHANNEL, JSON.stringify({ t: tenantId, e: eventId })])
    .catch((err) => logger.warn({ err: err.message }, '[eventBus] pg_notify failed (catch-up sweep will cover)'));
}

// ── Low-level ledger INSERT (used by both the request path and future background
// producers, e.g. the Day-122 cron). Returns the new event id, or null on a dedupe_key
// conflict (already emitted). Caller owns the client + its txn lifecycle. ──
async function insertEvent(client, {
  tenantId, eventType, entityType, entityId = null, actorUserId = null,
  payload = {}, dedupeKey = null, source = 'human', generation = 0,
}) {
  const { rows } = await client.query(
    `INSERT INTO anvatrix.domain_events
       (tenant_id, event_type, entity_type, entity_id, actor_user_id, payload, dedupe_key, source, generation)
     VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7, $8, $9)
     ON CONFLICT (tenant_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING
     RETURNING id`,
    [tenantId, eventType, entityType, entityId, actorUserId,
     JSON.stringify(payload || {}), dedupeKey, source, generation]
  );
  return rows[0] ? rows[0].id : null;
}

// ── Request-path emit ────────────────────────────────────────────────────────────
// Call from a tenantContext route, AFTER every 4xx guard and AFTER the mutation's
// success check (on the COMMITTED RETURNING row), exactly like the lead.assigned
// producer in customers.js. WHY placement matters: tenantContext.settle() COMMITs on
// ANY status < 500 and then drains req.afterCommit — so an emit on an earlier 4xx path
// would persist a PHANTOM event (and fire its NOTIFY) for a mutation that never
// happened. The ledger INSERT is SAVEPOINT-isolated (mirrors customers.js notifySafe)
// so a bus hiccup can NEVER roll back the real business mutation; the NOTIFY is queued
// on req.afterCommit so it fires only post-COMMIT, on adminPool.
//
// Returns the new event id (or null if skipped: unknown type, dedupe conflict, or an
// isolated INSERT failure). Never throws into the caller's mutation path.
async function emit(req, { eventType, entityType, entityId = null, payload = {}, dedupeKey = null }) {
  if (!req || !req.db || !Array.isArray(req.afterCommit)) {
    throw new Error('eventBus.emit is request-context only (needs req.db + req.afterCommit)');
  }
  if (!isKnownEventType(eventType)) {
    logger.warn({ eventType }, '[eventBus] unknown domain event type — emit skipped');
    return null;
  }
  const tenantId = req.auth.tenantId;
  const actorUserId = req.auth.userId || null;

  let eventId = null;
  await req.db.query('SAVEPOINT evt_emit');
  try {
    eventId = await insertEvent(req.db, {
      tenantId, eventType, entityType, entityId, actorUserId, payload, dedupeKey,
      source: 'human', generation: 0,
    });
    await req.db.query('RELEASE SAVEPOINT evt_emit');
  } catch (e) {
    // Roll back ONLY the emit (the mutation txn stays usable + commits). A lost trigger
    // is strictly better than a failed customer create. Near-impossible in practice —
    // the INSERT is well-formed and dedupe is handled by ON CONFLICT, not an exception.
    await req.db.query('ROLLBACK TO SAVEPOINT evt_emit').catch(() => {});
    logger.warn({ err: e.message, eventType }, '[eventBus] emit failed (isolated; mutation preserved)');
    return null;
  }

  // eventId null ⇒ dedupe_key collision (already emitted) → no second NOTIFY.
  if (eventId) {
    req.afterCommit.push(() => notify(tenantId, eventId));
  }
  return eventId;
}

// ── Dedicated DIRECT (non-pooler) LISTEN connection ──────────────────────────────
// Mirrors services/realtime.js verbatim (reconnect-with-backoff, graceful stop). It is
// deliberately a SEPARATE client on a SEPARATE channel — realtime.js stays untouched.
let _listenClient = null;
let _stopping = false;
let _reconnectTimer = null;
let _reconnectDelay = 1000;
let _onNotify = null; // wake-up callback (the dispatcher's tick), set by startListener

// Build a pg Client config forcing the DIRECT (session) endpoint. Neon's pooled host
// carries '-pooler' and SILENTLY DROPS LISTEN there, so we strip it / use an explicit
// unpooled override. Local Postgres has no '-pooler' → safe no-op. (Copy of
// realtime.js _listenConfig — kept local so realtime.js's proven client is untouched.)
function _listenConfig() {
  const directUrl = process.env.DATABASE_URL_UNPOOLED;
  if (directUrl) return { connectionString: directUrl, ssl: config.db.ssl ? { rejectUnauthorized: false } : false };
  const db = config.db;
  const ssl = db.ssl ? { rejectUnauthorized: false } : false;
  if (db.host) {
    const host = (process.env.PGHOST_UNPOOLED || db.host).replace('-pooler', '');
    return { host, port: db.port, database: db.database, user: db.user, password: db.password, ssl };
  }
  return { connectionString: (db.connectionString || '').replace('-pooler', ''), ssl };
}

async function _connectListener() {
  if (_stopping) return;
  const client = new Client(_listenConfig());
  client.on('notification', (msg) => {
    if (msg.channel !== CHANNEL) return; // ignore anvatrix_rt / anything else
    // We don't even parse the payload here: a NOTIFY is purely a wake-up. The dispatcher
    // re-fetches every pending row via SKIP LOCKED, so a malformed/partial payload, a
    // missed NOTIFY, and a duplicate NOTIFY are all harmless.
    if (_onNotify) {
      try { _onNotify(); } catch (err) { logger.warn({ err: err.message }, '[eventBus] onNotify threw'); }
    }
  });
  client.on('error', (err) => {
    logger.warn({ err: err.message }, '[eventBus] listener error — reconnecting');
    // Close the errored socket NOW; a pg Client 'error' does not end the connection, so without this it
    // leaks until Neon's idle timeout (~5 min) — one stranded socket per network blip. Idempotent.
    client.end().catch(() => {});
    _scheduleReconnect();
  });
  client.on('end', () => {
    if (!_stopping) _scheduleReconnect();
  });
  try {
    await client.connect();
    await client.query(`LISTEN ${CHANNEL}`);
    _listenClient = client;
    _reconnectDelay = 1000;
    logger.info('[eventBus] LISTEN connected (direct endpoint, channel ' + CHANNEL + ')');
  } catch (err) {
    logger.warn({ err: err.message }, '[eventBus] listener connect failed — retrying');
    try { await client.end(); } catch (_) { /* ignore */ }
    _scheduleReconnect();
  }
}

function _scheduleReconnect() {
  if (_stopping || _reconnectTimer) return;
  _listenClient = null;
  const delay = _reconnectDelay;
  _reconnectDelay = Math.min(_reconnectDelay * 2, 30000);
  _reconnectTimer = setTimeout(() => {
    _reconnectTimer = null;
    _connectListener();
  }, delay);
  if (_reconnectTimer.unref) _reconnectTimer.unref();
}

/** Start the LISTEN backbone. `onNotify` is invoked (no args) on every bus NOTIFY —
 *  pass the dispatcher's wake/tick. No-op if already started or disabled in config. */
function startListener(onNotify) {
  if (_listenClient || _reconnectTimer) return;
  if (!config.automation.listenerEnabled) {
    logger.info('[eventBus] listener disabled by config (AUTOMATION_LISTENER_ENABLED)');
    return;
  }
  _onNotify = typeof onNotify === 'function' ? onNotify : null;
  _stopping = false;
  _connectListener();
}

/** Stop the listener + cancel any pending reconnect (graceful shutdown). */
async function stopListener() {
  _stopping = true;
  if (_reconnectTimer) { clearTimeout(_reconnectTimer); _reconnectTimer = null; }
  const client = _listenClient;
  _listenClient = null;
  _onNotify = null;
  if (client) {
    try { await client.end(); } catch (_) { /* ignore */ }
  }
}

module.exports = {
  CHANNEL,
  DOMAIN_EVENT_TYPES,
  isKnownEventType,
  emit,
  insertEvent,
  notify,
  startListener,
  stopListener,
};
