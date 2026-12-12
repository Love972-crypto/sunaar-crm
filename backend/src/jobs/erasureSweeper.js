'use strict';
// ============================================================================
// Day 147 — Right-to-erasure sweeper (Sprint 30 · DPDP §12). In-process setInterval
// loop (mirrors the other sweepers). Drains APPROVED erasure DSRs — anvatrix.dpdp_requests
// rows with request_type='erasure', status='in_progress' (the Day-141 admin approval), and a
// linked customer_id — and HARD-DELETES the customer, then AUDIT-LOGS the erasure and marks
// the DSR 'completed'. Cross-tenant → adminPool; started ONLY in server.start().
//
// What a hard delete removes (verified against the live FK graph, Day 147):
//   • the customer row → CASCADEs customer_sources, tasks, wa_broadcast_recipients;
//   • customer_communications (message content + sender phone) — deleted EXPLICITLY (it carries
//     customer_id as a soft ref with NO FK, so a cascade can't reach it);
//   • call_logs / call_recordings → customer_id SET NULL (de-linked). Recordings are deliberately
//     RETAINED, not deleted: regulated verticals are under a legal retention hold (§10.4), and the
//     erased person's IDENTITY link is severed either way. The DSR row's own customer_id also
//     SET NULLs — captured before the delete so the audit + DSR close still reference it.
//
// The whole erasure runs in ONE transaction per DSR: the delete, the audit event, and the DSR
// status flip commit together (or roll back together), so an erasure can never be half-applied.
// ============================================================================
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const eventBus = require('../services/eventBus');

let timer = null;
let running = false;
let active = null;

async function tableReady() {
  return !!(await adminPool.query(`SELECT to_regclass('anvatrix.dpdp_requests') AS t`)).rows[0].t;
}

