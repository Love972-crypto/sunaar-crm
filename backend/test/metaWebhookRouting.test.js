'use strict';

process.env.META_APP_SECRET = 'zz-meta-routing-secret-abcdef123456';
process.env.META_VERIFY_TOKEN = 'zz-meta-routing-verify-token';

const { describe, it, before, after, afterEach } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const express = require('express');

const channelConnections = require('../src/services/channelConnections');
const metaWebhooks = require('../src/routes/metaWebhooks');

const APP_SECRET = process.env.META_APP_SECRET;
const sign = (body) => crypto.createHmac('sha256', APP_SECRET).update(body).digest('hex');
const originalRoutingTableReady = channelConnections.routingTableReady;

let server;
let baseUrl;

async function post(body, signature) {
  return fetch(`${baseUrl}/v1/webhooks/meta`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'X-Hub-Signature-256': signature,
    },
    body,
  });
}

before(async () => {
  const app = express();
  app.use(express.json({ verify: (req, _res, buf) => { req.rawBody = buf; } }));
  app.use('/v1/webhooks/meta', metaWebhooks);
  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  baseUrl = `http://127.0.0.1:${server.address().port}`;
});

afterEach(() => { channelConnections.routingTableReady = originalRoutingTableReady; });
after(() => { if (server) server.close(); });

describe('Meta webhook routing readiness', { concurrency: false }, () => {
  it('checks routing storage only after the HMAC signature succeeds', async () => {
    let readinessChecks = 0;
    channelConnections.routingTableReady = async () => { readinessChecks += 1; return false; };
    const body = JSON.stringify({ object: 'page', entry: [] });

    const response = await post(body, 'sha256=deadbeefdeadbeef');

    assert.equal(response.status, 401);
    assert.equal(readinessChecks, 0);
  });

  it('returns a retryable 503 when the base routing schema is unavailable', async () => {
    channelConnections.routingTableReady = async () => false;
    const body = JSON.stringify({ object: 'page', entry: [] });

    const response = await post(body, `sha256=${sign(body)}`);

    assert.equal(response.status, 503);
    assert.equal(response.headers.get('retry-after'), '60');
    assert.deepEqual(await response.json(), { error: 'meta_routing_not_ready' });
  });

  it('returns the same retryable 503 when the readiness query fails', async () => {
    channelConnections.routingTableReady = async () => { throw new Error('database offline'); };
    const body = JSON.stringify({ object: 'instagram', entry: [] });

    const response = await post(body, `sha256=${sign(body)}`);

    assert.equal(response.status, 503);
    assert.equal(response.headers.get('retry-after'), '60');
    assert.deepEqual(await response.json(), { error: 'meta_routing_not_ready' });
  });

  it('continues to acknowledge a signed empty delivery when routing is ready', async () => {
    channelConnections.routingTableReady = async () => true;
    const body = JSON.stringify({ object: 'page', entry: [] });

    const response = await post(body, `sha256=${sign(body)}`);

    assert.equal(response.status, 200);
    assert.equal((await response.json()).ok, true);
  });
});
