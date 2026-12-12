-- ============================================================================
-- Mobile health restriction flags (permission audit 23-Jul-2026).
--
-- Two silent background-network killers were invisible to the admin dashboards:
--   • data_saver_blocked  — Data Saver ON + metered network: Android blocks EVERY
--     background request for the app while the sync worker still runs (its
--     constraint is only CONNECTED), so the server just saw silence.
--   • background_restricted — App-Info "Restricted" battery mode: jobs are blocked
--     outright; the one-tap exemption dialog is the WRONG remedy (App Info is).
-- The device now reports both in every health beat; these columns store them so
-- Sync-health / Device-pipelines views can say WHY a phone went quiet.
--
-- Additive ADD COLUMN IF NOT EXISTS on the already-RLS mobile_pipeline_health
-- table → afterRls, idempotent, no data touched.
-- DEPLOY ORDER: run migrate:all BEFORE restarting the new backend (the upsert
-- references the columns unconditionally, matching how battery_restricted shipped).
-- ============================================================================
SET search_path = anvatrix, public;

ALTER TABLE anvatrix.mobile_pipeline_health
  ADD COLUMN IF NOT EXISTS data_saver_blocked BOOLEAN NOT NULL DEFAULT FALSE;

ALTER TABLE anvatrix.mobile_pipeline_health
  ADD COLUMN IF NOT EXISTS background_restricted BOOLEAN NOT NULL DEFAULT FALSE;
