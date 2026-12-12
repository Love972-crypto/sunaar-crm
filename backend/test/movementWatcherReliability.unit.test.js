'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const watcherTest = require('../src/jobs/movementWatcherSweeper').__test;

describe('movement watcher reliability transitions', () => {
  it('uses three one-minute control intervals as the minimum no-location threshold', () => {
    assert.equal(watcherTest.CONTROL_HEARTBEAT_INTERVAL_SECONDS, 60);
    assert.equal(watcherTest.MIN_OFFLINE_HEARTBEAT_INTERVALS, 3);
    assert.equal(watcherTest.MIN_OFFLINE_MINUTES, 3);
  });

  it('reads the last offline/resumed transition and ignores unrelated activity', async () => {
    const db = {
      async query(sql, params) {
        assert.match(sql, /action IN \('offline','resumed'\)/);
        assert.match(sql, /ORDER BY created_at DESC, id DESC/);
        assert.deepEqual(params, ['session-1']);
        return { rows: [{ action: 'offline' }] };
      },
    };
    assert.equal(await watcherTest.lastTrackingTransitionOf('session-1', db), 'offline');
  });

  it('uses a session row lock before writing a distributed transition marker', async () => {
    const statements = [];
    const db = {
      async query(sql) {
        statements.push(sql);
        if (sql.includes('FROM anvatrix.movement_sessions')) {
          return { rows: [{ is_offline: true }] };
        }
        if (sql.includes('SELECT action')) return { rows: [{ action: 'offline' }] };
        throw new Error('duplicate marker should not be inserted');
      },
    };
    const took = await watcherTest.markTrackingTransition(db, {
      sessionId: 'session-1',
      requestId: 'request-1',
      tenantId: 'tenant-1',
      action: 'offline',
      detail: null,
    });
    assert.equal(took, false);
    assert.match(statements[0], /FOR UPDATE OF s/);
    assert.equal(statements.length, 2);
  });
});
