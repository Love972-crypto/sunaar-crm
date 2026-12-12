'use strict';

// Validates the production Android App Links and Apple Universal Links files
// against identities supplied by the release owner. It never guesses a signing
// certificate or Apple application-identifier prefix.

const assert = require('node:assert/strict');
const { isIP } = require('node:net');
const path = require('node:path');

const ANDROID_PACKAGE = 'com.anvatrix.aicrm';
const IOS_BUNDLE = 'com.anvatrix.anvatrixCrm';
const OAUTH_RETURN_PATHS = Object.freeze([
  '/app/social/facebook-connect',
  '/app/social/instagram-connect',
]);
const OAUTH_RETURN_PATH = OAUTH_RETURN_PATHS[0];

function normalizeFingerprint(value) {
  const compact = String(value || '').trim().replace(/:/g, '').toUpperCase();
  if (!/^[0-9A-F]{64}$/.test(compact)) return null;
  return compact.match(/.{2}/g).join(':');
}

function parseExpectedFingerprints(value) {
  const raw = Array.isArray(value) ? value : String(value || '').split(',');
  const normalized = raw.map(normalizeFingerprint).filter(Boolean);
  if (normalized.length === 0 || normalized.length !== raw.filter((x) => String(x).trim()).length) {
    throw new Error('META_ANDROID_SHA256_FINGERPRINTS must contain one or more valid SHA-256 fingerprints.');
  }
  return [...new Set(normalized)];
}

function normalizeBase(value) {
  const raw = String(value || '').trim();
  let parsed;
  try {
    parsed = new URL(raw);
  } catch {
    throw new Error('APP_BASE_URL must be a valid HTTPS URL.');
  }
  const hostname = parsed.hostname.toLowerCase();
  const publicHostname = isIP(hostname.replace(/^\[|\]$/g, '')) === 0
    && hostname.includes('.')
    && !hostname.endsWith('.')
    && !/(?:^|\.)(?:localhost|local|internal|test|invalid|example)$/.test(hostname);
  if (parsed.protocol !== 'https:' || !publicHostname || parsed.username || parsed.password
      || parsed.pathname !== '/' || parsed.search || parsed.hash || raw.endsWith('/')) {
    throw new Error('APP_BASE_URL must be a public HTTPS origin without a path, trailing slash, credentials, query, or fragment.');
  }
  return parsed;
}

function validateExpectedIosAppId(value) {
  const appId = String(value || '').trim();
  if (!appId || !appId.endsWith(`.${IOS_BUNDLE}`) || !/^[A-Z0-9]+\.[A-Za-z0-9.-]+$/.test(appId)) {
    throw new Error(`META_IOS_APP_ID must be the signed application identifier ending in .${IOS_BUNDLE}.`);
  }
  return appId;
}

function validateAssetLinks(json, expectedFingerprints) {
  assert.ok(Array.isArray(json) && json.length > 0,
    'Android assetlinks must be a non-empty JSON array.');
  const entry = json.find((item) => item?.target?.namespace === 'android_app'
    && item?.target?.package_name === ANDROID_PACKAGE);
  assert.ok(entry, `Android assetlinks is missing package ${ANDROID_PACKAGE}.`);
  assert.ok(Array.isArray(entry.relation)
      && entry.relation.includes('delegate_permission/common.handle_all_urls'),
  'Android assetlinks is missing delegate_permission/common.handle_all_urls.');
  const actual = new Set((entry.target.sha256_cert_fingerprints || [])
    .map(normalizeFingerprint).filter(Boolean));
  for (const expected of expectedFingerprints) {
    assert.ok(actual.has(expected),
      'Android assetlinks does not contain every owner-supplied signing fingerprint.');
  }
}

function aasaDetails(json) {
  const details = json?.applinks?.details;
  assert.ok(Array.isArray(details) && details.length > 0,
    'Apple association is missing applinks.details.');
  return details;
}

function detailAppIds(detail) {
  return [
    ...(Array.isArray(detail?.appIDs) ? detail.appIDs : []),
    ...(typeof detail?.appID === 'string' ? [detail.appID] : []),
  ];
}

function detailHasOauthPath(detail, oauthReturnPath) {
  const allowed = (value) => {
    const pathRule = String(value || '');
    return pathRule === oauthReturnPath
      || pathRule === `${oauthReturnPath}*`
      || pathRule === `${oauthReturnPath}/*`;
  };
  if (Array.isArray(detail?.components)) {
    return detail.components.some((component) => (
      component?.exclude !== true && allowed(component?.['/'])
    ));
  }
  if (Array.isArray(detail?.paths)) {
    return detail.paths.some((entry) => allowed(entry));
  }
  return false;
}

