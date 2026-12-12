'use strict';

// Resumable drain for valid-HMAC Meta deliveries that exceeded the inline item
// cap. One claim owns a fenced lease; one process step handles at most chunkSize
// items. Cursor advancement happens only after every downstream idempotent enqueue
// succeeds, so a crash/reclaim replays safely without skipping an event.
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const spool = require('../services/metaWebhookSpool');
const ingest = require('../services/metaWebhookIngest');

let timer = null;
let running = false;
let active = null;
let missingMigrationLogged = false;
let lastCleanupAt = 0;

const RETRY_BASE_MS = 60 * 1000;
const RETRY_MAX_MS = 6 * 60 * 60 * 1000;
const MAX_CHUNK_SIZE = 25;
const MAX_BATCH_LIMIT = 5;

function cfg() {
  return config.metaWebhookSpool || {};
}

function positiveInt(value, fallback) {
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : fallback;
}

function boundedPositiveInt(value, fallback, maximum) {
  return Math.min(positiveInt(value, fallback), maximum);
}

function retryBackoffMs(attempts) {
  const used = positiveInt(attempts, 1);
  return Math.min(RETRY_MAX_MS, RETRY_BASE_MS * (2 ** Math.min(30, used - 1)));
}

function safeError(error) {
  const code = error && typeof error.code === 'string' ? `${error.code}: ` : '';
  const message = String(error?.message || 'Meta overflow processing failed')
    .replace(/(access[_ -]?token|app[_ -]?secret|signature)\s*[:=]\s*\S+/gi, '$1=[redacted]')
    .slice(0, 500);
  return `${code}${message}`;
}

async function claimOne(opts = {}) {
  const pool = opts.pool || adminPool;
  const leaseMs = boundedPositiveInt(opts.leaseMs || cfg().leaseMs, 120000, 10 * 60 * 1000);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const selected = await client.query(
      `SELECT id,payload_enc,item_count,cursor,status,attempts
         FROM anvatrix.meta_webhook_spool
        WHERE ((status IN ('pending','error') AND available_at<=now())
           OR (status='processing'
               AND processing_started_at<=now()-($1::bigint * interval '1 millisecond')))
        ORDER BY available_at,received_at,id
        FOR UPDATE SKIP LOCKED
        LIMIT 1`,
      [leaseMs],
    );
    if (!selected.rows.length) {
      await client.query('COMMIT');
      return null;
    }
    const row = selected.rows[0];
    const claimed = await client.query(
      `UPDATE anvatrix.meta_webhook_spool
          SET status='processing',processing_started_at=now(),lease_token=gen_random_uuid(),
              updated_at=now()
        WHERE id=$1
        RETURNING id,payload_enc,item_count,cursor,status,attempts,lease_token`,
      [row.id],
    );
    await client.query('COMMIT');
    return claimed.rows[0];
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    if (spool.isMigrationError(error)) throw new spool.MetaWebhookSpoolMigrationError();
    throw error;
  } finally {
    client.release();
  }
}

async function advanceCursor(job, nextCursor, opts = {}) {
  const pool = opts.pool || adminPool;
  const complete = nextCursor >= Number(job.item_count);
  const result = await pool.query(
    `UPDATE anvatrix.meta_webhook_spool
        SET cursor=$3,status=$4,attempts=0,available_at=now(),processing_started_at=NULL,
            lease_token=NULL,last_error=NULL,completed_at=CASE WHEN $4='done' THEN now() ELSE NULL END,
            updated_at=now()
      WHERE id=$1 AND status='processing' AND lease_token=$2 AND cursor=$5`,
    [job.id, job.lease_token, nextCursor, complete ? 'done' : 'pending', job.cursor],
  );
  return result.rowCount > 0;
}

async function refreshLease(job, opts = {}) {
  const pool = opts.pool || adminPool;
  const result = await pool.query(
    `UPDATE anvatrix.meta_webhook_spool
        SET processing_started_at=now(),updated_at=now()
      WHERE id=$1 AND status='processing' AND lease_token=$2`,
    [job.id, job.lease_token],
  );
  return result.rowCount > 0;
}

async function markFailure(job, error, opts = {}) {
  const pool = opts.pool || adminPool;
  const alertAfterAttempts = boundedPositiveInt(opts.maxAttempts || cfg().maxAttempts, 10, 100);
  const nextAttempts = Math.min(2_000_000_000, Number(job.attempts || 0) + 1);
  const alert = nextAttempts >= alertAfterAttempts;
  const delayMs = retryBackoffMs(nextAttempts);
  const result = await pool.query(
    `UPDATE anvatrix.meta_webhook_spool
        SET status='error',attempts=$3,
            available_at=now()+($4::bigint * interval '1 millisecond'),
            processing_started_at=NULL,lease_token=NULL,last_error=$5,
            updated_at=now()
      WHERE id=$1 AND status='processing' AND lease_token=$2`,
    [job.id, job.lease_token, nextAttempts, delayMs, safeError(error)],
  );
  return { updated: result.rowCount > 0, alert, attempts: nextAttempts, delayMs };
}

