-- RETIRED / INTENTIONAL NO-OP (2026-07-11)
--
-- Older builds guessed that every `missed` call with duration > 0 was incoming. Production
-- evidence proved duration cannot determine call direction. New sync code copies Android
-- CallLog.Calls.TYPE exactly and heals a deduped row only from an authoritative device re-sync.
-- Keep this filename for migrate-all ordering compatibility; never bulk-guess historical types.

SELECT 1;
