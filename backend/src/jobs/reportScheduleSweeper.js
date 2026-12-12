'use strict';
// Day 177 — scheduled-report email sweeper. In-process setInterval (NO Redis/BullMQ — mirrors
// reminderSweeper/slaSweeper). Each tick claims the oldest DUE active report_schedule, advances its
// next_run_at IN-TXN (fire-once per period; overlapping ticks / instances can't double-send), then
// AFTER COMMIT computes the report whole-tenant, emails it as a CSV attachment to the schedule's
// in-tenant recipients via mail.send(), and records last_status. A schedule that fails maxAttempts
// CONSECUTIVE times is auto-disabled (is_active=false) so it stops emailing errors + leaves the hot index.
//
// Cross-tenant by design → adminPool (platform_all_* / owner). NEVER req.db. tick({ tenantId }) lets a
// TEST scope to its own fixtures. mail.send() is a logged no-op when no transport is configured, so a
// dev/test run never actually sends. The compute + email happen POST-COMMIT (lock + connection already
// released) so a slow report query / SMTP round-trip never holds a row lock or idle-in-txn Neon conn.
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const mail = require('../mail');
const { nextRunAt } = require('../services/reportScheduleTiming');
const { buildReportCsv, REPORT_LABELS } = require('../services/reportData');

let timer = null;
let running = false;
let active = null;

// In-tenant recipient emails for a schedule (active users with a real email). adminPool needs the
// explicit tenant_id (no SET LOCAL) — omitting it would resolve across tenants.
async function recipientEmails(tenantId, userIds) {
  if (!Array.isArray(userIds) || userIds.length === 0) return [];
  const { rows } = await adminPool.query(
    `SELECT email FROM anvatrix.users
      WHERE tenant_id = $1 AND id = ANY($2::uuid[]) AND is_active = TRUE AND email IS NOT NULL AND email <> ''`,
    [tenantId, userIds]
  );
  return rows.map((r) => r.email);
}

async function processOne({ tenantId } = {}) {
  const client = await adminPool.connect();
  let job = null;
  try {
    await client.query('BEGIN');
    const params = [];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND s.tenant_id = $${params.length}`;
    }
    const { rows } = await client.query(
      `SELECT s.id, s.tenant_id, s.report_key, s.cadence, s.recipient_user_ids
         FROM anvatrix.report_schedules s
        WHERE s.is_active = TRUE AND s.next_run_at <= now()${tenantClause}
        ORDER BY s.next_run_at, s.id
        LIMIT 1
        FOR UPDATE OF s SKIP LOCKED`,
      params
    );
    if (rows.length === 0) {
      await client.query('ROLLBACK');
      return 'empty';
    }
    job = rows[0];

    const next = nextRunAt(job.cadence, new Date());
    if (!next) {
      // An invalid cadence (shouldn't pass create validation) — disable so it can't head-of-line block.
      await client.query(
        `UPDATE anvatrix.report_schedules
            SET is_active = FALSE, last_status = 'error', last_error = 'invalid cadence',
                last_run_at = now(), updated_at = now()
          WHERE id = $1`,
        [job.id]
      );
      await client.query('COMMIT');
      return 'handled';
    }
    // Advance next_run_at + stamp last_run_at IN-TXN (the durable "this period was processed"), then
    // COMMIT to release the lock BEFORE the slow compute + email run post-commit. Advancing from now()
    // (not the old next_run_at) means a delayed sweeper never blasts a backlog of missed periods.
    await client.query(
      `UPDATE anvatrix.report_schedules SET next_run_at = $2, last_run_at = now(), updated_at = now() WHERE id = $1`,
      [job.id, next]
    );
    await client.query('COMMIT');
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message, scheduleId: job && job.id }, '[report-schedule] claim failed');
    return 'error';
  } finally {
    client.release();
  }

  // ── post-commit: resolve recipients → compute the report → email it (best-effort, like the FCM push) ──
  try {
    const emails = await recipientEmails(job.tenant_id, job.recipient_user_ids);
    if (emails.length === 0) {
      await adminPool.query(
        `UPDATE anvatrix.report_schedules SET last_status = 'no_recipients', updated_at = now() WHERE id = $1`,
        [job.id]
      );
      return 'handled'; // not a failure — a later period retries once recipients are added
    }
    const built = await buildReportCsv(adminPool, job.tenant_id, job.report_key);
    const label = built.label || REPORT_LABELS[job.report_key] || 'Report';
    const subject = `${label} — your ${job.cadence} CRM report`;
    const html =
      `<p>Your scheduled <b>${label}</b> (${job.cadence}) is attached as a CSV.</p>` +
      (built.isEmpty ? '<p>No data in this period.</p>' : '') +
      '<p style="color:#888;font-size:12px">Sent by Anvatrix CRM. Manage schedules in Reports &rarr; Scheduled.</p>';
    const attachment = {
      filename: built.filename,
      content: Buffer.from(built.csv, 'utf8'),
      contentType: 'text/csv; charset=utf-8',
    };
    // Send PER RECIPIENT (a scalar `to`) — mail.send()'s undeliverable-domain + suppression guards
    // silently no-op on an array, so a bounced/suppressed address would otherwise keep getting mailed.
    // Per-recipient sends also keep recipients from seeing each other in a shared To:.
    let anySent = false;
    let lastError = null;
    for (const to of emails) {
      try {
        // eslint-disable-next-line no-await-in-loop
        const r = await mail.send(to, subject, html, [attachment]);
        if (r && !r.skipped) anySent = true;
      } catch (err) {
        lastError = err;
      }
    }
    if (!anySent && lastError) throw lastError; // every send failed → the catch records it (+ may auto-disable)
    await adminPool.query(
      // 'no_recipients' when every address was skipped (suppressed / undeliverable / no transport).
      `UPDATE anvatrix.report_schedules SET last_status = $2, attempts = 0, updated_at = now() WHERE id = $1`,
      [job.id, anySent ? 'sent' : 'no_recipients']
    );
    return 'handled';
  } catch (e) {
    logger.warn({ err: e.message, scheduleId: job.id }, '[report-schedule] send failed (soft)');
    // Count consecutive failures; auto-disable once it hits maxAttempts so it stops emailing errors.
    await adminPool
      .query(
        `UPDATE anvatrix.report_schedules
            SET last_status = 'error', last_error = $2, attempts = attempts + 1,
                is_active = (attempts + 1 < $3), updated_at = now()
          WHERE id = $1`,
        [job.id, String(e.message).slice(0, 300), config.reportSchedules.maxAttempts]
      )
      .catch(() => {});
    return 'error';
  }
}

// One sweep: drain up to batchLimit due schedules. Continue past a failing row; stop on the first empty.
async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    for (let i = 0; i < config.reportSchedules.batchLimit; i += 1) {
      const outcome = await processOne(opts);
      if (outcome === 'empty') break;
      if (outcome === 'handled') processed += 1;
    }
  } finally {
    running = false;
  }
  return processed;
}

function start() {
  if (timer || !config.reportSchedules.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[report-schedule] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.reportSchedules.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.reportSchedules.sweepIntervalMs }, '[report-schedule] sweeper started');
}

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

module.exports = { tick, processOne, start, stop, recipientEmails };
