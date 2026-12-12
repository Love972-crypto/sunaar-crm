-- ============================================================================
-- Day 107 (§7.8) — constrain anvatrix.notifications.priority to the catalogue values.
-- ============================================================================
-- The dispatcher (services/notify.js dispatch) + the sweepers only ever write HIGH/MED/LOW
-- (the eventTypes.js catalogue), and the column already DEFAULTs to 'MED'. This CHECK makes a
-- stray value impossible going forward. Optional hardening — the feature works without it.
--
-- Idempotent + safe: every existing row is already HIGH or MED. Added NOT VALID then VALIDATEd
-- so the table is never long-locked, and any unexpected legacy value surfaces loudly at VALIDATE
-- time rather than silently. Additive ALTER on an already-RLS-enabled table → registered in
-- migrate-all.js `afterRls`.
--
-- OWNER-HAND: Vipin runs this — `node db/run-sql.js migrate-notif-priority-check.sql`
--             (or `npm run migrate:all`). The dispatcher does NOT depend on it.

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'notifications_priority_check'
      AND conrelid = 'anvatrix.notifications'::regclass
  ) THEN
    ALTER TABLE anvatrix.notifications
      ADD CONSTRAINT notifications_priority_check
      CHECK (priority IN ('HIGH', 'MED', 'LOW')) NOT VALID;
    ALTER TABLE anvatrix.notifications
      VALIDATE CONSTRAINT notifications_priority_check;
  END IF;
END $$;
