-- Call hangup clock (production timing + recording match).
--
-- Android CallLog exposes DATE + DURATION only. Some OEMs store hangup in DATE,
-- so DATE+DURATION is not an honest end. The device now sends optional
-- started_at / ended_at / connected_at from PHONE_STATE. Identity stays
-- device_call_id + occurred_at (never rewritten here).
--
-- Additive ADD COLUMN IF NOT EXISTS on the already-RLS call_logs table → afterRls,
-- NO rls.sql change. Repeat runs are an operational no-op. No backfill: historical
-- rows keep NULL and reports fall back to occurred_at / occurred_at+duration.

BEGIN;
SET LOCAL search_path = anvatrix, public;

ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS started_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS ended_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS connected_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS timing_source TEXT;

ALTER TABLE anvatrix.call_logs
  DROP CONSTRAINT IF EXISTS call_logs_call_timing_range_check;
ALTER TABLE anvatrix.call_logs
  ADD CONSTRAINT call_logs_call_timing_range_check
  CHECK (started_at IS NULL OR ended_at IS NULL OR ended_at >= started_at);

ALTER TABLE anvatrix.call_logs
  DROP CONSTRAINT IF EXISTS call_logs_timing_source_check;
ALTER TABLE anvatrix.call_logs
  ADD CONSTRAINT call_logs_timing_source_check
  CHECK (timing_source IS NULL OR timing_source IN ('phone_state', 'call_log_inferred'));

COMMIT;
