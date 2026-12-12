-- DPDP data-subject requests: a tracked response deadline (owner decision, 6-Sep-2026).
--
-- WHY THIS EXISTS. The design asserted "We answer within 30 days" on the privacy
-- pages and on the DSR cards. Three passes removed it (audit class 290, D-304,
-- D-307) for the same reason each time: NOTHING in the product tracked such a
-- window — dpdp_requests had no due, deadline or SLA column, the shipped policy
-- names no period, and the only published commitment is 72 hours to ACKNOWLEDGE
-- on the grievance page. The owner's ruling was "build the backend first, then
-- make the promise" (D-339).
--
-- WHAT THIS DELIBERATELY DOES NOT DO. It does not choose the window. `due_at` is
-- NULLABLE with NO DEFAULT: a request logged today gets NULL unless a response
-- window has been CONFIGURED. No caller can supply one: createSchema in
-- src/routes/dpdpRequests.js is .strict() with no due_at field, so the only writer is
-- config.dpdp.responseDays (DPDP_RESPONSE_DAYS), unset by default. The schema makes
-- tracking POSSIBLE without asserting a
-- number the business has not agreed. Baking "30 days" into a DEFAULT here would
-- recreate the exact defect the three earlier passes removed — this time in a
-- place harder to see. The window belongs in config (config.dpdp.responseDays),
-- unset until the business fixes it.
--
-- SHAPE. Additive and idempotent: ADD COLUMN IF NOT EXISTS on an existing,
-- already-RLS-enabled table, so this registers in `afterRls` and rls.sql needs no
-- change. Repeat runs are an operational no-op; a partially applied state
-- converges. No backfill: historical rows keep NULL, which is truthful — no
-- deadline was ever agreed for them, and inventing one retroactively would be the
-- same lie in a different column.

BEGIN;
SET LOCAL search_path = anvatrix, public;

ALTER TABLE anvatrix.dpdp_requests
  ADD COLUMN IF NOT EXISTS due_at TIMESTAMPTZ;

COMMENT ON COLUMN anvatrix.dpdp_requests.due_at IS
  'When a response is owed, if the tenant has agreed a window. NULL = no deadline was set for this request; the product promises none by default (D-339).';

-- A deadline is only meaningful ahead of the request itself. Guarded so a repeat
-- run neither duplicates nor fails on an already-correct constraint.
ALTER TABLE anvatrix.dpdp_requests
  DROP CONSTRAINT IF EXISTS dpdp_requests_due_after_created_chk;
ALTER TABLE anvatrix.dpdp_requests
  ADD CONSTRAINT dpdp_requests_due_after_created_chk
  CHECK (due_at IS NULL OR due_at >= created_at);

-- The overdue/soonest-due queue the DSR screen will read. PARTIAL on the rows a
-- countdown can apply to: a deadline exists and the request is still open. Keeps
-- the index off the (majority) NULL rows and off closed ones.
CREATE INDEX IF NOT EXISTS ix_dpdp_requests_due_open
  ON anvatrix.dpdp_requests (tenant_id, due_at)
  WHERE due_at IS NOT NULL AND status IN ('pending', 'in_progress');

COMMIT;
