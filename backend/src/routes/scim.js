'use strict';
// Day 182 — SCIM 2.0 provisioning (Users-only). The tenant's IdP (Azure AD / Okta) calls these
// endpoints with a per-tenant BEARER TOKEN to auto-create / update / deactivate users.
//
// WHY its own router (not /v1): the IdP has NO user session, so tenantContext (which 401s without
// req.auth) can't be used. This router mounts at /scim/v2 BEFORE the fail-closed CORS in server.js
// (IdPs are server-to-server, no browser origin), resolves the tenant from the bearer token itself,
// and does every DB op on adminPool (the RLS-bypassing platform pool) scoped MANUALLY to the resolved
// tenantId — every query carries `AND tenant_id = $tenant`, never a bare cross-tenant read/write.
//
// SECURITY INVARIANTS:
//   • A SCIM-created user's role can NEVER be super_admin/admin (SAFE_JIT_ROLES from ssoProvision.js).
//   • Create/reactivate is seat-cap gated (assertUserCapacity) — an IdP group sync can't blow the plan.
//   • Deactivate ends sessions the SAME way routes/users.js does (token_version bump + refresh revoke).
//   • Users get a synthetic unusable bcrypt password + synthetic mobile (mirrors the SSO JIT path).
const express = require('express');
const rateLimit = require('express-rate-limit');
const bcrypt = require('bcryptjs');
const crypto = require('crypto');

const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const scim = require('../services/scim');
const { SAFE_JIT_ROLES } = require('../services/ssoProvision');
const { assertUserCapacity } = require('../services/planLimits');
const { insertEvent, notify } = require('../services/eventBus');
const { invalidatePurposeTokenRevalidation } = require('../middleware/auth');
const { revokeMobileDeviceCredentials } = require('../services/mobileReliability');

const router = express.Router();

// SCIM carries its OWN body parser (Day 202 bug-fix): the router is deliberately mounted BEFORE
// the global express.json() in server.js (pre-CORS, like the other machine-called routers), so
// without this every IdP POST/PATCH arrived with req.body undefined → a blanket 400
// "userName (email) is required". IdPs also send Content-Type application/scim+json, which the
// DEFAULT json type would reject even after the global parser — accept both explicitly.
router.use(express.json({ limit: '256kb', type: ['application/json', 'application/scim+json'] }));

// SCIM's own limiter — the /v1 tenant-plan limiter is skipped for Bearer-token (non-JWT) paths, and
// the IP floor is too coarse (Okta/Azure call from a few stable IPs). Key by the token hint so one
// tenant's IdP can't starve another's. Generous (IdPs batch-sync) but not unbounded.
// Parse the bearer token straight off the header — the limiter runs BEFORE scimAuth, so it can't
// rely on req._scimRawToken (which scimAuth sets). Keying on the token hash gives each tenant's IdP
// its own budget even when Azure/Okta egress from a shared IP range (SCIM review #2).
function bearerToken(req) {
  const m = /^Bearer\s+(.+)$/i.exec(req.headers.authorization || '');
  return m ? m[1].trim() : null;
}
const scimLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 600,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => 'scim:' + scim.sha256(bearerToken(req) || req.ip),
  handler: (req, res) => res.status(429).json(scimErr(429, 'Too many requests')),
});

// Run fn in a SINGLE adminPool transaction so a transaction-scoped advisory lock (the seat-cap gate
// inside assertUserCapacity) survives until the guarded write COMMITs. A bare adminPool.query() is
// autocommit → the lock would release before the INSERT, letting N concurrent creates blow the seat
// cap (SCIM review #1). Mirrors db.js withTenant's client lifecycle (minus the RLS set_config).
async function withAdminTxn(fn) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const r = await fn(client);
    await client.query('COMMIT');
    return r;
  } catch (e) {
    try { await client.query('ROLLBACK'); } catch { /* already dead */ }
    throw e;
  } finally {
    client.release();
  }
}

// ── SCIM error envelope (RFC 7644 §3.12) ──────────────────────────────────────────
function scimErr(status, detail, scimType) {
  return {
    schemas: ['urn:ietf:params:scim:api:messages:2.0:Error'],
    status: String(status),
    ...(scimType ? { scimType } : {}),
    detail,
  };
}

