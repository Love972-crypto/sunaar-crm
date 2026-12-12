'use strict';

// Safe, public production smoke for the customer-facing Meta release.
//
// This script deliberately does not authenticate, create a connection, sign a
// compliance request, or send a valid webhook payload. It proves that the new
// routes and Flutter bundle are deployed, fail closed at their public boundary,
// and that native app-link files are JSON instead of the Flutter SPA fallback.
// When META_VERIFY_TOKEN is present, it also performs Meta's read-only positive
// webhook verification challenge without ever printing the token or its URL.

const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const path = require('node:path');

const DEFAULT_API_BASE = 'https://crmapi.anvatrix.org';
const DEFAULT_APP_BASE = 'https://crm.anvatrix.org';
const ANDROID_PACKAGE = 'com.anvatrix.aicrm';
const IOS_BUNDLE = 'com.anvatrix.anvatrixCrm';

const REQUIRED_BUNDLE_STRINGS = Object.freeze([
  'Connect Facebook',
  'Connect Instagram',
  'Instagram Business Login',
  'Connect an Instagram Professional account directly. A Facebook Page is not required.',
  'instagram_business_manage_messages',
  'instagram_business_manage_comments',
  'Select a Facebook Page',
  'Create a Facebook Page',
  'Instagram is not connected',
  'instagram_business_basic',
  '/app/social/instagram-connect',
  // The Dart client composes OAuth URLs from a platform prefix plus these
  // suffixes. Check the stable strings that survive release compilation.
  '/v1/social/facebook',
  '/oauth/start',
  '/oauth/complete',
  '/v1/social/instagram',
  '/v1/social/inbox',
  'fb_oauth_error',
  'ig_oauth_error',
]);

const FORBIDDEN_BUNDLE_STRINGS = Object.freeze([
  'Advanced — paste credentials',
  'Advanced - paste credentials',
  'Page access token (re-enter to update)',
  '/v1/social/facebook/connect',
  'Facebook & Instagram',
]);

function normalizedBase(value, fallback) {
  const parsed = new URL(String(value || fallback));
  assert.match(parsed.protocol, /^https?:$/, 'base URL must use http or https');
  parsed.hash = '';
  parsed.search = '';
  if (!parsed.pathname.endsWith('/')) parsed.pathname += '/';
  return parsed;
}

function childUrl(base, relativePath, query = null) {
  const relative = String(relativePath || '').replace(/^\/+/, '');
  const url = new URL(relative, base);
  if (query) {
    for (const [key, value] of Object.entries(query)) {
      if (value !== undefined && value !== null) url.searchParams.set(key, String(value));
    }
  }
  return url;
}

function contentType(response) {
  return String(response.headers.get('content-type') || '').toLowerCase();
}

function safeSnippet(value) {
  return String(value || '').replace(/\s+/g, ' ').trim().slice(0, 180);
}

