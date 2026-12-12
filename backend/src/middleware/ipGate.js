'use strict';
// Day 183 — standalone per-tenant IP allowlist gate.
//
// The allowlist must apply to EVERY authenticated tenant surface, but not every authenticated route goes
// through tenantContext (admin integration routes run on adminPool; the SSE stream and /auth/refresh have
// their own chains). So the check lives here and is shared: tenantContext calls isRequestIpAllowed(), and
// the ipGate middleware is added directly to the authRequired-without-tenantContext routes. Without this
// the allowlist is only a perimeter on tenant-data REST routes, not the whole tenant.
//
// Exemption: the long-lived background call-sync worker runs from agents' phones on cellular (a carrier
// IP, NOT the office network); gating it would silently break call/recording sync with no UI to surface
// the 403. Interactive routes stay gated.
const logger = require('../logger');
const tenantSecurity = require('../services/tenantSecurity');

async function isRequestIpAllowed(req) {
  const tenantId = req.auth && req.auth.tenantId;
  if (!tenantId) return true; // nothing to gate on yet
  if (req.auth.isDeviceSync || req.auth.isMovementSync) return true; // background worker on a carrier IP — exempt
  try {
    const security = await tenantSecurity.getSecurity(tenantId);
    return tenantSecurity.ipAllowed(security.ipAllowlist, req.ip);
  } catch (e) {
    // Fail OPEN for availability, but make the downgrade VISIBLE (a flaky DB must not silently disable
    // an allowlist with no trace — finding from the security bug-hunt).
    logger.error({ err: e.message, tenantId }, '[ipGate] allowlist check failed — allowing (FAIL OPEN)');
    return true;
  }
}

async function ipGate(req, res, next) {
  if (await isRequestIpAllowed(req)) return next();
  return res.status(403).json({ error: 'ip_not_allowed' });
}

module.exports = { ipGate, isRequestIpAllowed };
