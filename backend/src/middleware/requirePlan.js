'use strict';
// Day 186 — plan-feature gate. The FIRST plan-gated primitive in the codebase (white-label is
// Enterprise-only). Run AFTER authRequired + tenantContext (needs req.db + req.auth.tenantId).
// 403 `plan_upgrade_required` (with the required tiers) when the tenant's effective plan isn't allowed.
//
// Mirrors requireRole's shape. Source of truth = planLimits.planFor() (tenant_subscriptions JOIN
// subscription_plans — NOT the stale tenants.plan column). Fail-CLOSED: a planFor() error denies (a
// premium feature must never dark-launch to a tenant that didn't pay for it).
const { planFor } = require('../services/planLimits');
const logger = require('../logger');

function requirePlan(...codes) {
  const allowed = new Set(codes);
  return async (req, res, next) => {
    try {
      if (!req.db || !req.auth || !req.auth.tenantId) {
        return res.status(401).json({ error: 'unauthenticated' });
      }
      const plan = await planFor(req.db, req.auth.tenantId);
      if (!allowed.has(plan.code)) {
        return res.status(403).json({ error: 'plan_upgrade_required', required_plans: [...allowed], current_plan: plan.code });
      }
      req.planCode = plan.code;
      return next();
    } catch (e) {
      logger.warn({ err: e.message }, '[requirePlan] plan lookup failed — denying (fail-closed)');
      return res.status(403).json({ error: 'plan_upgrade_required', required_plans: [...allowed] });
    }
  };
}

module.exports = { requirePlan };
