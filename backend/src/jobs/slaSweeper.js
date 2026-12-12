// SLA breach sweeper (apptask Day 18 · §7.5/§7.21.6).
//
// An in-process setInterval loop (mirrors reminderSweeper.js — NO Redis/BullMQ).
// Each tick claims breached customers: a row whose lifecycle_stage has a configured
// SLA budget, that has dwelled past it (now() - stage_entered_at > budget), and that
// has NOT been alerted this dwell (sla_alert_at IS NULL). For each it fans out an
// in-app notification to the assigned agent + the tenant's admins/super_admins, then
// stamps sla_alert_at (fire-once per dwell; the PATCH / POST :id/stage paths reset it
// to NULL on any stage entry).
//
// Cross-tenant by design → runs on adminPool (platform_all_* policies see every
// tenant). NEVER req.db. tick({ tenantId }) lets a TEST scope to its own fixtures
// so it can never touch a real tenant's rows on the shared DB.
//
// Correctness / delivery (same contract as reminderSweeper):
//   • Claim ONE row + write the notifications + flip sla_alert_at in ONE short txn
//     with FOR UPDATE OF c SKIP LOCKED — overlapping ticks can't double-claim.
//   • FCM happens AFTER COMMIT (lock + connection released) so a slow multi-recipient
//     push never holds a row lock / idle-in-txn Neon connection. The durable channel
//     is the committed notifications rows; a push failure is a logged soft-fail.
//   • No attempts column: on a pre-COMMIT 'error' the row keeps sla_alert_at NULL and
//     is retried next tick (idempotent-by-flag). The push is post-commit + soft, so a
//     push error can't roll back the flag → it can't loop.
const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const logger = require('../logger');
const { config } = require('../config');
const { pushAllowed } = require('../services/notifyPrefs');
const { bypassesQuietHours } = require('../services/eventTypes');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // the in-flight tick() promise (so stop() can await it)

// Build the per-stage SLA VALUES list from config (only stages with minutes > 0).
// Minutes occupy params $startIdx.. FIRST; an optional tenantId is appended AFTER.
function slaValues(startIdx) {
  const entries = Object.entries(config.sla.stages).filter(([, m]) => m > 0);
  const params = entries.map(([, m]) => m);
  const sql = entries.map(([s], i) => `('${s}'::text, $${startIdx + i}::int)`).join(',');
  return { sql, params, count: entries.length };
}

