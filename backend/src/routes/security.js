'use strict';
// Day 183/184 — per-tenant security config: IP allowlist + session timeout. Stored in
// tenants.settings.security (JSONB, no migration). Admin-only. The IP allowlist is ENFORCED in
// tenantContext (every authenticated tenant request); the session timeout drives the refresh-token
// expiry (services/tokens.js). On save we invalidate the tenantSecurity cache so it takes effect fast.
const express = require('express');
const { z } = require('zod');

const { adminPool } = require('../db');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const tenantSecurity = require('../services/tenantSecurity');

const router = express.Router();
const adminOnly = [authRequired, tenantContext, requireRole('super_admin', 'admin')];

router.get('/config', ...adminOnly, async (req, res, next) => {
  try {
    const s = await tenantSecurity.getSecurity(req.auth.tenantId);
    return res.json({
      ip_allowlist: s.ipAllowlist,
      session_timeout_minutes: s.sessionTimeoutMinutes,
      current_ip: req.ip || null, // the UI shows "your IP" + warns before a lockout
    });
  } catch (e) {
    return next(e);
  }
});

// Day 184 — any authenticated user may read their tenant's session timeout; the client idle-logout
// watcher needs it (GET /config above is admin-only). Just the number (or null) — no allowlist / IP.
router.get('/session-policy', authRequired, async (req, res, next) => {
  try {
    return res.json({ session_timeout_minutes: await tenantSecurity.sessionTimeoutMinutes(req.auth.tenantId) });
  } catch (e) {
    return next(e);
  }
});

const putSchema = z
  .object({
    ip_allowlist: z.array(z.string()).max(100).optional(),
    session_timeout_minutes: z.number().int().min(15).max(480).nullable().optional(),
  })
  .strict();

router.put('/config', ...adminOnly, async (req, res, next) => {
  const p = putSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });

  let list;
  if (p.data.ip_allowlist !== undefined) {
    const v = tenantSecurity.validateAllowlist(p.data.ip_allowlist);
    if (!v.ok) return res.status(400).json({ error: 'invalid_ip', detail: v.bad });
    list = v.list;
    // Self-lockout guard — a non-empty allowlist MUST include the admin's CURRENT IP, or they'd lock
    // themselves (and everyone) out the moment they save. Clearing the list (empty) is always allowed.
    if (list.length > 0 && !tenantSecurity.ipAllowed(list, req.ip)) {
      return res.status(400).json({ error: 'would_lock_out_self', current_ip: req.ip || null });
    }
  }

  // Patch ONLY the security sub-keys that changed, merged ATOMICALLY in one statement (jsonb || merge).
  // A read-modify-write on adminPool could clobber a concurrent settings write (an admin saving
  // working-days, or another security tab). tenants is RLS-free, so WHERE id scopes to the caller's tenant.
  const patch = {};
  if (list !== undefined) patch.ip_allowlist = list;
  if (p.data.session_timeout_minutes !== undefined) patch.session_timeout_minutes = p.data.session_timeout_minutes;
  try {
    const { rows } = await adminPool.query(
      `UPDATE anvatrix.tenants
          SET settings = jsonb_set(
            coalesce(settings, '{}'::jsonb),
            '{security}',
            coalesce(settings -> 'security', '{}'::jsonb) || $2::jsonb
          )
        WHERE id = $1
        RETURNING settings`,
      [req.auth.tenantId, JSON.stringify(patch)]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    tenantSecurity.invalidate(req.auth.tenantId);
    const s = tenantSecurity.parseSecurity(rows[0].settings);
    return res.json({ ip_allowlist: s.ipAllowlist, session_timeout_minutes: s.sessionTimeoutMinutes });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
