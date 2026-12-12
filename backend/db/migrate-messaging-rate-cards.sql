-- ============================================================================
-- Day 77 (§7.6, §9.3) — WhatsApp messaging rate card (GLOBAL / RLS-FREE).
-- Per-conversation Meta pricing by category, date-versioned (effective_from/_to).
-- Platform reference data (like subscription_plans / gst_settings) — NOT tenant-scoped,
-- NOT added to the rls.sql FOREACH loop.
-- Owner-run:  node db/run-sql.js migrate-messaging-rate-cards.sql
-- 🔴 rate_inr is NUMERIC(10,4): Meta rates are SUB-PAISE (₹0.7846 = 78.46 paise).
--    Integer-paise storage would truncate — round to paise only at the invoice boundary.
-- ============================================================================
CREATE TABLE IF NOT EXISTS anvatrix.messaging_rate_cards (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  category       TEXT NOT NULL CHECK (category IN ('marketing','utility','authentication','service')),
  currency       TEXT NOT NULL DEFAULT 'INR',
  rate_inr       NUMERIC(10,4) NOT NULL CHECK (rate_inr >= 0),
  effective_from DATE NOT NULL,
  effective_to   DATE,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (effective_to IS NULL OR effective_to > effective_from)
);

-- Fast "active rate for a category on date D" lookup.
CREATE INDEX IF NOT EXISTS ix_rate_cards_cat_from
  ON anvatrix.messaging_rate_cards (category, effective_from DESC);

-- At most one ACTIVE (effective_to IS NULL) row per category — guards a double-seed.
CREATE UNIQUE INDEX IF NOT EXISTS ux_rate_cards_active
  ON anvatrix.messaging_rate_cards (category) WHERE effective_to IS NULL;

-- T2 seed — Apr-2025 Meta India per-conversation rates (idempotent: skips on the active-row conflict).
INSERT INTO anvatrix.messaging_rate_cards (category, rate_inr, effective_from, effective_to)
VALUES ('marketing',      0.7846, DATE '2025-04-01', NULL),
       ('utility',        0.1150, DATE '2025-04-01', NULL),
       ('authentication', 0.1955, DATE '2025-04-01', NULL),
       ('service',        0.0000, DATE '2025-04-01', NULL)
ON CONFLICT DO NOTHING;
