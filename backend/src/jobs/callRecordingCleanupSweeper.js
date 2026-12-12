// Stranded call-recording cleanup sweeper (Day 92 · Day 91/92 call-sync follow-up).
//
// The recording upload is a three-step handshake: POST /upload-url INSERTs a
// call_recordings row with status='pending' and points call_logs.recording_id at
// it, the client PUTs the bytes to R2, then POST /recording/confirm flips the row
// to 'active'. On the battery-restricted OEMs handled in the Day 91/92 call-sync
// work the app is routinely killed mid-handshake — so a row gets stranded in
// status='pending' forever, call_logs.recording_id points at a recording with no
// backing R2 object, and abandoned attempts accumulate.
//
// This in-process setInterval loop (mirrors importCleanupSweeper.js — NO Redis/
// BullMQ) marks-FAILED any call_recordings row still 'pending' past
// CALL_RECORDING_PENDING_RETENTION_HOURS (default 24h) and NULLs the matching
// call_logs.recording_id. It is a platform-level sweep on adminPool
// (anvatrix_platform_app sees every tenant via the permissive platform_all_*
// RLS policy) that ALWAYS filters/keys on tenant_id, so it is RLS-safe; tick({
// tenantId }) lets a test scope to its own fixtures.
//
// SAFETY — only ever touches status='pending':
//   * the candidate SELECT filters status='pending' under FOR UPDATE SKIP LOCKED,
//     so a concurrent /confirm either committed first (row is 'active' → excluded)
//     or is in-flight (row locked → skipped this tick). An 'active' (or 'failed'/
//     'deleted') recording is NEVER reaped.
//   * the whole reap is one atomic statement: call_logs.recording_id is NULLed
//     ONLY for rows the same statement just flipped, and only where it still
//     points at the reaped row — so a retry that re-UPSERTed the row back to
//     'pending' (and re-pointed call_logs) is never clobbered.
//
// We deliberately do NOT delete the R2 object for the single-PUT path: the common
// stranding case never PUT any bytes, the storage_key is deterministic per call_log
// so a retry simply overwrites it, and deleting here would risk nuking bytes for an
// upload that confirms late (the exact app-killed-then-resumes case this sweeper
// exists for). Marking 'failed' keeps an audit trail of abandoned attempts and a
// later retry re-UPSERTs the same row back to 'pending' cleanly.
//
// Day 96 — MULTIPART is the exception. A stranded multipart row (status='pending',
// multipart_upload_id NOT NULL) has uploaded PARTS that R2 bills until the session is
// explicitly aborted — invisible to HeadObject and never overwritten by a retry. So
// when we reap such a row we ALSO best-effort r2.abortMultipartUpload() to free the
// parts. This is a POST-COMMIT side effect (the reap statement is authoritative and
// already committed); an abort failure is logged, never thrown. The R2 bucket's
// AbortIncompleteMultipartUpload lifecycle rule (manual infra — see LAUNCH-CHECKLIST.md)
// is the zero-code backstop for any session we miss. The multipart_upload_id reference
// is guarded by a column probe so the sweeper degrades cleanly before the owner-hand
// migration lands.
//
// INDEX: ix_call_recordings_tenant_status covers (tenant_id, status, created_at
// DESC) — the tenant-scoped tick() path is a direct index range scan; the
// cross-tenant sweep relies on the small cardinality of 'pending' rows (a transient
// state) plus the BATCH cap, so the scan stays cheap either way.
const { adminPool } = require('../db');
const logger = require('../logger');
const r2 = require('../services/r2');

const RETENTION_HOURS = Number(process.env.CALL_RECORDING_PENDING_RETENTION_HOURS || 24);
const INTERVAL_MS = Number(process.env.CALL_RECORDING_CLEANUP_INTERVAL_MS || 6 * 60 * 60 * 1000); // every 6h
const ENABLED = process.env.CALL_RECORDING_CLEANUP_ENABLED !== 'false';
const BATCH = 200; // cap rows reaped per tick (constant — never user input)

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// Day 96 — probe whether the multipart_upload_id column exists yet (owner-hand migration).
// Cached once true (the process restarts after migrating). While absent the sweeper runs
// its pre-Day-96 shape (counts only, no abort) so a not-yet-migrated DB never errors.
let _multipartColumnReady;
async function multipartColumnReady() {
  if (_multipartColumnReady === true) return true;
  try {
    const { rows } = await adminPool.query(
      `SELECT EXISTS(
                SELECT 1 FROM pg_catalog.pg_attribute
                 WHERE attrelid = to_regclass('anvatrix.call_recordings')
                   AND attname = 'multipart_upload_id' AND NOT attisdropped
              ) AS ok`
    );
    const ok = !!(rows[0] && rows[0].ok === true);
    if (ok) _multipartColumnReady = true;
    return ok;
  } catch {
    return false;
  }
}

