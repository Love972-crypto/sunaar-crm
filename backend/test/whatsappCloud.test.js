'use strict';
// ============================================================================
// §7.6 — WhatsApp Cloud API (direct) send path. Pure UNIT tests on bspClient.sendVia('cloud_api')
// with global.fetch mocked — NO database, NO migration needed, so this runs green immediately and
// proves the new Cloud API touchpoints (URL shape, Bearer auth, payload pass-through, wamid extract,
// and the unconfigured/non-2xx error contract). The settings route + end-to-end send are exercised
// against live Neon once the owner runs migrate-wa-cloud-api-creds.sql.
// ============================================================================

process.env.DB_ENCRYPTION_KEY =
  process.env.DB_ENCRYPTION_KEY ||
  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

const { describe, it, before, after, afterEach, mock } = require('node:test');
const assert = require('node:assert/strict');

const bsp = require('../src/services/bspClient');
const { config } = require('../src/config');
const { pool, adminPool } = require('../src/db');

const PAYLOAD = { messaging_product: 'whatsapp', to: '919358402382', type: 'text', text: { body: 'hi' } };

let calls = [];
function mockFetch(impl) {
  mock.method(global, 'fetch', async (url, opts) => {
    calls.push({ url: String(url), opts });
    return impl(url, opts);
  });
}

before(() => { calls = []; });
afterEach(() => { mock.restoreAll(); calls = []; });
after(async () => { await Promise.allSettled([pool.end(), adminPool.end()]); });

describe('§7.6 — Cloud API direct send (bspClient.sendVia)', () => {
  it('POSTs to graph.facebook.com/<ver>/<phone_number_id>/messages with a Bearer token', async () => {
    mockFetch(async () => new Response(JSON.stringify({ messages: [{ id: 'wamid.cloud1' }] }), { status: 200 }));
    const cfg = { cloudAccessToken: 'TKN-abc', cloudPhoneNumberId: '1216764868177908' };
    const res = await bsp.sendVia('cloud_api', cfg, PAYLOAD);

    assert.equal(calls.length, 1);
    assert.equal(calls[0].url, `https://graph.facebook.com/${config.bsp.graphApiVersion}/1216764868177908/messages`);
    assert.equal(calls[0].opts.method, 'POST');
    assert.equal(calls[0].opts.headers.authorization, 'Bearer TKN-abc');
    assert.equal(calls[0].opts.headers['content-type'], 'application/json');
    assert.deepEqual(JSON.parse(calls[0].opts.body), PAYLOAD); // payload passed through untouched
    // wamid extracted from { messages:[{id}] } (same shape as 360Dialog → httpSend handles both).
    assert.equal(res.provider, 'cloud_api');
    assert.equal(res.messageId, 'wamid.cloud1');
  });

  it('throws an unconfigured BspError when the token or phone-number-id is missing', async () => {
    mockFetch(async () => new Response('{}', { status: 200 }));
    await assert.rejects(
      () => bsp.sendVia('cloud_api', { cloudPhoneNumberId: '123' }, PAYLOAD), // no token
      (e) => e instanceof bsp.BspError && e.code === 'unconfigured' && e.provider === 'cloud_api',
    );
    await assert.rejects(
      () => bsp.sendVia('cloud_api', { cloudAccessToken: 'x' }, PAYLOAD), // no phone-number-id
      (e) => e instanceof bsp.BspError && e.code === 'unconfigured',
    );
    assert.equal(calls.length, 0, 'never hits the network when unconfigured');
  });

  it('maps a non-2xx Cloud API response to a BspError carrying the status + Meta error code', async () => {
    mockFetch(async () => new Response(JSON.stringify({ error: { code: 131030, message: 'recipient not allowed' } }), { status: 400 }));
    await assert.rejects(
      () => bsp.sendVia('cloud_api', { cloudAccessToken: 'TKN', cloudPhoneNumberId: '123' }, PAYLOAD),
      (e) => e instanceof bsp.BspError && e.provider === 'cloud_api' && e.status === 400 && e.code === 131030,
    );
  });

  it('treats a 2xx response without a wamid as a typed, untrackable-send failure', async () => {
    mockFetch(async () => new Response(JSON.stringify({ messages: [{}] }), { status: 200 }));
    await assert.rejects(
      () => bsp.sendVia(
        'cloud_api',
        { cloudAccessToken: 'TKN', cloudPhoneNumberId: '123' },
        PAYLOAD,
      ),
      (e) => e instanceof bsp.BspError
        && e.provider === 'cloud_api'
        && e.status === 200
        && e.code === 'missing_message_id',
    );
  });
});
