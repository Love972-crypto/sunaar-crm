'use strict';
// Day 181 — admin CRUD for a tenant's SAML SSO config (tenant_sso_config). Admin-only, RLS on req.db.
// Read returns the config + the SP URLs the admin pastes into their IdP (Google/Okta/Azure).
const crypto = require('crypto');
const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { SAFE_JIT_ROLES } = require('../services/ssoProvision');

const router = express.Router();
const adminOnly = [authRequired, tenantContext, requireRole('super_admin', 'admin')];

function shape(r) {
  if (!r) return null;
  return {
    enabled: r.enabled,
    idp_entity_id: r.idp_entity_id,
    idp_sso_url: r.idp_sso_url,
    idp_x509_cert: r.idp_x509_cert,
    default_role: r.default_role,
    jit_create: r.jit_create,
    allowed_domains: r.allowed_domains || [],
    attr_email: r.attr_email,
    attr_name: r.attr_name,
  };
}

router.get('/', ...adminOnly, async (req, res, next) => {
  try {
    const cur = await req.db.query(`SELECT * FROM anvatrix.tenant_sso_config WHERE tenant_id = $1`, [req.auth.tenantId]);
    const t = await req.db.query(`SELECT slug FROM anvatrix.tenants WHERE id = $1`, [req.auth.tenantId]);
    const slug = t.rows[0] && t.rows[0].slug;
    const base = `${req.protocol}://${req.get('host')}`;
    return res.json({
      config: shape(cur.rows[0]),
      sp: slug
        ? {
            login_url: `${base}/auth/sso/${slug}/login`,
            acs_url: `${base}/auth/sso/${slug}/acs`,
            metadata_url: `${base}/auth/sso/${slug}/metadata`,
            entity_id: `${base}/auth/sso/${slug}/metadata`,
          }
        : null,
      roles: [...SAFE_JIT_ROLES],
    });
  } catch (e) {
    return next(e);
  }
});

const putSchema = z
  .object({
    enabled: z.boolean().optional(),
    idp_entity_id: z.string().trim().max(500).nullish(),
    idp_sso_url: z.string().trim().url().max(1000).nullish(),
    idp_x509_cert: z.string().trim().max(20000).nullish(),
    default_role: z.enum(['manager', 'user']).optional(),
    jit_create: z.boolean().optional(),
    allowed_domains: z.array(z.string().trim().toLowerCase().max(253)).max(50).optional(),
    attr_email: z.string().trim().max(200).nullish(),
    attr_name: z.string().trim().max(200).nullish(),
  })
  .strict();

router.put('/', ...adminOnly, async (req, res, next) => {
  const p = putSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  const d = p.data;
  try {
    const cur = (await req.db.query(`SELECT * FROM anvatrix.tenant_sso_config WHERE tenant_id = $1`, [req.auth.tenantId]))
      .rows[0] || {};
    const merged = {
      enabled: d.enabled ?? cur.enabled ?? false,
      idp_entity_id: d.idp_entity_id !== undefined ? d.idp_entity_id : cur.idp_entity_id ?? null,
      idp_sso_url: d.idp_sso_url !== undefined ? d.idp_sso_url : cur.idp_sso_url ?? null,
      idp_x509_cert: d.idp_x509_cert !== undefined ? d.idp_x509_cert : cur.idp_x509_cert ?? null,
      default_role: d.default_role ?? cur.default_role ?? 'user',
      jit_create: d.jit_create ?? cur.jit_create ?? true,
      allowed_domains: d.allowed_domains ?? cur.allowed_domains ?? [],
      attr_email: d.attr_email !== undefined ? d.attr_email : cur.attr_email ?? null,
      attr_name: d.attr_name !== undefined ? d.attr_name : cur.attr_name ?? null,
    };
    // Validate the cert SHAPE at save time (else every login later fails with an opaque error and no
    // admin-side signal). Normalise a bare base64 body to PEM so both paste styles work; store the PEM.
    if (merged.idp_x509_cert) {
      const pem = /-----BEGIN/.test(merged.idp_x509_cert)
        ? merged.idp_x509_cert
        : `-----BEGIN CERTIFICATE-----\n${merged.idp_x509_cert.trim()}\n-----END CERTIFICATE-----`;
      try {
        // eslint-disable-next-line no-new
        new crypto.X509Certificate(pem);
        merged.idp_x509_cert = pem;
      } catch {
        return res.status(400).json({ error: 'invalid_cert' });
      }
    }
    // Can't ENABLE SSO without the three essentials, or the login/acs will just 404 confusingly.
    if (merged.enabled && !(merged.idp_sso_url && merged.idp_x509_cert && merged.idp_entity_id)) {
      return res.status(400).json({ error: 'incomplete_config' });
    }
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.tenant_sso_config
         (tenant_id, enabled, idp_entity_id, idp_sso_url, idp_x509_cert, default_role, jit_create,
          allowed_domains, attr_email, attr_name, created_by, updated_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, now())
       ON CONFLICT (tenant_id) DO UPDATE SET
         enabled = EXCLUDED.enabled, idp_entity_id = EXCLUDED.idp_entity_id, idp_sso_url = EXCLUDED.idp_sso_url,
         idp_x509_cert = EXCLUDED.idp_x509_cert, default_role = EXCLUDED.default_role,
         jit_create = EXCLUDED.jit_create, allowed_domains = EXCLUDED.allowed_domains,
         attr_email = EXCLUDED.attr_email, attr_name = EXCLUDED.attr_name, updated_at = now()
       RETURNING *`,
      [
        req.auth.tenantId,
        merged.enabled,
        merged.idp_entity_id,
        merged.idp_sso_url,
        merged.idp_x509_cert,
        merged.default_role,
        merged.jit_create,
        merged.allowed_domains,
        merged.attr_email,
        merged.attr_name,
        req.auth.userId,
      ]
    );
    return res.json({ config: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
