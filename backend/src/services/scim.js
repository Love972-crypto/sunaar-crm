'use strict';
// Day 182 — SCIM 2.0 provisioning: bearer-token gen/hash + cached tenant resolver.
//
// SECURITY MODEL (mirrors services/tokens.js + routes/leadWebhooks.js):
//   • The bearer token is 32 random bytes, prefixed `scim_` for at-a-glance identification in IdP
//     configs and log greps. The PLAINTEXT is returned to the admin exactly once at mint/rotate;
//     only its SHA-256 hash is ever stored (tenant_scim_config.token_hash). A leaked DB can never
//     yield a usable token.
//   • resolveByToken() hashes the incoming header value and looks the hash up on adminPool (the IdP
//     has no session → no tenantContext), constant-time by construction (the hash is the index key,
//     and an unknown/disabled config returns the same null the middleware turns into a flat 401).
//   • A 60s in-process cache keyed by the token HASH keeps the IdP's frequent polling off the DB;
//     invalidate(tenantId) is called by the admin config route on any mutation so a rotate/disable
//     takes effect on the next call, not after the TTL.
const crypto = require('crypto');
const { adminPool } = require('../db');
const logger = require('../logger');

const CACHE_TTL_MS = 60_000;
const CACHE_MAX = 5000; // hard cap so a token-spraying attacker can't grow the map unboundedly
const _cache = new Map(); // token_hash -> { at, config|null }

function sha256(value) {
  return crypto.createHash('sha256').update(value).digest('hex');
}

// A fresh SCIM bearer token. Returns { plaintext, hash, hint } — the plaintext is shown ONCE.
function mintToken() {
  const plaintext = 'scim_' + crypto.randomBytes(32).toString('hex');
  return { plaintext, hash: sha256(plaintext), hint: plaintext.slice(-6) };
}

// Resolve a raw bearer token → its tenant's enabled SCIM config, or null. Cached by hash.
// `null` is cached too (negative lookups) so a bad token can't hammer the DB — but only briefly.
async function resolveByToken(rawToken) {
  if (typeof rawToken !== 'string' || rawToken.length < 16) return null;
  const hash = sha256(rawToken);
  const hit = _cache.get(hash);
  if (hit && Date.now() - hit.at < CACHE_TTL_MS) return hit.config;
  let config = null;
  try {
    const { rows } = await adminPool.query(
      `SELECT s.tenant_id, s.enabled, s.default_role, s.default_branch_id
         FROM anvatrix.tenant_scim_config s
         JOIN anvatrix.tenants t ON t.id = s.tenant_id
        WHERE s.token_hash = $1 AND s.enabled = TRUE AND t.deleted_at IS NULL
        LIMIT 1`,
      [hash]
    );
    config = rows[0] || null;
  } catch (e) {
    // Fail CLOSED on a lookup error (unlike ipGate which fails open): a SCIM write is a
    // privilege-bearing mutation, so an unresolvable token must never provision anything.
    logger.error({ err: e.message }, '[scim] token resolve failed — denying');
    return null;
  }
  if (_cache.size >= CACHE_MAX) _cache.clear();
  _cache.set(hash, { at: Date.now(), config });
  return config;
}

function invalidate() {
  // A rotate replaces the hash (old hash never resolves again) and a disable flips `enabled`;
  // clearing the whole small map is simpler + safe (next calls re-read from the DB).
  _cache.clear();
}

// Best-effort "last used" stamp — never blocks or fails a SCIM request.
function touchLastUsed(tenantId) {
  adminPool
    .query('UPDATE anvatrix.tenant_scim_config SET last_used_at = now() WHERE tenant_id = $1', [tenantId])
    .catch(() => {});
}

module.exports = { sha256, mintToken, resolveByToken, invalidate, touchLastUsed, CACHE_TTL_MS };
