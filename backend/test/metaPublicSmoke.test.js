'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');

const {
  REQUIRED_BUNDLE_STRINGS,
  runSmoke,
} = require('../scripts/smoke-meta-public');

const VERIFY_TOKEN = 'test-only-meta-verify-token';
const FINGERPRINT = Array.from({ length: 32 }, () => 'AB').join(':');
// Keep the fixture independent from REQUIRED_BUNDLE_STRINGS: a stale smoke
// marker must fail against current app source instead of manufacturing its own pass.
const CURRENT_META_SOURCE_FILES = Object.freeze([
  'core/oauth_url_cleanup_policy.dart',
  'core/router.dart',
  'pages/app/app_shell.dart',
  'pages/app/facebook_connect_page.dart',
  'services/facebook_connect_api.dart',
  'services/social_inbox_api.dart',
  'widgets/meta_connection_widgets.dart',
]);
const CURRENT_META_SOURCE = CURRENT_META_SOURCE_FILES.map((relativePath) => fs.readFileSync(
  path.resolve(__dirname, '..', '..', 'app', 'lib', relativePath),
  'utf8',
)).join('\n');
const ASSET_LINKS = [{
  relation: ['delegate_permission/common.handle_all_urls'],
  target: {
    namespace: 'android_app',
    package_name: 'com.anvatrix.aicrm',
    sha256_cert_fingerprints: [FINGERPRINT],
  },
}];
const APPLE_ASSOCIATION = {
  applinks: {
    apps: [],
    details: [{
      appIDs: ['ABCDE12345.com.anvatrix.anvatrixCrm'],
      components: [
        { '/': '/app/social/facebook-connect*' },
        { '/': '/app/social/instagram-connect*' },
      ],
    }],
  },
};

function json(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(body));
}

function createFixtureServer({
  staleInbox = false,
  staleInstagram = false,
  legacyBundle = false,
  spaAssociations = false,
  staleCompliance = false,
} = {}) {
  const bundle = [
    CURRENT_META_SOURCE,
    ...(legacyBundle ? ['Advanced — paste credentials'] : []),
  ].join('\n');
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://fixture.test');
    if (url.pathname === '/health') {
      return json(res, 200, { ok: true, service: 'anvatrix-backend' });
    }
    if (url.pathname === '/v1/social/facebook') {
      return json(res, 401, { error: 'missing_token' });
    }
    if (new Set([
      'GET /v1/social/instagram',
      'DELETE /v1/social/instagram',
      'POST /v1/social/instagram/oauth/start',
      'POST /v1/social/instagram/business-login/oauth/start',
      'POST /v1/social/instagram/oauth/complete',
      'POST /v1/social/instagram/retry-failed',
    ]).has(`${req.method} ${url.pathname}`)) {
      return json(res, staleInstagram ? 404 : 401, {
        error: staleInstagram ? 'not_found' : 'missing_token',
      });
    }
    if (url.pathname === '/v1/social/inbox') {
      return json(res, staleInbox ? 404 : 401, {
        error: staleInbox ? 'not_found' : 'missing_token',
      });
    }
    if (url.pathname === '/v1/webhooks/meta' && req.method === 'GET') {
      if (url.searchParams.get('hub.verify_token') === VERIFY_TOKEN) {
        res.writeHead(200, { 'content-type': 'text/plain; charset=utf-8' });
        return res.end(url.searchParams.get('hub.challenge'));
      }
      return json(res, 403, { error: 'invalid_verify_token' });
    }
    if (url.pathname === '/v1/webhooks/meta/deauthorize' && req.method === 'POST') {
      if (staleCompliance) return json(res, 404, { error: 'not_found' });
      return json(res, 401, { error: 'invalid_signed_request' });
    }
    if (url.pathname === '/v1/webhooks/meta/data-deletion' && req.method === 'POST') {
      if (staleCompliance) return json(res, 404, { error: 'not_found' });
      return json(res, 401, { error: 'invalid_signed_request' });
    }
    if (url.pathname === '/v1/webhooks/meta/data-deletion/status') {
      if (staleCompliance) return json(res, 404, { error: 'not_found' });
      res.setHeader('cache-control', 'no-store');
      res.setHeader('pragma', 'no-cache');
      return json(res, 404, { error: 'not_found' });
    }
    if (url.pathname === '/') {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
      return res.end('<!doctype html><script src="flutter_bootstrap.js" async></script>');
    }
    if (url.pathname === '/flutter_bootstrap.js') {
      res.writeHead(200, { 'content-type': 'application/javascript' });
      return res.end('_flutter.buildConfig={"builds":[{"mainJsPath":"main.dart.js"}]};');
    }
    if (url.pathname === '/main.dart.js') {
      res.writeHead(200, { 'content-type': 'application/javascript' });
      return res.end(bundle);
    }
    if ([
      '/.well-known/assetlinks.json',
      '/.well-known/apple-app-site-association',
      '/apple-app-site-association',
    ].includes(url.pathname)) {
      if (spaAssociations) {
        res.writeHead(200, { 'content-type': 'text/html' });
        return res.end('<html><script src="flutter_bootstrap.js"></script></html>');
      }
      return json(
        res,
        200,
        url.pathname.endsWith('assetlinks.json') ? ASSET_LINKS : APPLE_ASSOCIATION,
      );
    }
    return json(res, 404, { error: 'not_found' });
  });
  return server;
}

