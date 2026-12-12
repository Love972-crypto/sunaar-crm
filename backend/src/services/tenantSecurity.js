'use strict';
// Day 183/184 — per-tenant security config: IP allowlist + session timeout. Stored in
// tenants.settings.security (JSONB) — NO migration. Read on the auth hot path (the IP gate runs in
// tenantContext on every authenticated tenant request), so it is CACHED in-process with a short TTL +
// explicit invalidation when an admin saves. Fails OPEN on a DB blip (never hard-block all traffic).
const ipaddr = require('ipaddr.js');
const { adminPool } = require('../db');
const logger = require('../logger');

const CACHE_TTL_MS = 60 * 1000;
const _cache = new Map(); // tenantId → { at, security }

const EMPTY = Object.freeze({ ipAllowlist: [], sessionTimeoutMinutes: null });

// Pull { ipAllowlist, sessionTimeoutMinutes } out of a tenants.settings JSONB blob.
function parseSecurity(settings) {
  const s = settings && typeof settings === 'object' && settings.security ? settings.security : {};
  const ipAllowlist = Array.isArray(s.ip_allowlist) ? s.ip_allowlist.filter((x) => typeof x === 'string') : [];
  const mins = Number.isFinite(s.session_timeout_minutes) ? s.session_timeout_minutes : null;
  return { ipAllowlist, sessionTimeoutMinutes: mins };
}

async function getSecurity(tenantId) {
  if (!tenantId) return EMPTY;
  const now = Date.now();
  const cached = _cache.get(tenantId);
  if (cached && now - cached.at < CACHE_TTL_MS) return cached.security;
  let security = EMPTY;
  try {
    const { rows } = await adminPool.query(`SELECT settings FROM anvatrix.tenants WHERE id = $1`, [tenantId]);
    if (rows[0]) security = parseSecurity(rows[0].settings);
  } catch (e) {
    // DB blip → fail OPEN (serve the last good value, else allow-all). Never cache a failure. LOG it: a
    // sustained outage that silently disables a tenant's allowlist is a security downgrade that must
    // leave a trace (and stale-but-non-empty is preferred over allow-all when we have a prior value).
    logger.error({ err: e.message, tenantId }, '[tenantSecurity] settings read failed — using last-good/allow-all');
    return cached ? cached.security : EMPTY;
  }
  _cache.set(tenantId, { at: now, security });
  return security;
}

function invalidate(tenantId) {
  if (tenantId) _cache.delete(tenantId);
}

// CIDR / single-IP allowlist match. Empty list = NO restriction (allow all). ipaddr.process normalises
// an IPv4-mapped IPv6 (::ffff:1.2.3.4) to v4, so a v4 client behind a v6 proxy still matches v4 rules.
function ipAllowed(allowlist, ip) {
  if (!allowlist || allowlist.length === 0) return true;
  if (!ip) return false; // a list is set but the client IP can't be resolved → deny (safe default)
  let addr;
  try {
    addr = ipaddr.process(ip);
  } catch {
    return false;
  }
  for (const entry of allowlist) {
    try {
      if (entry.includes('/')) {
        const [range, bits] = ipaddr.parseCIDR(entry);
        if (addr.kind() === range.kind() && addr.match(range, bits)) return true;
      } else {
        const single = ipaddr.process(entry);
        if (single.kind() === addr.kind() && single.toString() === addr.toString()) return true;
      }
    } catch {
      // skip a malformed stored entry rather than throwing on the hot path
    }
  }
  return false;
}

// Validate + normalise an admin-supplied allowlist (each entry a single IP or a CIDR). Returns
// { ok:true, list } or { ok:false, bad } (the offending entry, or a reason).
function validateAllowlist(entries) {
  if (!Array.isArray(entries)) return { ok: false, bad: 'not_a_list' };
  const list = [];
  for (const raw of entries) {
    const e = String(raw == null ? '' : raw).trim();
    if (!e) continue;
    try {
      if (e.includes('/')) ipaddr.parseCIDR(e);
      else ipaddr.process(e);
      list.push(e);
    } catch {
      return { ok: false, bad: e };
    }
  }
  if (list.length > 100) return { ok: false, bad: 'too_many' };
  return { ok: true, list };
}

async function sessionTimeoutMinutes(tenantId) {
  const s = await getSecurity(tenantId);
  return s.sessionTimeoutMinutes;
}

module.exports = {
  EMPTY,
  parseSecurity,
  getSecurity,
  invalidate,
  ipAllowed,
  validateAllowlist,
  sessionTimeoutMinutes,
};
