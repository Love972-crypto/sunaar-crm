-- ════════════════════════════════════════════════════════════════════════════════
-- Day 182 — Enterprise SCIM 2.0 provisioning (Users-only). Per-tenant IdP push config
-- (one row per tenant). The IdP (Azure AD / Okta) calls /scim/v2/* with a long-lived
-- BEARER TOKEN to create / update / deactivate users automatically.
--
-- SECURITY: only the token's SHA-256 HASH is stored (never the plaintext — mirrors
-- refresh_tokens.token_hash / email_verification_tokens). The plaintext is shown to the
-- admin exactly ONCE at mint/rotate time and can never be re-displayed. `token_hint` is
-- the last 6 chars for "which token is this" UX only (not a secret).
--
-- A SCIM-provisioned user's role can NEVER be super_admin/admin (the SAFE_JIT_ROLES
-- invariant from services/ssoProvision.js is re-enforced in the route) — the IdP is
-- trusted to say WHO, never to grant privilege.
--
-- OWNER RUN ORDER:
--   1) cd backend && node db/run-sql.js migrate-tenant-scim-config.sql
--   2) npm run migrate:rls          (rls.sql now lists 'tenant_scim_config')
--   3) restart the backend
-- ADDITIVE (a new table only) — safe to run live. Or just: npm run migrate:all
-- ════════════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.tenant_scim_config (
  tenant_id     UUID PRIMARY KEY REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  enabled       BOOLEAN NOT NULL DEFAULT FALSE,
  token_hash    TEXT,                            -- SHA-256(bearer token). NULL = no token minted yet.
  token_hint    TEXT,                            -- last 6 chars of the plaintext, for admin UX only
  token_minted_at TIMESTAMPTZ,
  default_role  TEXT NOT NULL DEFAULT 'user',    -- role for a SCIM-created user (never super_admin/admin)
  default_branch_id UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL, -- optional home branch
  last_used_at  TIMESTAMPTZ,                      -- updated (best-effort) when the IdP last called
  created_by    UUID,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Fast bearer-token → tenant lookup on the public SCIM path (hash is unique in practice;
-- a partial index keeps NULL (un-minted) rows out of the way).
CREATE UNIQUE INDEX IF NOT EXISTS ux_scim_token_hash
  ON anvatrix.tenant_scim_config (token_hash) WHERE token_hash IS NOT NULL;

-- Trace which users the IdP provisioned (nullable, additive) so a SCIM deactivate can find
-- its own rows and an admin can tell SCIM-managed users apart from hand-created ones.
ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS scim_external_id TEXT,   -- the IdP's stable user id (externalId)
  ADD COLUMN IF NOT EXISTS scim_managed     BOOLEAN NOT NULL DEFAULT FALSE;

-- One IdP externalId maps to at most one user per tenant (idempotent create on redelivery).
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_scim_external
  ON anvatrix.users (tenant_id, scim_external_id) WHERE scim_external_id IS NOT NULL;
