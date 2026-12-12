'use strict';

const { setTimeout: sleep } = require('node:timers/promises');
const { config } = require('../config');

// Meta connection changes combine database ownership updates with provider-side
// subscription mutations. PostgreSQL advisory locks give every PM2 worker the
// same ordering protocol while those two pieces are performed together.

function tenantKey(tenantId) {
  return `meta:tenant:${tenantId}`;
}

function userKey(metaUserRef) {
  return metaUserRef ? `meta:user:${metaUserRef}` : null;
}

function accountKey(platform, accountId) {
  return platform && accountId ? `meta:account:${platform}:${accountId}` : null;
}

function normalized(keys) {
  return [...new Set((keys || []).filter(Boolean).map(String))].sort();
}

// Keep this marker private to the module so callers cannot mistake an arbitrary
// provider/database deadlock for a lock-acquisition failure that is safe to retry.
const SESSION_LOCK_ACQUISITION_ERROR = Symbol('meta-session-lock-acquisition-error');

function markSessionLockAcquisitionError(error) {
  if (error && (typeof error === 'object' || typeof error === 'function')) {
    Object.defineProperty(error, SESSION_LOCK_ACQUISITION_ERROR, {
      configurable: true,
      value: true,
    });
  }
  return error;
}

function isSessionLockAcquisitionDeadlock(error) {
  return !!(error && error.code === '40P01' && error[SESSION_LOCK_ACQUISITION_ERROR]);
}

function isSessionLockAcquisitionRetryable(error) {
  return !!(error
    && error[SESSION_LOCK_ACQUISITION_ERROR]
    && (error.code === '40P01' || error.code === 'meta_advisory_lock_timeout'));
}

async function acquireSessionLock(client, key, {
  timeoutMs = config.meta.sessionLockTimeoutMs,
  pollMs = 50,
  now = Date.now,
  delay = sleep,
} = {}) {
  const timeout = Math.max(0, Number(timeoutMs) || 0);
  const poll = Math.max(10, Number(pollMs) || 50);
  const startedAt = now();

  while (true) {
    let result;
    try {
      // A blocking pg_advisory_lock can occupy every client forever if a stale
      // holder exists. Probe instead, keeping all waiting and the deadline in
      // this process while the direct PostgreSQL session remains checked out.
      // eslint-disable-next-line no-await-in-loop
      result = await client.query(
        'SELECT pg_try_advisory_lock(hashtextextended($1, 0)) AS locked',
        [key],
      );
    } catch (error) {
      throw markSessionLockAcquisitionError(error);
    }
    if (result.rows && result.rows[0] && result.rows[0].locked === true) return;

    const remainingMs = timeout - (now() - startedAt);
    if (remainingMs <= 0) {
      const error = new Error('Timed out waiting for a Meta advisory lock');
      error.code = 'meta_advisory_lock_timeout';
      error.timeoutMs = timeout;
      throw markSessionLockAcquisitionError(error);
    }
    // eslint-disable-next-line no-await-in-loop
    await delay(Math.min(poll, remainingMs));
  }
}

async function unlockSession(client, acquired) {
  let firstError = null;
  for (const key of [...acquired].reverse()) {
    try {
      // Advisory session locks are re-entrant, so every successful acquisition
      // must have exactly one matching unlock.
      // eslint-disable-next-line no-await-in-loop
      const result = await client.query(
        'SELECT pg_advisory_unlock(hashtextextended($1, 0))',
        [key],
      );
      if (!result.rows || !result.rows[0]
          || result.rows[0].pg_advisory_unlock !== true) {
        const error = new Error('Meta advisory lock ownership was lost before unlock');
        error.code = 'meta_advisory_unlock_not_owned';
        throw error;
      }
    } catch (error) {
      if (!firstError) firstError = error;
    }
  }
  if (firstError) throw firstError;
}

async function withSessionLocks(client, keys, work, lockOptions) {
  const acquired = [];
  try {
    for (const key of normalized(keys)) {
      // eslint-disable-next-line no-await-in-loop
      await acquireSessionLock(client, key, lockOptions);
      acquired.push(key);
    }
    return await work();
  } finally {
    await unlockSession(client, acquired);
  }
}

async function acquireTransactionLocks(client, keys) {
  for (const key of normalized(keys)) {
    // Transaction locks release automatically on COMMIT/ROLLBACK.
    // eslint-disable-next-line no-await-in-loop
    await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [key]);
  }
}

module.exports = {
  tenantKey,
  userKey,
  accountKey,
  normalized,
  markSessionLockAcquisitionError,
  isSessionLockAcquisitionDeadlock,
  isSessionLockAcquisitionRetryable,
  acquireSessionLock,
  unlockSession,
  withSessionLocks,
  acquireTransactionLocks,
};
