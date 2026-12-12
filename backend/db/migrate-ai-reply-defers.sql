-- ============================================================================
-- AI reply jobs: waiting is not the same as giving up (23-Aug-2026 audit).
--
-- A message that arrived while the agent was paused - a person was replying, the cooldown had not
-- elapsed, the spend cap was full - was marked 'skipped', which is terminal. Nothing ever came back
-- for it. The live trace that started this: a customer asked "aaj ka rate kya h", then "are you
-- there?", then "hello"; all three were skipped inside one pause window, the window lifted at 14:57,
-- and not one of those three questions was ever answered. To the owner the agent simply stopped.
--
-- Those jobs are now DEFERRED instead: put back in the queue with next_attempt_at set to the moment
-- the block actually lifts. `defers` bounds that (a deferral must never burn a delivery attempt, so
-- it cannot be counted in `attempts`) and keeps a wait from becoming an unbounded queue.
-- ============================================================================
ALTER TABLE anvatrix.ai_reply_jobs
  ADD COLUMN IF NOT EXISTS defers INT NOT NULL DEFAULT 0;

-- Claiming orders by next_attempt_at; deferred jobs sit in the future on the same index.
CREATE INDEX IF NOT EXISTS ai_reply_jobs_thread_inbound_idx
  ON anvatrix.ai_reply_jobs (tenant_id, channel, thread_key, inbound_at DESC);

COMMENT ON COLUMN anvatrix.ai_reply_jobs.defers IS
  'How many times this job was put back to wait for a transient block to lift (see jobs/aiReplySweeper.js). Never counts as a delivery attempt.';
