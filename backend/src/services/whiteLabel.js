'use strict';
// Day 186 — white-label config + the cached VERIFIED-DOMAIN set the dynamic CORS reads on every
// browser request. Stored in tenants.settings.white_label (JSONB, no migration):
//   { brand_color: '#RRGGBB'|null, logo_url is a separate top-level column,
//     custom_domain: 'crm.acme.com'|null, domain_status: 'none'|'pending'|'active',
//     domain_verify_token: 'anvatrix-verify=...'|null }
//
// The dynamic-CORS allowlist (server.js) must resolve "is this Origin a tenant's ACTIVE custom
// domain?" on every cross-origin request → cache the small set of active domains (60s TTL, refreshed
// on any white-label mutation via invalidate()). Fail-CLOSED for CORS: on a lookup error the cache
// serves its last-good set (never widens); a brand-new active domain simply waits out the TTL.
const { adminPool } = require('../db');
const logger = require('../logger');

const CACHE_TTL_MS = 60_000;
let _domains = null; // { at, set: Set<hostname-lowercased> }

function parseConfig(settings) {
  const w = (settings && settings.white_label) || {};
  return {
    brand_color: typeof w.brand_color === 'string' ? w.brand_color : null,
    custom_domain: typeof w.custom_domain === 'string' ? w.custom_domain : null,
    domain_status: w.domain_status || 'none',
    domain_verify_token: w.domain_verify_token || null,
  };
}

// A tenant's white-label config (admin read) — direct, uncached (admin traffic is low).
async function getConfig(tenantId) {
  const { rows } = await adminPool.query('SELECT settings, logo_url FROM anvatrix.tenants WHERE id = $1', [tenantId]);
  if (!rows[0]) return null;
  return { ...parseConfig(rows[0].settings), logo_url: rows[0].logo_url || null };
}

// The set of ACTIVE custom domains, lowercased — the CORS origin function's allowlist. Cached.
async function activeDomains() {
  const now = Date.now();
  if (_domains && now - _domains.at < CACHE_TTL_MS) return _domains.set;
  try {
    const { rows } = await adminPool.query(
      `SELECT lower(settings->'white_label'->>'custom_domain') AS d
         FROM anvatrix.tenants
        WHERE settings->'white_label'->>'domain_status' = 'active'
          AND settings->'white_label'->>'custom_domain' IS NOT NULL
          AND deleted_at IS NULL`
    );
    const set = new Set(rows.map((r) => r.d).filter(Boolean));
    _domains = { at: now, set };
    return set;
  } catch (e) {
    logger.error({ err: e.message }, '[white-label] active-domain refresh failed — serving last-good (fail-closed)');
    return _domains ? _domains.set : new Set(); // never WIDEN on error
  }
}

// Is this browser Origin an active tenant custom domain? Origin is like 'https://crm.acme.com'.
async function isActiveCustomOrigin(origin) {
  if (!origin) return false;
  let host;
  try { host = new URL(origin).hostname.toLowerCase(); } catch { return false; }
  const set = await activeDomains();
  return set.has(host);
}

function invalidate() { _domains = null; }

module.exports = { parseConfig, getConfig, activeDomains, isActiveCustomOrigin, invalidate, CACHE_TTL_MS };
