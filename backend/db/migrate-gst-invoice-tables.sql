-- ============================================================================
-- WHAT THIS DOES   (run ONCE, by hand, Neon SQL editor — owner only)
-- ----------------------------------------------------------------------------
-- Creates the GST-invoice tables (apptask Day 34 · §7.15):
--   • gst_settings      — Anvatrix's own seller GST profile (1 platform row) +
--                          optional per-tenant buyer GSTIN/state.
--   • invoice_counters  — per-financial-year sequence (ANVTRX-YYYY-NNNNNN), audit.
--   • billing_invoices  — the GST invoice: CGST/SGST/IGST split, place of supply,
--                          HSN 998314, GSTIN snapshots, R2 PDF key.
--   • invoice_line_items — line breakdown (tenant_id denormalised for RLS).
--
-- AFTER running this, run:  npm run migrate:rls
--   (rls.sql now lists billing_invoices + invoice_line_items, so RLS is applied.)
--
-- Then seed Anvatrix's seller GST profile — see the commented INSERT at the end.
-- Safe to re-run (IF NOT EXISTS / idempotent).
-- ============================================================================

BEGIN;

-- 1. gst_settings — RLS-FREE (system/admin managed, like subscription_plans). The
--    platform row is the SELLER (Anvatrix); a tenant row is that tenant's BUYER GSTIN.
CREATE TABLE IF NOT EXISTS anvatrix.gst_settings (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  scope       TEXT NOT NULL CHECK (scope IN ('platform','tenant')),
  tenant_id   UUID,                              -- NULL for the platform (seller) row
  legal_name  TEXT NOT NULL,
  trade_name  TEXT,
  gstin       TEXT,                              -- 15-char GSTIN; NULL if unregistered
  state_code  TEXT NOT NULL,                     -- 2-digit GST state code (e.g. 29 = Karnataka)
  address     TEXT,
  pan         TEXT,
  email       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT gst_settings_scope_tenant CHECK (
    (scope = 'platform' AND tenant_id IS NULL) OR
    (scope = 'tenant'   AND tenant_id IS NOT NULL))
);
-- At most ONE platform (seller) row; at most one row per tenant.
CREATE UNIQUE INDEX IF NOT EXISTS ux_gst_settings_platform
  ON anvatrix.gst_settings ((true)) WHERE scope = 'platform';
CREATE UNIQUE INDEX IF NOT EXISTS ux_gst_settings_tenant
  ON anvatrix.gst_settings (tenant_id) WHERE scope = 'tenant';

-- 2. invoice_counters — atomic per-FY sequence. One row per financial-year-end year.
CREATE TABLE IF NOT EXISTS anvatrix.invoice_counters (
  fy_end_year INTEGER PRIMARY KEY,               -- 2026 for FY 2025-26 (Apr 2025 → Mar 2026)
  last_seq    INTEGER NOT NULL DEFAULT 0,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. billing_invoices — the GST invoice. CHECK constraints make the split + total
--    self-consistent at the DB level (paise can never drift).
CREATE TABLE IF NOT EXISTS anvatrix.billing_invoices (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            UUID NOT NULL,
  invoice_number       TEXT UNIQUE NOT NULL,     -- ANVTRX-2026-000123
  subscription_id      UUID,                     -- anvatrix.tenant_subscriptions.id
  plan_code            TEXT,
  -- amounts (integer paise)
  taxable_paise        INTEGER NOT NULL CHECK (taxable_paise >= 0),
  cgst_paise           INTEGER NOT NULL DEFAULT 0,
  sgst_paise           INTEGER NOT NULL DEFAULT 0,
  igst_paise           INTEGER NOT NULL DEFAULT 0,
  gst_paise            INTEGER NOT NULL,
  total_paise          INTEGER NOT NULL,
  currency             TEXT NOT NULL DEFAULT 'INR',
  -- GST compliance
  place_of_supply      TEXT,                     -- 2-digit state code
  hsn_sac              TEXT NOT NULL DEFAULT '998314',
  intra_state          BOOLEAN NOT NULL,
  seller_gstin         TEXT,
  seller_state_code    TEXT,
  buyer_gstin          TEXT,
  buyer_state_code     TEXT,
  buyer_legal_name     TEXT,
  -- payment linkage
  razorpay_payment_id  TEXT,
  razorpay_invoice_id  TEXT,
  status               TEXT NOT NULL DEFAULT 'paid'
    CHECK (status IN ('paid','pending','failed','refunded','cancelled')),
  -- PDF object key in R2
  pdf_storage_key      TEXT,
  -- timestamps
  issued_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  paid_at              TIMESTAMPTZ,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT billing_invoices_gst_split  CHECK (gst_paise = cgst_paise + sgst_paise + igst_paise),
  CONSTRAINT billing_invoices_total      CHECK (total_paise = taxable_paise + gst_paise)
);
CREATE INDEX IF NOT EXISTS ix_billing_invoices_tenant
  ON anvatrix.billing_invoices (tenant_id, issued_at DESC);
CREATE INDEX IF NOT EXISTS ix_billing_invoices_payment
  ON anvatrix.billing_invoices (razorpay_payment_id);

-- 4. invoice_line_items — tenant_id denormalised so the standard tenant_iso RLS
--    policy (tenant_id = current_tenant_id()) applies uniformly.
CREATE TABLE IF NOT EXISTS anvatrix.invoice_line_items (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL,
  invoice_id    UUID NOT NULL REFERENCES anvatrix.billing_invoices(id) ON DELETE CASCADE,
  line_no       INTEGER NOT NULL DEFAULT 1,
  description   TEXT NOT NULL,
  hsn_sac       TEXT NOT NULL DEFAULT '998314',
  quantity      INTEGER NOT NULL DEFAULT 1,
  unit_paise    INTEGER NOT NULL,
  taxable_paise INTEGER NOT NULL,
  cgst_paise    INTEGER NOT NULL DEFAULT 0,
  sgst_paise    INTEGER NOT NULL DEFAULT 0,
  igst_paise    INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS ix_invoice_line_items_invoice
  ON anvatrix.invoice_line_items (invoice_id, line_no);

COMMIT;

-- ── REQUIRED (run once, fill in REAL values): Anvatrix's seller GST profile ──
-- The invoice generator reads this platform row for the seller GSTIN + state code
-- (place-of-supply needs it). Until it exists, createInvoice() loud-fails.
--
-- INSERT INTO anvatrix.gst_settings (scope, legal_name, trade_name, gstin, state_code, address, pan, email)
-- VALUES ('platform', '<Your Pvt Ltd legal name>', 'Anvatrix', '<15-char GSTIN>', '<2-digit state>',
--         '<registered address>', '<PAN>', 'billing@anvatrix.org')
-- ON CONFLICT DO NOTHING;
