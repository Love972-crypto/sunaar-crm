'use strict';
// Day 186 — white-label config (Enterprise-gated): brand accent color, tenant logo, and a concierge
// custom-domain (CNAME) verification flow. Admin-only. Stored in tenants.settings.white_label (JSONB,
// no migration) via an atomic sub-key merge (can't clobber a sibling settings key). The color/logo take
// effect immediately (the app reads them at load); a custom domain needs a manual ops cutover
// (nginx server block + certbot cert + Firebase authorized domain) — this flow gets it to
// 'pending_activation'; platform staff flip it 'active' (routes/platformTenants.js) once ops is done.
const express = require('express');
const dns = require('dns').promises;
const crypto = require('crypto');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { requirePlan } = require('../middleware/requirePlan');
const whiteLabel = require('../services/whiteLabel');
const { config } = require('../config');

const router = express.Router();
const adminRead = [authRequired, tenantContext, requireRole('super_admin', 'admin')];
// WRITE is additionally Enterprise/comp-gated (white-label is a premium entitlement).
const adminWrite = [...adminRead, requirePlan('enterprise', 'comp')];

// Our own domains a tenant may NOT claim as their "custom" one.
const RESERVED = /(^|\.)anvatrix\.(org|com|in)$/i;
const HOSTNAME = /^(?=.{1,253}$)([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$/i;
const CHALLENGE_HOST = '_anvatrix-challenge';

async function currentSettings(req) {
  return (await req.db.query('SELECT settings FROM anvatrix.tenants WHERE id = $1', [req.auth.tenantId])).rows[0]?.settings || {};
}
// Merge a partial white_label patch atomically (deep-merge the sub-key so we never wipe siblings).
async function mergeWhiteLabel(req, patch) {
  await req.db.query(
    `UPDATE anvatrix.tenants
        SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{white_label}',
                                 COALESCE(settings->'white_label', '{}'::jsonb) || $2::jsonb)
      WHERE id = $1`,
    [req.auth.tenantId, JSON.stringify(patch)]
  );
  whiteLabel.invalidate();
}

// Admin read — includes the plan gate STATE (so a non-Enterprise admin sees an honest upgrade prompt,
// not a 403). The write endpoints are what enforce the entitlement.
router.get('/', ...adminRead, async (req, res, next) => {
  try {
    const cfg = await whiteLabel.getConfig(req.auth.tenantId);
    const { planFor } = require('../services/planLimits');
    const plan = await planFor(req.db, req.auth.tenantId);
    const entitled = ['enterprise', 'comp'].includes(plan.code);
    return res.json({
      config: cfg,
      plan: plan.code,
      entitled,
      // The DNS record the tenant must add to prove domain ownership (shown once a domain is entered).
      dns_challenge: cfg && cfg.custom_domain && cfg.domain_verify_token
        ? { host: `${CHALLENGE_HOST}.${cfg.custom_domain}`, type: 'TXT', value: cfg.domain_verify_token }
        : null,
    });
  } catch (e) { return next(e); }
});

const brandSchema = z.object({
  brand_color: z.string().trim().regex(/^#[0-9a-fA-F]{6}$/).nullable(),
}).strict();

// Set / clear the brand accent color.
router.put('/brand', ...adminWrite, async (req, res, next) => {
  const p = brandSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_color' });
  try {
    await mergeWhiteLabel(req, { brand_color: p.data.brand_color });
    return res.json({ ok: true, brand_color: p.data.brand_color });
  } catch (e) { return next(e); }
});

const domainSchema = z.object({ custom_domain: z.string().trim().toLowerCase().max(253) }).strict();

// Register a custom domain → mint a verification token, status 'pending'. The tenant then adds the
// TXT record + CNAMEs their host to us and calls /domain/verify.
router.post('/domain', ...adminWrite, async (req, res, next) => {
  const p = domainSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_domain' });
  const domain = p.data.custom_domain;
  if (!HOSTNAME.test(domain)) return res.status(400).json({ error: 'invalid_domain' });
  if (RESERVED.test(domain)) return res.status(400).json({ error: 'reserved_domain' });
  try {
    // Uniqueness: no other tenant may already own this domain.
    const taken = await req.db.query(
      `SELECT 1 FROM anvatrix.tenants WHERE id <> $1 AND lower(settings->'white_label'->>'custom_domain') = $2`,
      [req.auth.tenantId, domain]
    );
    if (taken.rowCount) return res.status(409).json({ error: 'domain_taken' });
    const token = 'anvatrix-verify=' + crypto.randomBytes(16).toString('hex');
    await mergeWhiteLabel(req, { custom_domain: domain, domain_status: 'pending', domain_verify_token: token });
    return res.json({ ok: true, custom_domain: domain, domain_status: 'pending', dns_challenge: { host: `${CHALLENGE_HOST}.${domain}`, type: 'TXT', value: token } });
  } catch (e) { return next(e); }
});

// Verify DNS ownership: the _anvatrix-challenge.<domain> TXT record must contain our token. On success
// → 'pending_activation' (ops must still provision nginx+cert+Firebase before it goes live).
router.post('/domain/verify', ...adminWrite, async (req, res, next) => {
  try {
    const s = whiteLabel.parseConfig(await currentSettings(req));
    if (!s.custom_domain || !s.domain_verify_token) return res.status(400).json({ error: 'no_domain_pending' });
    let records = [];
    try {
      records = (await dns.resolveTxt(`${CHALLENGE_HOST}.${s.custom_domain}`)).map((chunks) => chunks.join(''));
    } catch (_) {
      return res.status(422).json({ error: 'txt_record_not_found', hint: `Add a TXT record at ${CHALLENGE_HOST}.${s.custom_domain}` });
    }
    if (!records.some((r) => r.includes(s.domain_verify_token))) {
      return res.status(422).json({ error: 'txt_record_mismatch' });
    }
    await mergeWhiteLabel(req, { domain_status: 'pending_activation' });
    return res.json({ ok: true, domain_status: 'pending_activation' });
  } catch (e) { return next(e); }
});

// Remove the custom domain.
router.delete('/domain', ...adminWrite, async (req, res, next) => {
  try {
    await mergeWhiteLabel(req, { custom_domain: null, domain_status: 'none', domain_verify_token: null });
    return res.json({ ok: true });
  } catch (e) { return next(e); }
});

module.exports = router;
// exported for the platform activation route + tests
module.exports.__const = { RESERVED, HOSTNAME, CHALLENGE_HOST };
