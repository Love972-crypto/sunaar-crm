'use strict';
// Day 181 — Enterprise SAML 2.0 SSO (SP-initiated). Anvatrix is the SP; the tenant's IdP (Okta / Azure /
// Google) authenticates. Flow: GET /:slug/login → redirect to IdP → IdP POSTs to /:slug/acs → node-saml
// validates the assertion (signature vs the tenant's IdP cert + Issuer + audience + Conditions) → JIT
// provision (services/ssoProvision) → issue the SAME Anvatrix tokens as a password login → hand off via a
// one-time code in the URL FRAGMENT → the SPA exchanges it at /exchange. Public paths use adminPool (the
// ACS is hit by the IdP, no session). Body is parsed by the GLOBAL express.json/urlencoded in server.js.
const crypto = require('crypto');
const express = require('express');
const rateLimit = require('express-rate-limit');
const bcrypt = require('bcryptjs');
const { SAML } = require('@node-saml/node-saml');

const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const { signAccessToken } = require('../middleware/auth');
const { issueRefreshToken } = require('../services/tokens');
const { evaluateSso } = require('../services/ssoProvision');
const oneTimeCode = require('../services/oneTimeCode');

const router = express.Router();

// Strict per-IP limiter on the public un-authed SSO endpoints (mirrors auth.js's sensitiveLimiter). The
// ACS does the most attacker-controlled, CPU-heavy work in the auth surface (base64 + XML-sig verify).
const ssoLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: config.isTest ? 100000 : 30,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => req.ip,
  message: { error: 'too_many_requests' },
});

// Single-use guard: validateInResponseTo is 'never' (no cross-instance request-id cache), so we enforce
// assertion single-use ourselves by remembering each accepted SAMLResponse hash for > its max age.
const REPLAY_TTL_MS = 6 * 60 * 1000;
const _seen = new Map(); // sha256(SAMLResponse) → expiry ms
function _isReplay(samlResponse) {
  const now = Date.now();
  for (const [k, exp] of _seen) if (exp <= now) _seen.delete(k);
  const key = crypto.createHash('sha256').update(String(samlResponse || '')).digest('hex');
  if (_seen.has(key)) return true;
  _seen.set(key, now + REPLAY_TTL_MS);
  return false;
}

// KEEP IN SYNC with routes/auth.js — the token response's user shape + the columns we read back.
const USER_COLS = `id, tenant_id, branch_id, role, name, email, mobile, password_hash,
  avatar_url, emp_code, partner_type, is_crm_user, is_email_verified, is_active, token_version,
  office_sim_label, office_sim_status`;

function publicUser(u) {
  return {
    id: u.id,
    tenant_id: u.tenant_id,
    branch_id: u.branch_id,
    role: u.role,
    name: u.name,
    email: u.email,
    mobile: u.mobile,
    avatar_url: u.avatar_url || null,
    emp_code: u.emp_code,
    partner_type: u.partner_type,
    is_crm_user: u.is_crm_user,
    is_email_verified: u.is_email_verified,
    is_active: u.is_active,
    office_sim_label: u.office_sim_label ?? null,
    office_sim_status: u.office_sim_status ?? null,
  };
}

async function loadSsoBySlug(slug) {
  const { rows } = await adminPool.query(
    `SELECT t.id AS tenant_id, t.slug, s.*
       FROM anvatrix.tenants t
       JOIN anvatrix.tenant_sso_config s ON s.tenant_id = t.id
      WHERE t.slug = $1 AND t.deleted_at IS NULL`,
    [slug]
  );
  return rows[0] || null;
}

// A slug is "usable" (login/metadata reachable) only when SSO is fully configured + enabled — so an
// unknown, disabled, and unconfigured slug are all indistinguishable (no existence oracle).
function usable(cfg) {
  return !!(cfg && cfg.enabled && cfg.idp_sso_url && cfg.idp_x509_cert);
}

function baseUrl(req) {
  return `${req.protocol}://${req.get('host')}`;
}

// The Flutter web origin (where /sso/callback lives) — crm.anvatrix.org in prod.
function appOrigin() {
  return config.appWebOrigin || config.publicWebUrl || 'https://crm.anvatrix.org';
}

