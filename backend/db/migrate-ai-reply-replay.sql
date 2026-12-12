-- ============================================================================
-- Never buy the same answer twice (23-Aug-2026 three-channel review).
--
-- fenceJob already stores the generated reply on the job immediately before the send. When the send
-- then failed for a retryable reason - a Cloud API 503, a 429, a connection refused - the retry
-- re-entered the runtime and called the model AGAIN, so one customer message could be paid for four
-- times over while its answer sat unused in the row.
--
-- `replay` is written at the same instant as reply_text: its presence is proof that a COMPLETE
-- answer was ready and the attempt died at the send, which is the only case where replaying the
-- stored text is safe. It carries the two decisions the ledger cannot re-derive afterwards - whether
-- that reply was a handover, and whether it carried the first-ever AI disclosure.
-- ============================================================================
ALTER TABLE anvatrix.ai_reply_jobs
  ADD COLUMN IF NOT EXISTS replay JSONB;

COMMENT ON COLUMN anvatrix.ai_reply_jobs.replay IS
  'Set by fenceJob with {handoff, disclose} when a generated reply is about to be sent. Present = the answer is already paid for; a retry replays it instead of calling the model again.';
