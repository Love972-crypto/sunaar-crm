'use strict';

// ============================================================================
// Automation dispatcher (Day 121 · §7.11) — the consumer side of the domain-event
// bus. It drains anvatrix.domain_events the SAME way reminderSweeper drains
// task_reminders: an in-process loop (NO Redis/BullMQ) that claims ONE pending row
// at a time with FOR UPDATE ... SKIP LOCKED, processes it, and flips it terminal —
// so overlapping ticks AND multiple app instances can never double-process a row.
//
// Two drivers feed the SAME claim loop:
//   • A low-latency WAKE: eventBus's LISTEN connection calls kick() on every NOTIFY.
//   • A catch-up INTERVAL: a setInterval safety net (config.automation.sweepIntervalMs)
//     so events emitted while the listener was down / a NOTIFY lost in the reconnect-
//     backoff window are still drained. The PERSISTED row is the source of truth, not
//     the fire-and-forget NOTIFY — this interval is what makes delivery at-least-once.
//
// Cross-tenant by design → runs on adminPool (anvatrix_platform_app / platform_all_).
// Any per-tenant WRITE a future action performs (Day 124) MUST go through
// db.withTenant({tenantId,...}) — NEVER a request's req.db, and NEVER an unscoped write
// on this client (RLS current_tenant_id() RAISEs without context). Day 121's consumer
// is a NO-OP OBSERVER: it claims + marks 'processed' + logs, exercising the bus end to
// end. Day 123 replaces consume()'s body with rule-matching; Day 124 adds action exec.
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const eventBus = require('../services/eventBus');
const ruleEngine = require('../services/ruleEngine');
const actionExecutor = require('../services/actionExecutor');
const automationRate = require('../services/automationRate');

const { sweepIntervalMs, catchupBatchLimit, maxAttempts, dispatcherEnabled } = config.automation;

let timer = null;
let running = false; // in-process overlap guard (set synchronously at tick() start)
let active = null; // the in-flight tick() promise, so stop() can await it

// Bump a failed event's attempt counter in its OWN committed txn (the failing client
// is unusable). At maxAttempts the row is sidelined to 'error' so it falls out of the
// hot partial index (ix_domain_events_pending) and can never head-of-line-block forever.
async function bumpAttempt(row, errMsg) {
  if (!row || !row.id) return;
  try {
    const { rows } = await adminPool.query(
      `UPDATE anvatrix.domain_events
          SET attempts        = attempts + 1,
              last_attempt_at = now(),
              last_error      = $3,
              status          = CASE WHEN attempts + 1 >= $2 THEN 'error' ELSE status END
        WHERE id = $1 AND status = 'pending'
        RETURNING status`,
      [row.id, maxAttempts, (errMsg || '').slice(0, 1000)]
    );
    // Day 129: when THIS attempt sidelines the event to 'error', record the terminal run row here —
    // the claim txn already rolled back, so bumpAttempt's own (autocommit) connection is the ONLY place
    // an 'error' outcome can ever be captured for the ops dashboard. Best-effort (never rethrow).
    if (rows[0] && rows[0].status === 'error') {
      try { await writeRunRow(adminPool, row, 'error', null, errMsg); }
      catch (e) { logger.warn({ err: e.message, eventId: row.id }, '[automation] could not write error run row'); }
    }
  } catch (e) {
    logger.warn({ err: e.message, eventId: row.id }, '[automation] could not bump attempts');
  }
}

