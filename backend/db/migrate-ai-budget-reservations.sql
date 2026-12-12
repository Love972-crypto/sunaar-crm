-- ============================================================================
-- Atomic AI spend caps (audit 26-Aug-2026, P0-2).
--
-- THE GAP: services/aiAgents.js budgetStatus() is a pure READ - SUM(...) over ai_usage_events - and
-- the caller checks it BEFORE the provider call while the actual spend is written AFTER it, by
-- recordUsage(). Between those two moments the spend is invisible, so two workers both read
-- "under the cap", both generate, and the agent's daily/monthly ceiling is passed. Nothing in the
-- read-then-write pair is atomic.
--
-- Today a single always-on instance with a sequential drain cannot interleave those steps, so this
-- is a scaling landmine rather than a live overspend. It becomes real with a second worker.
--
-- THE FIX: reserve first, settle after. A reservation is a claim on the cap that is visible to
-- every other worker the instant it commits, so the check becomes
--     used (ai_usage_events) + reserved (this table) + requested  <=  cap
-- evaluated under pg_advisory_xact_lock(tenant, agent) - the same serialisation the call-recording
-- multipart init already uses. The reservation is deleted once the real usage row exists (it would
-- otherwise double-count), and expires_at frees a claim whose worker died mid-call.
--
-- Deliberately NOT a per-period bucket table: the authoritative spend already lives in
-- ai_usage_events, and a second running total would be a cache that can disagree with it. This table
-- holds only IN-FLIGHT claims, so it stays tiny and self-clearing.
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.ai_budget_reservations (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  agent_id        UUID NOT NULL REFERENCES anvatrix.ai_agents(id) ON DELETE CASCADE,
  job_id          UUID,                                   -- transient; no FK, a reaped job must not block a release
  feature         TEXT NOT NULL DEFAULT 'reply',          -- reply | embedding | playground | evaluation
  est_tokens      INTEGER NOT NULL DEFAULT 0 CHECK (est_tokens >= 0),
  est_cost_inr    NUMERIC(12,4) NOT NULL DEFAULT 0 CHECK (est_cost_inr >= 0),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at      TIMESTAMPTZ NOT NULL
);

-- The hot path: "what is currently reserved for this agent". Partial on the live window so an
-- un-reaped expired row never slows the check down.
CREATE INDEX IF NOT EXISTS ix_ai_budget_reservations_live
  ON anvatrix.ai_budget_reservations (tenant_id, agent_id, expires_at);

CREATE INDEX IF NOT EXISTS ix_ai_budget_reservations_job
  ON anvatrix.ai_budget_reservations (tenant_id, job_id)
  WHERE job_id IS NOT NULL;