function buildSaml(req, cfg) {
  const acs = `${baseUrl(req)}/auth/sso/${cfg.slug}/acs`;
  const spEntityId = cfg.sp_entity_id || `${baseUrl(req)}/auth/sso/${cfg.slug}/metadata`;
  return new SAML({
    callbackUrl: acs,
    entryPoint: cfg.idp_sso_url,
    issuer: spEntityId,
    idpCert: cfg.idp_x509_cert, // the trust anchor — the assertion signature is verified against this
    idpIssuer: cfg.idp_entity_id || undefined, // bind the trusted cert to the EXPECTED <Issuer>
    audience: spEntityId, // enforce the assertion was minted FOR us
    wantAssertionsSigned: true, // reject an unsigned assertion
    wantAuthnResponseSigned: false, // most IdPs sign the assertion, not the whole response
    identifierFormat: 'urn:oasis:names:tc:SAML:1.1:nameid-format:emailAddress',
    // No cross-instance request-id cache, so InResponseTo isn't matched — single-use is enforced by the
    // app-level _isReplay() guard below. node-saml still enforces signature, Issuer, audience, Conditions.
    validateInResponseTo: 'never',
    maxAssertionAgeMs: 5 * 60 * 1000, // cap the reuse window
    acceptedClockSkewMs: 5000,
  });
}

function attrValue(profile, key, fallbacks) {
  if (!profile) return null;
  if (key && profile[key] != null) return profile[key];
  const a = profile.attributes || {};
  if (key && a[key] != null) return a[key];
  for (const f of fallbacks) if (a[f] != null) return a[f];
  return null;
}

function extractEmail(profile, cfg) {
  const v = attrValue(profile, cfg.attr_email, [
    'email',
    'emailAddress',
    'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/emailaddress',
  ]);
  return String(v || profile.nameID || profile.email || '').trim();
}

function extractName(profile, cfg) {
  const v = attrValue(profile, cfg.attr_name, [
    'displayName',
    'name',
    'cn',
    'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/name',
  ]);
  return String(v || '').trim();
}

// GET /:slug/metadata — SP metadata for the admin to configure their IdP. Gated so an unconfigured slug
// is indistinguishable from an unknown one.
router.get('/:slug/metadata', ssoLimiter, async (req, res, next) => {
  try {
    const cfg = await loadSsoBySlug(req.params.slug);
    if (!usable(cfg)) return res.status(404).type('text/plain').send('SSO not configured');
    const xml = buildSaml(req, cfg).generateServiceProviderMetadata(null, null);
    return res.type('application/xml').send(xml);
  } catch (e) {
    return next(e);
  }
});

// GET /:slug/login — SP-initiated: redirect the user to their IdP.
router.get('/:slug/login', ssoLimiter, async (req, res, next) => {
  try {
    const cfg = await loadSsoBySlug(req.params.slug);
    if (!usable(cfg)) return res.status(404).type('text/plain').send('SSO is not available for this workspace');
    const url = await buildSaml(req, cfg).getAuthorizeUrlAsync('', undefined, {});
    return res.redirect(url);
  } catch (e) {
    return next(e);
  }
});