// Map a users row → a SCIM User resource (RFC 7643 §4.1). Only fields an IdP round-trips.
function toScimUser(u) {
  const [givenName, ...rest] = String(u.name || '').trim().split(/\s+/);
  return {
    schemas: ['urn:ietf:params:scim:schemas:core:2.0:User'],
    id: u.id,
    externalId: u.scim_external_id || undefined,
    userName: u.email,
    name: { formatted: u.name, givenName: givenName || u.name, familyName: rest.join(' ') || undefined },
    displayName: u.name,
    emails: [{ value: u.email, primary: true, type: 'work' }],
    active: u.is_active,
    meta: {
      resourceType: 'User',
      created: u.created_at,
      lastModified: u.updated_at || u.created_at,
      location: `${config.apiBaseUrl}/scim/v2/Users/${u.id}`,
    },
  };
}

// NOTE: anvatrix.users has NO updated_at column (verified schema.sql) — the original D182 code
// selected/SET it and 500'd on every SCIM read/update. meta.lastModified falls back to
// created_at in toScimUser; a future users.updated_at migration can restore precision.
const USER_COLS = `id, tenant_id, name, email, mobile, role, is_active, scim_external_id, scim_managed,
  created_at`;

// ── Auth: resolve the bearer token → tenant, attach req.scim ──────────────────────
async function scimAuth(req, res, next) {
  const h = req.headers.authorization || '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  const token = m ? m[1].trim() : null;
  if (!token) {
    res.set('WWW-Authenticate', 'Bearer');
    return res.status(401).json(scimErr(401, 'Missing bearer token'));
  }
  req._scimRawToken = token; // for the limiter keyGenerator (hashed there)
  const cfg = await scim.resolveByToken(token);
  if (!cfg) return res.status(401).json(scimErr(401, 'Invalid or disabled SCIM token'));
  req.scim = {
    tenantId: cfg.tenant_id,
    // The default role a created user gets, hard-clamped to the SAFE set (never admin/super_admin).
    defaultRole: SAFE_JIT_ROLES.has(cfg.default_role) ? cfg.default_role : 'user',
    defaultBranchId: cfg.default_branch_id || null,
  };
  scim.touchLastUsed(cfg.tenant_id); // best-effort, non-blocking
  return next();
}

// Best-effort audit — SCIM has no req.db/afterCommit, so insert on adminPool + fire NOTIFY directly.
async function auditScim(tenantId, eventType, user) {
  try {
    const id = await insertEvent(adminPool, {
      tenantId,
      eventType,
      entityType: 'user',
      entityId: user.id,
      actorUserId: null, // a machine token, not a person
      // No email here. entityId IS user.id and scim_external_id identifies the same person in the
      // IdP, so the address adds nothing an auditor needs — and since D-344 this payload is copied
      // into the durable tenant_audit_log, where DPDP erasure would not reach it (D-352).
      payload: { scim_external_id: user.scim_external_id || null },
      source: 'system',
    });
    if (id) notify(tenantId, id);
  } catch (e) {
    logger.warn({ err: e.message, eventType }, '[scim] audit emit failed (non-fatal)');
  }
}

// End a user's sessions on deactivate/role change — IDENTICAL to routes/users.js.
async function endSessionsInTxn(client, tenantId, userId, reason) {
  await client.query(
    'UPDATE anvatrix.users SET token_version = token_version + 1 WHERE id = $1 AND tenant_id = $2',
    [userId, tenantId]
  );
  await client.query(
    `UPDATE anvatrix.refresh_tokens SET revoked_at = now(), revoked_reason = $3
      WHERE user_id = $1 AND tenant_id = $2 AND revoked_at IS NULL`,
    [userId, tenantId, reason]
  );
  await revokeMobileDeviceCredentials(client, {
    tenantId,
    userId,
    reason,
    healthStatus: 'paused',
  });
}

// ── Discovery endpoints (RFC 7644 §4) — static, unauthenticated is allowed but we still gate ──
router.use(scimLimiter);

