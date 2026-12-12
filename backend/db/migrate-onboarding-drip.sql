-- ============================================================================
-- Day 66 — onboarding lifecycle drip + marketing unsubscribe.
-- OWNER-HAND: run with  node db/run-sql.js migrate-onboarding-drip.sql
-- Idempotent (ADD COLUMN IF NOT EXISTS). NO rls.sql change — tenants +
-- tenant_subscriptions are platform-level (RLS-free), written via adminPool.
-- The server will 500 (undefined column) on the drip/unsubscribe paths until
-- this has run, so apply it BEFORE deploying the Day-66 build.
-- ============================================================================

-- The lifecycle drip stage, mirroring trial_reminder_stage's strict-ordinal CAS.
-- NULL → 'welcome' (T+0) → 'check_in' (T+1) → 'feature_highlight' (T+3, terminal).
ALTER TABLE anvatrix.tenant_subscriptions
  ADD COLUMN IF NOT EXISTS onboarding_drip_stage TEXT;

-- DPDP consent record for the marketing-email opt-out. NULL = subscribed.
-- The send-side gate (emailMarketingAllowed) reads this + tenants.marketing_optin.
ALTER TABLE anvatrix.tenants
  ADD COLUMN IF NOT EXISTS marketing_email_unsubscribed_at TIMESTAMPTZ;
