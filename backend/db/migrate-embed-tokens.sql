-- ════════════════════════════════════════════════════════════════════════════════
-- Day 179 — Embed dashboards (public, read-only iframe of a tenant's AGGREGATE report).
--
-- An admin mints an OPAQUE, revocable token for one (tenant, report_key). The public URL
-- /embed/<token> returns ONLY that one aggregate report — no auth, no PII. Allowed report_keys are
-- restricted (funnel | source_performance) at the API layer; an embed token can never name anything else.
-- Revocation = is_active=false (instant, no key rotation). Optional expiry + optional domain allow-list.
--
-- OWNER RUN ORDER:
--   1) cd backend && node db/run-sql.js migrate-embed-tokens.sql
--   2) npm run migrate:rls           (rls.sql now lists 'embed_tokens')
--   3) restart the backend
-- Plus an INFRA step for framing (see docs/DAY179-EMBED-DESIGN.md): nginx must send
--   `Content-Security-Policy: frame-ancestors *` (or an allow-list) for the /embed/* path ONLY, while
--   the rest of the app keeps X-Frame-Options: SAMEORIGIN. ADDITIVE migration — safe to run live.
-- ════════════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.embed_tokens (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  report_key      TEXT NOT NULL,                 -- funnel | source_performance (allow-list enforced in code)
  token           TEXT NOT NULL UNIQUE,          -- opaque high-entropy public id (base64url, 192-bit)
  label           TEXT,                          -- admin's note ("Investor deck", "Partner site")
  is_active       BOOLEAN NOT NULL DEFAULT TRUE, -- revoke = false (instant)
  allowed_domains TEXT[] NOT NULL DEFAULT '{}',  -- optional frame-ancestors allow-list (empty = any)
  expires_at      TIMESTAMPTZ,                   -- optional auto-expiry (default none)
  created_by      UUID,
  last_viewed_at  TIMESTAMPTZ,                   -- best-effort usage signal for the admin
  view_count      BIGINT NOT NULL DEFAULT 0,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Public hot path: look up an active token by its opaque id.
CREATE INDEX IF NOT EXISTS ix_embed_tokens_token ON anvatrix.embed_tokens (token);
-- Admin list per tenant (newest first).
CREATE INDEX IF NOT EXISTS ix_embed_tokens_tenant ON anvatrix.embed_tokens (tenant_id, created_at DESC);
