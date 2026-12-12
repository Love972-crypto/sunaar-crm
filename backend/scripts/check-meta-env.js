'use strict';

// Read-only Meta production environment preflight. The report intentionally
// contains only variable names and fixed diagnostic messages: secret values,
// URLs, tokens, and key material are never echoed.

const path = require('node:path');
const { isIP } = require('node:net');
const {
  FACEBOOK_OAUTH_SCOPES: REQUIRED_FACEBOOK_SCOPES,
  INSTAGRAM_OAUTH_SCOPES: REQUIRED_INSTAGRAM_SCOPES,
  INSTAGRAM_BUSINESS_OAUTH_SCOPES: REQUIRED_INSTAGRAM_BUSINESS_SCOPES,
} = require('../src/services/metaPermissions');

const REQUIRED_WORKERS = Object.freeze([
  'LEADGEN_SWEEPER_ENABLED',
  'SOCIAL_INBOX_SWEEPER_ENABLED',
  'META_WEBHOOK_SPOOL_SWEEPER_ENABLED',
  'META_SUBSCRIPTION_REPAIR_SWEEPER_ENABLED',
]);

function configured(value) {
  const normalized = String(value || '').trim();
  return normalized.length > 0 && !/(?:change\s*me|replace|placeholder)/i.test(normalized);
}

function validHttpsBase(value) {
  if (!configured(value)) return false;
  try {
    const raw = String(value).trim();
    const parsed = new URL(raw);
    const hostname = parsed.hostname.toLowerCase();
    const publicHostname = isIP(hostname.replace(/^\[|\]$/g, '')) === 0
      && hostname.includes('.')
      && !hostname.endsWith('.')
      && !/(?:^|\.)(?:localhost|local|internal|test|invalid|example)$/.test(hostname);
    return parsed.protocol === 'https:'
      && publicHostname
      && !parsed.username
      && !parsed.password
      && parsed.pathname === '/'
      && !parsed.search
      && !parsed.hash
      && !raw.endsWith('/');
  } catch {
    return false;
  }
}

function exactScopeSet(value, requiredScopes = REQUIRED_FACEBOOK_SCOPES) {
  const source = configured(value) ? String(value) : requiredScopes.join(',');
  const scopes = source.split(',').map((scope) => scope.trim()).filter(Boolean);
  const unique = new Set(scopes);
  return scopes.length === requiredScopes.length
    && unique.size === requiredScopes.length
    && requiredScopes.every((scope) => unique.has(scope));
}

