-- ============================================================================
-- Day 77 (§7.6, §9.3) — overage-invoice support on billing_invoices.
-- A month-end WhatsApp overage produces a PENDING invoice (NO auto-charge). These two
-- additive columns + a partial unique index make it exactly-once per tenant per month.
-- Owner-run:  node db/run-sql.js migrate-wa-overage-invoice.sql
--   (NO migrate:rls — billing_invoices is already in the rls.sql loop.)
-- ============================================================================
ALTER TABLE anvatrix.billing_invoices ADD COLUMN IF NOT EXISTS billing_month DATE;
ALTER TABLE anvatrix.billing_invoices ADD COLUMN IF NOT EXISTS invoice_type  TEXT;  -- NULL = subscription invoice

-- A whatsapp_overage invoice MUST carry its billing_month — else the partial unique index
-- below cannot dedup it ((tenant, NULL) is never equal to (tenant, NULL)).
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'ck_bi_overage_month') THEN
    ALTER TABLE anvatrix.billing_invoices
      ADD CONSTRAINT ck_bi_overage_month
      CHECK (invoice_type <> 'whatsapp_overage' OR billing_month IS NOT NULL);
  END IF;
END $$;

-- Exactly-once: at most one whatsapp_overage invoice per tenant per billing month.
CREATE UNIQUE INDEX IF NOT EXISTS ux_billing_invoices_overage_month
  ON anvatrix.billing_invoices (tenant_id, billing_month)
  WHERE invoice_type = 'whatsapp_overage';