// Day 129 — write ONE automation_runs row (the per-event ops rollup). Aggregates the per-action counts
// from the ALREADY-COMMITTED automation_action_log (under READ COMMITTED, a fresh statement on the claim
// client sees the phase-1 [withTenant pool] + phase-2 [adminPool] rows that committed before processOne
// re-entered its txn). occurred_at = the event's DOMAIN time; processed_at/latency stamped now().
// ON CONFLICT (event_id) DO NOTHING makes it exactly-once across a sequential retry.
async function writeRunRow(client, row, outcome, matchedCount, lastErrOverride) {
  const { rows: a } = await client.query(
    `SELECT count(*) FILTER (WHERE status = 'done')    AS done,
            count(*) FILTER (WHERE status = 'failed')  AS failed,
            count(*) FILTER (WHERE status = 'blocked') AS blocked,
            count(*) FILTER (WHERE status = 'skipped') AS skipped,
            count(DISTINCT automation_id)              AS rules,
            max(last_error) FILTER (WHERE status IN ('failed', 'blocked')) AS err
       FROM anvatrix.automation_action_log
      WHERE tenant_id = $1 AND event_id = $2`,
    [row.tenant_id, row.id]
  );
  const c = a[0] || {};
  const matched = matchedCount != null ? matchedCount : Number(c.rules || 0);
  await client.query(
    `INSERT INTO anvatrix.automation_runs
       (tenant_id, event_id, event_type, outcome, matched_rule_count,
        actions_done, actions_failed, actions_blocked, actions_skipped, last_error,
        occurred_at, processed_at, latency_ms)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, now(),
             LEAST(2147483647, GREATEST(0, EXTRACT(EPOCH FROM (now() - $11::timestamptz)) * 1000))::int)
     ON CONFLICT (event_id) DO NOTHING`,
    [row.tenant_id, row.id, row.event_type, outcome, matched,
      Number(c.done || 0), Number(c.failed || 0), Number(c.blocked || 0), Number(c.skipped || 0),
      (lastErrOverride || c.err || null), row.occurred_at]
  );
}

// In-txn writer for the terminal-COMMIT paths: a SAVEPOINT so a run-row failure can NEVER poison the
// claim txn (which would roll back the status flip and dead-letter a real event). Best-effort + logged.
async function recordRunInTxn(client, row, outcome, matchedCount) {
  try {
    await client.query('SAVEPOINT sp_run');
    await writeRunRow(client, row, outcome, matchedCount, null);
    await client.query('RELEASE SAVEPOINT sp_run');
  } catch (e) {
    try { await client.query('ROLLBACK TO SAVEPOINT sp_run'); } catch (_) { /* txn already aborted */ }
    logger.warn({ err: e.message, eventId: row.id }, '[automation] could not write run row (in-txn)');
  }
}

// Day-123 consumer: match the claimed event against the tenant's ENABLED rules and return the
// matched automation ids in deterministic priority order. Runs on the SAME claim client/txn, so
// the match + the status/matched_rule_ids write below COMMIT atomically with the claim. ACTION
// EXECUTION is Day 124 — this only matches + reports which rules fired. ruleEngine.matchRules is
// TOTAL (a malformed/oversized rule yields no-match, never throws into the claim loop).
// Returns { deferred:false, matchedIds } on the normal path, or { deferred:true, retryAfterMs } when
// the tenant is over its Day-128 execution rate (processOne then leaves the event pending — see there).
async function consume(client, event) {
  const { matched } = await ruleEngine.matchRules(client, event);
  if (matched.length === 0) return { deferred: false, matchedIds: [] };
  // Day-128: per-EVENT rate gate. Charged ONLY for an event that actually has actions to run
  // (matched > 0), BEFORE executing them. On deny the event is DEFERRED by processOne (left pending,
  // retried next window) — NOT dropped, NOT errored, and NOT charged a processOne attempt.
  const gate = await automationRate.checkRate(event.tenant_id);
  if (!gate.allowed) {
    logger.warn(
      { eventId: event.id, tenantId: event.tenant_id, retryAfterMs: gate.retryAfterMs },
      '[automation] tenant over execution rate — deferring event'
    );
    return { deferred: true, retryAfterMs: gate.retryAfterMs };
  }
  logger.info(
    { eventId: event.id, eventType: event.event_type, tenantId: event.tenant_id, matched: matched.length },
    '[automation] executing matched rule(s)'
  );
  // Day 124: execute the matched rules' actions (idempotent, fenced by automation_action_log).
  // Throws on a TRANSIENT failure → processOne retries the whole event (done actions skip via the log).
  await actionExecutor.executeMatched(event, matched);
  return { deferred: false, matchedIds: matched.map((r) => r.id) };
}

