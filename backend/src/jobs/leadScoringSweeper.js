'use strict';

// ============================================================================
// D166 — rule-based lead scoring sweeper. In-process setInterval (mirrors slaSweeper.js —
// NO Redis/BullMQ). Each tick claims customers whose score is stale (score_computed_at IS NULL,
// or older than config.leadScoring.recomputeAfterHours), gathers their observable signals (lead
// source, call count + recency, contact recency, pipeline stage) in ONE query, computes the
// rule score (services/leadScoring), and writes it to customers.score_computed.
//
// CRITICAL: writes score_computed ONLY (NEVER score_current — aliased to {var:score} in
// ruleEngine.enrich(); writing it would fire tenant automations). Emits NO domain event, so a
// recompute can never cascade into the automation dispatcher.
//
// Cross-tenant by design → runs on adminPool (platform_all_* policies). EVERY query carries an
// explicit WHERE tenant_id (NO `SET LOCAL app.tenant_id` — that is inert on adminPool and would
// lull a dev into dropping the WHERE clause → a cross-tenant write; this is the slaSweeper /
// leadgen discipline). tick({ tenantId }) lets a TEST scope to its own fixtures so it can never
// touch a real tenant's rows on the shared Neon DB.
//
// Correctness: claim ONE row FOR UPDATE OF c SKIP LOCKED, compute, UPDATE, COMMIT — one short
// txn, no network call inside it (no lock-held-across-IO). score_computed_at is the recompute
// lease (mirrors slaSweeper's sla_alert_at): a just-scored row is not re-claimed until it ages
// past recomputeAfterHours, which bounds load and gives idempotency under overlapping ticks.
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const { computeScore, MODEL_VERSION } = require('../services/leadScoring');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // the in-flight tick() promise (so stop() can await it)

// Claim and (re)score exactly ONE stale customer. Returns 'handled' | 'empty' | 'error'.
async function processOne({ tenantId } = {}) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');

    const params = [config.leadScoring.recomputeAfterHours, MODEL_VERSION];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND c.tenant_id = $${params.length}`;
    }

    const { rows } = await client.query(
      `SELECT c.id, c.tenant_id, c.lifecycle_stage, c.last_contacted_at, c.last_engaged_at,
              src.source                          AS source,
              COALESCE(cl.call_count, 0)          AS call_count,
              cl.last_call_at,
              COALESCE(cl.total_call_seconds, 0)  AS total_call_seconds,
              COALESCE(wa.wa_inbound, 0)          AS wa_inbound
         FROM anvatrix.customers c
         LEFT JOIN LATERAL (
           SELECT cs.source
             FROM anvatrix.customer_sources cs
            WHERE cs.tenant_id = c.tenant_id AND cs.customer_id = c.id
            ORDER BY cs.is_last_touch DESC, cs.captured_at DESC
            LIMIT 1
         ) src ON TRUE
         LEFT JOIN LATERAL (
           SELECT COUNT(*) AS call_count, MAX(occurred_at) AS last_call_at,
                  COALESCE(SUM(duration_seconds), 0) AS total_call_seconds
             FROM anvatrix.call_logs cl2
            WHERE cl2.tenant_id = c.tenant_id AND cl2.customer_id = c.id
         ) cl ON TRUE
         LEFT JOIN LATERAL (
           -- D167 responsiveness: inbound replies in the last 90 days. The created_at bound is
           -- MANDATORY — customer_communications is RANGE-partitioned by created_at, so an
           -- unbounded count would scan every partition.
           SELECT COUNT(*) AS wa_inbound
             FROM anvatrix.customer_communications cc
            WHERE cc.tenant_id = c.tenant_id AND cc.customer_id = c.id
              AND cc.direction = 'inbound'
              AND cc.created_at >= now() - interval '90 days'
         ) wa ON TRUE
        WHERE c.deleted_at IS NULL
          AND (c.score_computed_at IS NULL
               OR c.score_computed_at < now() - ($1::int * interval '1 hour')
               OR c.score_model_version IS DISTINCT FROM $2)${tenantClause}
        ORDER BY c.score_computed_at NULLS FIRST
        LIMIT 1
        FOR UPDATE OF c SKIP LOCKED`,
      params
    );
    if (rows.length === 0) {
      await client.query('ROLLBACK');
      return 'empty';
    }
    const r = rows[0];
    const { score, breakdown, version } = computeScore({
      source: r.source,
      lifecycleStage: r.lifecycle_stage,
      callCount: r.call_count,
      lastCallAt: r.last_call_at,
      totalCallSeconds: r.total_call_seconds,
      lastContactedAt: r.last_contacted_at,
      lastEngagedAt: r.last_engaged_at,
      waInboundCount: r.wa_inbound,
    });

    // Plain UPDATE → score_computed ONLY, NO domain event (never touches the automation bus).
    await client.query(
      `UPDATE anvatrix.customers
          SET score_computed = $1, score_breakdown = $2::jsonb, score_model_version = $3,
              score_computed_at = now()
        WHERE id = $4`,
      [score, JSON.stringify(breakdown), version, r.id]
    );
    await client.query('COMMIT');
    return 'handled';
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[leadScoring] processOne failed');
    return 'error'; // row keeps its old score_computed_at → retried next tick
  } finally {
    client.release();
  }
}

// One sweep: drain up to batchLimit rows. Continue past 'error', stop on 'empty'.
async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    for (let i = 0; i < config.leadScoring.batchLimit; i += 1) {
      const outcome = await processOne(opts); // eslint-disable-line no-await-in-loop
      if (outcome === 'empty') break;
      if (outcome === 'handled') processed += 1;
      // 'error' → keep going so other rows still get scored this tick
    }
  } finally {
    running = false;
  }
  return processed;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (timer || !config.leadScoring.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[leadScoring] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.leadScoring.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.leadScoring.sweepIntervalMs }, '[leadScoring] sweeper started');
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
