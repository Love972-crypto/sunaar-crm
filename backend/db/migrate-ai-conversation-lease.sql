-- ============================================================================
-- AI conversation lease (audit 26-Aug-2026, P0-1).
--
-- THE GAP: jobs/aiReplySweeper.js claims a JOB row (FOR UPDATE ... SKIP LOCKED) but nothing holds
-- the CONVERSATION across generate -> send. lockConversation() does take SELECT ... FOR UPDATE, yet
-- that transaction COMMITS before the LLM call, so two workers holding two different jobs on the
-- same thread can both pass the decision block, both pay for a generation, and both send. The
-- customer gets two replies to one backlog, possibly out of order.
--
-- Today a single always-on instance with a strictly sequential drain (the `running` guard in tick())
-- makes that unreachable - which is why this is a scaling landmine rather than a live incident. It
-- becomes real the moment a second instance exists, and that is exactly the kind of change nobody
-- remembers to re-audit.
--
-- THE FIX: one durable lease on the conversation itself.
--   processing_job_id  - the job currently allowed to generate and send on this thread
--   lease_expires_at   - so a worker killed mid-generation cannot wedge the thread forever
-- A second job on the same conversation cannot take the lease and DEFERS (it keeps its question,
-- it is not dropped). The send fence additionally requires the sender to still hold the lease, so
-- even a resurrected worker cannot deliver after its lease lapsed.
--
-- Additive and back-compatible: the sweeper probes for these columns and runs its previous path
-- when they are absent, so a server that pulls the code before migrate:all keeps working.
-- ============================================================================

ALTER TABLE anvatrix.ai_conversations
  ADD COLUMN IF NOT EXISTS processing_job_id UUID;

ALTER TABLE anvatrix.ai_conversations
  ADD COLUMN IF NOT EXISTS lease_expires_at TIMESTAMPTZ;

-- Deliberately NOT a foreign key to ai_reply_jobs: the lease is a transient claim, and a retention
-- sweep that reaps an old job row must never be blocked by, or cascade into, a live conversation.
-- A stale id is harmless - it only ever matches the holder, and lease_expires_at frees it anyway.

-- Finds an expired lease to reclaim without scanning the whole table.
CREATE INDEX IF NOT EXISTS ix_ai_conversations_lease
  ON anvatrix.ai_conversations (tenant_id, lease_expires_at)
  WHERE processing_job_id IS NOT NULL;
