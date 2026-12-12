-- ============================================================================
-- AI agents — cost savings (22-Aug-2026, owner ask "client ka paisa bachao").
-- TWO features, one additive migration (ALTERs on already-RLS-enabled tables → afterRls, NO new
-- rls.sql FOREACH entry):
--
--   1. FAQ direct answers — a customer question that matches a stored FAQ entry (exact / fuzzy /
--      semantic) is answered from the answer text itself, with NO model call at all (₹0). FAQ
--      documents now store one chunk per Q&A pair carrying the question, its normalised form and
--      the answer, so the match is on the QUESTION and the reply is the admin's own wording.
--
--   2. Prompt caching bookkeeping — providers bill cached input tokens at a fraction (Anthropic
--      reads 0.1x / writes 1.25x, OpenAI + Gemini automatic) so the ledger needs the cache-write
--      count next to the existing tokens_cached, and every reply records WHERE it came from
--      (model | faq) for the "free replies" reporting.
--
-- Idempotent; owner runs `npm run migrate:all`.
-- ============================================================================
BEGIN;

-- ---- 1) FAQ pairs on knowledge chunks ---------------------------------------------------------
ALTER TABLE anvatrix.ai_knowledge_chunks
  ADD COLUMN IF NOT EXISTS kind          TEXT NOT NULL DEFAULT 'text',  -- text | faq
  ADD COLUMN IF NOT EXISTS question      TEXT,                          -- FAQ: the question as written
  ADD COLUMN IF NOT EXISTS question_norm TEXT,                          -- lowercase, punctuation-free (matching)
  ADD COLUMN IF NOT EXISTS answer        TEXT;                          -- FAQ: what we send verbatim

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.ai_knowledge_chunks'::regclass AND conname = 'ai_knowledge_chunks_kind_chk'
  ) THEN
    ALTER TABLE anvatrix.ai_knowledge_chunks
      ADD CONSTRAINT ai_knowledge_chunks_kind_chk CHECK (kind IN ('text', 'faq'));
  END IF;
END $$;

-- Exact-match lookup (the zero-cost path: a repeat question never touches an LLM).
CREATE INDEX IF NOT EXISTS ix_ai_knowledge_faq_norm
  ON anvatrix.ai_knowledge_chunks (tenant_id, question_norm)
  WHERE kind = 'faq';

-- Fuzzy lookup (typos: "timming" → "timing"). pg_trgm is optional: without it the service uses
-- exact + semantic matching only.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_trgm') THEN
    EXECUTE 'CREATE INDEX IF NOT EXISTS ix_ai_knowledge_faq_trgm
               ON anvatrix.ai_knowledge_chunks USING gin (question_norm gin_trgm_ops)
              WHERE kind = ''faq''';
  ELSE
    RAISE NOTICE 'pg_trgm missing: fuzzy FAQ matching disabled (exact + semantic still work)';
  END IF;
END $$;

-- ---- 2) Agent settings + ledger ---------------------------------------------------------------
ALTER TABLE anvatrix.ai_agents
  -- Answer a matching FAQ without calling the model (free). ON by default: it is cheaper AND more
  -- accurate than paraphrasing an answer the owner already wrote.
  ADD COLUMN IF NOT EXISTS faq_direct_answer BOOLEAN NOT NULL DEFAULT TRUE,
  -- Last time this agent answered anyone: drives the prompt-cache hint (a cached prefix only pays
  -- off while it is still warm) and "last active" in the UI.
  ADD COLUMN IF NOT EXISTS last_reply_at     TIMESTAMPTZ;

-- Where the reply came from, for /jobs debugging: model | faq.
ALTER TABLE anvatrix.ai_reply_jobs
  ADD COLUMN IF NOT EXISTS reply_source TEXT;

ALTER TABLE anvatrix.ai_usage_events
  ADD COLUMN IF NOT EXISTS answer_source      TEXT NOT NULL DEFAULT 'model',  -- model | faq
  ADD COLUMN IF NOT EXISTS tokens_cache_write INTEGER NOT NULL DEFAULT 0;     -- Anthropic cache_creation

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.ai_usage_events'::regclass AND conname = 'ai_usage_events_answer_source_chk'
  ) THEN
    ALTER TABLE anvatrix.ai_usage_events
      ADD CONSTRAINT ai_usage_events_answer_source_chk CHECK (answer_source IN ('model', 'faq'));
  END IF;
END $$;

COMMIT;
