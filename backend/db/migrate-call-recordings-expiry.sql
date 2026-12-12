-- ============================================================================
-- Day 97 — call-recording retention / auto-expiry (§7.7, §7.19.7).
--
-- Adds the bake-in expiry data model: each active recording carries an expires_at
-- stamped at confirm time (created_at + per-tenant retention, default 180 days,
-- clamped 30..3650 — see compliance.recordingRetentionDays). The new
-- callRecordingExpirySweeper soft-deletes rows past expires_at (status='active' →
-- 'deleted', R2 bytes removed, the row + duration/disclosure audit columns kept so the
-- 'Recording expired' UI and DPDP proof-of-disclosure survive). deleted_at records WHEN.
--
-- REGULATED industries (loan_dsa / collection_nbfc / insurance) are EXEMPT: their rows
-- are left expires_at = NULL = never auto-deleted (the backfill skips them, and the
-- confirm-time stamp leaves them NULL). The sweep's `expires_at IS NOT NULL` filter then
-- skips them with no tenants JOIN.
--
-- ADDITIVE + idempotent (safe to re-run).
--
-- OWNER-HAND (never auto-run):
--   cd backend && node db/run-sql.js migrate-call-recordings-expiry.sql
-- Restart the process after applying (the route + sweeper column probes cache once true).
--
-- Wrapped in BEGIN/COMMIT (mirrors migrate-call-recordings-multipart.sql) so a partial
-- run — column added but backfill failed — rolls back cleanly and stays re-runnable.
-- ============================================================================
BEGIN;
SET LOCAL search_path = anvatrix, public;

ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS expires_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

-- Partial index whose key matches the cross-tenant sweep predicate EXACTLY (expires_at
-- leading; the sweep has no tenant_id equality, so a tenant_id-leading index is useless to
-- it). Keeps the candidate scan a bounded range scan instead of a seq-scan over all active
-- rows at the §7.7 projected ~900k-row scale.
CREATE INDEX IF NOT EXISTS ix_call_recordings_expiry
  ON anvatrix.call_recordings (expires_at)
  WHERE status = 'active' AND expires_at IS NOT NULL;

-- Backfill existing active rows so they are not invisible to the bake-in sweep forever.
-- created_at + clamped(settings.recording_retention_days, default 180). regexp_replace
-- strips non-digits so a hand-set garbage value can't throw the ::int cast; NULLIF('')
-- then COALESCE falls back to 180. Regulated industries are skipped → expires_at stays
-- NULL (exempt). Must MATCH compliance.recordingRetentionDays (30..3650, default 180).
UPDATE anvatrix.call_recordings r
   SET expires_at = r.created_at
       + (GREATEST(LEAST(
            COALESCE(
              NULLIF(regexp_replace(COALESCE(t.settings->>'recording_retention_days', ''), '\D', '', 'g'), '')::int,
              180
            ), 3650), 30) * interval '1 day')
  FROM anvatrix.tenants t
 WHERE r.tenant_id = t.id
   AND r.status = 'active'
   AND r.expires_at IS NULL
   AND lower(COALESCE(t.industry, '')) NOT IN ('loan_dsa', 'collection_nbfc', 'insurance');

COMMIT;