// One sweep: mark-failed up to BATCH stranded-pending recordings past their
// retention and detach the dangling call_logs.recording_id. Returns the count of
// recordings reaped.
async function tick({ tenantId, retentionHours } = {}) {
  if (running) return 0;
  running = true;
  let reaped = 0;
  try {
    const hours = Number.isFinite(retentionHours) ? retentionHours : RETENTION_HOURS;
    const params = [hours];
    let scope = '';
    if (tenantId) {
      params.push(tenantId);
      scope = ` AND tenant_id = $${params.length}`;
    }
    // Single atomic statement: claim → mark-failed → detach. The candidates CTE
    // locks the pending rows (SKIP LOCKED so a second instance/tick never double-
    // reaps), reaped flips them, detached NULLs only the call_logs that still point
    // at a just-reaped row. Day 96 — when the multipart_upload_id column exists we
    // also RETURN per-row storage_key + upload_id so the post-commit loop below can
    // abort any orphaned R2 multipart session.
    const hasMultipart = await multipartColumnReady();
    const reapedCols = hasMultipart
      ? `'tenant_id', r.tenant_id, 'agent_user_id', r.agent_user_id,
         'storage_key', r.storage_key, 'multipart_upload_id', r.multipart_upload_id`
      : `'tenant_id', r.tenant_id, 'agent_user_id', r.agent_user_id,
         'storage_key', NULL, 'multipart_upload_id', NULL`;
    const reapedReturning = hasMultipart
      ? `RETURNING r.id, r.tenant_id, r.agent_user_id, r.storage_key, r.multipart_upload_id`
      : `RETURNING r.id, r.tenant_id, r.agent_user_id`;
    const { rows } = await adminPool.query(
      `WITH candidates AS (
         SELECT id
           FROM anvatrix.call_recordings
          WHERE status = 'pending'
            AND updated_at < now() - ($1::int * interval '1 hour')${scope}
          ORDER BY updated_at ASC
          LIMIT ${BATCH}
          FOR UPDATE SKIP LOCKED
       ),
       reaped AS (
         UPDATE anvatrix.call_recordings r
            SET status = 'failed', updated_at = now()
           FROM candidates c
          WHERE r.id = c.id
            AND r.status = 'pending'
         ${reapedReturning}
       ),
       detached AS (
         UPDATE anvatrix.call_logs cl
            SET recording_id = NULL, updated_at = now()
           FROM reaped
          WHERE cl.tenant_id = reaped.tenant_id
            AND cl.recording_id = reaped.id
         RETURNING cl.id
       )
       SELECT
         (SELECT count(*)::int FROM detached) AS detached,
         COALESCE(
           json_agg(json_build_object('id', r.id, ${reapedCols})),
           '[]'::json
         ) AS reaped_rows
       FROM reaped r`,
      params
    );
    const reapedRows = (rows[0] && rows[0].reaped_rows) || [];
    reaped = reapedRows.length;
    if (reaped > 0) {
      logger.info(
        { reaped, detached: rows[0].detached, retentionHours: hours },
        '[call-recording-cleanup] reaped stranded pending recordings'
      );
      // POST-COMMIT best-effort: free orphaned multipart parts. The reap above is
      // already committed (adminPool autocommits) and is authoritative; an abort
      // failure here (NoSuchUpload, network) is logged and NEVER crashes the tick.
      if (hasMultipart && r2.isConfigured()) {
        for (const row of reapedRows) {
          if (!row.multipart_upload_id || !row.storage_key) continue;
          try {
            await r2.abortMultipartUpload({ key: row.storage_key, uploadId: row.multipart_upload_id });
          } catch (e) {
            logger.warn(
              { err: e.message, recordingId: row.id },
              '[call-recording-cleanup] abort orphaned multipart session failed'
            );
          }
        }
      }
      // POST-COMMIT (audit 21-Aug-2026): a reap is an incident, not housekeeping — leave the
      // agent a durable notification instead of only a logger.info no human ever saw. The
      // upload itself recovers automatically (the still-set recording_expected_at keeps the
      // call in wanted_recordings, and /upload-url's UPSERT flips failed→pending); this is
      // the human trace. Best-effort: a notification failure never crashes the tick.
      const byAgent = new Map();
      for (const row of reapedRows) {
        if (!row.agent_user_id) continue;
        const key = `${row.tenant_id}:${row.agent_user_id}`;
        const entry = byAgent.get(key)
          || { tenantId: row.tenant_id, userId: row.agent_user_id, count: 0 };
        entry.count += 1;
        byAgent.set(key, entry);
      }
      for (const entry of byAgent.values()) {
        try {
          await adminPool.query(
            `INSERT INTO anvatrix.notifications
               (tenant_id,user_id,event_type,title,body,deep_link,payload,priority)
             VALUES ($1,$2,'call.sync_health_alert',$3,$4,'anvatrix://calls',$5::jsonb,'HIGH')`,
            [
              entry.tenantId,
              entry.userId,
              'Call recording upload reset',
              entry.count === 1
                ? 'A call recording upload stalled for a day and was reset. Open the app on network so it retries.'
                : `${entry.count} call recording uploads stalled for a day and were reset. Open the app on network so they retry.`,
              JSON.stringify({ kind: 'recording_reaped', count: entry.count }),
            ]
          );
        } catch (e) {
          logger.warn({ err: e.message }, '[call-recording-cleanup] reap notification failed');
        }
      }
    }
  } catch (e) {
    logger.error({ err: e.message }, '[call-recording-cleanup] tick crash');
  } finally {
    running = false;
  }
  return reaped;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (timer || !ENABLED) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[call-recording-cleanup] tick error'));
    if (active) active.finally(() => { active = null; });
  }, INTERVAL_MS);
  timer.unref();
  logger.info(
    { everyMs: INTERVAL_MS, retentionHours: RETENTION_HOURS },
    '[call-recording-cleanup] sweeper started'
  );
}

// Stop + await any in-flight tick so shutdown never races pool.end().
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
      /* already logged */
    }
  }
  running = false;
}

module.exports = { tick, start, stop };
