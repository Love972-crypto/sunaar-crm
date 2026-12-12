-- ============================================================================
-- AI knowledge isolation (audit 26-Aug-2026, P0-5).
--
-- THE BUG: ai_knowledge_docs.agent_id was declared
--     agent_id UUID REFERENCES anvatrix.ai_agents(id) ON DELETE SET NULL  -- NULL = shared
-- and retrieval scoped with `(d.agent_id IS NULL OR d.agent_id = $agent)`. Those two facts
-- together mean deleting an agent SET its private documents' agent_id to NULL — which the
-- retrieval predicate reads as "shared with every agent". An ordinary admin action (delete an
-- agent) silently published that agent's private knowledge to every other agent in the tenant.
--
-- THE FIX: make the sharing decision EXPLICIT instead of inferring it from a nullable FK.
--   scope='shared' → every agent may retrieve it (agent_id is irrelevant).
--   scope='agent'  → only agent_id may retrieve it.
-- Retrieval becomes `(d.scope='shared' OR (d.scope='agent' AND d.agent_id = $agent))`, so a
-- deleted agent's document (scope='agent', agent_id NULL after the FK fires) matches NOTHING.
-- It is orphaned and invisible — fail-closed — instead of being shared. The row is deliberately
-- KEPT so an admin can reassign, explicitly share, or delete it.
--
-- Backfill is deliberately semantics-preserving: rows that are NULL today already behave as
-- shared, so they stay shared. Only rows that already name an agent become scope='agent'.
-- ============================================================================

ALTER TABLE anvatrix.ai_knowledge_docs
  ADD COLUMN IF NOT EXISTS scope TEXT NOT NULL DEFAULT 'shared';

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.ai_knowledge_docs'::regclass
       AND conname = 'ck_ai_knowledge_docs_scope'
  ) THEN
    ALTER TABLE anvatrix.ai_knowledge_docs
      ADD CONSTRAINT ck_ai_knowledge_docs_scope CHECK (scope IN ('shared', 'agent'));
  END IF;
END $$;

-- Preserve today's behaviour exactly: a document that already names an agent was private to it;
-- a NULL one was already shared with everybody and stays that way.
UPDATE anvatrix.ai_knowledge_docs
   SET scope = 'agent'
 WHERE agent_id IS NOT NULL AND scope <> 'agent';

-- A scoped document MUST name an agent while that agent exists. Once the agent is deleted the FK
-- sets agent_id NULL and the row becomes orphaned — still scope='agent', so still unreachable by
-- retrieval. This is why the constraint is NOT `scope='agent' => agent_id IS NOT NULL`.
CREATE INDEX IF NOT EXISTS ix_ai_knowledge_docs_scope
  ON anvatrix.ai_knowledge_docs (tenant_id, scope, agent_id);

-- Orphaned scoped documents an admin still has to decide about (reassign / share / delete).
CREATE INDEX IF NOT EXISTS ix_ai_knowledge_docs_orphaned
  ON anvatrix.ai_knowledge_docs (tenant_id, created_at DESC)
  WHERE scope = 'agent' AND agent_id IS NULL;
