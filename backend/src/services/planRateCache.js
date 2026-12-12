'use strict';
// ============================================================================
// Per-tenant rate-cap resolution + a tiny in-memory cache (Day 67 · §7.12.2).
//
// The per-tenant limiter (middleware/tenantRateLimit.js) needs the tenant's
// requests-per-minute ceiling on EVERY /v1 request. Hitting Postgres each time
// would defeat the point, so this module caches `rate_per_min` per tenant with a
// short TTL. The source of truth is the SAME join planLimits.planFor() uses —
// `tenant_subscriptions JOIN subscription_plans` on adminPool (tenant_subscriptions
// is platform-level / RLS-free, readable via the platform_all_* policy). We never
// read tenants.plan (verified-STALE: 'free' for every tenant — billing/dunning write
// tenant_subscriptions, not tenants.plan; a limiter keyed off it would throttle every
// paid tenant to 60/min = a billing-integrity bug).
//
// 🔴 Single-process safe. This in-memory Map (like express-rate-limit's MemoryStore)
// is CORRECT for the one-Node-process V1 — there are no counters to diverge. Swap the
// cache + the limiter store to rate-limit-redis + Upstash ONLY before a 2nd app instance.
//
// FAIL-OPEN throughout: getTenantRpm NEVER throws. A 0-row read or a query error
// returns HIGH_DEFAULT (the Enterprise ceiling), so a limiter-backend hiccup can never
// 429/500 a legitimate request. A missing platform_all_* policy (→ 0 rows) is logged.
// ============================================================================
const { adminPool } = require('../db');
const logger = require('../logger');

// The ceiling handed to 'comp' / no-subscription / 0-row / query-error tenants. Equal to
// the Enterprise seed (rate_per_min:5000) so an unmapped tenant is generously capped — never
// NaN (which would make express-rate-limit's max meaningless) and never the wrong-and-tight 60.
const HIGH_DEFAULT = 5000;

// Cache freshness window. A plan change (upgrade/downgrade/suspend) is reflected within
// 120s on its own; the billing webhook + dunning.applyTransition also call invalidate()
// so an upgrade lifts the cap (and a suspend drops it) within the SAME request, not 120s later.
const TTL_MS = 120 * 1000;

// tenantId → { rpm, exp } where exp is an epoch-ms expiry. Module-level so it lives for the
// process lifetime (and is shared across all requests on this single instance).
const cache = new Map();

// The effective plan's per-minute cap for a tenant. Mirrors planFor()'s active-status set so a
// past_due/suspended tenant still resolves to its paid ceiling (dunning, not rate-limiting, gates
// a lapsed account). ORDER BY created_at DESC + LIMIT 1 is belt-and-braces: tenant_subscriptions
// has UNIQUE(tenant_id) so there is at most one row, but the explicit single-row shape keeps the
// query total even if that constraint ever changes.
async function _fetchRpm(tenantId) {
  // D188 — one combined read: the plan's cap (subscription join) AND a platform-set per-tenant
  // override (tenants.settings.rate_limit_override_rpm). LEFT JOIN off `tenants` so a tenant with no
  // active subscription still yields ONE row carrying the override. NULLS LAST keeps the joined
  // (non-null-created_at) sub row ahead of the no-sub null.
  const { rows } = await adminPool.query(
    `SELECT p.limits->>'rate_per_min' AS rpm,
            t.settings->>'rate_limit_override_rpm' AS override,
            (s.tenant_id IS NOT NULL) AS has_sub
       FROM anvatrix.tenants t
       LEFT JOIN anvatrix.tenant_subscriptions s
              ON s.tenant_id = t.id AND s.status IN ('active', 'trial', 'past_due', 'suspended')
       LEFT JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
      WHERE t.id = $1
      ORDER BY s.created_at DESC NULLS LAST
      LIMIT 1`,
    [tenantId]
  );
  const row = rows[0];
  if (!row || !row.has_sub) {
    // No active subscription row. Do NOT silently fall to 60 — that could mask a missing
    // platform_all_* RLS policy on adminPool (the read would then see zero rows for EVERY tenant).
    // Surface it; resolveRpm still hands back the high ceiling (honoring an override above it).
    logger.warn({ tenantId }, 'no subscription row — rate cap defaulted');
  }
  return resolveRpm(row);
}

// PURE (DB-free, test-seam): given the joined row { rpm, override, has_sub } compute the effective
// per-minute cap = max(plan cap, override). The override RAISES the ceiling (an enterprise deal buys
// MORE headroom); it never LOWERS it — a tenant can't self-throttle and a small/stale override can't
// drop a paid tenant below its plan. All of 0 / '' / null / NaN collapse to "no override" / the
// HIGH_DEFAULT ceiling so the limiter's max() is always a positive finite number.
function resolveRpm(row) {
  const ov = row ? Number(row.override) : NaN;
  const overrideRpm = Number.isFinite(ov) && ov > 0 ? ov : 0;
  const planRpm = row && row.has_sub ? (Number(row.rpm) || HIGH_DEFAULT) : HIGH_DEFAULT;
  return Math.max(planRpm, overrideRpm);
}

// Resolve a tenant's requests-per-minute ceiling, cached for TTL_MS. NEVER throws: on any
// query error it logs + returns HIGH_DEFAULT (fail-open — a DB blip must not 429 anyone).
async function getTenantRpm(tenantId) {
  if (!tenantId) return HIGH_DEFAULT;
  const now = Date.now();
  const hit = cache.get(tenantId);
  if (hit && hit.exp > now) return hit.rpm;
  let rpm;
  try {
    rpm = await _fetchRpm(tenantId);
  } catch (e) {
    logger.warn({ tenantId, err: e.message }, 'rate cap lookup failed — defaulting (fail-open)');
    rpm = HIGH_DEFAULT;
  }
  cache.set(tenantId, { rpm, exp: now + TTL_MS });
  return rpm;
}

// Drop a tenant's cached cap so the NEXT request re-reads the live plan. Called by the billing
// webhook (upgrade → instant raise) and dunning.applyTransition (downgrade/suspend → instant drop).
function invalidate(tenantId) {
  if (tenantId) cache.delete(tenantId);
}

module.exports = { getTenantRpm, invalidate, HIGH_DEFAULT, resolveRpm };
