'use strict';
// ============================================================================
// Day 143 — Children's consent / parental verification (DPDP §9). Edu-tech tenants
// must obtain verifiable parental consent before processing a (possibly minor) lead's
// data. This module is the single source of truth for:
//   • WHICH tenants require it (industry === 'edutech'),
//   • WHETHER a given lead has satisfied it (parental_consent_verified_at set),
//   • the column-readiness probe so enforcement is a safe no-op before the migration runs,
//   • the OTP key namespacing so a parental-consent code can NEVER be confused with a
//     signup OTP for the same email, and is bound to the specific customer.
//
// The verification channel is EMAIL OTP to the guardian (no SMS exists — auth.js §OTP).
// ============================================================================

// Industries whose leads are treated as children's data under DPDP §9. A Set so a future
// vertical (e.g. another minor-facing category) can be added without touching callers.
const PARENTAL_CONSENT_INDUSTRIES = new Set(['edutech']);

/** True when the tenant's industry requires verifiable parental consent (edu-tech). */
function parentalConsentRequired(tenantRow) {
  const industry = String(tenantRow && tenantRow.industry ? tenantRow.industry : '')
    .trim()
    .toLowerCase();
  return PARENTAL_CONSENT_INDUSTRIES.has(industry);
}

/** True when a lead has completed parental verification. */
function parentalConsentSatisfied(customerRow) {
  return !!(customerRow && customerRow.parental_consent_verified_at);
}

// The otp_verifications key for a parental-consent code: customer-BOUND + namespaced, so it
// cannot collide with a signup OTP for the same email, and a code minted for one lead can
// never verify another. otp_verifications.email is free TEXT (no email-format CHECK), so a
// synthetic key is safe to store.
function otpKey(customerId) {
  return `pcons:${customerId}`;
}

// Column-readiness probe: parental_consent_verified_at exists only after the Day-143
// migration. Enforcement fails OPEN until then (never block a send before the feature is
// deployed). Latch ONLY on a confirmed `true` (mirrors customers.js slaColumnsReady) — caching
// a `false` here would PERMANENTLY disable enforcement in a worker that first probed before a
// rolling migration landed, until that process restarts.
let _ready = false;
async function columnsReady(db) {
  if (_ready) return true;
  const { rows } = await db.query(
    `SELECT EXISTS(SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'customers'
         AND column_name = 'parental_consent_verified_at') AS r`
  );
  if (rows[0].r) _ready = true;
  return !!rows[0].r;
}

// Reset the cache — test-only seam (a test may run before/after the migration).
function _resetColumnCache() { _ready = false; }

/**
 * The enforcement gate. Returns null when processing is allowed, or { reason } when it must
 * be blocked (an edu-tech lead without verified parental consent). Fails OPEN (returns null)
 * before the migration, or when the customer can't be found (the caller's own 404 covers that).
 * Runs on the caller's tenant-scoped db (req.db).
 */
async function consentGate(db, tenantId, customerId) {
  if (!(await columnsReady(db))) return null;
  const { rows } = await db.query(
    `SELECT t.industry, c.parental_consent_verified_at
       FROM anvatrix.customers c
       JOIN anvatrix.tenants t ON t.id = c.tenant_id
      WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL`,
    [tenantId, customerId]
  );
  const row = rows[0];
  if (!row) return null;
  if (!parentalConsentRequired(row)) return null;
  if (parentalConsentSatisfied(row)) return null;
  return { reason: 'parental_consent_required' };
}

module.exports = {
  PARENTAL_CONSENT_INDUSTRIES,
  parentalConsentRequired,
  parentalConsentSatisfied,
  otpKey,
  columnsReady,
  consentGate,
  _resetColumnCache,
};
