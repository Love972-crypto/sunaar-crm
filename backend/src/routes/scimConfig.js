'use strict';
// Day 182 — admin CRUD for a tenant's SCIM provisioning config (tenant_scim_config). Admin-only, RLS
// on req.db. The IdP (Azure AD / Okta) is configured with the base URL + the bearer token this route
// mints. Mirrors routes/ssoConfig.js. SECURITY: only the token's SHA-256 hash is stored; the plaintext
// is returned to the admin exactly ONCE (mint/rotate). GET never re-exposes it (only `token_hint`).
const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { SAFE_JIT_ROLES } = require('../services/ssoProvision');
const { config } = require('../config');
const scim = require('../services/scim');

const router = express.Router();
const adminOnly = [authRequired, tenantContext, requireRole('super_admin', 'admin')];

function shape(r) {
  if (!r) return { enabled: false, has_token: false, token_hint: null, default_role: 'user', default_branch_id: null };
  return {
    enabled: r.enabled,
    has_token: !!r.token_hash,
    token_hint: r.token_hint, // last 6 chars — identifies the token, is not itself a secret
    token_minted_at: r.token_minted_at,
    last_used_at: r.last_used_at,
    default_role: r.default_role,
    default_branch_id: r.default_branch_id,
  };
}

router.get('/', ...adminOnly, async (req, res, next) => {
  try {
    const cur = await req.db.query('SELECT * FROM anvatrix.tenant_scim_config WHERE tenant_id = $1', [req.auth.tenantId]);
    return res.json({
      config: shape(cur.rows[0]),
      // The two things the admin pastes into their IdP's SCIM setup. The token comes from POST /token.
      base_url: `${config.apiBaseUrl}/scim/v2`,
      roles: [...SAFE_JIT_ROLES],
    });
  } catch (e) { return next(e); }
});

const putSchema = z
  .object({
    enabled: z.boolean().optional(),
    default_role: z.enum(['manager', 'user']).optional(),
    default_branch_id: z.string().uuid().nullish(),
  })
  .strict();

router.put('/', ...adminOnly, async (req, res, next) => {
  const p = putSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  const d = p.data;
  try {
    // Can't ENABLE SCIM without a token (an enabled-but-token-less config would 401 every IdP call).
    if (d.enabled === true) {
      const has = await req.db.query('SELECT token_hash FROM anvatrix.tenant_scim_config WHERE tenant_id = $1', [req.auth.tenantId]);
      if (!has.rows[0] || !has.rows[0].token_hash) return res.status(400).json({ error: 'token_required' });
    }
    if (d.default_branch_id) {
      const b = await req.db.query('SELECT 1 FROM anvatrix.branches WHERE id = $1 AND tenant_id = $2', [d.default_branch_id, req.auth.tenantId]);
      if (!b.rows[0]) return res.status(400).json({ error: 'invalid_branch' });
    }
    const cur = (await req.db.query('SELECT * FROM anvatrix.tenant_scim_config WHERE tenant_id = $1', [req.auth.tenantId])).rows[0] || {};
    const row = (await req.db.query(
      `INSERT INTO anvatrix.tenant_scim_config (tenant_id, enabled, default_role, default_branch_id, created_by)
       VALUES ($1,$2,$3,$4,$5)
       ON CONFLICT (tenant_id) DO UPDATE
         SET enabled = $2, default_role = $3, default_branch_id = $4, updated_at = now()
       RETURNING *`,
      [
        req.auth.tenantId,
        d.enabled ?? cur.enabled ?? false,
        d.default_role ?? cur.default_role ?? 'user',
        d.default_branch_id === undefined ? (cur.default_branch_id ?? null) : d.default_branch_id,
        req.auth.userId,
      ]
    )).rows[0];
    scim.invalidate(); // enable/disable takes effect on the next IdP call, not after the cache TTL
    return res.json({ config: shape(row) });
  } catch (e) { return next(e); }
});

// Mint (or rotate) the bearer token. Returns the PLAINTEXT once — never retrievable again.
router.post('/token', ...adminOnly, async (req, res, next) => {
  try {
    const { plaintext, hash, hint } = scim.mintToken();
    const row = (await req.db.query(
      `INSERT INTO anvatrix.tenant_scim_config (tenant_id, token_hash, token_hint, token_minted_at, created_by)
       VALUES ($1,$2,$3, now(), $4)
       ON CONFLICT (tenant_id) DO UPDATE
         SET token_hash = $2, token_hint = $3, token_minted_at = now(), updated_at = now()
       RETURNING *`,
      [req.auth.tenantId, hash, hint, req.auth.userId]
    )).rows[0];
    scim.invalidate(); // the OLD token hash must stop resolving immediately
    return res.json({ token: plaintext, config: shape(row) }); // plaintext ONLY in this response
  } catch (e) { return next(e); }
});

// Revoke: null the token + disable (an IdP can no longer provision until a new token is minted).
router.delete('/token', ...adminOnly, async (req, res, next) => {
  try {
    await req.db.query(
      `UPDATE anvatrix.tenant_scim_config
          SET token_hash = NULL, token_hint = NULL, enabled = FALSE, updated_at = now()
        WHERE tenant_id = $1`,
      [req.auth.tenantId]
    );
    scim.invalidate();
    return res.json({ ok: true });
  } catch (e) { return next(e); }
});

module.exports = router;
