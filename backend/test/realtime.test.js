'use strict';

// Unit tests for the realtime emitter's COALESCING — the scale-critical bit: a burst of same
// (tenant, resource) emits must collapse to ONE pg_notify so an import/bulk-move can't storm the
// channel. We spy on adminPool.query (no real DB round-trip needed).

const test = require('node:test');
const assert = require('node:assert');

const { adminPool } = require('../src/db');
const realtime = require('../src/services/realtime');

function spyOnNotify() {
  const calls = [];
  const orig = adminPool.query;
  adminPool.query = async (sql, params) => {
    calls.push({ sql, params });
    return { rows: [] };
  };
  return { calls, restore: () => { adminPool.query = orig; } };
}

const wait = (ms) => new Promise((r) => setTimeout(r, ms));

test('coalesces a burst of same-(tenant,resource) emits into one notify', async () => {
  const spy = spyOnNotify();
  try {
    realtime.emit('tenant-1', 'calls');
    realtime.emit('tenant-1', 'calls');
    realtime.emit('tenant-1', 'calls');
    await wait(450); // > COALESCE_MS (300)
    assert.equal(spy.calls.length, 1, 'three rapid emits → exactly one notify');
    assert.equal(spy.calls[0].params[0], realtime.CHANNEL);
    assert.deepEqual(JSON.parse(spy.calls[0].params[1]), { t: 'tenant-1', r: 'calls' });
  } finally {
    spy.restore();
  }
});

test('different resources / tenants each get their own notify', async () => {
  const spy = spyOnNotify();
  try {
    realtime.emit('tenant-2', 'calls');
    realtime.emit('tenant-2', 'customers');
    realtime.emit('tenant-3', 'calls');
    await wait(450);
    assert.equal(spy.calls.length, 3, 'three distinct keys → three notifies');
  } finally {
    spy.restore();
  }
});

test('emit ignores empty tenant or resource', async () => {
  const spy = spyOnNotify();
  try {
    realtime.emit('', 'calls');
    realtime.emit('tenant-4', '');
    await wait(450);
    assert.equal(spy.calls.length, 0, 'no notify for missing args');
  } finally {
    spy.restore();
  }
});

test('emitAfterCommit queues request emits until the transaction commit hook runs', async () => {
  const spy = spyOnNotify();
  try {
    const req = { auth: { tenantId: 'tenant-5' }, afterCommit: [] };
    realtime.emitAfterCommit(req, 'calls');
    await wait(450);
    assert.equal(spy.calls.length, 0, 'no notify before commit');
    assert.equal(req.afterCommit.length, 1, 'one post-commit hook registered');

    await req.afterCommit[0]();
    await wait(450);
    assert.equal(spy.calls.length, 1, 'notify fires after commit hook');
    assert.deepEqual(JSON.parse(spy.calls[0].params[1]), { t: 'tenant-5', r: 'calls' });
  } finally {
    spy.restore();
  }
});

test('drops a backpressured SSE socket so cursor catch-up can reconnect cleanly', () => {
  const tenantId = 'tenant-slow-sse';
  let destroyed = false;
  const conn = {
    alive: true,
    res: {
      write: () => false,
      destroy: () => { destroyed = true; },
    },
  };
  realtime.addConnection(tenantId, conn);
  try {
    realtime.__test.fanOut(tenantId, 'movement_points');
    assert.equal(conn.alive, false);
    assert.equal(destroyed, true);
    assert.equal(realtime.connectionCount(), 0);
  } finally {
    realtime.removeConnection(tenantId, conn);
  }
});
