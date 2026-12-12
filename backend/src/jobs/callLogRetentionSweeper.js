// Call-log RETENTION sweeper — keeps the CRM on a ROLLING window of call history by hard-deleting
// call_logs past the retention period (default 180 days), so old calls drop off the call report
// and customer timelines automatically.
//
// Relationship to callRecordingExpirySweeper.js: that job soft-deletes the AUDIO (R2 bytes +
// status='deleted') at each recording's expiry. THIS job removes the call_log METADATA row once it
// is past retention — but ONLY when it has no live recording left, so it can NEVER orphan R2 bytes
// or destroy a legally-retained recording. The dependent call_recordings + call_notes rows are
// removed automatically by their ON DELETE CASCADE FKs.
//
// A call_log is deleted ONLY when ALL of these hold (so the delete is irreversible-but-safe):
//   • occurred_at < now() - retention days, AND
//   • is_important = FALSE        — manager-flagged coaching evidence is kept forever, AND
//   • NOT EXISTS a recording for it with status <> 'deleted' — an active/pending/failed OR an
//     EXEMPT (regulated-industry, never-expiring) recording keeps the WHOLE call, so we never
//     remove the metadata of a recording that must be retained, and never leak its R2 audio.
//
// Cross-tenant on adminPool (platform_all_* USING(true)) — NOT an RLS bypass: every query keys on
// tenant_id and tick({ tenantId }) lets a test scope to its own fixtures. A hard DELETE that finds
// nothing is naturally idempotent, so a plain interval is safe (mirrors importCleanupSweeper.js).
//
// ON BY DEFAULT (set CALL_LOG_RETENTION_ENABLED=false to disable) — owner decision: the rolling
// 180-day window is the STANDING behaviour. There is NO end-user/tenant toggle — retention is an
// operator decision (backend env only). SAFETY NET: the sweep is a no-op until the
// call_logs.is_important migration is applied (sweepDepsReady), so NOTHING deletes until the schema
// supports it — applying that migration + deploying this code is the deliberate, IRREVERSIBLE
// cutover. Exemptions kept forever: coaching-flagged, still-recorded, regulated. See LAUNCH-CHECKLIST.md.
const { adminPool } = require('../db');
const logger = require('../logger');

// Distinct CALL_LOG_RETENTION_ prefix — deliberately NOT the recording sweeper's RECORDING_EXPIRY_
// prefix, so an .env typo can never silently enable/disable the wrong sweeper.
const INTERVAL_MS = Number(process.env.CALL_LOG_RETENTION_INTERVAL_MS || 6 * 60 * 60 * 1000); // every 6h
const ENABLED = process.env.CALL_LOG_RETENTION_ENABLED !== 'false'; // ON by default; set =false to disable
// Retention window in days, clamped to [30, 3650] so a 0/negative/garbage value can never delete
// recent data. Default 180 (parity with compliance.recordingRetentionDays).
const RETENTION_DAYS = (() => {
  const n = Number.parseInt(process.env.CALL_LOG_RETENTION_DAYS, 10);
  if (!Number.isFinite(n)) return 180;
  return Math.max(30, Math.min(3650, n));
})();
const BATCH = 500; // call_logs removed per statement (constant — never user input)
const MAX_BATCHES = 40; // per-tick safety cap (≤ 20k rows/tick) so a large backlog drains over ticks

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// Cached dependency probe. The candidate filter reads call_logs.is_important (Day 94 — the
// coaching flag the exemption keys on). While it's absent the sweep is a clean no-op (returns 0)
// rather than crashing every tick on a missing column. Cached once present (the process restarts
// after migrating). call_recordings is a base-schema table, so the NOT EXISTS sub-select is safe.
let _depsReady;
async function sweepDepsReady() {
  if (_depsReady === true) return true;
  try {
    const { rows } = await adminPool.query(
      `SELECT EXISTS(SELECT 1 FROM pg_catalog.pg_attribute
                      WHERE attrelid = to_regclass('anvatrix.call_logs')
                        AND attname = 'is_important' AND NOT attisdropped) AS ok`
    );
    const ok = !!(rows[0] && rows[0].ok === true);
    if (ok) _depsReady = true;
    return ok;
  } catch {
    return false;
  }
}

// Hard-delete up to BATCH eligible call_logs in ONE statement. Returns the row count. The keyset
// sub-select takes the OLDEST eligible rows first; ON DELETE CASCADE removes their call_recordings
// + call_notes. Guarded so a call with any non-deleted recording (active/pending/failed/exempt) is
// never removed — that protects both R2 bytes and regulated-retention metadata.
async function deleteBatch(tenantId) {
  const params = [RETENTION_DAYS];
  let scope = '';
  if (tenantId) {
    params.push(tenantId);
    scope = ` AND c.tenant_id = $${params.length}`;
  }
  const { rowCount } = await adminPool.query(
    `DELETE FROM anvatrix.call_logs cl
      WHERE cl.id IN (
        SELECT c.id FROM anvatrix.call_logs c
         WHERE c.occurred_at < now() - ($1::int * interval '1 day')
           AND c.is_important = FALSE${scope}
           AND NOT EXISTS (
             SELECT 1 FROM anvatrix.call_recordings r
              WHERE r.call_log_id = c.id AND r.status <> 'deleted'
           )
         ORDER BY c.occurred_at ASC
         LIMIT ${BATCH}
      )`,
    params
  );
  return rowCount;
}

// One sweep: hard-delete eligible call_logs in batches (up to MAX_BATCHES). Returns the count.
async function tick({ tenantId } = {}) {
  if (running) return 0;
  running = true;
  let deleted = 0;
  try {
    if (!(await sweepDepsReady())) return 0; // is_important not migrated → no-op
    for (let i = 0; i < MAX_BATCHES; i += 1) {
      const n = await deleteBatch(tenantId);
      deleted += n;
      if (n < BATCH) break; // drained this scope
    }
  } catch (e) {
    logger.error({ err: e.message }, '[call-log-retention] tick crash');
  } finally {
    running = false;
  }
  if (deleted > 0) {
    logger.info({ deleted, retentionDays: RETENTION_DAYS }, '[call-log-retention] deleted call_logs past retention');
  }
  return deleted;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (!ENABLED) {
    logger.info('[call-log-retention] sweeper disabled via CALL_LOG_RETENTION_ENABLED=false');
    return;
  }
  if (timer) return;
  sweepDepsReady().then((ok) => {
    if (!ok) {
      logger.warn('[call-log-retention] call_logs.is_important absent — sweeper is a no-op until migrate-call-coaching-notes.sql is applied');
    }
  });
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[call-log-retention] tick error'));
    if (active) active.finally(() => { active = null; });
  }, INTERVAL_MS);
  timer.unref();
  logger.info({ everyMs: INTERVAL_MS, retentionDays: RETENTION_DAYS }, '[call-log-retention] sweeper started');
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
