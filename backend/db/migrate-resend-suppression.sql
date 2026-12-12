-- ============================================================================
-- Day 106 — Resend email suppression + webhook event ledger (T5).
-- OWNER-HAND: run with  node db/run-sql.js migrate-resend-suppression.sql
-- Idempotent (CREATE TABLE IF NOT EXISTS). NO db/rls.sql change — BOTH tables are
-- PLATFORM-LEVEL / RLS-FREE: a hard bounce is a GLOBAL fact about an address, and the
-- Resend webhook + the pre-send gate run with NO tenant context (adminPool only), exactly
-- like tenants / subscription_plans / messaging_rate_cards. The /v1/webhooks/resend route
-- self-skips (acks 200) until this has run, so a pre-migration event never retry-storms.
-- ============================================================================

-- Bounced / complained addresses. Keyed on the LOWERCASED email (global). mail.send() reads
-- this before dispatching; the Resend webhook writes it. kind drives the blast radius:
--   'hard_bounce' → dead address → blocks ALL mail (incl. OTP/invoice).
--   'complaint'   → spam report  → blocks MARKETING only (never security/billing).
CREATE TABLE IF NOT EXISTS anvatrix.email_suppression (
  email           TEXT PRIMARY KEY,
  kind            TEXT NOT NULL,
  reason          TEXT,
  resend_email_id TEXT,
  suppressed_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_event_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Webhook idempotency ledger. svix delivers at-least-once and retries any non-2xx; the unique
-- svix_id makes the whole handler a no-op on a redelivery (ON CONFLICT DO NOTHING RETURNING).
-- Keeps the raw event payload for forensics.
CREATE TABLE IF NOT EXISTS anvatrix.email_events (
  svix_id         TEXT PRIMARY KEY,
  event_type      TEXT NOT NULL,
  resend_email_id TEXT,
  recipient       TEXT,
  payload         JSONB,
  received_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_email_events_received ON anvatrix.email_events (received_at DESC);

-- Grants. The platform role (adminPool / anvatrix_platform_app) reads + writes both tables; the
-- ALTER DEFAULT PRIVILEGES in rls.sql also covers owner-created tables, but grant explicitly so a
-- fresh apply BEFORE/independent of rls.sql still works. RLS is deliberately NOT enabled (see the
-- platform-level exclusion comment in db/rls.sql) — these tables carry no tenant_id to scope on.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_platform_app') THEN
    GRANT SELECT, INSERT, UPDATE, DELETE ON anvatrix.email_suppression TO anvatrix_platform_app;
    GRANT SELECT, INSERT, UPDATE, DELETE ON anvatrix.email_events       TO anvatrix_platform_app;
  END IF;
  -- The tenant role only READS suppression (the admin page joins it against the tenant's OWN
  -- contacts/users via RLS-scoped subqueries; the un-block DELETE itself runs on adminPool).
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_app') THEN
    GRANT SELECT ON anvatrix.email_suppression TO anvatrix_app;
  END IF;
END $$;
