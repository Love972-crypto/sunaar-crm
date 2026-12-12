-- ============================================================================
-- Sprint 31 / Day 151 — Wage components master (Salary structure foundation)
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-wage-components.sql   (this file — creates the table)
--     2) npm run migrate:rls                              (applies rls.sql with wage_components
--                                                          already appended to its FOREACH loop)
-- If migrate:rls runs FIRST it would ALTER … ENABLE RLS on a table that doesn't exist yet, and a
-- name in the FOREACH for a non-existent table aborts the whole RLS step. Until both run, the new
-- table has NO RLS policy → a SILENT cross-tenant leak window.
--
-- A wage component is a per-tenant pay-line definition (Basic, HRA, DA, Conveyance, LTA, Special…)
-- carrying the STATUTORY WAGE-BASE flags that drive every downstream engine:
--   is_pf_wage       → counts toward the EPF/EPS wage base (Basic + DA + retaining allowance).
--   is_esi_wage      → counts toward ESI gross (most cash allowances paid at ≤2-month intervals).
--   is_bonus_wage    → counts toward the Payment of Bonus Act 1965 wage (Basic + DA only).
--   is_gratuity_wage → counts toward gratuity (last-drawn Basic + DA).
--   is_lta_eligible  → Leave Travel Allowance (income-tax §10(5) exemption marker).
-- Salary structures (Day 152) SNAPSHOT these flags onto each line, so editing/deactivating a
-- component later never rewrites historical structures.
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.wage_components (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  key              TEXT NOT NULL,                       -- 'BASIC','HRA','DA','CONV','LTA','SPECIAL',… (UPPER, app-normalised)
  name             TEXT NOT NULL,
  component_type   TEXT NOT NULL DEFAULT 'earning',     -- earning / deduction / employer_contribution
  -- How the amount is derived when building a structure (Day 153). 'balancing' = the
  -- residual that makes the earnings sum to the target gross/CTC (typically Special Allowance).
  calc_type        TEXT NOT NULL DEFAULT 'fixed',       -- fixed / percent_of_ctc / percent_of_basic / percent_of_gross / balancing
  default_percent  NUMERIC(7,3),                        -- % of the basis when calc_type is percent_* (e.g. 40.000; max 9999.999); NULL otherwise

  -- ── Statutory wage-base inclusion flags (the heart of Day 151) ──────────────
  is_pf_wage       BOOLEAN NOT NULL DEFAULT FALSE,
  is_esi_wage      BOOLEAN NOT NULL DEFAULT FALSE,
  is_bonus_wage    BOOLEAN NOT NULL DEFAULT FALSE,
  is_gratuity_wage BOOLEAN NOT NULL DEFAULT FALSE,
  is_lta_eligible  BOOLEAN NOT NULL DEFAULT FALSE,
  is_taxable       BOOLEAN NOT NULL DEFAULT TRUE,       -- counts toward taxable salary (TDS); exemptions applied in the TDS engine

  -- ── Meta ────────────────────────────────────────────────────────────────────
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  is_preset        BOOLEAN NOT NULL DEFAULT FALSE,      -- shipped default vs admin-created
  sort_order       INTEGER NOT NULL DEFAULT 0,
  created_by       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),

  CONSTRAINT wage_components_type_chk
    CHECK (component_type IN ('earning','deduction','employer_contribution')),
  CONSTRAINT wage_components_calc_chk
    CHECK (calc_type IN ('fixed','percent_of_ctc','percent_of_basic','percent_of_gross','balancing')),
  -- A percent_* component must carry a percent; a non-percent one must not (clean data for the builder).
  -- left(...) = 'percent_' is used instead of LIKE so there is zero escaping ambiguity.
  CONSTRAINT wage_components_percent_chk
    CHECK (
      (left(calc_type, 8) = 'percent_' AND default_percent IS NOT NULL AND default_percent >= 0)
      OR (left(calc_type, 8) <> 'percent_' AND default_percent IS NULL)
    ),
  UNIQUE (tenant_id, key)
);

CREATE INDEX IF NOT EXISTS ix_wage_components_tenant
  ON anvatrix.wage_components (tenant_id, sort_order) WHERE is_active;
