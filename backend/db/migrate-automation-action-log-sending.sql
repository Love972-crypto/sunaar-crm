-- ============================================================================
-- Day 124 hardening (code-review fix) — add a 'sending' (in-flight) status to automation_action_log.
--
-- WHY: external actions (send_template / webhook_call) are IRREVERSIBLE. The old fence was
-- check-'done' → send → write-'done'. A process crash AFTER the send succeeded but BEFORE the 'done'
-- write left no 'done' row, so the retry RE-SENT — a double WhatsApp (real money + spam) / double webhook.
-- The fix CLAIMS the slot as 'sending' BEFORE the send: a slot already 'sending' is never re-sent. This
-- turns external delivery from at-least-once into AT-MOST-ONCE (a crash in the send window → a
-- possibly-MISSED send, which for a paid WhatsApp is the safer failure than a double). Transient send
-- errors still record 'failed' and are re-claimable, so they still retry normally.
--
-- Additive + idempotent: drop + re-add the status CHECK to include 'sending'. ALTER on an already-RLS
-- table (no new table, no RLS change) → registered in db/migrate-all.js `afterRls`.
--   🚩 OWNER runs:  node db/run-sql.js migrate-automation-action-log-sending.sql
-- ============================================================================

BEGIN;

ALTER TABLE anvatrix.automation_action_log
  DROP CONSTRAINT IF EXISTS automation_action_log_status_check;

ALTER TABLE anvatrix.automation_action_log
  ADD CONSTRAINT automation_action_log_status_check
  CHECK (status IN ('done', 'failed', 'blocked', 'skipped', 'sending'));

COMMIT;
