-- ============================================================================
-- Day 78 — Consent capture + UI polish (§10.3 DPDP, §7.6 WhatsApp)
-- OWNER-HAND migration. Run:  node db/run-sql.js migrate-consent-day78.sql
-- THEN (after editing rls.sql to add the two new tables):  npm run migrate:rls
-- Order matters: this file creates the tables; rls.sql's FOREACH then ENABLEs RLS
-- on them. Running migrate:rls FIRST would raise 42P01 and halt the loop mid-policy.
-- All additive / idempotent (IF NOT EXISTS). Per the Phase-2 convention (Days 71-77 comms
-- tables live in their migrate-*.sql, NOT schema.sql), this file is the source of truth — a
-- fresh install runs schema.sql + every migrate-*.sql in order. Not mirrored into schema.sql.
-- ============================================================================
BEGIN;

-- ── T4: per-change consent audit (tenant-scoped, RLS). NOT partitioned (low volume).
-- ip is TEXT-nullable on purpose: the STOP path has no client IP (it's the BSP's), and
-- req.ip can be empty in tests — an INET cast would 22P02-crash. Mirrors tenants.signup_consent_ip.
CREATE TABLE IF NOT EXISTS anvatrix.consent_audit_log (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  customer_id   UUID,                                   -- nullable: orphan/suppression events have no row
  phone_e164    TEXT,                                   -- recorded for orphan STOP (customer_id null)
  channel       anvatrix.consent_channel,               -- nullable for global ('all') events
  action        TEXT NOT NULL CHECK (action IN ('granted','withdrawn')),
  source        TEXT NOT NULL CHECK (source IN ('ui','whatsapp_stop','bulk_import','system')),
  effective_at  TIMESTAMPTZ NOT NULL DEFAULT now(),     -- historical consented_at for imports; now() for ui/stop
  proof_url     TEXT,                                   -- per-row bulk-import proof
  ip            TEXT,                                   -- NULL on webhook/STOP; req.ip on the UI path
  user_agent    TEXT,
  changed_by    UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL, -- NULL for STOP/system
  external_id   TEXT,                                   -- wamid for a STOP-originated row
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- Latest-row-per-channel probe for the ConsentManagerPage timestamps + the audit feed.
CREATE INDEX IF NOT EXISTS ix_cal_tenant_customer_channel
  ON anvatrix.consent_audit_log (tenant_id, customer_id, channel, created_at DESC);

-- ── D3: phone-keyed WhatsApp suppression — survives no-customer-row (DPDP §14 withdrawal
-- must be honored even for not-yet-stored / soft-deleted / cap-orphan contacts). RLS-scoped.
-- Deliberately NOT FK'd to customers so it persists across delete + re-import.
CREATE TABLE IF NOT EXISTS anvatrix.whatsapp_phone_suppressions (
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  phone_e164    TEXT NOT NULL,
  suppressed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  source        TEXT NOT NULL DEFAULT 'whatsapp_stop',
  PRIMARY KEY (tenant_id, phone_e164)
);

-- ── T5 seam (STUB only this day): fire-once dedup marker for the consent-expiry reminder.
-- Reset to NULL on any re-grant (consentManager.applyConsent) so a renewed consent is
-- eligible again in a future cycle. No sweeper is wired until template + queue infra land.
ALTER TABLE anvatrix.customers   ADD COLUMN IF NOT EXISTS consent_reminder_sent_at TIMESTAMPTZ;

-- ── T2: distinguish a consent-only import from a customer-data import, so the existing
-- "undo" (which DELETEs customers by import_run_id) can REFUSE consent imports — they only
-- UPDATE existing customers and must never trigger a delete.
ALTER TABLE anvatrix.import_runs ADD COLUMN IF NOT EXISTS run_type TEXT NOT NULL DEFAULT 'customer_data';

COMMIT;
