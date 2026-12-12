-- ============================================================================
-- Sprint 31 / Day 154 — State minimum wages master + quarterly refresh ledger
-- ============================================================================
-- PLATFORM-LEVEL / RLS-FREE: minimum wages are GOVERNMENT data, identical for every
-- tenant — like subscription_plans / gst_settings. NOT added to the rls.sql FOREACH
-- (no tenant_id). Registered in migrate-all.js's afterRls bucket. Idempotent.
--
-- anvatrix_app reads it (the rls.sql `GRANT SELECT ON ALL TABLES` covers it, and with no
-- RLS policy the role sees every row). The Bonus Act engine (services/statutory/bonus.js)
-- references min_wage_per_month for the §12 "whichever is higher" cap.
--
-- The seeded figures below are SEED BASELINES (source='seed_baseline') — a sensible
-- starting set so the engines have data on a fresh DB. The quarterly refresh job
-- (jobs/minWageRefreshSweeper.js) is the integration point for live state-gazette updates.
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.state_minimum_wages (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  state_code          TEXT NOT NULL,                          -- 'DL','MH','KA',… (2-letter)
  state_name          TEXT NOT NULL,
  skill_category      TEXT NOT NULL,                          -- unskilled / semi_skilled / skilled / highly_skilled
  zone                TEXT NOT NULL DEFAULT 'ALL',            -- 'ALL' = no zonal split (else 'A'/'B'/'C')
  min_wage_per_month  NUMERIC(10,2) NOT NULL,
  min_wage_per_day    NUMERIC(10,2) NOT NULL DEFAULT 0,
  effective_from      DATE NOT NULL,
  effective_to        DATE,                                   -- NULL = currently in force
  source              TEXT NOT NULL DEFAULT 'seed_baseline',
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT smw_skill_chk
    CHECK (skill_category IN ('unskilled','semi_skilled','skilled','highly_skilled')),
  CONSTRAINT smw_effective_chk CHECK (effective_to IS NULL OR effective_to >= effective_from),
  UNIQUE (state_code, skill_category, zone, effective_from)
);
-- Fast "current wage for this state + skill" lookup (the Bonus engine's hot path).
CREATE INDEX IF NOT EXISTS ix_smw_current
  ON anvatrix.state_minimum_wages (state_code, skill_category) WHERE effective_to IS NULL;

-- Quarterly-refresh idempotency ledger (one row per quarter the job runs).
CREATE TABLE IF NOT EXISTS anvatrix.state_min_wage_refresh_runs (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  quarter_start DATE NOT NULL UNIQUE,                         -- first day of the quarter (Jan/Apr/Jul/Oct 1)
  rows_upserted INTEGER NOT NULL DEFAULT 0,
  processed_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ── Seed baseline (idempotent) ────────────────────────────────────────────────
-- Plausible starting figures across the major states. day = month / 26 working days.
INSERT INTO anvatrix.state_minimum_wages
  (state_code, state_name, skill_category, zone, min_wage_per_month, min_wage_per_day, effective_from, source)
SELECT v.code, v.name, v.cat, 'ALL', v.mon, ROUND(v.mon / 26.0, 2), DATE '2026-04-01', 'seed_baseline'
FROM (VALUES
  ('DL','Delhi','unskilled',18066),     ('DL','Delhi','semi_skilled',19929),     ('DL','Delhi','skilled',21917),
  ('MH','Maharashtra','unskilled',13500), ('MH','Maharashtra','semi_skilled',14500), ('MH','Maharashtra','skilled',15500),
  ('KA','Karnataka','unskilled',15000), ('KA','Karnataka','semi_skilled',16000), ('KA','Karnataka','skilled',17000),
  ('TN','Tamil Nadu','unskilled',12000), ('TN','Tamil Nadu','semi_skilled',13000), ('TN','Tamil Nadu','skilled',14500),
  ('GJ','Gujarat','unskilled',12500),   ('GJ','Gujarat','semi_skilled',13000),   ('GJ','Gujarat','skilled',13500),
  ('WB','West Bengal','unskilled',11000), ('WB','West Bengal','semi_skilled',12000), ('WB','West Bengal','skilled',13500),
  ('UP','Uttar Pradesh','unskilled',10500), ('UP','Uttar Pradesh','semi_skilled',11500), ('UP','Uttar Pradesh','skilled',12800),
  ('TG','Telangana','unskilled',12000), ('TG','Telangana','semi_skilled',13500), ('TG','Telangana','skilled',15000),
  ('AP','Andhra Pradesh','unskilled',11800), ('AP','Andhra Pradesh','semi_skilled',13000), ('AP','Andhra Pradesh','skilled',14500),
  ('HR','Haryana','unskilled',11500),   ('HR','Haryana','semi_skilled',12000),   ('HR','Haryana','skilled',12500)
) AS v(code, name, cat, mon)
ON CONFLICT (state_code, skill_category, zone, effective_from) DO NOTHING;