function checkMetaEnvironment(env = {}) {
  const checks = [];
  const add = (name, ok, failure) => checks.push({ name, ok: Boolean(ok), failure });

  add('APP_BASE_URL uses HTTPS', validHttpsBase(env.APP_BASE_URL),
    'APP_BASE_URL must be an HTTPS origin without a path, trailing slash, credentials, query, or fragment.');
  add('API_BASE_URL uses HTTPS', validHttpsBase(env.API_BASE_URL),
    'API_BASE_URL must be an HTTPS origin without a path, trailing slash, credentials, query, or fragment.');
  add('META_APP_ID is configured', configured(env.META_APP_ID),
    'META_APP_ID is missing or still a placeholder.');
  add('META_APP_SECRET is configured', configured(env.META_APP_SECRET),
    'META_APP_SECRET is missing or still a placeholder.');
  add('META_INSTAGRAM_APP_ID is configured', configured(env.META_INSTAGRAM_APP_ID),
    'META_INSTAGRAM_APP_ID is missing or still a placeholder.');
  add('META_INSTAGRAM_APP_SECRET is configured', configured(env.META_INSTAGRAM_APP_SECRET),
    'META_INSTAGRAM_APP_SECRET is missing or still a placeholder.');
  const sharedAppId = String(env.META_APP_ID || '').trim();
  const directInstagramAppId = String(env.META_INSTAGRAM_APP_ID || '').trim();
  const sharedAppSecret = String(env.META_APP_SECRET || '').trim();
  const directInstagramAppSecret = String(env.META_INSTAGRAM_APP_SECRET || '').trim();
  add('Facebook and direct Instagram app ids are distinct',
    !configured(sharedAppId) || !configured(directInstagramAppId)
      || sharedAppId !== directInstagramAppId,
    'The retained Facebook-Login app and direct Instagram-Login app must use different app ids.');
  add('Facebook and direct Instagram app secrets are distinct',
    !configured(sharedAppSecret) || !configured(directInstagramAppSecret)
      || sharedAppSecret !== directInstagramAppSecret,
    'The retained Facebook-Login app and direct Instagram-Login app must use different app secrets.');
  add('META_VERIFY_TOKEN is configured', configured(env.META_VERIFY_TOKEN),
    'META_VERIFY_TOKEN is missing or still a placeholder.');
  const facebookConfigId = String(
    env.META_FACEBOOK_LOGIN_CONFIG_ID || env.META_LOGIN_CONFIG_ID || '',
  ).trim();
  const instagramConfigId = String(env.META_INSTAGRAM_LOGIN_CONFIG_ID || '').trim();
  const facebookConfigIdValid = configured(facebookConfigId) && /^\d+$/.test(facebookConfigId);
  const instagramConfigIdValid = configured(instagramConfigId) && /^\d+$/.test(instagramConfigId);
  add('META_FACEBOOK_LOGIN_CONFIG_ID is configured and numeric',
    facebookConfigIdValid,
    'A numeric Facebook Login for Business configuration id is required.');
  add('META_INSTAGRAM_LOGIN_CONFIG_ID is configured and numeric',
    instagramConfigIdValid,
    'A separate numeric Instagram Login for Business configuration id is required.');
  add('Facebook and Instagram Login configuration ids are distinct',
    !facebookConfigIdValid || !instagramConfigIdValid || facebookConfigId !== instagramConfigId,
    'META_FACEBOOK_LOGIN_CONFIG_ID and META_INSTAGRAM_LOGIN_CONFIG_ID must use different reviewed Login for Business configurations.');
  add('DB_ENCRYPTION_KEY is 64 hexadecimal characters',
    /^[0-9a-f]{64}$/i.test(String(env.DB_ENCRYPTION_KEY || '').trim()),
    'DB_ENCRYPTION_KEY must be exactly 32 bytes encoded as 64 hexadecimal characters.');
  add('META_FACEBOOK_OAUTH_SCOPES is the exact Facebook scope set', exactScopeSet(
    env.META_FACEBOOK_OAUTH_SCOPES,
    REQUIRED_FACEBOOK_SCOPES,
  ), 'Facebook scopes have a missing, duplicate, or unsupported permission.');
  add('META_INSTAGRAM_OAUTH_SCOPES is the exact Instagram scope set', exactScopeSet(
    env.META_INSTAGRAM_OAUTH_SCOPES,
    REQUIRED_INSTAGRAM_SCOPES,
  ), 'Instagram scopes have a missing, duplicate, or unsupported permission.');
  add('META_INSTAGRAM_BUSINESS_OAUTH_SCOPES is the exact page-less Instagram scope set', exactScopeSet(
    env.META_INSTAGRAM_BUSINESS_OAUTH_SCOPES,
    REQUIRED_INSTAGRAM_BUSINESS_SCOPES,
  ), 'Page-less Instagram scopes have a missing, duplicate, or unsupported permission.');
  add('META_PUBLIC_TRAFFIC_APPROVED is true',
    String(env.META_PUBLIC_TRAFFIC_APPROVED || '').trim().toLowerCase() === 'true',
    'Keep public traffic blocked until App Review, Live mode, and the external client smoke pass.');
  add('META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED is true',
    String(env.META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED || '').trim().toLowerCase() === 'true',
    'Keep page-less Instagram traffic blocked until its Advanced Access, Live mode, and external-account smoke pass.');

  for (const name of REQUIRED_WORKERS) {
    add(`${name} is explicitly true`, String(env[name] || '').trim().toLowerCase() === 'true',
      `${name} must be explicitly true in the production API environment.`);
  }

  return { ok: checks.every((check) => check.ok), checks };
}

function formatChecks(result) {
  const lines = ['Meta environment preflight'];
  for (const check of result.checks) {
    lines.push(`  ${check.ok ? '[PASS]' : '[FAIL]'} ${check.name}`);
    if (!check.ok) lines.push(`         ${check.failure}`);
  }
  lines.push(`${result.ok ? 'PASS' : 'FAIL'}: ${result.checks.filter((x) => x.ok).length}/${result.checks.length} checks passed.`);
  return lines.join('\n');
}

function main() {
  require('dotenv').config({ path: path.resolve(__dirname, '..', '.env') });
  const result = checkMetaEnvironment(process.env);
  console.log(`\n${formatChecks(result)}\n`);
  if (!result.ok) process.exitCode = 1;
}

if (require.main === module) main();

module.exports = {
  REQUIRED_FACEBOOK_SCOPES,
  REQUIRED_INSTAGRAM_SCOPES,
  REQUIRED_INSTAGRAM_BUSINESS_SCOPES,
  REQUIRED_WORKERS,
  checkMetaEnvironment,
  exactScopeSet,
  formatChecks,
  validHttpsBase,
};
