-- ============================================================================
-- WHAT THIS DOES   (run ONCE, owner only:  node db/run-sql.js migrate-corrections-drop-company-approved.sql)
-- ----------------------------------------------------------------------------
-- Day 58 decision (Vipin, 2026-06-09): DROP the dead `company_approved` status
-- from attendance_corrections. The Day-57 company-decision approve path writes
-- final_status='applied' DIRECTLY (one atomic CAS in the same txn — see
-- routes/attendance.js applyCorrection), so 'company_approved' is NEVER written
-- by any endpoint and the queue Zod enum already omits it. Leaving it in the
-- CHECK + the open-correction unique index is a "lying" schema: a future write of
-- that value would be treated as OPEN and silently block a legitimate re-request.
--
-- Reachable states are exactly FIVE:
--   pending → branch_approved → applied   (+ terminals branch_rejected / company_rejected)
--
-- Safe to re-run (DROP … IF EXISTS + recreate). No data touched — no live row
-- has ever held 'company_approved', so the tighter CHECK validates cleanly.
-- ============================================================================

-- 1) Tighten the status CHECK (inline constraint is auto-named <table>_<col>_check).
ALTER TABLE anvatrix.attendance_corrections
  DROP CONSTRAINT IF EXISTS attendance_corrections_final_status_check;
ALTER TABLE anvatrix.attendance_corrections
  ADD CONSTRAINT attendance_corrections_final_status_check
  CHECK (final_status IN ('pending','branch_approved','branch_rejected',
                          'company_rejected','applied'));

-- 2) Recreate the "one OPEN correction per record" unique index WITHOUT company_approved.
DROP INDEX IF EXISTS anvatrix.ux_att_corrections_open;
CREATE UNIQUE INDEX IF NOT EXISTS ux_att_corrections_open
  ON anvatrix.attendance_corrections (tenant_id, attendance_record_id)
  WHERE final_status IN ('pending','branch_approved');
