-- ============================================================================
-- Day 77 (§7.6) — per-conversation WhatsApp cost ledger (TENANT-SCOPED).
-- One row per OUTBOUND send; only the conversation-OPENER for a category within a 24h
-- window is billable (is_new_conversation + cost_inr > 0). Service/free-form = 0.
-- 🔴 Costs are NUMERIC (sub-paise rates) — round to integer paise only at invoicing.
-- comm_id is a BARE UUID (no FK): customer_communications is PARTITIONED (PG15 can't FK a
-- partitioned table); comm_created_at is kept to locate the partition if ever joined.
-- Owner-run (in this order):
--   node db/run-sql.js migrate-communication-costs.sql
--   npm run migrate:rls        -- AFTER rls.sql lists 'communication_costs'
-- ============================================================================
CREATE TABLE IF NOT EXISTS anvatrix.communication_costs (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  customer_id         UUID,
  comm_id             UUID NOT NULL,
  comm_created_at     TIMESTAMPTZ NOT NULL,
  channel             TEXT NOT NULL DEFAULT 'whatsapp',
  category            TEXT NOT NULL CHECK (category IN ('marketing','utility','authentication','service')),
  provider            TEXT,
  is_new_conversation BOOLEAN NOT NULL DEFAULT FALSE,
  rate_inr            NUMERIC(10,4) NOT NULL DEFAULT 0,
  cost_inr            NUMERIC(12,4) NOT NULL DEFAULT 0,
  billing_month       DATE NOT NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Monthly rollup (the usage report + the overage sweeper).
CREATE INDEX IF NOT EXISTS ix_comm_costs_tenant_month
  ON anvatrix.communication_costs (tenant_id, billing_month, category);

-- The is_new_conversation 24h probe (per tenant+customer+category, newest first).
CREATE INDEX IF NOT EXISTS ix_comm_costs_probe
  ON anvatrix.communication_costs (tenant_id, customer_id, category, created_at DESC);
