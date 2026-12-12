-- ============================================================================
-- Day 44 (DPDP §10.11) — owner signup-consent record on the platform tenants table.
--
-- ADDITIVE + nullable/defaulted, so a deploy-before-migrate cannot corrupt data — but
-- the BACKEND that writes these columns must NOT run before this migration, or every
-- POST /auth/provision 500s with "column ... does not exist". RUN THIS FIRST.
--
-- anvatrix.tenants is a PLATFORM-level, RLS-FREE table → NO rls.sql change, NO
-- migrate:rls. Idempotent (IF NOT EXISTS) — safe to re-run.
--
--   cd backend && node db/run-sql.js migrate-tos-consent.sql
-- ============================================================================
ALTER TABLE anvatrix.tenants
  ADD COLUMN IF NOT EXISTS signup_consent_at    TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS signup_consent_ip    TEXT,
  ADD COLUMN IF NOT EXISTS signup_terms_version TEXT,
  ADD COLUMN IF NOT EXISTS marketing_optin      BOOLEAN NOT NULL DEFAULT FALSE;
