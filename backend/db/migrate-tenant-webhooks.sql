-- ============================================================================
-- Day 131 — Outbound tenant webhooks: SUBSCRIPTION store (Sprint 27 · W27).
-- A tenant subscribes an external HTTPS endpoint to a set of domain event types
-- (the same eventBus.DOMAIN_EVENT_TYPES the automation engine fires on). When a
-- subscribed event occurs, the webhook dispatcher (jobs/webhookDispatcher.js)
-- fans it out to anvatrix.webhook_deliveries (Day 132) and POSTs a SIGNED JSON
-- body to webhook_url (HMAC-SHA256, Stripe-style t=,v1= header — Day 133).
--
-- Mirrors lead_webhooks (Day 118) but INVERTED: lead_webhooks is INBOUND (an
-- external system POSTs leads to us); this is OUTBOUND (we POST domain events to
-- the tenant). The signing secret is REQUIRED here (every outbound POST is signed)
-- and stored AES-256-GCM via services/encrypt.js, shown PLAINTEXT exactly once on
-- create/rotate — never returned again (only has_secret on the admin list).
--
-- 🚩 OWNER runs (additive / idempotent — safe to re-run):
--     node db/run-sql.js migrate-tenant-webhooks.sql
--     npm run migrate:rls   ← REQUIRED: tenant_webhooks is a NEW tenant-scoped table
--                             holding ENCRYPTED per-tenant signing secrets — appended
--                             to the db/rls.sql FOREACH array (OMISSION = a SILENT
--                             cross-tenant leak of one tenant's signing secrets).
--   Registered in db/migrate-all.js `beforeRls`, AFTER migrate-automation-action-log.sql.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.tenant_webhooks (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name             TEXT NOT NULL DEFAULT 'Outbound webhook',
  webhook_url      TEXT NOT NULL,                       -- HTTPS only, SSRF-screened at write + delivery
  secret_enc       TEXT NOT NULL,                       -- AES-256-GCM "iv:tag:ct"; outbound is ALWAYS signed
  event_types      TEXT[] NOT NULL,                     -- subset of eventBus.DOMAIN_EVENT_TYPES (validated app-side)
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  last_delivery_at TIMESTAMPTZ,                          -- stamped on a successful delivery (admin card)
  created_by       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Per-tenant admin list (active first, newest first). The fan-out join (Day 132) also
-- seeks active subscriptions per tenant via this index.
CREATE INDEX IF NOT EXISTS ix_tenant_webhooks_tenant_active
  ON anvatrix.tenant_webhooks (tenant_id, is_active, created_at DESC);

COMMIT;
