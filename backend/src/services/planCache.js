'use strict';
// ============================================================================
// Day 204 — the planFor() cache (docs/DAY204-PLAN.md). Tier-1 of the "caching layer"
// day: deliberately NOT Redis (apptask's one-liner is superseded — production is a
// load-bearing single PM2 fork; deviation note in Finalblueprint §7.12.2), and NOT a
// generic response cache (deferred to its own day — that class can leak cross-tenant
// bytes if a key misses a scope dimension; this cache stores only the tenant's own
// PLAN row, which no role/scope dimension changes).
//
// What it caches: the effective plan {code, limits, features} that planLimits.planFor()
// resolves on EVERY plan-gated request (requirePlan, user/lead caps, WA entitlement,
// wa-usage + the D202 usage endpoint). One tenant → one tiny object.
//
// Discipline (structural clone of services/planRateCache.js):
//   • module-level Map tenantId → { plan, exp }, TTL backstop (90s default — a plan
//     change is also EXPLICITLY invalidated, so the TTL only covers owner-run SQL and
//     missed writers).
//   • invalidate(tenantId) at EVERY subscription write, transport per writer type:
//       - autocommit/adminPool writers (billing webhook, dunning transition): SYNC call.
//       - tenantContext-txn writers (checkout upsert): via req.afterCommit — NEVER
//         inside the txn (a concurrent read-back would race the COMMIT and re-cache
//         the OLD plan for a full TTL).
//   • degradation ladder on a fetch error: fresh → serve STALE if present (+warn) →
//     rethrow (no entry to fall back on).
//   • isTest seam (automationRate.js convention): BYPASS the cache under the test
//     suite UNLESS the caller passes an explicit opts.ttlMs — so the ~100 live-DB
//     suites keep exact pre-cache behavior with zero edits, while planCache.test.js
//     exercises the real path deliberately.
//   • kill switch: PLAN_CACHE_ENABLED=false → pure pass-through (config.cache.enabled).
//   • stats surfaced on /health (beside the D201 `tracing` flag): hits/misses/entries.
//
// 🔴 Single-process safe (like planRateCache). The documented cross-instance upgrade
// path is LISTEN/NOTIFY-driven invalidation or Redis — ONLY before a 2nd app instance.
// ============================================================================
const { config } = require('../config');
const logger = require('../logger');

const cache = new Map(); // tenantId → { plan, exp }
const stats = { hits: 0, misses: 0, staleServes: 0 };

/**
 * Resolve a tenant's plan through the cache.
 * @param {string} tenantId
 * @param {() => Promise<object>} fetchFn  the real resolver (planLimits._fetchPlan)
 * @param {{ttlMs?: number}} opts          explicit ttlMs ALSO forces the real path under isTest
 */
async function getPlan(tenantId, fetchFn, opts = {}) {
  const explicit = opts.ttlMs !== undefined;
  if (!tenantId || !config.cache.enabled || (config.isTest && !explicit)) {
    return fetchFn();
  }
  const ttl = explicit ? opts.ttlMs : config.cache.planTtlMs;
  const now = Date.now();
  const hit = cache.get(tenantId);
  if (hit && hit.exp > now) {
    stats.hits += 1;
    return hit.plan;
  }
  stats.misses += 1;
  try {
    const plan = await fetchFn();
    cache.set(tenantId, { plan, exp: now + ttl });
    return plan;
  } catch (e) {
    if (hit) {
      // Degradation ladder: a DB blip must not 500 every plan-gated request when we
      // still hold a recently-valid answer. Served stale is logged, never silent.
      stats.staleServes += 1;
      logger.warn({ tenantId, err: e.message }, '[planCache] fetch failed — serving stale plan');
      return hit.plan;
    }
    throw e;
  }
}

// Drop a tenant's cached plan so the NEXT read re-resolves. Call at EVERY subscription
// write (see the transport rules in the header).
function invalidate(tenantId) {
  if (tenantId) cache.delete(tenantId);
}

function _resetForTest() {
  cache.clear();
  stats.hits = 0;
  stats.misses = 0;
  stats.staleServes = 0;
}

function healthStats() {
  return {
    enabled: config.cache.enabled,
    entries: cache.size,
    hits: stats.hits,
    misses: stats.misses,
    stale_serves: stats.staleServes,
  };
}

module.exports = { getPlan, invalidate, _resetForTest, healthStats };
