-- ============================================================================
-- Shared Meta App — channel_connections (Day 111 · Phase 3 social lead sources).
-- Per docs/META-SHARED-APP-DECISION.md (2026-06-20): ONE Anvatrix Meta App serves
-- every tenant. Facebook Lead Ads / Messenger / Instagram events all arrive at the
-- single app-level webhook /v1/webhooks/meta with NO tenant id in the URL — the
-- tenant is resolved FROM the payload's account id (FB Page id / IG business id /
-- WA phone_number_id) via THIS table. The per-connection page access token is
-- AES-256-GCM encrypted at rest (services/encrypt.js), exactly like the WhatsApp
-- Cloud creds in tenant_comms_config.
--
-- UNIQUE(platform, external_account_id) is the routing key: a given Page/IG account
-- belongs to exactly ONE tenant, so a shared-app webhook can map page_id → tenant
-- and two tenants can never claim the same account.
--
-- 🚩 OWNER runs (idempotent — creates the table + indexes only):
--     node db/run-sql.js migrate-channel-connections.sql
--     npm run migrate:rls          ← REQUIRED: this is a NEW tenant-scoped table, so it
--                                     must get its tenant_iso_/platform_all_ RLS policies
--                                     (it is appended to the db/rls.sql FOREACH array).
--   migrate-all.js lists this in `beforeRls`, so a fresh-DB `npm run migrate:all`
--   creates it before the RLS step automatically.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.channel_connections (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id),
  platform            TEXT NOT NULL CHECK (platform IN ('whatsapp', 'facebook', 'instagram')),
  -- The routing key Meta puts in webhook payloads (entry[].id): FB Page id, IG business
  -- account id, or WA phone_number_id. Resolved → tenant on the shared-app webhook.
  external_account_id TEXT NOT NULL,
  page_token_enc      TEXT,          -- Page/long-lived access token, AES-256-GCM "iv:tag:ct" hex
  fb_page_id          TEXT,          -- convenience mirror for Facebook (== external_account_id)
  fb_page_name        TEXT,
  waba_id             TEXT,
  phone_number_id     TEXT,
  ig_business_id      TEXT,
  ig_username         TEXT,
  status              TEXT NOT NULL DEFAULT 'active'
                        CHECK (status IN ('active', 'revoked', 'token_expired', 'error')),
  scopes              JSONB NOT NULL DEFAULT '[]'::jsonb,
  subscribed_fields   JSONB NOT NULL DEFAULT '[]'::jsonb,
  capabilities        JSONB NOT NULL DEFAULT '{}'::jsonb,
  last_error          TEXT,
  last_synced_at      TIMESTAMPTZ,
  connected_by        UUID,          -- the admin user who connected it (audit)
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Existing installations may already have the Day-111 base table. Keep this same migration
-- idempotent so the owner can rerun it and gain the client-grade OAuth/readiness fields without a
-- destructive rebuild.
ALTER TABLE anvatrix.channel_connections
  ADD COLUMN IF NOT EXISTS fb_page_name TEXT,
  ADD COLUMN IF NOT EXISTS ig_business_id TEXT,
  ADD COLUMN IF NOT EXISTS subscribed_fields JSONB NOT NULL DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS capabilities JSONB NOT NULL DEFAULT '{}'::jsonb,
  ADD COLUMN IF NOT EXISTS last_error TEXT,
  ADD COLUMN IF NOT EXISTS last_synced_at TIMESTAMPTZ;

-- A Page/account belongs to exactly one tenant — the shared-app routing guarantee.
CREATE UNIQUE INDEX IF NOT EXISTS ux_channel_conn_platform_account
  ON anvatrix.channel_connections (platform, external_account_id);

-- Per-tenant lookup (the Connect page reads "my facebook connection").
CREATE INDEX IF NOT EXISTS ix_channel_conn_tenant_platform
  ON anvatrix.channel_connections (tenant_id, platform);

-- One active account per connector per tenant. Retain older rows as revoked audit
-- records, but never let an unordered stale token drive the Connect page/webhook.
WITH ranked AS (
  SELECT id, row_number() OVER (
    PARTITION BY tenant_id, platform ORDER BY updated_at DESC, created_at DESC, id DESC
  ) AS rn
  FROM anvatrix.channel_connections
  WHERE status = 'active'
)
UPDATE anvatrix.channel_connections c
   SET status='revoked', page_token_enc=NULL, updated_at=now()
  FROM ranked r WHERE c.id=r.id AND r.rn>1;
CREATE UNIQUE INDEX IF NOT EXISTS ux_channel_conn_one_active_per_tenant_platform
  ON anvatrix.channel_connections (tenant_id, platform)
  WHERE status = 'active';

COMMIT;