async function request(label, url, {
  timeoutMs,
  method = 'GET',
  headers = {},
  body,
} = {}) {
  let response;
  try {
    response = await fetch(url, {
      method,
      headers: {
        'cache-control': 'no-cache',
        pragma: 'no-cache',
        ...headers,
      },
      body,
      cache: 'no-store',
      redirect: 'manual',
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (error) {
    throw new Error(`${label}: request failed (${error?.name || 'network_error'})`);
  }
  const text = await response.text();
  return { response, text };
}

function expectStatus(label, response, expected) {
  assert.equal(response.status, expected,
    `${label}: expected HTTP ${expected}, got ${response.status}`);
}

function expectJson(label, response, text) {
  assert.match(contentType(response), /^application\/json(?:\s*;|$)/,
    `${label}: expected application/json, got ${contentType(response) || 'missing content-type'}`);
  try {
    return JSON.parse(text);
  } catch {
    throw new Error(`${label}: response was not valid JSON`);
  }
}

async function checkHealth(ctx) {
  const label = 'API health';
  const { response, text } = await request(label, childUrl(ctx.apiBase, 'health'), ctx);
  expectStatus(label, response, 200);
  const json = expectJson(label, response, text);
  assert.equal(json.ok, true, `${label}: JSON did not report ok=true`);
  assert.equal(json.service, 'anvatrix-backend', `${label}: unexpected service identity`);
}

async function checkProtectedRoute(ctx, route, name, method = 'GET') {
  const label = `${name} protected route`;
  const { response, text } = await request(label, childUrl(ctx.apiBase, route), {
    ...ctx,
    method,
  });
  expectStatus(label, response, 401);
  const json = expectJson(label, response, text);
  assert.ok(['missing_token', 'invalid_token', 'unauthorized', 'authentication_required'].includes(json.error),
    `${label}: unexpected error envelope ${safeSnippet(text)}`);
}

async function checkWrongWebhookToken(ctx) {
  const label = 'Meta webhook wrong-token rejection';
  const wrongToken = `smoke-wrong-${crypto.randomBytes(12).toString('hex')}`;
  const { response, text } = await request(label, childUrl(ctx.apiBase, 'v1/webhooks/meta', {
    'hub.mode': 'subscribe',
    'hub.verify_token': wrongToken,
    'hub.challenge': 'safe-negative-smoke',
  }), ctx);
  expectStatus(label, response, 403);
  const json = expectJson(label, response, text);
  assert.equal(json.error, 'invalid_verify_token', `${label}: unexpected error envelope`);
}

async function checkPositiveWebhookToken(ctx) {
  const label = 'Meta webhook positive verification';
  const challenge = `anvatrix-${crypto.randomBytes(12).toString('hex')}`;
  const { response, text } = await request(label, childUrl(ctx.apiBase, 'v1/webhooks/meta', {
    'hub.mode': 'subscribe',
    'hub.verify_token': ctx.verifyToken,
    'hub.challenge': challenge,
  }), ctx);
  expectStatus(label, response, 200);
  assert.equal(text, challenge, `${label}: challenge was not echoed exactly`);
}

async function checkInvalidComplianceCallback(ctx, endpoint, name) {
  const label = `${name} invalid-signature rejection`;
  const { response, text } = await request(label, childUrl(ctx.apiBase, endpoint), {
    ...ctx,
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: 'signed_request=invalid.invalid',
  });
  expectStatus(label, response, 401);
  const json = expectJson(label, response, text);
  assert.equal(json.error, 'invalid_signed_request', `${label}: unexpected error envelope`);
}

async function checkDeletionStatus(ctx) {
  const label = 'Meta deletion invalid-code status';
  const { response, text } = await request(label, childUrl(
    ctx.apiBase,
    'v1/webhooks/meta/data-deletion/status',
    { code: `invalid-${crypto.randomBytes(8).toString('hex')}` },
  ), ctx);
  expectStatus(label, response, 404);
  const json = expectJson(label, response, text);
  assert.equal(json.error, 'not_found', `${label}: unexpected error envelope`);
  assert.match(String(response.headers.get('cache-control') || ''), /(?:^|,)\s*no-store\b/i,
    `${label}: compliance no-store header missing (generic 404 fallback suspected)`);
  assert.match(String(response.headers.get('pragma') || ''), /\bno-cache\b/i,
    `${label}: compliance no-cache header missing (generic 404 fallback suspected)`);
}

async function checkFlutterBundle(ctx) {
  const label = 'Flutter OAuth-only Meta bundle';
  const cacheBust = String(Date.now());
  const { response: indexResponse, text: indexHtml } = await request(
    label,
    childUrl(ctx.appBase, '', { meta_smoke: cacheBust }),
    ctx,
  );
  expectStatus(label, indexResponse, 200);
  assert.match(contentType(indexResponse), /^text\/html(?:\s*;|$)/,
    `${label}: app root was not HTML`);
  assert.match(indexHtml, /flutter_bootstrap\.js/i,
    `${label}: app root did not reference flutter_bootstrap.js`);

  const bootstrapUrl = childUrl(ctx.appBase, 'flutter_bootstrap.js', { meta_smoke: cacheBust });
  const { response: bootstrapResponse, text: bootstrap } = await request(label, bootstrapUrl, ctx);
  expectStatus(label, bootstrapResponse, 200);
  const mainPath = bootstrap.match(/"mainJsPath"\s*:\s*"([^"]+)"/)?.[1] || 'main.dart.js';
  assert.match(mainPath, /\.js(?:\?|$)/i,
    `${label}: deployed build does not expose a JavaScript bundle for copy verification`);
  const bundleUrl = new URL(mainPath, bootstrapUrl);
  assert.equal(bundleUrl.origin, ctx.appBase.origin,
    `${label}: main bundle unexpectedly points to another origin`);
  bundleUrl.searchParams.set('meta_smoke', cacheBust);
  const { response: bundleResponse, text: bundle } = await request(label, bundleUrl, ctx);
  expectStatus(label, bundleResponse, 200);

  for (const required of REQUIRED_BUNDLE_STRINGS) {
    assert.ok(bundle.includes(required), `${label}: missing current marker ${JSON.stringify(required)}`);
  }
  for (const forbidden of FORBIDDEN_BUNDLE_STRINGS) {
    assert.ok(!bundle.includes(forbidden), `${label}: legacy marker is still deployed ${JSON.stringify(forbidden)}`);
  }
}

function validateAssetLinks(json) {
  assert.ok(Array.isArray(json) && json.length > 0,
    'Android assetlinks: expected a non-empty JSON array');
  const entry = json.find((item) => item?.target?.package_name === ANDROID_PACKAGE);
  assert.ok(entry, `Android assetlinks: ${ANDROID_PACKAGE} entry missing`);
  assert.ok(Array.isArray(entry.relation)
      && entry.relation.includes('delegate_permission/common.handle_all_urls'),
  'Android assetlinks: handle_all_urls relation missing');
  assert.equal(entry.target.namespace, 'android_app',
    'Android assetlinks: namespace must be android_app');
  const fingerprints = entry.target.sha256_cert_fingerprints;
  assert.ok(Array.isArray(fingerprints) && fingerprints.length > 0,
    'Android assetlinks: signing fingerprint missing');
  for (const fingerprint of fingerprints) {
    assert.match(fingerprint, /^(?:[0-9A-F]{2}:){31}[0-9A-F]{2}$/i,
      'Android assetlinks: invalid SHA-256 fingerprint');
  }
}

function aasaAppIds(json) {
  const details = json?.applinks?.details;
  assert.ok(Array.isArray(details) && details.length > 0,
    'Apple association: applinks.details is missing');
  return details.flatMap((detail) => [
    ...(Array.isArray(detail?.appIDs) ? detail.appIDs : []),
    ...(typeof detail?.appID === 'string' ? [detail.appID] : []),
  ]);
}

function validateAppleAssociation(json) {
  const details = json?.applinks?.details;
  const appIds = aasaAppIds(json);
  const appId = appIds.find((value) => String(value).endsWith(`.${IOS_BUNDLE}`));
  assert.ok(appId, `Apple association: signed ${IOS_BUNDLE} app ID missing`);
  assert.ok(!/replace|placeholder|example/i.test(appId),
    'Apple association: app ID still contains a placeholder');
  assert.match(appId, /^[A-Z0-9]+\.com\.anvatrix\.anvatrixCrm$/i,
    'Apple association: app ID prefix is malformed');
  for (const path of [
    '/app/social/facebook-connect',
    '/app/social/instagram-connect',
  ]) {
    const hasOauthPath = details.some((detail) => (
      Array.isArray(detail?.components)
        && detail.components.some((component) => (
          component?.exclude !== true
            && String(component?.['/'] || '').startsWith(path)
        ))
    ));
    assert.equal(hasOauthPath, true,
      `Apple association: ${path} Meta OAuth return component is missing`);
  }
}

async function fetchAssociationJson(ctx, relativePath, name) {
  const label = `${name} association JSON`;
  const { response, text } = await request(
    label,
    childUrl(ctx.appBase, relativePath, { meta_smoke: Date.now() }),
    ctx,
  );
  expectStatus(label, response, 200);
  const json = expectJson(label, response, text);
  assert.ok(!/replace_|placeholder|flutter_bootstrap/i.test(text),
    `${label}: placeholder or Flutter SPA fallback detected`);
  return json;
}

async function checkAssetLinks(ctx) {
  validateAssetLinks(await fetchAssociationJson(
    ctx, '.well-known/assetlinks.json', 'Android assetlinks',
  ));
}

async function checkAppleWellKnown(ctx) {
  validateAppleAssociation(await fetchAssociationJson(
    ctx, '.well-known/apple-app-site-association', 'Apple well-known',
  ));
}

async function checkAppleRoot(ctx) {
  validateAppleAssociation(await fetchAssociationJson(
    ctx, 'apple-app-site-association', 'Apple root alias',
  ));
}

function safeError(error, verifyToken) {
  let message = safeSnippet(error?.message || error || 'unknown failure');
  if (verifyToken) message = message.split(String(verifyToken)).join('[redacted]');
  return message;
}

async function runSmoke({
  apiBaseUrl = DEFAULT_API_BASE,
  appBaseUrl = DEFAULT_APP_BASE,
  verifyToken = '',
  timeoutMs = 20_000,
} = {}) {
  const ctx = {
    apiBase: normalizedBase(apiBaseUrl, DEFAULT_API_BASE),
    appBase: normalizedBase(appBaseUrl, DEFAULT_APP_BASE),
    verifyToken: String(verifyToken || ''),
    timeoutMs: Math.max(1_000, Math.min(Number(timeoutMs) || 20_000, 60_000)),
  };
  const definitions = [
    ['API health', () => checkHealth(ctx)],
    ['Facebook connection route is deployed and protected',
      () => checkProtectedRoute(ctx, 'v1/social/facebook', 'Facebook connection')],
    ['Instagram status route is deployed and protected',
      () => checkProtectedRoute(ctx, 'v1/social/instagram', 'Instagram status')],
    ['Instagram OAuth start route is deployed and protected',
      () => checkProtectedRoute(ctx, 'v1/social/instagram/oauth/start', 'Instagram OAuth start', 'POST')],
    ['Instagram Business Login OAuth start route is deployed and protected',
      () => checkProtectedRoute(
        ctx,
        'v1/social/instagram/business-login/oauth/start',
        'Instagram Business Login OAuth start',
        'POST',
      )],
    ['Instagram OAuth complete route is deployed and protected',
      () => checkProtectedRoute(ctx, 'v1/social/instagram/oauth/complete', 'Instagram OAuth complete', 'POST')],
    ['Instagram retry route is deployed and protected',
      () => checkProtectedRoute(ctx, 'v1/social/instagram/retry-failed', 'Instagram retry', 'POST')],
    ['Instagram disconnect route is deployed and protected',
      () => checkProtectedRoute(ctx, 'v1/social/instagram', 'Instagram disconnect', 'DELETE')],
    ['Social Inbox route is deployed and protected',
      () => checkProtectedRoute(ctx, 'v1/social/inbox', 'Social Inbox')],
    ['Meta webhook rejects a wrong verify token', () => checkWrongWebhookToken(ctx)],
    ...(ctx.verifyToken
      ? [['Meta webhook echoes the configured positive challenge', () => checkPositiveWebhookToken(ctx)]]
      : []),
    ['Meta deauthorize callback rejects an invalid signature', () => checkInvalidComplianceCallback(
      ctx, 'v1/webhooks/meta/deauthorize', 'Meta deauthorize callback',
    )],
    ['Meta data-deletion callback rejects an invalid signature', () => checkInvalidComplianceCallback(
      ctx, 'v1/webhooks/meta/data-deletion', 'Meta data-deletion callback',
    )],
    ['Meta deletion status hides an invalid code', () => checkDeletionStatus(ctx)],
    ['Flutter bundle is the OAuth-only Meta build', () => checkFlutterBundle(ctx)],
    ['Android association is production JSON', () => checkAssetLinks(ctx)],
    ['Apple well-known association is production JSON', () => checkAppleWellKnown(ctx)],
    ['Apple root association alias is production JSON', () => checkAppleRoot(ctx)],
  ];

  const checks = [];
  for (const [name, work] of definitions) {
    try {
      // Sequential output keeps provider/public edge traffic intentionally tiny.
      // eslint-disable-next-line no-await-in-loop
      await work();
      checks.push({ name, ok: true });
    } catch (error) {
      checks.push({ name, ok: false, error: safeError(error, ctx.verifyToken) });
    }
  }
  return { ok: checks.every((check) => check.ok), checks };
}

function parseArgs(argv) {
  const values = {};
  for (const arg of argv) {
    const match = /^--(api-base|app-base|timeout-ms)=(.+)$/.exec(arg);
    if (!match) throw new Error(`unknown argument: ${arg}`);
    values[match[1]] = match[2];
  }
  return values;
}

async function main() {
  // General public checks load their ordinary base URLs from backend/.env. The
  // positive handshake is intentionally opt-in through META_SMOKE_VERIFY_TOKEN:
  // unlike the runtime token, it must never be sent merely because .env exists.
  require('dotenv').config({ path: path.resolve(__dirname, '..', '.env') });
  const args = parseArgs(process.argv.slice(2));
  const result = await runSmoke({
    apiBaseUrl: args['api-base'] || process.env.META_SMOKE_API_BASE_URL || DEFAULT_API_BASE,
    appBaseUrl: args['app-base'] || process.env.META_SMOKE_APP_BASE_URL || DEFAULT_APP_BASE,
    verifyToken: process.env.META_SMOKE_VERIFY_TOKEN || '',
    timeoutMs: args['timeout-ms'] || process.env.META_SMOKE_TIMEOUT_MS || 20_000,
  });

  console.log('\nMeta public production smoke');
  for (const check of result.checks) {
    console.log(`  ${check.ok ? '[PASS]' : '[FAIL]'} ${check.name}${check.error ? ` — ${check.error}` : ''}`);
  }
  console.log(`\n${result.ok ? 'PASS' : 'FAIL'}: ${result.checks.filter((x) => x.ok).length}/${result.checks.length} checks passed.\n`);
  if (!result.ok) process.exitCode = 1;
}

if (require.main === module) {
  main().catch((error) => {
    console.error(`Meta public smoke could not start: ${safeError(error, process.env.META_SMOKE_VERIFY_TOKEN)}`);
    process.exitCode = 1;
  });
}

module.exports = {
  ANDROID_PACKAGE,
  IOS_BUNDLE,
  REQUIRED_BUNDLE_STRINGS,
  FORBIDDEN_BUNDLE_STRINGS,
  runSmoke,
  validateAssetLinks,
  validateAppleAssociation,
};
