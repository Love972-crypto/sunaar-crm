'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const channelConnections = require('../src/services/channelConnections');
const repair = require('../src/services/metaSubscriptionRepair');
const sweeper = require('../src/jobs/metaSubscriptionRepairSweeper');

describe('Meta subscription repair worker', { concurrency: false }, () => {
  it('drains a bounded batch and counts durable provider outcomes', async (t) => {
    t.mock.method(channelConnections, 'tableReady', async () => true);
    const outcomes = ['healthy', 'retry', 'stale_generation', 'empty'];
    let calls = 0;
    t.mock.method(repair, 'processOne', async () => {
      calls += 1;
      return outcomes.shift();
    });

    const processed = await sweeper.tick({ batchLimit: 10, pool: {} });
    assert.equal(processed, 2);
    assert.equal(calls, 4);
  });

  it('does no provider work before the connection storage contract is ready', async (t) => {
    t.mock.method(channelConnections, 'tableReady', async () => false);
    let calls = 0;
    t.mock.method(repair, 'processOne', async () => { calls += 1; return 'healthy'; });

    assert.equal(await sweeper.tick({ batchLimit: 5, pool: {} }), 0);
    assert.equal(calls, 0);
  });

  it('redacts credential-shaped values from worker errors', () => {
    assert.equal(
      sweeper.safeError(new Error('access_token=secret-value failed')),
      'access_token=[redacted] failed',
    );
  });
});
