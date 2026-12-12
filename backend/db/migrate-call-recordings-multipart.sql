-- ============================================================================
-- Day 96 — resumable multipart upload for large call recordings (> 10 MB).
--
-- We deliberately REUSE the existing 'pending' status for an in-flight multipart
-- upload: no status CHECK-constraint change, no Flutter label change, no sync-health
-- chip churn. A stalled multipart row is indistinguishable from a stranded single-PUT
-- 'pending' row and is reaped by the SAME Day-92 cleanup sweeper (which now also
-- aborts the orphaned R2 session — see callRecordingCleanupSweeper.js).
--
-- The only new state is the R2 UploadId: the server-internal handle required to
-- complete or abort the multipart session after a battery/network kill. It is NEVER
-- returned to the client.
--
-- ADDITIVE + idempotent (safe to re-run).
--
-- OWNER-HAND (never auto-run):
--   cd backend && node db/run-sql.js migrate-call-recordings-multipart.sql
-- The process must be restarted after applying (the route's column-readiness probe
-- callRecordingMultipartReady caches once true — mirrors callCoachingReady).
--
-- Wrapped in BEGIN/COMMIT (mirrors migrate-call-coaching-notes.sql) so a partial run
-- rolls back cleanly and the file stays re-runnable — never a half-applied state.
-- ============================================================================
BEGIN;
SET LOCAL search_path = anvatrix, public;

ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS multipart_upload_id TEXT;

COMMIT;
