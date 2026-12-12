-- ============================================================================
-- Sprint 31 / Day 152 — Per-employee salary structures + version history
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-wage-components.sql    (Day 151 — the master, FK'd below)
--     2) node db/run-sql.js migrate-salary-structures.sql  (this file)
--     3) npm run migrate:rls                               (rls.sql FOREACH already lists both new tables)
-- If migrate:rls runs before these, ALTER … ENABLE RLS on a missing table aborts the RLS step.
--
-- VERSIONING MODEL (append-only history — never mutate a non-draft version):
--   • Each row in salary_structures is ONE version of an employee's CTC breakup.
--   • status: draft → active → superseded (or cancelled). A new active version SUPERSEDES the
--     prior one (prior.status='superseded', prior.effective_to = new.effective_from - 1 day).
--   • At most ONE 'active' version per employee, enforced by a partial unique index.
--   • salary_structure_components SNAPSHOTS each wage component's fields (name + statutory flags +
--     amounts) at build time, so editing/deactivating the Day-151 master never rewrites history.
-- Money: NUMERIC(15,2) rupees (matches customers.deal_value), the repo's large-rupee convention.
-- ============================================================================

-- ── Salary structure (one row per version, per employee) ──────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.salary_structures (
  id                     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id              UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  employee_id            UUID NOT NULL REFERENCES anvatrix.users(id)   ON DELETE CASCADE,
  version                INTEGER NOT NULL,                       -- 1,2,3… per (tenant,employee)
  status                 TEXT NOT NULL DEFAULT 'draft',          -- draft / active / superseded / cancelled
  effective_from         DATE NOT NULL,
  effective_to           DATE,                                   -- NULL = open-ended (current); set on supersede
  ctc_annual             NUMERIC(15,2) NOT NULL,                 -- the target the breakup reconciles to
  gross_monthly          NUMERIC(15,2) NOT NULL DEFAULT 0,       -- Σ earning lines / month
  gross_annual           NUMERIC(15,2) NOT NULL DEFAULT 0,
  employer_cost_annual   NUMERIC(15,2) NOT NULL DEFAULT 0,       -- Σ employer_contribution lines / year (CTC reconciliation)
  basic_annual           NUMERIC(15,2) NOT NULL DEFAULT 0,       -- snapshot of the BASIC line (EPFO 50% check audit)
  wages_annual           NUMERIC(15,2) NOT NULL DEFAULT 0,       -- snapshot of Σ is_pf_wage earnings (Basic+DA)
  epfo_compliant         BOOLEAN NOT NULL DEFAULT FALSE,         -- wages_annual >= 50% of ctc_annual at save time
  notes                  TEXT,
  created_by             UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT salary_structures_status_chk    CHECK (status IN ('draft','active','superseded','cancelled')),
  CONSTRAINT salary_structures_effective_chk CHECK (effective_to IS NULL OR effective_to >= effective_from),
  CONSTRAINT salary_structures_ctc_chk       CHECK (ctc_annual >= 0),
  UNIQUE (tenant_id, employee_id, version)
);
-- At most ONE active structure per employee (NULL-safe partial unique).
CREATE UNIQUE INDEX IF NOT EXISTS uq_salary_structures_active
  ON anvatrix.salary_structures (tenant_id, employee_id) WHERE status = 'active';
CREATE INDEX IF NOT EXISTS ix_salary_structures_emp
  ON anvatrix.salary_structures (tenant_id, employee_id, version DESC);

-- ── Salary structure line items (snapshot of each wage component) ──────────────────
CREATE TABLE IF NOT EXISTS anvatrix.salary_structure_components (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  structure_id      UUID NOT NULL REFERENCES anvatrix.salary_structures(id) ON DELETE CASCADE,
  -- Soft link to the master (the SNAPSHOT below is authoritative; SET NULL so deleting a master
  -- row never deletes history — the line keeps its own key/name/flags).
  wage_component_id UUID REFERENCES anvatrix.wage_components(id) ON DELETE SET NULL,
  component_key     TEXT NOT NULL,
  component_name    TEXT NOT NULL,
  component_type    TEXT NOT NULL DEFAULT 'earning',
  calc_type         TEXT NOT NULL DEFAULT 'fixed',
  calc_value        NUMERIC(10,3),                          -- the % or fixed monthly input used
  amount_monthly    NUMERIC(15,2) NOT NULL DEFAULT 0,
  amount_annual     NUMERIC(15,2) NOT NULL DEFAULT 0,
  -- Snapshotted statutory wage-base flags (frozen at build time).
  is_pf_wage        BOOLEAN NOT NULL DEFAULT FALSE,
  is_esi_wage       BOOLEAN NOT NULL DEFAULT FALSE,
  is_bonus_wage     BOOLEAN NOT NULL DEFAULT FALSE,
  is_gratuity_wage  BOOLEAN NOT NULL DEFAULT FALSE,
  is_lta_eligible   BOOLEAN NOT NULL DEFAULT FALSE,
  is_taxable        BOOLEAN NOT NULL DEFAULT TRUE,
  sort_order        INTEGER NOT NULL DEFAULT 0,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ssc_type_chk CHECK (component_type IN ('earning','deduction','employer_contribution')),
  CONSTRAINT ssc_calc_chk CHECK (calc_type IN ('fixed','percent_of_ctc','percent_of_basic','percent_of_gross','balancing')),
  UNIQUE (structure_id, component_key)
);
CREATE INDEX IF NOT EXISTS ix_ssc_structure
  ON anvatrix.salary_structure_components (structure_id, sort_order);
