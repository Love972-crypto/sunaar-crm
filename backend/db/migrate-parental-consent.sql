-- ============================================================================
-- Day 143 — Children's consent / parental verification (Sprint 29 · W29 · DPDP §9).
-- Edu-tech tenants process leads who may be minors. Under DPDP §9 a Data Fiduciary
-- must obtain VERIFIABLE parental consent before processing a child's personal data.
-- These additive columns on `customers` carry the guardian contact + the verified
-- timestamp; the verification itself is an email OTP to the guardian (there is NO SMS
-- channel in this product — see auth.js §OTP). The Day-143 enforcement gate blocks
-- outbound messaging to an edu-tech lead until parental_consent_verified_at is set.
--
-- 🚩 OWNER runs (additive / idempotent — safe to re-run):
--     node db/run-sql.js migrate-parental-consent.sql
--   No RLS change — these are columns on the ALREADY-RLS-enabled `customers` table.
--   Registered in db/migrate-all.js `afterRls`.
-- ============================================================================

BEGIN;

-- The verifying guardian's name + email (the OTP target). Nullable — only edu-tech leads
-- ever populate them; everyone else stays NULL.
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS guardian_name  TEXT;
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS guardian_email TEXT;

-- Stamped when the guardian completes the email-OTP verification. NULL = not yet verified
-- (the enforcement gate treats NULL as "consent outstanding" for edu-tech tenants).
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS parental_consent_verified_at TIMESTAMPTZ;

COMMIT;