// Claim and process exactly ONE pending event. Returns:
//   'handled' — a row was processed (or sidelined)
//   'empty'   — nothing pending (stop the batch)
//   'error'   — this row failed (keep going; it was backed off / sidelined)
async function processOne({ tenantId, throttled } = {}) {
  const client = await adminPool.connect();
  let row = null;
  try {
    await client.query('BEGIN');

    const params = [];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND tenant_id = $${params.length}`;
    }
    // Day 128 fairness: skip tenants already found over their execution rate THIS sweep, so one
    // throttled tenant's backlog can't monopolize the cross-tenant batch (its deferred rows are also
    // excluded across ticks by the FUTURE last_attempt_at stamped below).
    let throttledClause = '';
    if (throttled && throttled.size > 0) {
      params.push([...throttled]);
      throttledClause = ` AND tenant_id <> ALL($${params.length}::uuid[])`;
    }
    // Oldest pending event; lock it so a concurrent tick / another instance skips it.
    // A row that previously errored (attempts > 0) is backed off by `attempts` minutes
    // from its last attempt so it can't be re-claimed every tick and block rows behind it.
    // A rate-deferred row carries a FUTURE last_attempt_at, so the same predicate excludes it
    // until its window opens (Day 128).
    const { rows } = await client.query(
      `SELECT id, tenant_id, event_type, entity_type, entity_id, actor_user_id,
              payload, source, generation, attempts, occurred_at
         FROM anvatrix.domain_events
        WHERE status = 'pending'${tenantClause}${throttledClause}
          AND (last_attempt_at IS NULL OR last_attempt_at < now() - (attempts * interval '1 minute'))
        ORDER BY occurred_at, id
        LIMIT 1
        FOR UPDATE SKIP LOCKED`,
      params
    );
    if (rows.length === 0) {
      await client.query('ROLLBACK');
      return 'empty';
    }
    row = rows[0];

    // Day-124 anti-loop: once a cascade reaches the generation cap, STOP — mark processed with no
    // actions run. Guard on GENERATION, NEVER source (a gen-0 clock event is source='automation'
    // yet must still fire). Checked here (before matching) so a capped event costs zero rule work.
    if ((row.generation || 0) >= config.automation.maxGeneration) {
      await client.query(
        `UPDATE anvatrix.domain_events
            SET status = 'processed', processed_at = now(), attempts = attempts + 1,
                last_attempt_at = now(), last_error = 'generation_cap'
          WHERE id = $1`,
        [row.id]
      );
      await recordRunInTxn(client, row, 'generation_cap', 0); // Day 129 — surface the runaway-cascade cap
      await client.query('COMMIT');
      logger.warn(
        { eventId: row.id, generation: row.generation, tenantId: row.tenant_id },
        '[automation] generation cap reached — actions skipped'
      );
      return 'handled';
    }

    // Match on the SAME txn (Day 123), then flip terminal + record the matched rule ids + COMMIT.
    // consume() returns either a defer signal or the matched automation ids (priority order); processOne
    // owns the single terminal UPDATE, so matched_rule_ids is folded into it (one write, atomic w/ claim).
    const result = await consume(client, row);
    if (result.deferred) {
      // DEFER (Day 128): the tenant is over its execution rate. Leave the event PENDING and stamp a
      // FUTURE last_attempt_at so the claim's backoff predicate excludes it until the window opens —
      // WITHOUT bumping attempts (a deferral is NOT a failure; it must never count toward maxAttempts
      // or sideline a legitimate event to 'error'). Committed on the still-locked row (no rollback),
      // so no concurrent tick / instance can interleave-execute it.
      await client.query(
        `UPDATE anvatrix.domain_events
            SET last_attempt_at = now() + ($2::bigint * interval '1 millisecond')
          WHERE id = $1`,
        [row.id, Math.max(1000, Math.min(result.retryAfterMs || 60000, 600000))]
      );
      await client.query('COMMIT');
      if (throttled) throttled.add(row.tenant_id); // fairness: skip this tenant for the rest of the sweep
      return 'deferred';
    }
    const matchedIds = result.matchedIds;
    await client.query(
      `UPDATE anvatrix.domain_events
          SET status = 'processed', processed_at = now(), attempts = attempts + 1, last_attempt_at = now(),
              matched_rule_ids = $2
        WHERE id = $1`,
      [row.id, matchedIds && matchedIds.length ? matchedIds : null]
    );
    // Day 129: record a run row ONLY for events that actually ran actions (matched > 0). A no-match
    // event still flips terminal above but gets NO run row — else this table grows at full event volume.
    if (matchedIds && matchedIds.length) {
      await recordRunInTxn(client, row, 'processed', matchedIds.length);
    }
    await client.query('COMMIT');
    return 'handled';
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, eventId: row && row.id }, '[automation] processOne failed');
    await bumpAttempt(row, e.message); // separate txn; sidelines the row at maxAttempts
    return 'error';
  } finally {
    client.release();
  }
}

// One sweep: drain up to catchupBatchLimit pending events. Continues past a failing row
// so one bad event can't stall the whole (cross-tenant) drain; stops at the first empty
// claim. Pass { tenantId } to scope to a single tenant (tests only).
async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  // Day 128: tenants found over-rate during THIS sweep. Ephemeral (per tick) — excludes a throttled
  // tenant's remaining rows so it can't monopolize the batch while OTHER tenants still drain.
  const throttled = new Set();
  try {
    for (let i = 0; i < catchupBatchLimit; i += 1) {
      const outcome = await processOne({ ...opts, throttled });
      if (outcome === 'empty') break;
      if (outcome === 'handled') processed += 1;
      // 'error' → keep going so other rows still get processed this tick
      // 'deferred' → keep going; the tenant is now in `throttled`, so its other rows are skipped this tick
    }
  } finally {
    running = false;
  }
  return processed;
}

// Kick a drain if one isn't already running. Called by BOTH the interval and the
// LISTEN wake. Tracks the in-flight promise so stop() can await it (never overwrite
// `active` with a no-op running-guard tick, or stop() could race pool.end()).
function kick() {
  if (running) return;
  active = tick().catch((e) => logger.error({ err: e.message }, '[automation] tick crash'));
  active.finally(() => { active = null; });
}

// Start the interval + the LISTEN wake. Called ONLY from server.start() so test requires
// of the app never spin a background timer or open a LISTEN socket. unref() the timer so
// a pending tick never holds the process open at shutdown.
function start() {
  if (timer || !dispatcherEnabled) {
    if (!dispatcherEnabled) logger.info('[automation] dispatcher disabled by config (AUTOMATION_DISPATCHER_ENABLED)');
    return;
  }
  // Low-latency path: a bus NOTIFY wakes a drain immediately.
  eventBus.startListener(kick);
  // Catch-up path: the at-least-once safety net (covers a downed/lagging listener).
  timer = setInterval(() => {
    if (running) return;
    kick();
  }, sweepIntervalMs);
  if (timer.unref) timer.unref();
  logger.info({ everyMs: sweepIntervalMs, batchLimit: catchupBatchLimit }, '[automation] dispatcher started');
}

// Stop the interval + the LISTEN connection AND await any in-flight tick, so graceful
// shutdown can be sure no processOne() will connect() after the pools start closing.
async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  await eventBus.stopListener();
  const inFlight = active;
  if (inFlight) {
    try { await inFlight; } catch { /* already logged by kick's .catch */ }
  }
  running = false;
}

module.exports = { tick, processOne, kick, start, stop, consume };
