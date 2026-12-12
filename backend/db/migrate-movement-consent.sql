-- ============================================================================
-- GPStacking Phase 5 — DPDP consent for movement tracking.
-- ============================================================================
-- Owner-hand, idempotent, ADDITIVE. A single nullable column on the already-RLS-enabled `users` table:
--   movement_tracking_consent_at — NOT NULL ⟺ the employee has EXPLICITLY consented to out-of-branch
--   GPS tracking; NULL = never consented OR revoked. Continuous employee location is sensitive personal
--   data under India's DPDP Act, so a trip cannot START without this (routes/movement.js /start gates on
--   it), and REVOKING it stops collection + auto-completes any live trip (end_reason 'consent_revoked').
--
-- afterRls (no rls.sql change — `users` is already in the FOREACH). Register in migrate-all.js afterRls.
-- The code deploys BEFORE this runs: routes/movement.js probes for the column (ensureConsentCol) and
-- SKIPS the consent gate until it exists, so a pre-migration DB keeps working (baseline = no gate).
-- ============================================================================

ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS movement_tracking_consent_at TIMESTAMPTZ;
