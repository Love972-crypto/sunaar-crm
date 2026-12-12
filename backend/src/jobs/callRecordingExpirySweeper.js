// Call-recording RETENTION / auto-expiry sweeper (Day 97 · §7.7, §7.19.7).
//
// ⚠️ This is the OPPOSITE job to callRecordingCleanupSweeper.js. That one reaps stranded
// status='pending' UPLOADS (never touches active recordings) and deletes NO R2 bytes. THIS
// one deletes OLD, CONFIRMED, status='active' recordings past their retention window and
// REMOVES the R2 audio. Two separate files, two separate env gates — do NOT merge them.
//
// Model: expires_at is BAKED IN at /confirm + /multipart/complete time (created_at-equivalent
// now() + per-tenant retention; NULL = exempt, e.g. regulated industries). The sweep reads ONLY
// expires_at and never re-derives policy — so lowering retention later affects only future
// recordings, never a retroactive delete-storm. Each tick takes up to BATCH rows where
// status='active' AND expires_at < now(), excluding manager-flagged (call_logs.is_important)
// coaching evidence, and per-row:
//   (1) delete the R2 object FIRST (idempotent — a missing key succeeds), THEN
//   (2) flip status='active' → 'deleted', stamp deleted_at (SOFT-delete: the row + duration_ms
//       + disclosure_* audit columns stay so the shipped 'Recording expired' UI and DPDP
//       proof-of-disclosure survive; call_logs.recording_id is intentionally NOT NULLed — the
//       read path derives recordings via (call_log_id, status), never via that column).
// R2-FIRST is deliberate: a crash between (1) and (2) leaves the row 'active' so the next tick
// retries (deleteObject no-ops) — the bytes are gone before we ever claim 'deleted', the right
// failure mode for a deletion job (DB-first could certify 'deleted' while billable bytes linger).
//
// Cross-tenant on adminPool (anvatrix_platform_app, platform_all_* USING(true)) — NOT an RLS
// bypass: every query keys on tenant_id and tick({ tenantId }) lets a test scope to its fixtures.
// Naturally idempotent (a 'deleted' row is excluded by the candidate filter), so a plain
// interval is safe — no run-ledger / clock-gate needed (mirrors importCleanupSweeper.js).
//
// ON BY DEFAULT (set RECORDING_EXPIRY_ENABLED=false to disable) — owner decision: the rolling
// 180-day recording-retention window is the STANDING behaviour, in lockstep with the call-log
// sweeper. There is NO end-user/tenant toggle (backend env only). SAFETY NET: the sweep is a no-op
// until call_recordings.expires_at + call_logs.is_important are migrated (sweepDepsReady), so NOTHING
// deletes until the schema supports it — applying that migration (which backfills expires_at) +
// deploying this code is the deliberate, IRREVERSIBLE cutover. Regulated industries stay exempt
// (expires_at NULL); deletes the R2 bytes. See LAUNCH-CHECKLIST.md.
const { adminPool } = require('../db');
const r2 = require('../services/r2');
const logger = require('../logger');

// Distinct RECORDING_EXPIRY_ prefix — deliberately NOT the Day-92 sweeper's CALL_RECORDING_
// prefix, so an .env typo can never silently disable the wrong sweeper.
const INTERVAL_MS = Number(process.env.RECORDING_EXPIRY_INTERVAL_MS || 6 * 60 * 60 * 1000); // every 6h
const ENABLED = process.env.RECORDING_EXPIRY_ENABLED !== 'false'; // ON by default; set =false to disable
const BATCH = 200; // cap rows reaped per tick (constant — never user input)

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// Cached dependency probe. The candidate query needs BOTH call_recordings.expires_at (Day 97,
// owner-hand migration) AND call_logs.is_important (Day 94 — the JOIN that excludes manager-
// flagged coaching evidence). Probe both: applying the Day-97 migration WITHOUT the Day-94 one
// (the single-file owner-hand path; migrate:all runs them in order) would otherwise crash the
// candidate SELECT every tick on a missing column. While either is absent the sweep is a clean
// no-op (returns 0). Cached once both are present (the process restarts after migrating).
let _depsReady;
async function sweepDepsReady() {
  if (_depsReady === true) return true;
  try {
    const { rows } = await adminPool.query(
      `SELECT
         EXISTS(SELECT 1 FROM pg_catalog.pg_attribute
                 WHERE attrelid = to_regclass('anvatrix.call_recordings')
                   AND attname = 'expires_at' AND NOT attisdropped) AS expiry_ok,
         EXISTS(SELECT 1 FROM pg_catalog.pg_attribute
                 WHERE attrelid = to_regclass('anvatrix.call_logs')
                   AND attname = 'is_important' AND NOT attisdropped) AS coaching_ok`
    );
    const ok = !!(rows[0] && rows[0].expiry_ok === true && rows[0].coaching_ok === true);
    if (ok) _depsReady = true;
    return ok;
  } catch {
    return false;
  }
}

