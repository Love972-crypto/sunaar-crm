'use strict';
// ============================================================================
// Day 143 — Children's consent: parental verification (DPDP §9). Mounted at
// /v1/dpdp/parental-consent. An edu-tech lead may be a minor, so before the business
// processes (messages / works) the lead, a parent/guardian must verify consent. The
// channel is an EMAIL OTP to the guardian (no SMS exists — see auth.js §OTP):
//
//   GET  /v1/dpdp/parental-consent/:customerId          → status (required / verified / guardian)
//   POST /v1/dpdp/parental-consent/:customerId/send      → record guardian + email a 6-digit code
//   POST /v1/dpdp/parental-consent/:customerId/verify    → check the code, stamp consent
//
// Within-tenant visibility is scope-gated (applyScope) exactly like routes/messages.js, so an
// agent can only act on a lead they can already see. The OTP itself lives in the existing
// otp_verifications table (adminPool), under a customer-BOUND namespaced key (parentalConsent.otpKey)
// so a parental code can never be confused with a signup OTP or reused across leads.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const crypto = require('node:crypto');
const { z } = require('zod');

const { config } = require('../config');
const logger = require('../logger');
const { adminPool } = require('../db');
const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { applyScope } = require('../middleware/scope');
const { sha256 } = require('../services/tokens');
const mail = require('../mail');
const eventBus = require('../services/eventBus');
const {
  parentalConsentRequired,
  parentalConsentSatisfied,
  otpKey,
  columnsReady,
} = require('../services/parentalConsent');

const router = express.Router();
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Per-user buckets (not IP) so a shared office NAT isn't pooled. Generous reads, tight sends.
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId || req.ip, message: { error: 'too_many_requests' },
});
const sendLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30, standardHeaders: true, legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId || req.ip, message: { error: 'too_many_requests' },
});

const sendSchema = z
  .object({
    guardian_name: z.string().trim().min(1).max(160),
    guardian_email: z.string().trim().email().max(254),
  })
  .strict();

const verifySchema = z.object({ code: z.string().regex(/^\d{6}$/) }).strict();

// Scope-gated load: the lead joined with its tenant (for industry + business name), filtered to
// what the caller may see. Returns the row or null (caller maps null → 404, never leaking existence).
async function loadCustomer(req, customerId) {
  const params = [req.auth.tenantId, customerId];
  const scope = req.scope.customerClause(params);
  const { rows } = await req.db.query(
    `SELECT c.id, c.guardian_name, c.guardian_email, c.parental_consent_verified_at,
            t.industry, t.name AS business_name
       FROM anvatrix.customers c
       JOIN anvatrix.tenants t ON t.id = c.tenant_id
      WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL${scope ? ` AND ${scope}` : ''}`,
    params
  );
  return rows[0] || null;
}

function statusShape(row) {
  return {
    required: parentalConsentRequired(row),
    verified: parentalConsentSatisfied(row),
    guardian_name: row.guardian_name || null,
    guardian_email: row.guardian_email || null,
    parental_consent_verified_at: row.parental_consent_verified_at || null,
  };
}

// ── GET status ──
router.get('/:customerId', authRequired, readLimiter, tenantContext, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.customerId || '')) return res.status(400).json({ error: 'invalid_customer_id' });
  try {
    if (!(await columnsReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const row = await loadCustomer(req, req.params.customerId);
    if (!row) return res.status(404).json({ error: 'customer_not_found' });
    return res.json({ parental_consent: statusShape(row) });
  } catch (e) { return next(e); }
});

