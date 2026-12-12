'use strict';

// The silent sync-nudge contract: a data-ONLY FCM message. If a `notification` key ever
// sneaks in, Android renders a visible system notification for every nudge and the
// "silent" wake becomes user-facing spam — these tests are the fence.

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { buildDataMessage, sendDataToTokens } = require('../src/firebase');

describe('firebase data-only message', () => {
  it('never carries a notification key at any level', () => {
    const message = buildDataMessage({ data: { type: 'call_sync_nudge' }, ttlSeconds: 600 });
    assert.equal('notification' in message, false);
    assert.equal('notification' in (message.android || {}), false);
    assert.equal('apns' in message, false, 'no APNs alert payload — Android-only transport');
    assert.equal('webpush' in message, false);
  });

  it('is high priority with a bounded NUMERIC millisecond TTL and stringified data', () => {
    const message = buildDataMessage({ data: { type: 'call_sync_nudge', n: 7 }, ttlSeconds: 600 });
    assert.equal(message.android.priority, 'high');
    // firebase-admin validates AndroidConfig.ttl with validator.isNumber (milliseconds)
    // and formats the "Ns" wire string itself — a pre-formatted string would fail
    // validateMessage and silently kill every nudge send. This fence is load-bearing.
    assert.equal(typeof message.android.ttl, 'number');
    assert.equal(message.android.ttl, 600000);
    assert.deepEqual(message.data, { type: 'call_sync_nudge', n: '7' });
    assert.equal(buildDataMessage({ ttlSeconds: -5 }).android.ttl, 0);
    assert.equal(buildDataMessage({ ttlSeconds: 90.9 }).android.ttl, 90000);
  });

  it('short-circuits an empty token list without touching Firebase', async () => {
    assert.deepEqual(
      await sendDataToTokens({ tokens: [], data: { type: 'call_sync_nudge' } }),
      { success: 0, failure: 0, dead: [] }
    );
    assert.deepEqual(
      await sendDataToTokens({ data: { type: 'call_sync_nudge' } }),
      { success: 0, failure: 0, dead: [] }
    );
  });
});
