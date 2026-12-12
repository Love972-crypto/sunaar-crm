-- Preserve Android CallLog.Calls.TYPE faithfully. Only a genuine MISSED_TYPE belongs in the
-- Missed KPI; rejected, blocked and voicemail rows remain auditable without inflating it.
SET search_path = anvatrix, public;

ALTER TABLE anvatrix.call_logs
  DROP CONSTRAINT IF EXISTS call_logs_call_type_check;

ALTER TABLE anvatrix.call_logs
  ADD CONSTRAINT call_logs_call_type_check
  CHECK (call_type IN (
    'incoming', 'outgoing', 'missed', 'rejected', 'blocked', 'voicemail', 'unknown'
  ));