// DPDP §7.19.9 — record each retention deletion in file_access_log (action='delete', no user).
// Best-effort: an audit-write failure is logged but never blocks the reap (the byte deletion
// already happened; the row is already 'deleted').
async function writeDeletionAudit(row) {
  try {
    await adminPool.query(
      `INSERT INTO anvatrix.file_access_log (tenant_id, file_id, user_id, action, ip_address, user_agent)
       VALUES ($1, $2, NULL, 'delete', NULL, 'callRecordingExpirySweeper/v1')`,
      [row.tenant_id, row.id]
    );
  } catch (e) {
    logger.warn({ err: e.message, recordingId: row.id }, '[recording-expiry] audit log write failed');
  }
}

// One sweep: soft-delete up to BATCH expired recordings (R2 bytes + status flip). Returns count.
async function tick({ tenantId } = {}) {
  if (running) return 0;
  running = true;
  let deleted = 0;
  let bytesFreed = 0;
  try {
    if (!(await sweepDepsReady())) return 0; // not migrated (expires_at / is_important) → no-op
    const params = [];
    let scope = '';
    if (tenantId) {
      params.push(tenantId);
      scope = ` AND r.tenant_id = $${params.length}`;
    }
    // Candidates: active + past expiry + NOT manager-flagged. The partial index
    // ix_call_recordings_expiry serves the expires_at range; the JOIN to call_logs excludes
    // is_important coaching evidence (the flag lives on call_logs, not call_recordings).
    const { rows } = await adminPool.query(
      `SELECT r.id, r.tenant_id, r.storage_key, r.size_bytes
         FROM anvatrix.call_recordings r
         JOIN anvatrix.call_logs cl
           ON cl.id = r.call_log_id AND cl.tenant_id = r.tenant_id
        WHERE r.status = 'active'
          AND r.expires_at IS NOT NULL
          AND r.expires_at < now()
          AND cl.is_important = FALSE${scope}
        ORDER BY r.expires_at ASC
        LIMIT ${BATCH}`,
      params
    );
    for (const row of rows) {
      try {
        // (1) R2 FIRST — idempotent (r2.deleteObject on a missing key succeeds). If R2 is
        // unconfigured we still flip the DB row (else the row is re-selected every tick
        // forever); the bytes, if any, are then reclaimed by the bucket lifecycle rule.
        if (r2.isConfigured() && row.storage_key) {
          await r2.deleteObject(row.storage_key);
        }
        // (2) Soft-delete. Guarded on status='active' so a concurrent confirm/reaper never
        // double-flips. recording_id is intentionally left intact (see header).
        const upd = await adminPool.query(
          `UPDATE anvatrix.call_recordings
              SET status = 'deleted', deleted_at = now(), updated_at = now()
            WHERE id = $1 AND tenant_id = $2 AND status = 'active'`,
          [row.id, row.tenant_id]
        );
        if (upd.rowCount > 0) {
          deleted += 1;
          bytesFreed += Number(row.size_bytes) || 0;
          await writeDeletionAudit(row);
        }
      } catch (e) {
        logger.warn({ err: e.message, recordingId: row.id }, '[recording-expiry] delete failed — retry next tick');
      }
    }
  } catch (e) {
    logger.error({ err: e.message }, '[recording-expiry] tick crash');
  } finally {
    running = false;
  }
  if (deleted > 0) {
    logger.info({ deleted, bytesFreed }, '[recording-expiry] soft-deleted expired recordings, freed R2 bytes');
  }
  return deleted;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (!ENABLED) {
    logger.info('[recording-expiry] sweeper disabled via RECORDING_EXPIRY_ENABLED=false');
    return;
  }
  if (timer) return;
  // Loud, one-time signal if enabled before the migrations land — so ops sees the no-op state
  // in logs rather than silent nothing.
  sweepDepsReady().then((ok) => {
    if (!ok) {
      logger.warn('[recording-expiry] expires_at / is_important column absent — sweeper is a no-op until migrate-call-recordings-expiry.sql (and the Day-94 migrate-call-coaching-notes.sql) are applied');
    }
  });
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[recording-expiry] tick error'));
    if (active) active.finally(() => { active = null; });
  }, INTERVAL_MS);
  timer.unref();
  logger.info({ everyMs: INTERVAL_MS }, '[recording-expiry] sweeper started');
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
