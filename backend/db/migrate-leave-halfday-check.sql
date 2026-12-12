-- ============================================================================
-- Sprint 13 / Day 62 — leave_requests.half_day_session integrity (§7.16.2)
-- ============================================================================
-- Owner-hand, idempotent. Stacks on migrate-leave-tables.sql (run that + migrate:rls FIRST).
--   node db/run-sql.js migrate-leave-halfday-check.sql
--
-- The Day-61 table only enforced `from_date = to_date` for half-days. This adds the missing
-- guard so the data layer can't be corrupted by a future caller: a half-day MUST carry an
-- AM/PM session, and a full-day MUST NOT carry one. total_days (0.5) is also server-computed
-- in routes/leave.js — this CHECK is the belt-and-suspenders at the DB.
ALTER TABLE anvatrix.leave_requests
  DROP CONSTRAINT IF EXISTS chk_leave_half_session;
ALTER TABLE anvatrix.leave_requests
  ADD CONSTRAINT chk_leave_half_session
  CHECK (
    CASE WHEN is_half_day THEN half_day_session IN ('AM','PM')
         ELSE half_day_session IS NULL END
  );
