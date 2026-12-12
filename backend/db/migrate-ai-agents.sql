-- ============================================================================
-- AI Agents (owner ask 22-Aug-2026) — in-app chatbot builder with bring-your-own LLM keys.
-- FIVE tenant-scoped tables (ALL appended to db/rls.sql FOREACH + registered in migrate-all.js
-- beforeRls; omitting one = silent cross-tenant leak):
--   ai_agents          — one row per agent: provider/model/key (encrypted), instructions, tone,
--                        disclosure/handoff policy, token + cost caps, loop guards.
--   ai_agent_channels  — which channel/account an agent answers (whatsapp | facebook | instagram);
--                        one live binding per (tenant, channel, account).
--   ai_conversations   — per-thread state (ai | human | paused), summary memory, counters.
--                        Keyed (channel, thread_key): whatsapp → phone_e164, social → social_threads.id.
--                        customer_id is OPTIONAL (social DMs never auto-create customers).
--   ai_reply_jobs      — durable queue: ONE job per inbound provider message id (UNIQUE), enqueued
--                        inside the inbound-log transaction, drained out-of-band by
--                        jobs/aiReplySweeper.js (SKIP LOCKED claim, lease, backoff, dead-letter).
--   ai_usage_events    — token/cost ledger per LLM call (reply / playground / validate / summary).
-- Idempotent; owner runs `npm run migrate:all` (includes migrate:rls).
-- ============================================================================
BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.ai_agents (
  id                          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name                        TEXT NOT NULL,
  description                 TEXT,
  enabled                     BOOLEAN NOT NULL DEFAULT FALSE,          -- per-tenant opt-in (OFF by default)
  provider                    TEXT NOT NULL
                                CHECK (provider IN ('openai','anthropic','gemini','openrouter','groq','xai','ollama','openai_compatible')),
  model                       TEXT NOT NULL,
  base_url                    TEXT,                                    -- custom endpoint (ollama / openai_compatible only)
  api_key_enc                 TEXT,                                    -- services/encrypt.js "iv:tag:ct"; NULL = none (local servers)
  extra_headers_enc           TEXT,                                    -- encrypted JSON map (tunnel / proxy auth)
  instructions                TEXT NOT NULL DEFAULT '',
  tone                        TEXT NOT NULL DEFAULT 'friendly'
                                CHECK (tone IN ('friendly','professional','concise','warm','playful')),
  language                    TEXT NOT NULL DEFAULT 'auto',            -- auto | en | hi | hinglish | ...
  business_name               TEXT,
  disclosure_enabled          BOOLEAN NOT NULL DEFAULT TRUE,
  disclosure_text             TEXT,
  handoff_enabled             BOOLEAN NOT NULL DEFAULT TRUE,
  handoff_keywords            TEXT[] NOT NULL DEFAULT ARRAY['human','agent','representative','real person','call me','talk to someone','insaan','baat karni','baat karna'],
  handoff_message             TEXT,
  temperature                 NUMERIC(3,2) NOT NULL DEFAULT 0.40 CHECK (temperature >= 0 AND temperature <= 2),
  max_output_tokens           INTEGER NOT NULL DEFAULT 400 CHECK (max_output_tokens BETWEEN 32 AND 8192),
  max_context_messages        INTEGER NOT NULL DEFAULT 20 CHECK (max_context_messages BETWEEN 2 AND 100),
  daily_token_cap             INTEGER CHECK (daily_token_cap IS NULL OR daily_token_cap > 0),
  monthly_token_cap           INTEGER CHECK (monthly_token_cap IS NULL OR monthly_token_cap > 0),
  monthly_cost_cap_inr        NUMERIC(12,2) CHECK (monthly_cost_cap_inr IS NULL OR monthly_cost_cap_inr > 0),
  max_replies_per_day         INTEGER NOT NULL DEFAULT 40 CHECK (max_replies_per_day BETWEEN 1 AND 1000),  -- per conversation
  reply_cooldown_seconds      INTEGER NOT NULL DEFAULT 2 CHECK (reply_cooldown_seconds BETWEEN 0 AND 3600),
  human_pause_minutes         INTEGER NOT NULL DEFAULT 120 CHECK (human_pause_minutes BETWEEN 0 AND 10080),
  knowledge_enabled           BOOLEAN NOT NULL DEFAULT TRUE,
  last_validated_at           TIMESTAMPTZ,
  last_error                  TEXT,
  created_by                  UUID,
  created_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_ai_agents_tenant ON anvatrix.ai_agents (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS anvatrix.ai_agent_channels (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  agent_id            UUID NOT NULL REFERENCES anvatrix.ai_agents(id) ON DELETE CASCADE,
  channel             TEXT NOT NULL CHECK (channel IN ('whatsapp','facebook','instagram')),
  account_external_id TEXT,                                            -- NULL = every account on that channel
  enabled             BOOLEAN NOT NULL DEFAULT TRUE,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_ai_agent_channels_agent ON anvatrix.ai_agent_channels (tenant_id, agent_id);
-- One live agent per (tenant, channel, account); a wildcard binding is the key '*'.
CREATE UNIQUE INDEX IF NOT EXISTS ux_ai_agent_channels_live
  ON anvatrix.ai_agent_channels (tenant_id, channel, COALESCE(account_external_id, '*'))
  WHERE enabled;

CREATE TABLE IF NOT EXISTS anvatrix.ai_conversations (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  channel             TEXT NOT NULL CHECK (channel IN ('whatsapp','facebook','instagram')),
  thread_key          TEXT NOT NULL,
  customer_id         UUID,
  agent_id            UUID REFERENCES anvatrix.ai_agents(id) ON DELETE SET NULL,
  state               TEXT NOT NULL DEFAULT 'ai' CHECK (state IN ('ai','human','paused')),
  state_reason        TEXT,
  state_changed_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  state_changed_by    UUID,
  resume_at           TIMESTAMPTZ,                                     -- when a human pause lifts automatically
  summary             TEXT,                                            -- rolling memory (older turns compacted)
  disclosure_sent_at  TIMESTAMPTZ,
  last_inbound_at     TIMESTAMPTZ,
  last_ai_reply_at    TIMESTAMPTZ,
  ai_reply_count      INTEGER NOT NULL DEFAULT 0,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, channel, thread_key)
);
CREATE INDEX IF NOT EXISTS ix_ai_conversations_customer ON anvatrix.ai_conversations (tenant_id, customer_id) WHERE customer_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_ai_conversations_recent ON anvatrix.ai_conversations (tenant_id, updated_at DESC);

CREATE TABLE IF NOT EXISTS anvatrix.ai_reply_jobs (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  channel             TEXT NOT NULL CHECK (channel IN ('whatsapp','facebook','instagram')),
  thread_key          TEXT NOT NULL,
  external_message_id TEXT NOT NULL,                                   -- wamid / Meta mid (idempotency key)
  account_external_id TEXT,                                            -- phone_number_id / page id / ig id
  customer_id         UUID,
  social_thread_id    UUID,
  inbound_comm_id     UUID,
  inbound_type        TEXT,
  inbound_text        TEXT,
  inbound_at          TIMESTAMPTZ,
  status              TEXT NOT NULL DEFAULT 'pending'
                        CHECK (status IN ('pending','processing','sending','done','skipped','error','dead')),
  attempts            INTEGER NOT NULL DEFAULT 0,
  next_attempt_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_attempt_at     TIMESTAMPTZ,
  last_error          TEXT,
  skip_reason         TEXT,
  agent_id            UUID,
  conversation_id     UUID,
  reply_text          TEXT,
  reply_external_id   TEXT,
  usage_event_id      UUID,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, channel, external_message_id)
);
CREATE INDEX IF NOT EXISTS ix_ai_reply_jobs_claim
  ON anvatrix.ai_reply_jobs (next_attempt_at) WHERE status IN ('pending','error','processing','sending');
CREATE INDEX IF NOT EXISTS ix_ai_reply_jobs_thread ON anvatrix.ai_reply_jobs (tenant_id, channel, thread_key, created_at DESC);

CREATE TABLE IF NOT EXISTS anvatrix.ai_usage_events (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  agent_id         UUID,
  conversation_id  UUID,
  customer_id      UUID,
  job_id           UUID,
  user_id          UUID,
  feature          TEXT NOT NULL CHECK (feature IN ('reply','playground','validate','summary','embedding')),
  provider         TEXT NOT NULL,
  model            TEXT NOT NULL,
  tokens_in        INTEGER NOT NULL DEFAULT 0,
  tokens_out       INTEGER NOT NULL DEFAULT 0,
  tokens_cached    INTEGER NOT NULL DEFAULT 0,
  cost_usd         NUMERIC(12,6) NOT NULL DEFAULT 0,
  cost_inr         NUMERIC(12,4) NOT NULL DEFAULT 0,
  latency_ms       INTEGER,
  status           TEXT NOT NULL DEFAULT 'ok' CHECK (status IN ('ok','error','denied')),
  error            TEXT,
  billing_month    DATE NOT NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_ai_usage_month ON anvatrix.ai_usage_events (tenant_id, billing_month);
CREATE INDEX IF NOT EXISTS ix_ai_usage_agent ON anvatrix.ai_usage_events (tenant_id, agent_id, created_at DESC);

COMMIT;