async function pruneTerminalRows(opts = {}) {
  const pool = opts.pool || adminPool;
  const doneRetentionMs = positiveInt(
    opts.doneRetentionMs || cfg().doneRetentionMs,
    7 * 24 * 60 * 60 * 1000,
  );
  const limit = boundedPositiveInt(opts.cleanupBatchLimit || cfg().cleanupBatchLimit, 100, 1000);
  const { rows } = await pool.query(
    `WITH doomed AS (
       SELECT id FROM anvatrix.meta_webhook_spool
        WHERE status='done' AND COALESCE(completed_at,updated_at)
                < now()-($1::bigint * interval '1 millisecond')
        ORDER BY COALESCE(completed_at,updated_at),id
        LIMIT $2 FOR UPDATE SKIP LOCKED
     )
     DELETE FROM anvatrix.meta_webhook_spool s
      USING doomed d WHERE s.id=d.id
     RETURNING s.id`,
    [doneRetentionMs, limit],
  );
  return rows.length;
}

async function processOne(opts = {}) {
  const job = await claimOne(opts);
  if (!job) return 'empty';
  const processItem = opts.processItem || ingest.processItem;
  // Environment input is untrusted operational input too. Keep one claim to at
  // most 25 item transactions even if a deployment accidentally configures an
  // enormous value.
  const chunkSize = boundedPositiveInt(opts.chunkSize || cfg().chunkSize, 25, MAX_CHUNK_SIZE);
  try {
    const envelope = spool.decodeEnvelope(job.payload_enc);
    if (envelope.items.length !== Number(job.item_count)) {
      throw new Error('Meta overflow item count does not match its durable envelope');
    }
    const start = Number(job.cursor);
    if (!Number.isInteger(start) || start < 0 || start > envelope.items.length) {
      throw new Error('Meta overflow cursor is invalid');
    }
    const end = Math.min(envelope.items.length, start + chunkSize);
    const processOptions = {
      signatureCredential: envelope.signatureCredential,
      // Version-2 receipts freeze the connection's auth domain alongside the
      // HMAC credential. Version 1 is the pre-direct shared-app format and is
      // revalidated against the current shared/Page domain under the row lock.
      requireFrozenAuthDomain: envelope.version === 2,
    };
    for (let index = start; index < end; index += 1) {
      // Deliberately serial: tenant resolution and downstream queue writes are
      // bounded by chunkSize and preserve a deterministic resumable cursor.
      // Refresh the durable lease before every effect. A stale worker whose row
      // was reclaimed stops before amplifying downstream writes.
      // eslint-disable-next-line no-await-in-loop
      if (!(await refreshLease(job, opts))) return 'lease_lost';
      // eslint-disable-next-line no-await-in-loop
      await processItem(envelope.items[index], processOptions);
    }
    const advanced = await advanceCursor(job, end, opts);
    return advanced ? (end === envelope.items.length ? 'done' : 'continued') : 'lease_lost';
  } catch (error) {
    const failure = await markFailure(job, error, opts).catch((markError) => {
      logger.error(
        { err: safeError(markError), spoolId: job.id },
        '[meta-webhook-spool] failure state could not be persisted; lease will be reclaimed',
      );
      return null;
    });
    const context = {
      err: safeError(error), spoolId: job.id, attempts: failure?.attempts,
      operatorAlert: !!failure?.alert,
    };
    if (failure?.alert) logger.error(context, '[meta-webhook-spool] chunk remains retrying; operator attention required');
    else logger.warn(context, '[meta-webhook-spool] chunk deferred');
    return 'error';
  }
}

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    const ready = await spool.tableReady(opts.pool || adminPool);
    if (!ready) {
      if (!missingMigrationLogged) {
        logger.error(
          { migration: 'migrate-meta-webhook-spool.sql' },
          '[meta-webhook-spool] migration missing; valid over-cap deliveries will receive retryable 503',
        );
        missingMigrationLogged = true;
      }
      return 0;
    }
    missingMigrationLogged = false;
    const cleanupEveryMs = boundedPositiveInt(
      opts.cleanupIntervalMs || cfg().cleanupIntervalMs,
      60 * 60 * 1000,
      24 * 60 * 60 * 1000,
    );
    const now = Date.now();
    if (opts.forceCleanup === true || now - lastCleanupAt >= cleanupEveryMs) {
      const pruned = await pruneTerminalRows(opts);
      lastCleanupAt = now;
      if (pruned > 0) {
        logger.info({ count: pruned }, '[meta-webhook-spool] expired completed envelopes pruned');
      }
    }
    // Five claims x 25 items is the documented per-tick ceiling. This prevents
    // an env typo from multiplying into thousands of downstream transactions.
    const limit = boundedPositiveInt(opts.batchLimit || cfg().batchLimit, 5, MAX_BATCH_LIMIT);
    for (let index = 0; index < limit; index += 1) {
      // eslint-disable-next-line no-await-in-loop
      const result = await processOne(opts);
      if (result === 'empty') break;
      if (result === 'done' || result === 'continued') processed += 1;
    }
    return processed;
  } finally {
    running = false;
  }
}

function start() {
  if (timer || cfg().sweeperEnabled === false) return;
  const everyMs = positiveInt(cfg().sweepIntervalMs, 5000);
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((error) => {
      logger.error({ err: safeError(error) }, '[meta-webhook-spool] tick failed');
    });
    active.finally(() => { active = null; });
  }, everyMs);
  timer.unref();
  logger.info({ everyMs }, '[meta-webhook-spool] sweeper started');
}

async function stop() {
  if (timer) clearInterval(timer);
  timer = null;
  if (active) await active.catch(() => {});
  running = false;
}

module.exports = {
  MAX_CHUNK_SIZE,
  MAX_BATCH_LIMIT,
  retryBackoffMs,
  boundedPositiveInt,
  safeError,
  claimOne,
  advanceCursor,
  refreshLease,
  markFailure,
  pruneTerminalRows,
  processOne,
  tick,
  start,
  stop,
};