router.get('/ServiceProviderConfig', scimAuth, (req, res) => {
  res.json({
    schemas: ['urn:ietf:params:scim:schemas:core:2.0:ServiceProviderConfig'],
    patch: { supported: true },
    bulk: { supported: false, maxOperations: 0, maxPayloadSize: 0 },
    filter: { supported: true, maxResults: 200 },
    changePassword: { supported: false },
    sort: { supported: false },
    etag: { supported: false },
    authenticationSchemes: [
      { type: 'oauthbearertoken', name: 'OAuth Bearer Token', description: 'Per-tenant SCIM bearer token' },
    ],
  });
});

router.get('/ResourceTypes', scimAuth, (req, res) => {
  res.json({
    schemas: ['urn:ietf:params:scim:api:messages:2.0:ListResponse'],
    totalResults: 1,
    Resources: [{
      schemas: ['urn:ietf:params:scim:schemas:core:2.0:ResourceType'],
      id: 'User', name: 'User', endpoint: '/Users',
      schema: 'urn:ietf:params:scim:schemas:core:2.0:User',
    }],
  });
});

router.get('/Schemas', scimAuth, (req, res) => {
  res.json({
    schemas: ['urn:ietf:params:scim:api:messages:2.0:ListResponse'],
    totalResults: 1,
    Resources: [{ id: 'urn:ietf:params:scim:schemas:core:2.0:User', name: 'User' }],
  });
});

// ── GET /Users — list, with the ONE filter IdPs use: userName eq "x" / externalId eq "x" ──
router.get('/Users', scimAuth, async (req, res, next) => {
  try {
    const { tenantId } = req.scim;
    const startIndex = Math.max(1, parseInt(req.query.startIndex, 10) || 1);
    const count = Math.min(200, Math.max(0, parseInt(req.query.count, 10) || 100));
    const where = ['tenant_id = $1', "role <> 'super_admin'"];
    const params = [tenantId];
    // SCIM filter: `userName eq "a@b.com"` or `externalId eq "..."` (the only shapes Azure/Okta send
    // for a reconciliation lookup). Anything else → unfiltered page (safe superset).
    const f = typeof req.query.filter === 'string' ? req.query.filter : '';
    const mm = /^(userName|externalId)\s+eq\s+"([^"]*)"$/i.exec(f.trim());
    if (mm) {
      const col = mm[1].toLowerCase() === 'username' ? 'lower(email)' : 'scim_external_id';
      params.push(mm[1].toLowerCase() === 'username' ? mm[2].toLowerCase() : mm[2]);
      where.push(`${col} = $${params.length}`);
    }
    const total = (await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.users WHERE ${where.join(' AND ')}`, params
    )).rows[0].n;
    params.push(count, startIndex - 1);
    const { rows } = await adminPool.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE ${where.join(' AND ')}
        ORDER BY created_at ASC, id ASC LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params
    );
    res.json({
      schemas: ['urn:ietf:params:scim:api:messages:2.0:ListResponse'],
      totalResults: total,
      startIndex,
      itemsPerPage: rows.length,
      Resources: rows.map(toScimUser),
    });
  } catch (e) { next(e); }
});

router.get('/Users/:id', scimAuth, async (req, res, next) => {
  try {
    const { rows } = await adminPool.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE id = $1 AND tenant_id = $2 AND role <> 'super_admin'`,
      [req.params.id, req.scim.tenantId]
    );
    if (!rows[0]) return res.status(404).json(scimErr(404, 'User not found'));
    res.json(toScimUser(rows[0]));
  } catch (e) { next(e); }
});

// Pull { email, name, active, externalId } out of a SCIM User body (schema-tolerant).
function readScimBody(body) {
  const email = String(body.userName || (body.emails && body.emails[0] && body.emails[0].value) || '')
    .trim().toLowerCase();
  const name = String(
    (body.name && body.name.formatted) || body.displayName ||
    [body.name && body.name.givenName, body.name && body.name.familyName].filter(Boolean).join(' ') ||
    email.split('@')[0] || ''
  ).trim();
  const active = body.active === undefined ? true : body.active === true || body.active === 'True';
  const externalId = body.externalId != null ? String(body.externalId) : null;
  return { email, name, active, externalId };
}