function validateAppleAssociation(json, expectedAppId) {
  const details = aasaDetails(json);
  const matching = details.filter((detail) => detailAppIds(detail).includes(expectedAppId));
  assert.ok(matching.length > 0,
    'Apple association does not contain the owner-supplied signed app ID.');
  for (const oauthReturnPath of OAUTH_RETURN_PATHS) {
    assert.ok(matching.some((detail) => detailHasOauthPath(detail, oauthReturnPath)),
      `Apple association does not allow the ${oauthReturnPath} OAuth return path.`);
  }
}

function jsonContentType(response) {
  return /^application\/json(?:\s*;|$)/i.test(String(response.headers.get('content-type') || ''));
}

async function fetchJson(fetchImpl, url, timeoutMs) {
  const response = await fetchImpl(url, {
    cache: 'no-store',
    redirect: 'manual',
    headers: { 'cache-control': 'no-cache', pragma: 'no-cache' },
    signal: AbortSignal.timeout(timeoutMs),
  });
  if (response.status !== 200) throw new Error(`expected HTTP 200, received ${response.status}.`);
  if (!jsonContentType(response)) throw new Error('expected Content-Type application/json.');
  const body = await response.text();
  try {
    return JSON.parse(body);
  } catch {
    throw new Error('response body is not valid JSON.');
  }
}

async function runAssociationChecks({
  appBaseUrl,
  androidFingerprints,
  iosAppId,
  timeoutMs = 20_000,
  fetchImpl = fetch,
} = {}) {
  const base = normalizeBase(appBaseUrl);
  const expectedFingerprints = parseExpectedFingerprints(androidFingerprints);
  const expectedAppId = validateExpectedIosAppId(iosAppId);
  const definitions = [
    ['Android /.well-known/assetlinks.json', '/.well-known/assetlinks.json',
      (json) => validateAssetLinks(json, expectedFingerprints)],
    ['Apple /.well-known/apple-app-site-association',
      '/.well-known/apple-app-site-association',
      (json) => validateAppleAssociation(json, expectedAppId)],
    ['Apple /apple-app-site-association', '/apple-app-site-association',
      (json) => validateAppleAssociation(json, expectedAppId)],
  ];
  const checks = [];
  for (const [name, relativePath, validate] of definitions) {
    try {
      const url = new URL(relativePath, base);
      url.searchParams.set('meta_preflight', String(Date.now()));
      // Sequential requests keep public-edge traffic deliberately tiny.
      // eslint-disable-next-line no-await-in-loop
      const json = await fetchJson(fetchImpl, url, Math.max(1000, Number(timeoutMs) || 20_000));
      validate(json);
      checks.push({ name, ok: true });
    } catch (error) {
      checks.push({ name, ok: false, failure: String(error?.message || 'validation failed') });
    }
  }
  return { ok: checks.every((check) => check.ok), checks };
}

function parseArgs(argv) {
  const args = {};
  for (const arg of argv) {
    const match = /^--(app-base|android-sha256|ios-app-id|timeout-ms)=(.+)$/.exec(arg);
    if (!match) throw new Error(`unknown argument: ${arg}`);
    args[match[1]] = match[2];
  }
  return args;
}

function formatChecks(result) {
  const lines = ['Meta app-link association preflight'];
  for (const check of result.checks) {
    lines.push(`  ${check.ok ? '[PASS]' : '[FAIL]'} ${check.name}`);
    if (!check.ok) lines.push(`         ${check.failure}`);
  }
  lines.push(`${result.ok ? 'PASS' : 'FAIL'}: ${result.checks.filter((x) => x.ok).length}/${result.checks.length} checks passed.`);
  return lines.join('\n');
}

async function main() {
  require('dotenv').config({ path: path.resolve(__dirname, '..', '.env') });
  const args = parseArgs(process.argv.slice(2));
  const result = await runAssociationChecks({
    appBaseUrl: args['app-base'] || process.env.META_ASSOCIATION_APP_BASE_URL
      || process.env.APP_BASE_URL,
    androidFingerprints: args['android-sha256']
      || process.env.META_ANDROID_SHA256_FINGERPRINTS,
    iosAppId: args['ios-app-id'] || process.env.META_IOS_APP_ID,
    timeoutMs: args['timeout-ms'] || process.env.META_ASSOCIATION_TIMEOUT_MS || 20_000,
  });
  console.log(`\n${formatChecks(result)}\n`);
  if (!result.ok) process.exitCode = 1;
}

if (require.main === module) {
  main().catch((error) => {
    console.error(`Meta app-link association preflight could not start: ${error?.message || 'unknown failure'}`);
    process.exitCode = 1;
  });
}

module.exports = {
  ANDROID_PACKAGE,
  IOS_BUNDLE,
  OAUTH_RETURN_PATH,
  OAUTH_RETURN_PATHS,
  formatChecks,
  normalizeFingerprint,
  normalizeBase,
  parseExpectedFingerprints,
  runAssociationChecks,
  validateAppleAssociation,
  validateAssetLinks,
  validateExpectedIosAppId,
};