async function withFixture(options, work) {
  const server = createFixtureServer(options);
  server.listen(0, '127.0.0.1');
  await new Promise((resolve) => server.once('listening', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  try {
    return await work(baseUrl);
  } finally {
    await new Promise((resolve, reject) => server.close((error) => (
      error ? reject(error) : resolve()
    )));
  }
}

describe('safe public Meta production smoke', { concurrency: false }, () => {
  it('anchors every deployed-bundle marker in the current Flutter source', () => {
    for (const marker of REQUIRED_BUNDLE_STRINGS) {
      assert.ok(
        CURRENT_META_SOURCE.includes(marker),
        `bundle marker is absent from current Flutter source: ${JSON.stringify(marker)}`,
      );
    }
  });

  it('proves the deployed route, OAuth bundle, callback, verify-token, and native-link contracts', async () => {
    await withFixture({}, async (baseUrl) => {
      const result = await runSmoke({
        apiBaseUrl: baseUrl,
        appBaseUrl: baseUrl,
        verifyToken: VERIFY_TOKEN,
        timeoutMs: 5_000,
      });

      assert.equal(result.ok, true, JSON.stringify(result.checks, null, 2));
      assert.equal(result.checks.length, 18);
      assert.equal(result.checks.every((check) => check.ok), true);
    });
  });

  it('fails when the API is stale, the legacy credential UI is deployed, or links fall through to the SPA', async () => {
    await withFixture({
      staleInbox: true,
      staleInstagram: true,
      legacyBundle: true,
      spaAssociations: true,
      staleCompliance: true,
    }, async (baseUrl) => {
      const result = await runSmoke({
        apiBaseUrl: baseUrl,
        appBaseUrl: baseUrl,
        timeoutMs: 5_000,
      });

      assert.equal(result.ok, false);
      const failed = result.checks.filter((check) => !check.ok);
      assert.ok(failed.some((check) => check.name.includes('Social Inbox')));
      assert.equal(
        failed.filter((check) => check.name.includes('Instagram')).length,
        6,
      );
      assert.ok(failed.some((check) => check.name.includes('Flutter bundle')));
      assert.equal(failed.filter((check) => check.name.includes('Meta deauthor')
        || check.name.includes('Meta data-deletion')
        || check.name.includes('Meta deletion status')).length, 3);
      assert.equal(failed.filter((check) => check.name.includes('association')).length, 3);
    });
  });
});
