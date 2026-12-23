BEGIN;
SET LOCAL search_path = anvatrix, public;

-- ═════════════════════════════════════════════════
-- ERP link — 23-Dec-2026, owner request.
--
-- Bills stop being typed in by CRM staff. The backend READS the showroom ERP (its own
-- PostgreSQL, read-only) and keeps a small mirror here:
--
--   erp_customers       the ERP customer master (mobile, birthday, anniversary, first purchase)
--   erp_bills           one row per ERP sale bill from the link's start date, with what the
--                       matcher decided about it (credited / no call / old customer / …)
--   erp_kitty_accounts  gold-scheme accounts with their paid / pending instalments
--   erp_sync_state      one row per company: when each pull last ran and how it went
--   calling_duties      which CRM-Lite person does thank-you / celebration / kitty calling
--   calling_tasks       the calls themselves, one per (kind, customer or account, period)
--
-- and lead_conversions learns where a row came from (typed in, or the ERP) and can be
-- VOIDED by an admin instead of deleted, so a removed bill is never credited again.
--
-- All tenant-scoped → listed in the rls.sql FOREACH (tenant_iso_). Read on req.db by
-- routes/erp.js + routes/calling.js; written by jobs/erpSyncSweeper.js through adminPool.
-- ADDITIVE: new tables + nullable/defaulted columns, so it is safe to run ahead of the deploy.
--
-- Owner runs:  cd backend && npm run migrate:all
-- ═════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.erp_customers (
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- The ERP's own key: '<its showroom id>/<customer id>'. A customer id repeats across showrooms.
  erp_customer_key    TEXT NOT NULL,
  branch_code         TEXT,
  cust_id             TEXT NOT NULL,
  name                TEXT,
  -- Last 10 digits, or NULL when the ERP has no usable mobile. Several customers can share one.
  mobile10            TEXT,
  birthday            DATE,
  anniversary         DATE,
  -- Earliest real sale bill (net above zero) in ALL the ERP's history; NULL = never bought.
  first_purchase_date DATE,
  synced_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, erp_customer_key),
  CONSTRAINT erp_customers_mobile_chk CHECK (mobile10 IS NULL OR mobile10 ~ '^[0-9]{10}$')
);
-- The ERP marks a customer who asked not to be rung; such a customer never gets a calling task.
ALTER TABLE anvatrix.erp_customers ADD COLUMN IF NOT EXISTS do_not_contact BOOLEAN NOT NULL DEFAULT FALSE;
CREATE INDEX IF NOT EXISTS ix_erp_customers_mobile
  ON anvatrix.erp_customers (tenant_id, mobile10) WHERE mobile10 IS NOT NULL;
-- "Whose birthday / anniversary is today" — month-day match, same idea as the customers dob index.
CREATE INDEX IF NOT EXISTS ix_erp_customers_birthday
  ON anvatrix.erp_customers (tenant_id, (EXTRACT(MONTH FROM birthday)), (EXTRACT(DAY FROM birthday)))
  WHERE birthday IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_erp_customers_anniversary
  ON anvatrix.erp_customers (tenant_id, (EXTRACT(MONTH FROM anniversary)), (EXTRACT(DAY FROM anniversary)))
  WHERE anniversary IS NOT NULL;

CREATE TABLE IF NOT EXISTS anvatrix.erp_bills (
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- '<financial year>/<showroom id>/<bill number>' — a bill number alone restarts every 1 April.
  erp_bill_key       TEXT NOT NULL,
  branch_code        TEXT,
  invoice_no         TEXT NOT NULL,
  bill_date          DATE NOT NULL,
  -- NULL when the bill's documents name no customer, or more than one (it then counts for nobody).
  erp_customer_key   TEXT,
  customer_name      TEXT,
  mobile10           TEXT,
  -- Sale value with returns already taken off.
  net_amount         NUMERIC(14,2) NOT NULL DEFAULT 0,
  is_sale            BOOLEAN NOT NULL DEFAULT TRUE,
  is_fully_returned  BOOLEAN NOT NULL DEFAULT FALSE,
  -- What the matcher decided. 'pending' = not looked at yet.
  match_status       TEXT NOT NULL DEFAULT 'pending',
  matched_customer_id UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  matched_agent_id   UUID,
  conversion_id      UUID,
  decided_at         TIMESTAMPTZ,
  -- An admin's own decision wins over the matcher and is never re-evaluated.
  locked_by          UUID,
  lock_reason        TEXT,
  synced_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, erp_bill_key),
  CONSTRAINT erp_bills_status_chk CHECK (match_status IN (
    'pending', 'before_start', 'credited', 'no_lead', 'no_call', 'old_customer', 'later_month',
    'not_a_sale', 'no_customer', 'removed'
  )),
  CONSTRAINT erp_bills_mobile_chk CHECK (mobile10 IS NULL OR mobile10 ~ '^[0-9]{10}$')
);
CREATE INDEX IF NOT EXISTS ix_erp_bills_date ON anvatrix.erp_bills (tenant_id, bill_date DESC);
CREATE INDEX IF NOT EXISTS ix_erp_bills_status ON anvatrix.erp_bills (tenant_id, match_status, bill_date DESC);
CREATE INDEX IF NOT EXISTS ix_erp_bills_mobile ON anvatrix.erp_bills (tenant_id, mobile10) WHERE mobile10 IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_erp_bills_customer ON anvatrix.erp_bills (tenant_id, erp_customer_key) WHERE erp_customer_key IS NOT NULL;