// ── POST /Users — create (or return the existing on redelivery) ──
router.post('/Users', scimAuth, async (req, res, next) => {
  try {
    const { tenantId, defaultRole, defaultBranchId } = req.scim;
    const { email, name, active, externalId } = readScimBody(req.body || {});
    if (!email || !email.includes('@')) return res.status(400).json(scimErr(400, 'userName (email) is required', 'invalidValue'));

    // Idempotency (IdPs redeliver): if a user already exists by externalId OR email, return it 200/409.
    const existing = (await adminPool.query(
      `SELECT ${USER_COLS} FROM anvatrix.users
        WHERE tenant_id = $1 AND (($2::text IS NOT NULL AND scim_external_id = $2) OR lower(email) = $3)
        LIMIT 1`,
      [tenantId, externalId, email]
    )).rows[0];
    if (existing) {
      // Azure treats 409 as "already there, reconcile" — return the canonical resource.
      return res.status(409).json({ ...scimErr(409, 'User already exists', 'uniqueness'), id: existing.id });
    }

    const pw = await bcrypt.hash(crypto.randomBytes(32).toString('hex'), 10);
    const syntheticMobile = ('scim' + crypto.randomBytes(8).toString('hex')).slice(0, 20);
    // Seat cap + INSERT in ONE txn so the seat-cap advisory lock holds until the row lands (no race).
    let user;
    try {
      user = await withAdminTxn(async (client) => {
        await assertUserCapacity(client, tenantId); // 402 PlanLimitError if over → rolls back below
        const ins = await client.query(
          `INSERT INTO anvatrix.users
             (tenant_id, role, name, mobile, email, password_hash, branch_id, is_crm_user, is_email_verified,
              is_active, scim_external_id, scim_managed)
           VALUES ($1,$2,$3,$4,$5,$6,$7,FALSE,TRUE,$8,$9,TRUE)
           ON CONFLICT (tenant_id, email) DO NOTHING
           RETURNING ${USER_COLS}`,
          [tenantId, defaultRole, name, syntheticMobile, email, pw, defaultBranchId, active, externalId]
        );
        return ins.rows[0];
      });
    } catch (e) {
      if (e.status === 402) return res.status(400).json(scimErr(400, 'Seat limit reached for this plan', 'tooMany'));
      throw e;
    }
    if (!user) {
      // Lost a race with a concurrent create for the same email — re-read + return it.
      user = (await adminPool.query(
        `SELECT ${USER_COLS} FROM anvatrix.users WHERE tenant_id = $1 AND lower(email) = $2`,
        [tenantId, email]
      )).rows[0];
      if (user) return res.status(409).json({ ...scimErr(409, 'User already exists', 'uniqueness'), id: user.id });
      return res.status(500).json(scimErr(500, 'Could not create user'));
    }
    await auditScim(tenantId, 'user.scim_provisioned', user);
    res.status(201).json(toScimUser(user));
  } catch (e) { next(e); }
});

