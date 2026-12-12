// ============================================================================
// Plan-limit enforcement (§7.15 · Day 33) — gate resource creation by the tenant's
// subscription plan. A tenant at its plan's max_users / max_leads gets a clean 402
// (Payment Required) so the UI can prompt an upgrade, instead of silently
// over-creating. null limit = unlimited (Enterprise).
// ============================================================================
// Anti-TOCTOU: a transaction-scoped advisory lock per (tenant, resource) serializes
// concurrent creates inside the request's tenantContext transaction, so two parallel
// "create the 11th user" requests can't both pass the count check. The lock releases
// at COMMIT (the response 'finish'), after the INSERT has landed.

const planCache = require('./planCache');

class PlanLimitError extends Error {
  constructor(resource, limit, current) {
    super('plan_limit_reached');
    this.name = 'PlanLimitError';
    this.status = 402;
    this.resource = resource; // 'users' | 'leads'
    this.limit = limit;
    this.current = current;
  }
}

const RES_KEY = { users: 1, leads: 2 };

// The tenant's effective plan (the attached paid plan if any, else Free). Reads the
// global RLS-free subscription_plans + the tenant's own (RLS-scoped) subscription.
// Day 204 — cached per tenant via services/planCache (90s TTL + explicit invalidation
// at every subscription write; see that module's header). Under the test suite the
// cache self-bypasses, so this behaves exactly as before unless a test opts in.
async function _fetchPlan(db, tenantId) {
  const { rows } = await db.query(
    `SELECT p.code, p.limits, p.features
       FROM anvatrix.tenant_subscriptions s
       JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
      WHERE s.tenant_id = $1
        AND s.status IN ('active', 'trial', 'past_due', 'suspended')`,
    [tenantId]
  );
  if (rows[0]) {
    return { code: rows[0].code, limits: rows[0].limits || {}, features: rows[0].features || {} };
  }
  const free = await db.query(
    `SELECT code, limits, features FROM anvatrix.subscription_plans WHERE code = 'free'`
  );
  const r = free.rows[0] || {};
  return { code: 'free', limits: r.limits || {}, features: r.features || {} };
}

async function planFor(db, tenantId, opts = {}) {
  return planCache.getPlan(tenantId, () => _fetchPlan(db, tenantId), opts);
}

// Generic: throw PlanLimitError if creating [adding] more rows would exceed [max].
async function _assert(db, tenantId, { resource, max, table, liveClause, adding = 1 }) {
  if (max == null) return; // unlimited
  await db.query('SELECT pg_advisory_xact_lock(hashtext($1), $2)', [tenantId, RES_KEY[resource] || 0]);
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM anvatrix.${table} WHERE tenant_id = $1 AND ${liveClause}`,
    [tenantId]
  );
  const current = rows[0].n;
  if (current + adding > max) throw new PlanLimitError(resource, max, current);
}

async function assertUserCapacity(db, tenantId, adding = 1) {
  const { limits } = await planFor(db, tenantId);
  await _assert(db, tenantId, {
    resource: 'users',
    max: limits.max_users,
    table: 'users',
    liveClause: 'is_active = TRUE',
    adding,
  });
}

async function assertLeadCapacity(db, tenantId, adding = 1) {
  const { limits } = await planFor(db, tenantId);
  await _assert(db, tenantId, {
    resource: 'leads',
    max: limits.max_leads,
    table: 'customers',
    liveClause: 'deleted_at IS NULL',
    adding,
  });
}

function featureEnabled(plan, feature) {
  return Boolean(plan && plan.features && plan.features[feature] === true);
}

module.exports = {
  PlanLimitError,
  planFor,
  assertUserCapacity,
  assertLeadCapacity,
  featureEnabled,
};
