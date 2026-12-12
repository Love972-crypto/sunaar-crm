'use strict';

// Shared execution policy for every SQL file applied by `npm run migrate:all`.
// Migrations are deliberately repeat-safe, so a whole-file retry is safe for
// transient PostgreSQL concurrency failures. Deterministic SQL
// errors are never retried: they must fail fast and be fixed in source.

const DEFAULT_MAX_ATTEMPTS = 4;
const BASE_RETRY_DELAY_MS = 500;
const MAX_RETRY_DELAY_MS = 4000;
const MIGRATION_SEARCH_PATH_SQL = 'SET search_path = anvatrix, public';

const RETRYABLE_POSTGRES_CODES = new Set([
  '40001', // serialization_failure
  '40P01', // deadlock_detected
]);

const sleep = (delayMs) => new Promise((resolve) => setTimeout(resolve, delayMs));

function isRetryablePostgresError(error) {
  return !!error && RETRYABLE_POSTGRES_CODES.has(error.code);
}

function retryDelayMs(failedAttempt, random = Math.random) {
  const exponential = Math.min(
    BASE_RETRY_DELAY_MS * (2 ** Math.max(0, failedAttempt - 1)),
    MAX_RETRY_DELAY_MS,
  );
  const jitter = Math.floor(exponential * 0.25 * random());
  return exponential + jitter;
}

async function runWithTransientRetry(operation, {
  maxAttempts = DEFAULT_MAX_ATTEMPTS,
  sleepFn = sleep,
  random = Math.random,
  onRetry = () => {},
} = {}) {
  if (!Number.isInteger(maxAttempts) || maxAttempts < 1) {
    throw new TypeError('maxAttempts must be a positive integer');
  }

  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      return await operation({ attempt, maxAttempts });
    } catch (error) {
      error.migrationAttempts = attempt;
      if (!isRetryablePostgresError(error) || attempt === maxAttempts) throw error;

      const delayMs = retryDelayMs(attempt, random);
      await onRetry({ error, attempt, maxAttempts, delayMs });
      await sleepFn(delayMs);
    }
  }

  throw new Error('migration retry loop exited unexpectedly');
}

async function executeMigrationSql({
  pool,
  sql,
  file,
  logger,
  maxAttempts = DEFAULT_MAX_ATTEMPTS,
  sleepFn = sleep,
  random = Math.random,
}) {
  // Keep the preamble and file in the same protocol query as defense-in-depth.
  // Owner DDL uses the direct endpoint (config.dbOwner); a separate session-level
  // SET would still be needlessly fragile if an operator misconfigured a pooler.
  const sqlWithPreamble = `${MIGRATION_SEARCH_PATH_SQL};\n${sql}`;

  return runWithTransientRetry(async () => {
    const client = await pool.connect();
    let destroyClient = false;
    try {
      // Do not depend on a role/database default. Extension objects (pg_trgm,
      // btree_gin, etc.) live in `anvatrix` on existing production databases.
      await client.query(sqlWithPreamble);
    } catch (error) {
      // Files may contain an explicit BEGIN. Normalize an aborted session before
      // returning it to the pool or starting the next whole-file attempt.
      try {
        await client.query('ROLLBACK');
      } catch {
        // Never return a broken or still-aborted physical connection to pg.Pool.
        destroyClient = true;
      }
      throw error;
    } finally {
      client.release(destroyClient);
    }
  }, {
    maxAttempts,
    sleepFn,
    random,
    onRetry: ({ error, attempt, maxAttempts: attempts, delayMs }) => {
      logger.warn({
        file,
        code: error.code,
        err: error.message,
        detail: error.detail,
        hint: error.hint,
        table: error.table,
        constraint: error.constraint,
        attempt,
        maxAttempts: attempts,
        retryInMs: delayMs,
      }, '[migration] transient PostgreSQL failure; retrying whole SQL file');
    },
  });
}

module.exports = {
  BASE_RETRY_DELAY_MS,
  DEFAULT_MAX_ATTEMPTS,
  MAX_RETRY_DELAY_MS,
  MIGRATION_SEARCH_PATH_SQL,
  RETRYABLE_POSTGRES_CODES,
  executeMigrationSql,
  isRetryablePostgresError,
  retryDelayMs,
  runWithTransientRetry,
};