// Erase ONE approved erasure DSR atomically. Returns the erased customer_id, or null if none due.
// Exposed for tests (called directly with the sweeper disabled).
async function eraseOne() {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    // Claim the oldest approved erasure DSR (FOR UPDATE SKIP LOCKED → multi-instance safe).
    const { rows } = await client.query(
      `SELECT id, tenant_id, customer_id, resolved_by
         FROM anvatrix.dpdp_requests
        WHERE request_type = 'erasure' AND status = 'in_progress' AND customer_id IS NOT NULL
        ORDER BY created_at
        FOR UPDATE SKIP LOCKED
        LIMIT 1`
    );
    if (!rows.length) { await client.query('ROLLBACK'); return null; }
    const dsr = rows[0];
    const { tenant_id: tenantId, customer_id: customerId } = dsr;

    // 1) Message content/PII has NO FK to customers (soft ref) → delete it explicitly first.
    await client.query(
      `DELETE FROM anvatrix.customer_communications WHERE tenant_id = $1 AND customer_id = $2`,
      [tenantId, customerId]
    );
    // Social inbox tables are additive and may not be migrated on an older install.
    // When present, erase raw webhook payloads, messages, threads and identities
    // tied to this customer before the customer FK is nulled.
    const socialReady = (await client.query(
      `SELECT to_regclass('anvatrix.social_identities') AS identities,
              to_regclass('anvatrix.social_inbound_events') AS events`
    )).rows[0];
    // AI agent memory for this person's social threads (thread ids are the conversation keys).
    let aiThreadIds = [];
    if (socialReady.identities && socialReady.events) {
      aiThreadIds = (await client.query('SELECT id FROM anvatrix.social_threads WHERE tenant_id=$1 AND customer_id=$2', [tenantId, customerId])).rows.map((r) => r.id);
    }
    if (socialReady.identities && socialReady.events) {
      const identities = await client.query(
        `SELECT platform,external_user_id FROM anvatrix.social_identities
          WHERE tenant_id=$1 AND customer_id=$2`,
        [tenantId, customerId]
      );
      for (const identity of identities.rows) {
        // eslint-disable-next-line no-await-in-loop
        await client.query(
          `DELETE FROM anvatrix.social_inbound_events
            WHERE tenant_id=$1 AND platform=$2
              AND (actor_external_id=$3 OR recipient_external_id=$3
                   OR payload->>'identityId'=$3)`,
          [tenantId, identity.platform, identity.external_user_id]
        );
      }
      await client.query(
        `DELETE FROM anvatrix.social_threads WHERE tenant_id=$1 AND customer_id=$2`,
        [tenantId, customerId]
      );
      await client.query(
        `DELETE FROM anvatrix.social_identities WHERE tenant_id=$1 AND customer_id=$2`,
        [tenantId, customerId]
      );
    }
    // 1b) AI agent memory + ledger rows tied to this customer (additive tables; skip when absent).
    const aiReady = (await client.query("SELECT to_regclass('anvatrix.ai_conversations') AS c")).rows[0].c;
    if (aiReady) {
      const phone = (await client.query('SELECT phone_e164 FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2', [tenantId, customerId])).rows[0];
      const phoneKey = phone && phone.phone_e164 ? phone.phone_e164 : null;
      const threadKeys = aiThreadIds.map(String);
      // Jobs carry the verbatim inbound text → delete by customer, by social thread, or by the phone-keyed thread.
      await client.query(
        `DELETE FROM anvatrix.ai_reply_jobs
          WHERE tenant_id = $1 AND (customer_id = $2 OR social_thread_id = ANY($3::uuid[]) OR (channel = 'whatsapp' AND thread_key = $4))`,
        [tenantId, customerId, aiThreadIds, phoneKey],
      );
      // The cost ledger holds no personal data and feeds the spend caps: sever the identity link, keep the spend.
      await client.query('UPDATE anvatrix.ai_usage_events SET customer_id = NULL, conversation_id = NULL WHERE tenant_id = $1 AND customer_id = $2', [tenantId, customerId]);
      await client.query(
        `DELETE FROM anvatrix.ai_conversations
          WHERE tenant_id = $1 AND (customer_id = $2 OR (channel IN ('facebook','instagram') AND thread_key = ANY($3::text[])) OR (channel = 'whatsapp' AND thread_key = $4))`,
        [tenantId, customerId, threadKeys, phoneKey],
      );
    }
    // 2) Hard-delete the customer → CASCADE sources/tasks/wa_recipients; SET NULL calls/recordings/this DSR.
    const del = await client.query(
      `DELETE FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2`,
      [tenantId, customerId]
    );
    if (del.rowCount === 0) {
      // The customer was already gone (e.g. manually deleted between approval and this run). We still
      // audit + close the DSR (deleted: 0) so the request is resolved — log it so the trail is explicit.
      logger.warn({ tenantId, customerId, dsrId: dsr.id }, '[erasure] customer already absent (deleted: 0)');
    }
    // 3) Audit the erasure in the domain-event ledger. The tenant audit log no longer reads THIS row:
    //    since D-344 the screen reads anvatrix.tenant_audit_log, and trg_domain_events_audit_capture
    //    copies each emit across. The trail therefore survives the purge domain_events is destined for.
    //    The payload
    //    carries NO erased PII — only the reference ids + outcome. actor = the approver (or system/null).
    await eventBus.insertEvent(client, {
      tenantId,
      eventType: 'customer.erased',
      entityType: 'customer',
      entityId: customerId,
      actorUserId: dsr.resolved_by || null,
      payload: { reason: 'right_to_erasure', dsr_id: dsr.id, deleted: del.rowCount },
      source: 'automation',
      dedupeKey: `erasure:${dsr.id}`, // idempotency fence — a re-run can never double-audit
    });
    // 4) Close the DSR (its customer_id was just SET NULL by the delete; that's fine — it stays as the
    //    accountability record that this principal's data WAS erased).
    await client.query(
      `UPDATE anvatrix.dpdp_requests
          SET status = 'completed',
              resolved_at = COALESCE(resolved_at, now()),
              resolution_note = COALESCE(resolution_note, 'Customer hard-deleted (DPDP right to erasure)'),
              updated_at = now()
        WHERE id = $1`,
      [dsr.id]
    );
    await client.query('COMMIT');
    logger.info({ tenantId, customerId, dsrId: dsr.id }, '[erasure] customer hard-deleted + audited');
    return customerId;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[erasure] erase failed (rolled back)');
    throw e;
  } finally {
    client.release();
  }
}

async function tick() {
  if (running) return 0;
  running = true;
  try {
    if (!(await tableReady())) return 0;
    let erased = 0;
    // Drain a bounded burst per tick.
    for (let i = 0; i < 25; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      const id = await eraseOne().catch((e) => { logger.error({ err: e.message }, '[erasure] tick item failed'); return null; });
      if (!id) break;
      erased += 1;
    }
    return erased;
  } catch (e) {
    logger.error({ err: e.message }, '[erasure] tick crash');
    return 0;
  } finally {
    running = false;
  }
}

function start() {
  if (timer || !config.dpdp.erasureSweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[erasure] tick crash'));
    active.finally(() => { active = null; });
  }, config.dpdp.erasureSweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.dpdp.erasureSweepIntervalMs }, '[erasure] sweeper started');
}

async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  const inFlight = active;
  if (inFlight) { try { await inFlight; } catch { /* logged */ } }
  running = false;
}

module.exports = { tick, eraseOne, start, stop };