// ── POST send — record the guardian + email a code ──
router.post('/:customerId/send', authRequired, sendLimiter, tenantContext, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.customerId || '')) return res.status(400).json({ error: 'invalid_customer_id' });
  const parsed = sendSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const guardianEmail = parsed.data.guardian_email.toLowerCase();
  const guardianName = parsed.data.guardian_name;
  try {
    if (!(await columnsReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const row = await loadCustomer(req, req.params.customerId);
    if (!row) return res.status(404).json({ error: 'customer_not_found' });

    // DPDP §9 integrity — the guardian must be a real parent/guardian, NOT an agent self-attesting.
    // Refuse a guardian_email that belongs to ANY user in this workspace (the caller or a colleague),
    // which closes the easiest forgery path: routing the OTP to one's own / a teammate's inbox and
    // approving the child-data gate without a real guardian. An external personal address can't be
    // detected here, but the verify step is now audited (who approved) so that path stays traceable.
    const internal = await req.db.query(
      `SELECT 1 FROM anvatrix.users WHERE tenant_id = $1 AND lower(email) = $2 LIMIT 1`,
      [req.auth.tenantId, guardianEmail]
    );
    if (internal.rows.length) return res.status(400).json({ error: 'guardian_email_internal' });

    // Persist the guardian on the lead (tenant-scoped req.db). Does NOT clear an existing
    // verification — re-sending a fresh code to the SAME guardian shouldn't un-verify; but if
    // the guardian email CHANGES, the prior verification no longer applies, so reset it.
    const emailChanged = (row.guardian_email || '').toLowerCase() !== guardianEmail;
    await req.db.query(
      `UPDATE anvatrix.customers
          SET guardian_name = $3, guardian_email = $4,
              parental_consent_verified_at = CASE WHEN $5 THEN NULL ELSE parental_consent_verified_at END,
              updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, row.id, guardianName, guardianEmail, emailChanged]
    );

    // Anti-bomb (mirror auth.js /otp/send): <=1 per 30s AND <=5 per 15min, keyed on the
    // customer-bound OTP key (adminPool — otp_verifications is platform-level / RLS-free).
    const key = otpKey(row.id);
    const recent = await adminPool.query(
      `SELECT count(*)::int AS n, max(created_at) AS last
         FROM anvatrix.otp_verifications
        WHERE email = $1 AND created_at > now() - interval '15 minutes'`,
      [key]
    );
    const { n, last } = recent.rows[0];
    if (last && Date.now() - new Date(last).getTime() < 30000) {
      return res.status(429).json({ error: 'otp_too_soon' });
    }
    if (n >= 5) return res.status(429).json({ error: 'otp_rate_limited' });

    const code = crypto.randomInt(0, 1000000).toString().padStart(6, '0');
    await adminPool.query(
      `INSERT INTO anvatrix.otp_verifications (email, code_hash, expires_at)
       VALUES ($1, $2, now() + interval '10 minutes')`,
      [key, sha256(code)]
    );
    if (mail.isEnabled()) {
      await mail.sendParentalConsentOtpEmail(guardianEmail, guardianName, code, row.business_name);
    }
    // Dev convenience ONLY — never returned in the response.
    if (!config.isProd) logger.info({ customerId: row.id, code }, '[parental-consent] dev code (email channel)');
    return res.json({ ok: true });
  } catch (e) { return next(e); }
});

// ── POST verify — check the code, stamp consent ──
// verify shares the roomier read bucket (the 3-attempts-per-OTP cap is the real brute-force guard);
// a guardian legitimately re-keys a misread digit a few times and must not be throttled by the send bucket.
router.post('/:customerId/verify', authRequired, readLimiter, tenantContext, applyScope, async (req, res, next) => {
  if (!UUID_RE.test(req.params.customerId || '')) return res.status(400).json({ error: 'invalid_customer_id' });
  const parsed = verifySchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const { code } = parsed.data;
  try {
    if (!(await columnsReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const row = await loadCustomer(req, req.params.customerId);
    if (!row) return res.status(404).json({ error: 'customer_not_found' });
    if (!row.guardian_email) return res.status(400).json({ error: 'guardian_not_set' });

    const key = otpKey(row.id);
    const { rows } = await adminPool.query(
      `SELECT id, code_hash, attempts FROM anvatrix.otp_verifications
        WHERE email = $1 AND used_at IS NULL AND expires_at > now()
        ORDER BY created_at DESC LIMIT 1`,
      [key]
    );
    if (rows.length === 0) return res.status(400).json({ error: 'otp_expired' });
    const otp = rows[0];
    if (otp.attempts >= 3) {
      await adminPool.query(`UPDATE anvatrix.otp_verifications SET used_at = now() WHERE id = $1`, [otp.id]);
      return res.status(429).json({ error: 'otp_too_many_attempts' });
    }
    if (sha256(code) !== otp.code_hash) {
      await adminPool.query(`UPDATE anvatrix.otp_verifications SET attempts = attempts + 1 WHERE id = $1`, [otp.id]);
      return res.status(400).json({ error: 'otp_invalid', attempts_left: Math.max(0, 2 - otp.attempts) });
    }
    // Correct → STAMP the lead's consent FIRST (on the request txn), THEN burn the code. Ordering
    // matters: if the stamp throws, the request txn rolls back AND the code is NOT burned, so the
    // guardian can retry. Burning first would, on a crash before the stamp, consume the only valid
    // code yet never record consent — permanently stranding the lead behind the messaging gate.
    const upd = await req.db.query(
      `UPDATE anvatrix.customers SET parental_consent_verified_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2
        RETURNING parental_consent_verified_at`,
      [req.auth.tenantId, row.id]
    );
    // Accountability (DPDP §9) — record WHO approved a child's parental consent, in the domain-event
    // ledger, atomically with the stamp on req.db. Since D-344 the tenant audit log reads the durable
    // projection anvatrix.tenant_audit_log, not this row; trg_domain_events_audit_capture copies it there. dedupeKey on the consumed OTP
    // makes a retried verify idempotent. This is the deterrent that makes a guardian-email forgery
    // traceable to a specific agent. SAVEPOINT-isolated so an audit hiccup never rolls back the stamp.
    await req.db.query('SAVEPOINT pconsent_evt');
    try {
      await eventBus.insertEvent(req.db, {
        tenantId: req.auth.tenantId,
        eventType: 'customer.parental_consent_verified',
        entityType: 'customer',
        entityId: row.id,
        actorUserId: req.auth.userId,
        // The deterrent is WHO approved WHICH consent, and every part of that is an id:
        // actorUserId is the agent, entityId is the customer, otp_id is the verification that was
        // consumed. The guardian's address is the only personal datum here and the only one the
        // record does not need — and since D-344 this payload lands in the durable
        // tenant_audit_log, which DPDP erasure does not reach (D-352).
        payload: { otp_id: otp.id },
        source: 'human',
        dedupeKey: `pconsent:${row.id}:${otp.id}`,
      });
      await req.db.query('RELEASE SAVEPOINT pconsent_evt');
    } catch (e) {
      await req.db.query('ROLLBACK TO SAVEPOINT pconsent_evt').catch(() => {});
      logger.warn({ err: e.message, customerId: row.id }, '[parental-consent] audit event failed (isolated)');
    }
    await adminPool.query(`UPDATE anvatrix.otp_verifications SET used_at = now() WHERE id = $1`, [otp.id]);
    return res.json({ ok: true, verified: true, parental_consent_verified_at: upd.rows[0].parental_consent_verified_at });
  } catch (e) { return next(e); }
});

module.exports = router;
