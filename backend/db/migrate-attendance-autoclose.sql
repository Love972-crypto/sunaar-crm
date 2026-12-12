-- ============================================================================
-- Attendance V2 — Slice A: safe auto-close / missing-punch-out (no fake 12 AM out).
-- ============================================================================
-- Owner-hand, idempotent, SAFE to re-run:
--     node db/run-sql.js migrate-attendance-autoclose.sql
--
-- WHY: today the stale-attendance sweeper (jobs/staleAttendanceSweeper.js) closes a
-- forgotten open row by STAMPING punch_out_at = branch-local midnight and status='absent'.
-- That FABRICATES an out-time the employee never performed (the exact bug Vipin flagged:
-- "never fabricate an out-time"). V2 replaces that with an HONEST state:
--   forgot punch-out → status='missing_punch_out', punch_out_at STAYS NULL, worked_minutes=0,
--                      is_auto_closed=TRUE, auto_close_reason='forgot_punch_out'
-- and the row is unpaid until a correction confirms the real time.
--
-- This migration is purely ADDITIVE on the already-RLS attendance_records table:
--   • 3 header flags (missing_punch_out / is_auto_closed / is_auto_generated) + auto_close_reason
--   • widen the status CHECK to admit the new 'missing_punch_out' value
-- No new table → NO rls.sql FOREACH entry → registered in migrate-all.js `afterRls`.
-- ============================================================================

-- 1) Header flags. Additive + defaulted so EXISTING rows behave exactly as today
--    (not auto-closed, not auto-generated, no reason). NOTE: missing_punch_out is a STATUS
--    value (single source of truth), deliberately NOT also a boolean column — dual state drifts.
ALTER TABLE anvatrix.attendance_records
  ADD COLUMN IF NOT EXISTS is_auto_closed     BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS is_auto_generated  BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS auto_close_reason  TEXT;

-- 2) Widen the status CHECK to admit 'missing_punch_out' (inline constraint is
--    auto-named <table>_<col>_check). DROP … IF EXISTS + recreate = re-runnable.
ALTER TABLE anvatrix.attendance_records
  DROP CONSTRAINT IF EXISTS attendance_records_status_check;
ALTER TABLE anvatrix.attendance_records
  ADD CONSTRAINT attendance_records_status_check
  CHECK (status IN ('present','late','late_fined','half_day','absent',
                    'leave','holiday','weekly_off','missing_punch_out'));