// Shared update core for PUT (replace) + PATCH (Azure sends `active:false` here to deactivate).
async function applyUpdate(req, res, next, patchActiveOnly) {
  try {
    const { tenantId } = req.scim;
    const cur = (await adminPool.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE id = $1 AND tenant_id = $2 AND role <> 'super_admin'`,
      [req.params.id, tenantId]
    )).rows[0];
    if (!cur) return res.status(404).json(scimErr(404, 'User not found'));

    let nextActive = cur.is_active;
    let nextName = cur.name;
    let nextEmail = cur.email;

    if (patchActiveOnly) {
      // RFC 7644 PATCH — Azure/Okta send Operations:[{op:'replace', path:'active', value:false}] or a
      // whole-object replace. Extract the active flag + optional name/email from either shape.
      const ops = Array.isArray(req.body && req.body.Operations) ? req.body.Operations : [];
      for (const op of ops) {
        const path = (op.path || '').toLowerCase();
        const val = op.value;
        if (path === 'active') nextActive = val === true || val === 'True';
        else if (path === '' && val && typeof val === 'object') {
          if (val.active !== undefined) nextActive = val.active === true || val.active === 'True';
          if (val.displayName) nextName = String(val.displayName).trim();
        } else if (path === 'displayname' || path === 'name.formatted') nextName = String(val).trim();
      }
    } else {
      const b = readScimBody(req.body || {});
      nextActive = b.active;
      if (b.name) nextName = b.name;
      if (b.email && b.email.includes('@')) nextEmail = b.email;
    }

    const wasActive = cur.is_active;
    const reactivating = nextActive && !wasActive;
    // Reactivation (false→true) re-checks the seat cap — cap + UPDATE in ONE txn so the advisory
    // lock holds until the flip commits (no race, same fix as create). A pure update (no reactivate)
    // needs no lock, so it runs as a plain query.
    let upd;
    try {
      upd = await withAdminTxn(async (client) => {
        if (reactivating) await assertUserCapacity(client, tenantId);
        const updated = (await client.query(
          `UPDATE anvatrix.users SET name = $3, email = $4, is_active = $5, scim_managed = TRUE
            WHERE id = $1 AND tenant_id = $2 RETURNING ${USER_COLS}`,
          [req.params.id, tenantId, nextName, nextEmail, nextActive]
        )).rows[0];
        if (wasActive && !nextActive) {
          await endSessionsInTxn(client, tenantId, req.params.id, 'scim_deprovisioned');
        }
        return updated;
      });
    } catch (e) {
      if (e.status === 402) return res.status(400).json(scimErr(400, 'Seat limit reached for this plan', 'tooMany'));
      throw e;
    }

    // Invalidation follows the committed deactivation+revocation transaction;
    // doing it earlier can repopulate the one-minute legacy-token cache with
    // the old version before COMMIT.
    if (wasActive && !nextActive) invalidatePurposeTokenRevalidation(req.params.id);

    const evt = wasActive && !nextActive ? 'user.scim_deprovisioned' : 'user.scim_updated';
    await auditScim(tenantId, evt, upd);
    res.json(toScimUser(upd));
  } catch (e) { next(e); }
}

router.put('/Users/:id', scimAuth, (req, res, next) => applyUpdate(req, res, next, false));
router.patch('/Users/:id', scimAuth, (req, res, next) => applyUpdate(req, res, next, true));

// ── DELETE /Users/:id — SCIM delete = DEACTIVATE (we never hard-delete; keep the audit trail) ──
router.delete('/Users/:id', scimAuth, async (req, res, next) => {
  try {
    const { tenantId } = req.scim;
    const upd = await withAdminTxn(async (client) => {
      const updated = (await client.query(
        `UPDATE anvatrix.users SET is_active = FALSE, scim_managed = TRUE
          WHERE id = $1 AND tenant_id = $2 AND role <> 'super_admin' AND is_active = TRUE
          RETURNING ${USER_COLS}`,
        [req.params.id, tenantId]
      )).rows[0];
      if (updated) {
        await endSessionsInTxn(client, tenantId, req.params.id, 'scim_deprovisioned');
      }
      return updated;
    });
    if (upd) {
      invalidatePurposeTokenRevalidation(req.params.id);
      await auditScim(tenantId, 'user.scim_deprovisioned', upd);
    }
    // SCIM DELETE is idempotent — 204 whether it was active, already inactive, or unknown.
    res.status(204).end();
  } catch (e) { next(e); }
});

// SCIM-shaped 404 + error handler for anything under this router (IdPs expect the SCIM error envelope).
router.use((req, res) => res.status(404).json(scimErr(404, 'Not found')));
// eslint-disable-next-line no-unused-vars
router.use((err, req, res, _next) => {
  logger.error({ err: err.message }, '[scim] unhandled');
  res.status(500).json(scimErr(500, 'Internal error'));
});

module.exports = router;
// Pure test seams (DB-free) — the SCIM body mapper + resource serializer.
module.exports.__test = { toScimUser, readScimBody, scimErr };