CREATE TABLE IF NOT EXISTS anvatrix.erp_kitty_accounts (
  tenant_id            UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  account_key          TEXT NOT NULL,
  branch_code          TEXT,
  cust_id              TEXT,
  customer_name        TEXT,
  mobile10             TEXT,
  scheme_type          TEXT,
  scheme_account_no    TEXT,
  installment_amount   NUMERIC(14,2),
  total_installments   INTEGER,
  paid_installments    INTEGER,
  -- min(draw number, total) - paid, never below zero — the RSO app's own rule.
  pending_installments INTEGER NOT NULL DEFAULT 0,
  draw_date            DATE,
  last_payment_date    DATE,
  -- Group ACTIVE + maturity OPEN + no close date.
  is_actionable        BOOLEAN NOT NULL DEFAULT FALSE,
  synced_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, account_key),
  CONSTRAINT erp_kitty_pending_chk CHECK (pending_installments >= 0),
  CONSTRAINT erp_kitty_mobile_chk CHECK (mobile10 IS NULL OR mobile10 ~ '^[0-9]{10}$')
);
CREATE INDEX IF NOT EXISTS ix_erp_kitty_due
  ON anvatrix.erp_kitty_accounts (tenant_id, pending_installments DESC)
  WHERE is_actionable AND pending_installments > 0;

CREATE TABLE IF NOT EXISTS anvatrix.erp_sync_state (
  tenant_id         UUID PRIMARY KEY REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- Bills are mirrored from this day on; set once, at the first pull.
  bills_from        DATE,
  bills_synced_at   TIMESTAMPTZ,
  masters_synced_at TIMESTAMPTZ,
  -- The company's local day the calling list was last built for.
  tasks_built_for   DATE,
  last_error        TEXT,
  last_error_at     TIMESTAMPTZ,
  counts            JSONB NOT NULL DEFAULT '{}'::jsonb,
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS anvatrix.calling_duties (
  tenant_id  UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id    UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  kind       TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, user_id, kind),
  CONSTRAINT calling_duties_kind_chk CHECK (kind IN ('thank_you', 'celebration', 'kitty'))
);

CREATE TABLE IF NOT EXISTS anvatrix.calling_tasks (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  kind                TEXT NOT NULL,
  -- One call per (kind, customer or account, period): the list can be rebuilt any number of times.
  dedupe_key          TEXT NOT NULL,
  due_date            DATE NOT NULL,
  customer_name       TEXT,
  mobile10            TEXT NOT NULL,
  erp_customer_key    TEXT,
  branch_code         TEXT,
  -- Why this call: bill numbers + amount, the occasion, or the instalments pending.
  detail              JSONB NOT NULL DEFAULT '{}'::jsonb,
  assigned_to_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  status              TEXT NOT NULL DEFAULT 'pending',
  outcome             TEXT,
  note                TEXT,
  completed_at        TIMESTAMPTZ,
  completed_by        UUID,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT calling_tasks_dedupe_uq UNIQUE (tenant_id, dedupe_key),
  CONSTRAINT calling_tasks_kind_chk CHECK (kind IN ('thank_you', 'birthday', 'anniversary', 'kitty')),
  CONSTRAINT calling_tasks_status_chk CHECK (status IN ('pending', 'done', 'closed')),
  CONSTRAINT calling_tasks_outcome_chk CHECK (outcome IS NULL OR outcome IN (
    'spoke', 'wished', 'will_pay', 'paid', 'no_answer', 'call_back', 'wrong_number', 'not_interested'
  )),
  CONSTRAINT calling_tasks_mobile_chk CHECK (mobile10 ~ '^[0-9]{10}$')
);
-- "My calls for a day, by kind" (the CRM-Lite screen) and the admin's per-day report.
CREATE INDEX IF NOT EXISTS ix_calling_tasks_assignee
  ON anvatrix.calling_tasks (tenant_id, assigned_to_user_id, kind, due_date, status);
CREATE INDEX IF NOT EXISTS ix_calling_tasks_day
  ON anvatrix.calling_tasks (tenant_id, kind, due_date, status);

-- lead_conversions: where a row came from, and a way to take one back without losing it.
ALTER TABLE anvatrix.lead_conversions ADD COLUMN IF NOT EXISTS source TEXT NOT NULL DEFAULT 'manual';
ALTER TABLE anvatrix.lead_conversions ADD COLUMN IF NOT EXISTS erp_bill_key TEXT;
ALTER TABLE anvatrix.lead_conversions ADD COLUMN IF NOT EXISTS voided_at TIMESTAMPTZ;
ALTER TABLE anvatrix.lead_conversions ADD COLUMN IF NOT EXISTS voided_by UUID;
ALTER TABLE anvatrix.lead_conversions ADD COLUMN IF NOT EXISTS void_reason TEXT;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'lead_conversions_source_chk'
                    AND conrelid = 'anvatrix.lead_conversions'::regclass) THEN
    ALTER TABLE anvatrix.lead_conversions
      ADD CONSTRAINT lead_conversions_source_chk CHECK (source IN ('manual', 'erp'));
  END IF;
END $$;
-- One ERP bill can be on only one account at a time (a voided row is history, not a credit).
CREATE UNIQUE INDEX IF NOT EXISTS ux_lead_conversions_erp_bill
  ON anvatrix.lead_conversions (tenant_id, erp_bill_key)
  WHERE erp_bill_key IS NOT NULL AND voided_at IS NULL;

COMMIT;
