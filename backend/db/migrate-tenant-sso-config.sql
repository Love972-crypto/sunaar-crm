-- ════════════════════════════════════════════════════════════════════════════════
-- Day 181 — Enterprise SAML 2.0 SSO. Per-tenant IdP config (one row per tenant).
--
-- Anvatrix is the SP; the tenant's Okta/Azure/Google is the IdP. The public SSO endpoints
-- (/v1/auth/sso/:slug/{metadata,login,acs}) read this on adminPool (no session — the ACS is hit by the
-- IdP); the admin config CRUD reads/writes on req.db (RLS → tenant_sso_config is in the rls.sql FOREACH).
-- idp_x509_cert is the TRUST ANCHOR: every assertion's signature is verified against it.
--
-- OWNER RUN ORDER:
--   1) cd backend && node db/run-sql.js migrate-tenant-sso-config.sql
--   2) npm run migrate:rls          (rls.sql now lists 'tenant_sso_config')
--   3) restart the backend
-- ADDITIVE (a new table only) — safe to run live.
-- ════════════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.tenant_sso_config (
  tenant_id       UUID PRIMARY KEY REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  enabled         BOOLEAN NOT NULL DEFAULT FALSE,
  idp_entity_id   TEXT,                          -- the IdP's entityID (issuer we expect)
  idp_sso_url     TEXT,                          -- where we redirect the user to authenticate
  idp_x509_cert   TEXT,                          -- PEM — the IdP signing cert (trust anchor)
  sp_entity_id    TEXT,                          -- our SP entityID for this tenant (derived if null)
  default_role    TEXT NOT NULL DEFAULT 'user', -- role for a JIT-created user (never super_admin/admin)
  jit_create      BOOLEAN NOT NULL DEFAULT TRUE, -- false = only pre-provisioned users may sign in
  allowed_domains TEXT[] NOT NULL DEFAULT '{}',  -- optional email-domain allow-list for JIT
  attr_email      TEXT,                          -- assertion attribute keys (null = nameID / defaults)
  attr_name       TEXT,
  attr_role       TEXT,                          -- reserved (V1 ignores assertion role — escalation guard)
  enforce_sso     BOOLEAN NOT NULL DEFAULT FALSE,-- RESERVED — V1 does NOT enforce this; password login stays ON
  created_by      UUID,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
