-- ============================================================================
-- HRMS Phase 4 / Day 8 — leave_types: is_encashable + is_compoff flags (⚠ MONEY-adjacent).
-- ============================================================================
-- Owner-hand, idempotent. Vipin runs this BY HAND; the agent never executes DDL.
--
-- WHAT + WHY:
--   • is_encashable BOOL DEFAULT false — the FnF leave-encashment selector (Day 8). FnF encashes
--     ONLY leave types flagged is_encashable: leave_encashment = SUM(closing balance of every
--     is_encashable PAID type) × daily_wage. Default FALSE so a pre-flag tenant encashes NOTHING
--     (back-compat: today's behaviour is "no encashment"), and an admin opts a type in explicitly.
--     NOTE: leave_types already has the OLDER `encashable_on_exit` column from the Sprint-13
--     migrate-leave-tables.sql, but the LOCKED Day-8 plan names the flag `is_encashable`; this is
--     the flag the FnF engine reads. The two are independent (encashable_on_exit is unused by FnF v1).
--   • is_compoff BOOL DEFAULT false — the comp-off leave-type marker (USED by Day 9, seeded here so
--     the column exists before either money day; additive + default-false = inert until Day 9).
--
-- This is a PURE ADDITIVE ALTER on the ALREADY-RLS-enabled leave_types table (it is in the db/rls.sql
-- FOREACH from Sprint 13), so it needs NO rls.sql change and sits in migrate-all.js `afterRls`
-- (mirrors migrate-corrections-reason-category.sql — additive columns on an already-RLS table).
--
-- RUN ORDER: independent of the loans/arrears/FnF run order. Registered in migrate-all.js afterRls.
-- ============================================================================

BEGIN;

ALTER TABLE anvatrix.leave_types
  ADD COLUMN IF NOT EXISTS is_encashable BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS is_compoff    BOOLEAN NOT NULL DEFAULT FALSE;

COMMIT;
