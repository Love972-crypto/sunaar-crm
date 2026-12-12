-- ============================================================================
-- WHAT THIS DOES   (run ONCE, owner only:  node db/run-sql.js migrate-corrections-reason-category.sql)
-- ----------------------------------------------------------------------------
-- HRMS Phase 4 (Day 5 / Epic B5) — add an ADDITIVE, NULLABLE `reason_category`
-- enum to attendance_corrections, KEEPING the existing free-text `reason`.
--
-- WHY additive + keep-free-text (R6): `reason` is free-text (CHECK len 3..1000),
-- the queue ILIKE-searches it, the CSV emits a "Reason" column, and EVERY existing
-- row is free-text. A hard enum swap would orphan history + break search + strip
-- the admin context. So we layer a category ON TOP and BACKFILL legacy rows:
--   • a cheap keyword map where the free text is obvious (ILIKE), then
--   • the catch-all 'other' for everything still NULL.
-- The application then makes `reason_category` REQUIRED on new creates and keeps
-- `reason` required only when category='other'.
--
-- attendance_corrections ALREADY exists and ALREADY has RLS (db/rls.sql FOREACH
-- lists it). This is a pure additive ALTER on that table → it belongs in the
-- afterRls list of db/migrate-all.js; NO new db/rls.sql FOREACH entry is needed.
--
-- Safe to re-run: ADD COLUMN IF NOT EXISTS + DROP/ADD CONSTRAINT IF EXISTS, and
-- the backfill is idempotent (it only ever touches rows still NULL).
-- ============================================================================

-- 1) The additive, NULLABLE column. NULL = "not yet categorised" (legacy rows pre-backfill).
ALTER TABLE anvatrix.attendance_corrections
  ADD COLUMN IF NOT EXISTS reason_category TEXT;

-- 2) The value CHECK (NULL passes — the column stays nullable for legacy + pre-backfill safety;
--    the application requires a category on NEW creates). Auto-named would clash on re-run, so
--    name it explicitly + DROP IF EXISTS first.
ALTER TABLE anvatrix.attendance_corrections
  DROP CONSTRAINT IF EXISTS att_corr_reason_category_check;
ALTER TABLE anvatrix.attendance_corrections
  ADD CONSTRAINT att_corr_reason_category_check
  CHECK (reason_category IS NULL OR reason_category IN
         ('forgot_punch','wrong_time','on_duty','network_issue','other'));

-- 3) BACKFILL legacy rows. Best-effort keyword map on the free-text reason (only rows still NULL,
--    so re-running is a no-op once filled). Order matters — the first matching CASE branch wins.
UPDATE anvatrix.attendance_corrections
   SET reason_category = CASE
     WHEN reason ILIKE '%forgot%' OR reason ILIKE '%forget%'
       OR reason ILIKE '%miss%punch%' OR reason ILIKE '%punch out%'
       OR reason ILIKE '%punch in%' OR reason ILIKE '%did not punch%'
       OR reason ILIKE '%didn''t punch%'                              THEN 'forgot_punch'
     WHEN reason ILIKE '%on duty%' OR reason ILIKE '%on-duty%'
       OR reason ILIKE '%field%'   OR reason ILIKE '%client%visit%'
       OR reason ILIKE '%outdoor%' OR reason ILIKE '%site%'           THEN 'on_duty'
     WHEN reason ILIKE '%network%' OR reason ILIKE '%internet%'
       OR reason ILIKE '%no signal%' OR reason ILIKE '%connectivity%'
       OR reason ILIKE '%app%not%work%' OR reason ILIKE '%offline%'   THEN 'network_issue'
     WHEN reason ILIKE '%wrong%time%' OR reason ILIKE '%incorrect%time%'
       OR reason ILIKE '%logged%wrong%' OR reason ILIKE '%system logged%'
       OR reason ILIKE '%recorded%wrong%'                            THEN 'wrong_time'
     ELSE 'other'
   END
 WHERE reason_category IS NULL;
