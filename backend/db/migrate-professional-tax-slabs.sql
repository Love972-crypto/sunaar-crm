-- ============================================================================
-- Sprint 32 / Day 158 — Professional Tax (PT) slab master (state-aware)
-- ============================================================================
-- PLATFORM-LEVEL / RLS-FREE: PT slabs are STATE-GOVERNMENT data, identical for every tenant —
-- like state_minimum_wages. NOT in the rls.sql FOREACH. Registered in migrate-all.js afterRls.
-- Idempotent. anvatrix_app reads it (GRANT SELECT covers it; no RLS policy = full read).
--
-- The PT engine (services/statutory/pt.js) is fully SLAB-DRIVEN — a state present here is handled,
-- a state ABSENT here returns ₹0 (correct for the no-PT states: Delhi, Haryana, UP, Uttarakhand,
-- Rajasthan, etc.). Maharashtra is gender-specific (women have a higher exemption), so the table
-- carries a `gender` column. The annual PT for a "special month" state (Maharashtra Feb, MP March)
-- is 11 × monthly + 1 × special_month_tax (e.g. MH = 11×200 + 300 = ₹2,500/yr).
--
-- Seeded states (well-documented, FY 2025-26): Maharashtra, Karnataka, West Bengal, Telangana,
-- Andhra Pradesh, Gujarat, Madhya Pradesh. Marked source='seed_baseline'. Other PT states can be
-- added later; the engine needs no code change.
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.professional_tax_slabs (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  state_code         TEXT NOT NULL,                 -- 'MH','KA','WB',…
  state_name         TEXT NOT NULL,
  gender             TEXT NOT NULL DEFAULT 'all',   -- 'all' / 'male' / 'female' (MH is gendered)
  income_from        NUMERIC(12,2) NOT NULL,        -- monthly gross lower bound (inclusive)
  income_to          NUMERIC(12,2),                 -- inclusive upper bound; NULL = no ceiling
  monthly_tax        NUMERIC(8,2) NOT NULL,         -- PT in a normal month
  special_month      INTEGER,                       -- 1–12 month with a different amount (e.g. 2=Feb); NULL = none
  special_month_tax  NUMERIC(8,2),                  -- PT in the special month (overrides monthly_tax)
  effective_from     DATE NOT NULL,
  source             TEXT NOT NULL DEFAULT 'seed_baseline',
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT pt_gender_chk CHECK (gender IN ('all','male','female')),
  CONSTRAINT pt_special_chk CHECK (special_month IS NULL OR (special_month BETWEEN 1 AND 12)),
  CONSTRAINT pt_range_chk CHECK (income_to IS NULL OR income_to >= income_from),
  UNIQUE (state_code, gender, income_from, effective_from)
);
CREATE INDEX IF NOT EXISTS ix_pt_lookup
  ON anvatrix.professional_tax_slabs (state_code, gender, income_from);

-- ── Seed baseline (idempotent) ────────────────────────────────────────────────
INSERT INTO anvatrix.professional_tax_slabs
  (state_code, state_name, gender, income_from, income_to, monthly_tax, special_month, special_month_tax, effective_from, source)
-- Explicit casts on the numeric/int columns so the VALUES type inference can never trip on the
-- NULL-first rows (income_to / special_month / special_month_tax) on any Postgres version.
SELECT v.code, v.name, v.gender, v.ifrom::numeric, v.ito::numeric, v.mtax::numeric,
       v.smonth::int, v.stax::numeric, DATE '2026-04-01', 'seed_baseline'
FROM (VALUES
  -- Maharashtra (gender-specific; ₹300 in February for the top male slab)
  ('MH','Maharashtra','male',       0,     7500,  0,   NULL, NULL),
  ('MH','Maharashtra','male',    7501,    10000,  175, NULL, NULL),
  ('MH','Maharashtra','male',   10001,     NULL,  200, 2,    300),
  ('MH','Maharashtra','female',     0,    25000,  0,   NULL, NULL),
  ('MH','Maharashtra','female', 25001,     NULL,  200, 2,    300),
  -- Karnataka (exemption ₹25,000; ₹200 above, ₹300 in Feb from 1 Apr 2025 → ₹2,500/yr)
  ('KA','Karnataka','all',          0,    24999,  0,   NULL, NULL),
  ('KA','Karnataka','all',      25000,     NULL,  200, 2,    300),
  -- West Bengal
  ('WB','West Bengal','all',        0,    10000,  0,   NULL, NULL),
  ('WB','West Bengal','all',    10001,    15000,  110, NULL, NULL),
  ('WB','West Bengal','all',    15001,    25000,  130, NULL, NULL),
  ('WB','West Bengal','all',    25001,    40000,  150, NULL, NULL),
  ('WB','West Bengal','all',    40001,     NULL,  200, NULL, NULL),
  -- Telangana
  ('TG','Telangana','all',          0,    15000,  0,   NULL, NULL),
  ('TG','Telangana','all',      15001,    20000,  150, NULL, NULL),
  ('TG','Telangana','all',      20001,     NULL,  200, NULL, NULL),
  -- Andhra Pradesh (same slabs as Telangana)
  ('AP','Andhra Pradesh','all',     0,    15000,  0,   NULL, NULL),
  ('AP','Andhra Pradesh','all', 15001,    20000,  150, NULL, NULL),
  ('AP','Andhra Pradesh','all', 20001,     NULL,  200, NULL, NULL),
  -- Gujarat (exemption ₹12,000; ₹200 above)
  ('GJ','Gujarat','all',            0,    12000,  0,   NULL, NULL),
  ('GJ','Gujarat','all',        12001,     NULL,  200, NULL, NULL),
  -- Madhya Pradesh (₹212 in the last month → 11×208 + 212 = ₹2,500/yr)
  ('MP','Madhya Pradesh','all',     0,    18750,  0,   NULL, NULL),
  ('MP','Madhya Pradesh','all', 18751,    25000,  125, NULL, NULL),
  ('MP','Madhya Pradesh','all', 25001,    33333,  167, NULL, NULL),
  ('MP','Madhya Pradesh','all', 33334,     NULL,  208, 3,    212)
) AS v(code, name, gender, ifrom, ito, mtax, smonth, stax)
ON CONFLICT (state_code, gender, income_from, effective_from) DO NOTHING;
