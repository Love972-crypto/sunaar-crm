'use strict';
// ============================================================================
// Day 146 — Tenant data export sweeper (Sprint 30 · DPDP §11). In-process setInterval
// loop (mirrors the other sweepers — NO node-cron/BullMQ). Each tick claims pending
// anvatrix.tenant_data_exports rows (FOR UPDATE SKIP LOCKED → multi-instance safe),
// builds the ENCRYPTED ZIP of all that tenant's data (services/tenantExport.js), uploads
// it to R2, presigns a download link (default 7-day TTL), records it on the job, and
// emails the requester. Cross-tenant → adminPool; started ONLY in server.start().
// ============================================================================
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const r2 = require('../services/r2');
const mail = require('../mail');
const { buildTenantExport } = require('../services/tenantExport');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick promise (so stop() can await it)

async function tableReady() {
  return !!(await adminPool.query(`SELECT to_regclass('anvatrix.tenant_data_exports') AS t`)).rows[0].t;
}

// Claim the oldest pending job, flip it to 'processing' atomically, and return it (or null).
// FOR UPDATE OF e SKIP LOCKED so two instances/ticks never grab the same job.
async function claim() {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const { rows } = await client.query(
      // Claim a pending job OR reclaim one stranded in 'processing' by a crashed worker (>30 min,
      // tracked by updated_at). Without the stale-lease arm, a crash mid-export would leave the job
      // 'processing' forever — and the POST dedup (which blocks on pending/processing) would then
      // refuse every future export for that tenant. The 30m lease >> a normal export's runtime.
      `SELECT e.id, e.tenant_id, e.requested_by,
              t.name AS tenant_name, t.billing_email,
              u.email AS requester_email, u.name AS requester_name
         FROM anvatrix.tenant_data_exports e
         JOIN anvatrix.tenants t ON t.id = e.tenant_id
         LEFT JOIN anvatrix.users u ON u.id = e.requested_by
        WHERE e.status = 'pending'
           OR (e.status = 'processing' AND e.updated_at < now() - interval '30 minutes')
        ORDER BY e.created_at
        FOR UPDATE OF e SKIP LOCKED
        LIMIT 1`
    );
    if (!rows.length) { await client.query('ROLLBACK'); return null; }
    await client.query(
      `UPDATE anvatrix.tenant_data_exports SET status = 'processing', updated_at = now() WHERE id = $1`,
      [rows[0].id]
    );
    await client.query('COMMIT');
    return rows[0];
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

async function fail(id, reason) {
  await adminPool
    .query(
      `UPDATE anvatrix.tenant_data_exports SET status = 'failed', error = $2, updated_at = now() WHERE id = $1`,
      [id, String(reason).slice(0, 500)]
    )
    .catch((e) => logger.error({ err: e.message, id }, '[tenant-export] fail-mark error'));
}

// Process one CLAIMED ('processing') job end-to-end. Exposed for tests. Returns the final status.
async function processJob(job) {
  if (!r2.isConfigured()) { await fail(job.id, 'storage_not_configured'); return 'failed'; }

  let built;
  try {
    built = await buildTenantExport(adminPool, job.tenant_id, {
      maxRows: config.dpdp.exportMaxRowsPerTable,
      maxBytes: config.dpdp.exportMaxBytes,
    });
  } catch (e) {
    // encryption_not_configured / export_too_large are clean, actionable reasons; anything else is a build crash.
    const known = e.message === 'encryption_not_configured' || e.message === 'export_too_large';
    await fail(job.id, known ? e.message : `build_failed: ${e.message}`);
    return 'failed';
  }

  const storageKey = `tenants/${job.tenant_id}/exports/${job.id}.zip.enc`;
  const ttl = config.dpdp.exportLinkTtlSeconds;
  try {
    await r2.putObjectBytes(storageKey, built.buffer, 'application/octet-stream');
    const url = await r2.presignGet({
      key: storageKey,
      expiresIn: ttl,
      responseContentDisposition: `attachment; filename="anvatrix-export-${job.id}.zip.enc"`,
      responseContentType: 'application/octet-stream',
    });
    const to = job.requester_email || job.billing_email || null;
    await adminPool.query(
      `UPDATE anvatrix.tenant_data_exports
          SET status = 'completed', storage_key = $2, download_url = $3,
              url_expires_at = now() + ($4::int * interval '1 second'),
              size_bytes = $5, table_count = $6, row_count = $7, delivered_to = $8,
              completed_at = now(), updated_at = now()
        WHERE id = $1`,
      [job.id, storageKey, url, ttl, built.buffer.length, built.tableCount, built.rowCount, to]
    );
    // Best-effort email — a delivery failure must not flip the (completed) job to failed; the link
    // is already on the row for the in-app download.
    if (to && mail.isEnabled()) {
      const days = Math.max(1, Math.round(ttl / 86400));
      await mail
        .sendDataExportEmail(to, job.requester_name || job.tenant_name, url, days)
        .catch((e) => logger.error({ err: e.message, id: job.id }, '[tenant-export] email failed'));
    }
    return 'completed';
  } catch (e) {
    await fail(job.id, `upload_failed: ${e.message}`);
    return 'failed';
  }
}

async function tick() {
  if (running) return 0;
  running = true;
  try {
    if (!(await tableReady())) return 0;
    let processed = 0;
    // Exports are heavy (full-tenant read + zip + encrypt + upload) — cap the per-tick burst.
    for (let i = 0; i < 5; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      const job = await claim();
      if (!job) break;
      // eslint-disable-next-line no-await-in-loop
      await processJob(job);
      processed += 1;
    }
    return processed;
  } catch (e) {
    logger.error({ err: e.message }, '[tenant-export] tick crash');
    return 0;
  } finally {
    running = false;
  }
}

function start() {
  if (timer || !config.dpdp.exportSweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[tenant-export] tick crash'));
    active.finally(() => { active = null; });
  }, config.dpdp.exportSweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.dpdp.exportSweepIntervalMs }, '[tenant-export] sweeper started');
}

async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  const inFlight = active;
  if (inFlight) { try { await inFlight; } catch { /* logged */ } }
  running = false;
}

module.exports = { tick, processJob, claim, start, stop };