// POST /:slug/acs — the IdP posts the SAMLResponse here.
router.post('/:slug/acs', ssoLimiter, async (req, res, next) => {
  try {
    const cfg = await loadSsoBySlug(req.params.slug);
    if (!usable(cfg)) return res.status(404).send(errHtml('SSO is not available for this workspace.'));

    let profile;
    try {
      ({ profile } = await buildSaml(req, cfg).validatePostResponseAsync(req.body || {}));
    } catch (err) {
      logger.warn({ err: err.message, slug: cfg.slug }, '[sso] assertion validation failed');
      return res.status(401).send(errHtml('We could not verify your sign-in. Please try again.'));
    }

    // Single-use: reject a replayed (already-consumed) SAMLResponse.
    if (_isReplay(req.body && req.body.SAMLResponse)) {
      return res.status(401).send(errHtml('This sign-in was already used. Please sign in again.'));
    }

    const email = extractEmail(profile, cfg).toLowerCase();
    const name = extractName(profile, cfg);

    const found = await adminPool.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE tenant_id = $1 AND lower(email) = $2`,
      [cfg.tenant_id, email]
    );
    const decision = evaluateSso(
      { defaultRole: cfg.default_role, jitCreate: cfg.jit_create, allowedDomains: cfg.allowed_domains },
      { email, name },
      found.rows[0] || null
    );
    if (!decision.ok) return res.status(403).send(errHtml(errMessage(decision.error)));

    let user = found.rows[0];
    if (decision.action === 'create') {
      // SSO users have NO password: a random, unguessable bcrypt hash satisfies the NOT NULL column and
      // can never authenticate via /auth/login. mobile is NOT NULL + UNIQUE → a synthetic placeholder.
      // is_crm_user defaults FALSE (mirrors the admin-create path; grant CRM access explicitly).
      const pw = await bcrypt.hash(crypto.randomBytes(32).toString('hex'), 10);
      const syntheticMobile = ('sso' + crypto.randomBytes(8).toString('hex')).slice(0, 20);
      const ins = await adminPool.query(
        `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user, is_email_verified)
         VALUES ($1, $2, $3, $4, $5, $6, FALSE, TRUE)
         ON CONFLICT (tenant_id, email) DO NOTHING
         RETURNING ${USER_COLS}`,
        [cfg.tenant_id, decision.role, decision.name, syntheticMobile, decision.email, pw]
      );
      user = ins.rows[0];
      if (!user) {
        // A concurrent ACS for the same new email won the race — re-read and log that user in.
        const again = await adminPool.query(
          `SELECT ${USER_COLS} FROM anvatrix.users WHERE tenant_id = $1 AND lower(email) = $2`,
          [cfg.tenant_id, decision.email]
        );
        user = again.rows[0];
      }
      if (!user) return res.status(500).send(errHtml('Could not complete sign-in. Please try again.'));
    }

    // Issue the SAME token pair as a password login, then hand off via a one-time code in the URL FRAGMENT
    // (never the query — a fragment is not sent to servers/logs or in a Referer). The SPA swaps it.
    const accessToken = signAccessToken(user);
    const refresh = await issueRefreshToken(adminPool, {
      userId: user.id,
      tenantId: user.tenant_id,
      userType: 'tenant',
      ip: req.ip || null,
      userAgent: req.headers['user-agent'] || null,
    });
    const code = oneTimeCode.mint({
      access_token: accessToken,
      refresh_token: refresh.token,
      refresh_expires_at: refresh.expiresAt,
      user: publicUser(user),
    });
    return res.redirect(`${appOrigin()}/#/sso/callback?code=${encodeURIComponent(code)}`);
  } catch (e) {
    return next(e);
  }
});

// POST /exchange — the SPA swaps the one-time code for the tokens (JSON). Public, single-use.
router.post('/exchange', ssoLimiter, (req, res) => {
  const payload = oneTimeCode.consume(String((req.body && req.body.code) || ''));
  if (!payload) return res.status(400).json({ error: 'invalid_code' });
  return res.json(payload);
});

function errMessage(code) {
  switch (code) {
    case 'domain_not_allowed':
      return 'Your email domain is not permitted for this workspace.';
    case 'not_provisioned':
      return 'No account exists for you here yet. Ask an admin to invite you first.';
    case 'user_inactive':
      return 'Your account is deactivated. Please contact your admin.';
    case 'no_email':
      return 'Your identity provider did not return an email address.';
    default:
      return 'Sign-in could not be completed.';
  }
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

function errHtml(msg) {
  return (
    '<!doctype html><meta charset="utf-8"><title>Sign-in</title>' +
    '<body style="font-family:system-ui,Segoe UI,Roboto,sans-serif;max-width:520px;margin:64px auto;padding:0 20px;color:#111827">' +
    '<h2 style="font-weight:800">Sign-in failed</h2>' +
    `<p style="color:#6B7280;line-height:1.5">${escapeHtml(msg)}</p>` +
    `<p><a href="${escapeHtml(appOrigin())}/#/login" style="color:#3D5AFE">Back to sign in</a></p></body>`
  );
}

module.exports = router;
