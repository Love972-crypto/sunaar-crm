-- ============================================================================
-- AI Agents — knowledge base (22-Aug-2026). Tenant-scoped documents (pasted text, FAQ entries,
-- web pages, uploaded TXT / MD / CSV / DOCX / PDF) split into chunks the agent retrieves at reply
-- time: full-text search (always) + pgvector cosine when the tenant's provider has embeddings.
-- Both tables are appended to db/rls.sql FOREACH and registered in migrate-all.js beforeRls.
-- The embedding column is an UNTYPED vector (dimensions differ per provider: OpenAI 1536, Gemini /
-- Ollama 768); rows are compared only within one embedding_model, so dimensions always match.
-- ============================================================================
BEGIN;

-- pgvector is OPTIONAL: without it the knowledge base runs on full-text search only (the service
-- probes pg_extension at runtime). Installed into public on fresh databases; an existing install in
-- any schema is left where it is.
DO $$
BEGIN
  BEGIN
    EXECUTE 'CREATE EXTENSION IF NOT EXISTS vector SCHEMA public';
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'pgvector unavailable (%): AI knowledge base will use full-text search only', SQLERRM;
  END;
END $$;

CREATE TABLE IF NOT EXISTS anvatrix.ai_knowledge_docs (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  agent_id         UUID REFERENCES anvatrix.ai_agents(id) ON DELETE SET NULL,   -- NULL = shared by every agent
  source_type      TEXT NOT NULL CHECK (source_type IN ('text','faq','url','file')),
  title            TEXT NOT NULL,
  source_url       TEXT,
  r2_key           TEXT,
  file_name        TEXT,
  mime_type        TEXT,
  size_bytes       INTEGER,
  content_hash     TEXT,
  char_count       INTEGER NOT NULL DEFAULT 0,
  chunk_count      INTEGER NOT NULL DEFAULT 0,
  embedding_model  TEXT,                                   -- '<provider>:<model>' when embedded
  status           TEXT NOT NULL DEFAULT 'ready' CHECK (status IN ('ready','failed')),
  last_error       TEXT,
  created_by       UUID,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_ai_knowledge_docs_tenant ON anvatrix.ai_knowledge_docs (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS anvatrix.ai_knowledge_chunks (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  doc_id           UUID NOT NULL REFERENCES anvatrix.ai_knowledge_docs(id) ON DELETE CASCADE,
  agent_id         UUID,
  chunk_index      INTEGER NOT NULL,
  heading          TEXT,
  content          TEXT NOT NULL,
  token_estimate   INTEGER NOT NULL DEFAULT 0,
  tsv              TSVECTOR GENERATED ALWAYS AS (to_tsvector('simple', coalesce(heading, '') || ' ' || content)) STORED,
  embedding_model  TEXT,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_ai_knowledge_chunks_doc ON anvatrix.ai_knowledge_chunks (tenant_id, doc_id, chunk_index);
CREATE INDEX IF NOT EXISTS ix_ai_knowledge_chunks_tsv ON anvatrix.ai_knowledge_chunks USING GIN (tsv);

-- The embedding column only when the vector type exists (public or anvatrix — both on the search
-- path). Untyped on purpose: dimensions differ per provider and rows are compared per embedding_model.
DO $$
BEGIN
  IF to_regtype('vector') IS NOT NULL THEN
    EXECUTE 'ALTER TABLE anvatrix.ai_knowledge_chunks ADD COLUMN IF NOT EXISTS embedding vector';
  ELSE
    RAISE NOTICE 'vector type missing: ai_knowledge_chunks.embedding not created (full-text only)';
  END IF;
END $$;

COMMIT;
