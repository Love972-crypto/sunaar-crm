BEGIN;
SET LOCAL search_path = anvatrix, public;

-- ════════════════════════════════════════════════════════════════════════════════
-- Conversion Details ("the bill") for a Won lead — 20-Dec-2026, owner request.
--
-- Mirrors the old site's Conversion Details form one-for-one: when a lead is Won the
-- agent records what was actually sold — a Purchase (invoice numbers + amounts + bill
-- date), a Kitty enrolment (group / account numbers + amounts + enrolment date) or Both —
-- against the showroom's own Customer ID, the mobile that ID was made with, and the
-- showroom (a branch). A lead can carry several ("Record another purchase").
--
-- Append-only by design: there is no update or delete path, so a row is the record of what
-- was entered (the incentive calculation will read these rows).
--
-- Tenant-scoped → listed in the rls.sql FOREACH (tenant_iso_). Read/written by
-- routes/leadConversions.js on req.db. ADDITIVE (a new table only): the running backend
-- never touches it until the new route ships, so this is safe to run ahead of the deploy.
--
-- Owner runs:  cd backend && npm run migrate:all
-- ════════════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.lead_conversions (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  customer_id          UUID NOT NULL REFERENCES anvatrix.customers(id) ON DELETE CASCADE,
  -- The showroom. SET NULL so removing a branch never deletes sales history; showroom_name
  -- keeps what it was called on the day.
  branch_id            UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  showroom_name        TEXT NOT NULL,
  conversion_type      TEXT NOT NULL,
  -- The showroom's own Customer ID and the 10-digit mobile that ID was created with.
  store_customer_id    TEXT NOT NULL,
  customer_mobile      TEXT NOT NULL,
  -- [{ "group_no": "...", "account_no": "...", "amount": 5000 }, …]  (Kitty / Both)
  kitty_entries        JSONB NOT NULL DEFAULT '[]'::jsonb,
  kitty_amount         NUMERIC(14,2) NOT NULL DEFAULT 0,
  kitty_enrolment_date DATE,
  -- [{ "number": "INV-101", "amount": 42000 }, …]                    (Purchase / Both)
  invoices             JSONB NOT NULL DEFAULT '[]'::jsonb,
  purchase_amount      NUMERIC(14,2) NOT NULL DEFAULT 0,
  bill_date            DATE,
  bill_url             TEXT,
  -- Who the lead belonged to when this was recorded, and who typed it in. Bare UUIDs (no FK),
  -- like tasks.created_by: a later user delete must not rewrite or cascade a sales record.
  agent_id             UUID,
  recorded_by          UUID,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT lead_conversions_type_chk
    CHECK (conversion_type IN ('kitty', 'purchase', 'both')),
  CONSTRAINT lead_conversions_mobile_chk
    CHECK (customer_mobile ~ '^[0-9]{10}$'),
  CONSTRAINT lead_conversions_amounts_chk
    CHECK (kitty_amount >= 0 AND purchase_amount >= 0)
);

-- "This lead's conversions, oldest first" — the Conversion history on the lead (Purchase #1, #2 …).
CREATE INDEX IF NOT EXISTS ix_lead_conversions_customer
  ON anvatrix.lead_conversions (tenant_id, customer_id, created_at);

-- "This company's conversions, newest first" — the conversion list / incentive period scans.
CREATE INDEX IF NOT EXISTS ix_lead_conversions_tenant_created
  ON anvatrix.lead_conversions (tenant_id, created_at DESC);

COMMIT;
