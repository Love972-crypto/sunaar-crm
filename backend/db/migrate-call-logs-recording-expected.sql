-- Call-recording reliability audit 21-Aug-2026 — the reconciliation primitive.
--
-- The device's /sync recording claim was previously consumed only into the transient
-- pending_recordings response array: once the device-side upload job died (force-stop,
-- auth-dead self-disable, app-data clear), the server held no durable record that audio
-- was ever promised, so a call with lost audio was bit-for-bit identical to a call that
-- never had a recording. The server could not enumerate, age, alert on, or re-request
-- missing recordings — the root observability hole behind "recording kabhi aayi hi nahi".
--
-- recording_expected_at persists the promise inside the same /sync transaction that
-- stores the call. recording_missing_reason records a device-reported terminal loss
-- (e.g. 'source_file_missing') so a permanently lost recording becomes an explicit,
-- queryable state. Rows with an unfulfilled promise are re-offered to the device via
-- wanted_recordings on every /sync and /heartbeat response.
--
-- Additive ADD COLUMN IF NOT EXISTS on the already-RLS call_logs table → afterRls,
-- NO rls.sql change.
SET search_path = anvatrix, public;

ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS recording_expected_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS recording_missing_reason TEXT;

-- wanted_recordings sweep: promised-but-unfulfilled rows per agent, oldest first.
CREATE INDEX IF NOT EXISTS ix_call_logs_recording_expected
  ON anvatrix.call_logs (tenant_id, agent_user_id, recording_expected_at)
  WHERE recording_expected_at IS NOT NULL;
