'use strict';
// ============================================================================
// Platform audit trail (§7.18.5 · first wired on Day 202) — every cross-tenant read/
// action a platform-staff token performs MUST land in anvatrix.platform_audit_log.
// The table has existed since Day 1 with ZERO writers (flagged by the DPDP audit);
// the Day-202 platform usage endpoint is its first caller.
//
// Contract: WRITE-THEN-SERVE, FAIL-CLOSED. The route awaits writeAudit() BEFORE
// returning data; if the audit INSERT fails the route 500s — an unaudited
// cross-tenant read must not happen. (This also makes test assertions on the audit
// row deterministic — no finish-hook race.)
// ============================================================================
const { adminPool } = require('../db');

/**
 * Insert one audit row for the CURRENT platform request. Throws on failure — the
 * caller decides (the Day-202 stance: let it bubble → the route 500s, fail-closed).
 *
 * @param {object} req    the Express request (req.platform from platformAuthRequired)
 * @param {object} o
 * @param {string} o.action              e.g. 'tenant_usage_report'
 * @param {string=} o.targetTenantId     specific tenant, or null for a fleet-wide read
 * @param {string=} o.targetResourceType e.g. 'tenant'
 * @param {string=} o.targetResourceId
 * @param {object=} o.payload            sanitized — NEVER passwords/tokens
 * @param {number=} o.responseStatus     intended status (route serves right after)
 */
async function writeAudit(req, {
  action,
  targetTenantId = null,
  targetResourceType = null,
  targetResourceId = null,
  payload = null,
  responseStatus = 200,
}) {
  if (!req || !req.platform || !req.platform.userId || !req.platform.jti) {
    throw new Error('platform audit requires req.platform (platformAuthRequired first)');
  }
  await adminPool.query(
    `INSERT INTO anvatrix.platform_audit_log
       (platform_user_id, action, target_tenant_id, target_resource_type, target_resource_id,
        jwt_jti, request_method, request_path, request_payload, response_status, ip_address)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9::jsonb, $10, $11)`,
    [
      req.platform.userId,
      action,
      targetTenantId,
      targetResourceType,
      targetResourceId,
      req.platform.jti,
      req.method,
      req.originalUrl ? String(req.originalUrl).split('?')[0] : req.path || null,
      payload == null ? null : JSON.stringify(payload),
      responseStatus,
      req.ip,
    ]
  );
}

module.exports = { writeAudit };