// Claim and process exactly ONE breached customer. Returns 'handled' | 'empty' | 'error'.
async function processOne({ tenantId } = {}) {
  const client = await adminPool.connect();
  let push = null; // captured AFTER commit for the out-of-txn FCM send
  let row = null;
  try {
    const sla = slaValues(1);
    if (sla.count === 0) return 'empty'; // no stage has an SLA → nothing to sweep

    await client.query('BEGIN');

    const params = [...sla.params];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND c.tenant_id = $${params.length}`;
    }

    const { rows } = await client.query(
      `SELECT c.id, c.tenant_id, c.name, c.lifecycle_stage, c.assigned_agent_id
         FROM anvatrix.customers c
         JOIN (VALUES ${sla.sql}) AS sla(stage, minutes) ON sla.stage = c.lifecycle_stage
        WHERE c.deleted_at IS NULL
          AND c.assigned_agent_id IS NOT NULL
          AND c.sla_alert_at IS NULL
          AND c.stage_entered_at IS NOT NULL
          AND c.stage_entered_at < now() - (sla.minutes * interval '1 minute')${tenantClause}
        ORDER BY c.stage_entered_at
        LIMIT 1
        FOR UPDATE OF c SKIP LOCKED`,
      params
    );
    if (rows.length === 0) {
      await client.query('ROLLBACK');
      return 'empty';
    }
    row = rows[0];

    // Recipients: the assigned agent + the tenant's admins/super_admins (scope.js
    // FULL_ACCESS), de-duped (one row per user id), active only. The explicit
    // tenant_id is mandatory on adminPool (no SET LOCAL) — omitting it would alert
    // across tenants.
    const recip = await client.query(
      `SELECT u.id, (u.id = $2) AS is_agent
         FROM anvatrix.users u
        WHERE u.tenant_id = $1
          AND u.is_active = TRUE
          AND (u.role IN ('admin','super_admin') OR u.id = $2)`,
      [row.tenant_id, row.assigned_agent_id]
    );

    // No live recipient (agent inactive AND no active admin/super_admin)? Do NOT
    // flip sla_alert_at — otherwise the breach is silently marked "alerted" forever
    // with nobody notified. Roll back so a later tick re-claims it once someone is
    // active to receive it.
    if (recip.rows.length === 0) {
      await client.query('ROLLBACK');
      logger.warn({ customerId: row.id, tenantId: row.tenant_id },
        '[sla] breach has no active recipient — leaving un-alerted for retry');
      return 'handled'; // not an error; just nothing to send this pass
    }

    const deepLink = `anvatrix://customers/${row.id}`;
    const eventType = 'customer.sla_breach';
    const title = 'SLA breached';
    const who = row.name || 'A lead';
    for (const r of recip.rows) {
      const body = r.is_agent
        ? `${who} has been in “${row.lifecycle_stage}” past its SLA`
        : `${who} (agent overdue) is past its “${row.lifecycle_stage}” SLA`;
      await client.query(
        `INSERT INTO anvatrix.notifications
           (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
         VALUES ($1, $2, $3, $4, $5, $6, $7, 'HIGH')`,
        [row.tenant_id, r.id, eventType, title, body, deepLink,
         { customer_id: row.id, lifecycle_stage: row.lifecycle_stage, role: r.is_agent ? 'agent' : 'manager' }]
      );
    }

    // Flip the dedupe flag BEFORE the network call, then COMMIT (releases lock + conn).
    await client.query(`UPDATE anvatrix.customers SET sla_alert_at = now() WHERE id = $1`, [row.id]);
    await client.query('COMMIT');

    const userIds = recip.rows.map((r) => r.id);
    if (userIds.length > 0) {
      push = {
        tenantId: row.tenant_id,
        userIds,
        eventType,
        title,
        body: `${who} past its “${row.lifecycle_stage}” SLA`,
        customerId: row.id,
        deepLink,
      };
    }
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, customerId: row && row.id }, '[sla] processOne failed');
    return 'error'; // row keeps sla_alert_at NULL → retried next tick (idempotent-by-flag)
  } finally {
    client.release();
  }

  // ── post-commit, best-effort push for ALL recipients in ONE multicast ──
  if (push) {
    try {
      // Per-recipient gate: keep only users whose push for this event isn't muted and
      // who aren't in quiet hours. The in-app notifications were written regardless.
      const allowed = [];
      for (const uid of push.userIds) {
        // eslint-disable-next-line no-await-in-loop
        // §7.8 critical override: customer.sla_breach MUST reach a manager even inside quiet
        // hours — bypassesQuietHours() is true for it in the catalogue. An explicit MUTE still
        // wins (pushAllowed returns !muted when ignoreQuietHours). Before Day 107 this call
        // omitted the flag, so SLA breaches were wrongly suppressed during a tenant's quiet window.
        if (await pushAllowed(adminPool, push.tenantId, uid, push.eventType, { ignoreQuietHours: bypassesQuietHours(push.eventType) })) allowed.push(uid);
      }
      const tk = allowed.length === 0
        ? { rows: [] }
        : await adminPool.query(
            `SELECT fcm_token FROM anvatrix.device_tokens
              WHERE tenant_id = $1 AND user_id = ANY($2::uuid[]) AND is_active = TRUE`,
            [push.tenantId, allowed]
          );
      const tokens = tk.rows.map((x) => x.fcm_token);
      if (tokens.length > 0) {
        const result = await sendToTokens({
          tokens,
          title: push.title,
          body: push.body,
          data: { type: push.eventType, customer_id: push.customerId, deep_link: push.deepLink },
        });
        if (result.dead && result.dead.length > 0) {
          await adminPool.query(
            `UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`,
            [result.dead]
          );
        }
      }
    } catch (e) {
      logger.warn({ err: e.message }, '[sla] FCM send failed (soft)');
    }
  }
  return 'handled';
}

// One sweep: drain up to batchLimit breaches. Continue past 'error', stop on 'empty'.
async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    for (let i = 0; i < config.sla.batchLimit; i += 1) {
      const outcome = await processOne(opts);
      if (outcome === 'empty') break;
      if (outcome === 'handled') processed += 1;
      // 'error' → keep going so other rows still get processed this tick
    }
  } finally {
    running = false;
  }
  return processed;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (timer || !config.sla.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return; // skip an overlapping tick without clobbering `active`
    active = tick().catch((e) => logger.error({ err: e.message }, '[sla] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.sla.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.sla.sweepIntervalMs }, '[sla] sweeper started');
}

// Stop the interval AND await any in-flight tick so shutdown never races pool.end().
async function stop() {
  if (timer) {
    clearInterval(timer);
    timer = null;
  }
  const inFlight = active;
  if (inFlight) {
    try {
      await inFlight;
    } catch {
      /* already logged by the interval .catch */
    }
  }
  running = false;
}

module.exports = { tick, processOne, start, stop };
