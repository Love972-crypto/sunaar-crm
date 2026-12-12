// Import-file cleanup sweeper (Day-24 follow-up · Vipin's storage concern).
//
// The lead DATA lives in Postgres; the raw uploaded Excel/CSV in R2 is only needed
// briefly — through the wizard (preview/validate/run re-parse it) and the 24h undo
// + error-CSV window. After that it's dead weight + a privacy (DPDP data-min) risk.
//
// So this in-process setInterval loop (mirrors slaSweeper.js — NO Redis/BullMQ)
// PURGES the R2 object for any import_run older than IMPORT_FILE_RETENTION_HOURS
// (default 48h) and blanks its `file_key`. It NEVER touches customers (the leads)
// or the import_run RECORD — only the raw file. Cross-tenant → adminPool (sees all
// tenants); tick({ tenantId }) lets a test scope to its own fixtures.
//
// R2 DELETE is idempotent (a missing key succeeds), so re-purging is harmless. A
// transient R2/DB error on one row just leaves its file_key set → retried next tick.
const { adminPool } = require('../db');
const r2 = require('../services/r2');
const logger = require('../logger');

const RETENTION_HOURS = Number(process.env.IMPORT_FILE_RETENTION_HOURS || 48);
const INTERVAL_MS = Number(process.env.IMPORT_CLEANUP_INTERVAL_MS || 6 * 60 * 60 * 1000); // every 6h
const ENABLED = process.env.IMPORT_CLEANUP_ENABLED !== 'false';
const BATCH = 100; // cap rows purged per tick (constant — never user input)

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// One sweep: purge up to BATCH import files past their retention. Returns the count.
async function tick({ tenantId, retentionHours } = {}) {
  if (running) return 0;
  running = true;
  let cleaned = 0;
  try {
    const hours = Number.isFinite(retentionHours) ? retentionHours : RETENTION_HOURS;
    const params = [hours];
    let where = `file_key IS NOT NULL AND file_key <> '' AND created_at < now() - ($1::int * interval '1 hour')`;
    if (tenantId) {
      params.push(tenantId);
      where += ` AND tenant_id = $${params.length}`;
    }
    const { rows } = await adminPool.query(
      `SELECT id, file_key FROM anvatrix.import_runs
        WHERE ${where} ORDER BY created_at ASC LIMIT ${BATCH}`,
      params
    );
    for (const row of rows) {
      try {
        if (r2.isConfigured()) await r2.deleteObject(row.file_key);
        // Blank the key (NOT NULL-safe — matches the '' the row started with) so it's
        // never re-selected. The data + counts stay; only the raw file is gone.
        await adminPool.query(
          `UPDATE anvatrix.import_runs SET file_key = '', updated_at = now() WHERE id = $1`,
          [row.id]
        );
        cleaned += 1;
      } catch (e) {
        logger.warn({ err: e.message, id: row.id }, '[import-cleanup] purge failed — retry next tick');
      }
    }
  } catch (e) {
    logger.error({ err: e.message }, '[import-cleanup] tick crash');
  } finally {
    running = false;
  }
  if (cleaned > 0) logger.info({ cleaned }, '[import-cleanup] purged old import files from R2');
  return cleaned;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (timer || !ENABLED) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[import-cleanup] tick error'));
    if (active) active.finally(() => { active = null; });
  }, INTERVAL_MS);
  timer.unref();
  logger.info({ everyMs: INTERVAL_MS, retentionHours: RETENTION_HOURS }, '[import-cleanup] sweeper started');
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
