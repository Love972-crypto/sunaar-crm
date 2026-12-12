'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const locks = require('../src/services/metaAdvisoryLocks');

describe('Meta advisory session-lock failure boundary', () => {
  it('marks acquisition deadlocks and releases already acquired locks', async () => {
    const calls = [];
    const client = {
      async query(sql, params) {
        const statement = String(sql);
        calls.push({ statement, key: params[0] });
        if (statement.includes('pg_try_advisory_lock') && params[0] === 'lock-b') {
          throw Object.assign(new Error('deadlock detected'), { code: '40P01' });
        }
        if (statement.includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: true }] };
        }
        if (statement.includes('pg_try_advisory_lock')) {
          return { rows: [{ locked: true }] };
        }
        return { rows: [] };
      },
    };
    let workCalls = 0;

    await assert.rejects(
      locks.withSessionLocks(client, ['lock-b', 'lock-a'], async () => {
        workCalls += 1;
      }),
      (error) => locks.isSessionLockAcquisitionDeadlock(error),
    );

    assert.equal(workCalls, 0);
    assert.deepEqual(calls.map(({ statement, key }) => [
      statement.includes('pg_advisory_unlock') ? 'unlock' : 'lock', key,
    ]), [
      ['lock', 'lock-a'],
      ['lock', 'lock-b'],
      ['unlock', 'lock-a'],
    ]);
  });

  it('does not classify a deadlock thrown after work starts as retryable', async () => {
    const client = {
      async query(sql) {
        if (String(sql).includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: true }] };
        }
        return { rows: [{ locked: true }] };
      },
    };
    const failure = Object.assign(new Error('deadlock detected'), { code: '40P01' });

    await assert.rejects(
      locks.withSessionLocks(client, ['lock-a'], async () => { throw failure; }),
      (error) => error === failure && !locks.isSessionLockAcquisitionDeadlock(error),
    );
  });

  it('does not classify transaction-lock deadlocks as session acquisition retries', async () => {
    const failure = Object.assign(new Error('deadlock detected'), { code: '40P01' });
    const client = { async query() { throw failure; } };

    await assert.rejects(
      locks.acquireTransactionLocks(client, ['lock-a']),
      (error) => error === failure && !locks.isSessionLockAcquisitionDeadlock(error),
    );
  });

  it('fails closed when the checked-out session no longer owns the lock', async () => {
    const client = {
      async query(sql) {
        if (String(sql).includes('pg_advisory_unlock')) {
          return { rows: [{ pg_advisory_unlock: false }] };
        }
        return { rows: [{ locked: true }] };
      },
    };

    await assert.rejects(
      locks.withSessionLocks(client, ['lock-a'], async () => 'done'),
      (error) => error && error.code === 'meta_advisory_unlock_not_owned',
    );
  });

  it('bounds contention without starting protected work', async () => {
    let workCalls = 0;
    const client = {
      async query() { return { rows: [{ locked: false }] }; },
    };

    await assert.rejects(
      locks.withSessionLocks(
        client,
        ['lock-a'],
        async () => { workCalls += 1; },
        { timeoutMs: 0 },
      ),
      (error) => error
        && error.code === 'meta_advisory_lock_timeout'
        && locks.isSessionLockAcquisitionRetryable(error),
    );
    assert.equal(workCalls, 0);
  });
});
