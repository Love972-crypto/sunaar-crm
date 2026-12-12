-- ============================================================================
-- HRMS Payroll V2 -- canonical employee compensation + audited run adjustments.
-- ============================================================================
-- OWNER-RUN, additive and idempotent. The application never executes this file.
-- Run order (registered in db/migrate-all.js):
--   payroll_groups -> payroll group assignment -> payroll_runs -> THIS -> RLS.
--
-- employee_compensation_versions is the sole effective-dated rate contract used by
-- the V2 payroll resolver. `users.monthly_salary` remains a deploy-window fallback
-- only; new salary writes use the compensation API. Legacy `salary_type='hourly'`
-- rows are deliberately NOT backfilled -- hourly cannot be guessed to mean daily.
--
-- payroll_run_adjustments stores one audited value per run x employee x kind. It is
-- independent of payroll_run_lines because a draft recompute deletes/reinserts line
-- rows. The adjustment therefore survives every recompute and is frozen into the
-- line snapshot at finalize. payroll_run_adjustment_events is the append-only
-- before/after/actor history for every replacement or deletion.
-- ============================================================================

BEGIN;

-- A fresh migrate:all currently adds these legacy profile columns later in its
-- after-RLS phase. Create the two prerequisites here too so this before-RLS
-- migration can backfill safely; the original migration remains an idempotent no-op.
ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS salary_type    TEXT,
  ADD COLUMN IF NOT EXISTS monthly_salary NUMERIC(15,2),
  ADD COLUMN IF NOT EXISTS date_of_joining DATE;

-- Day counts are fractional money inputs (half-day leave and daily-paid credits).
-- The original run migration used INTEGER display columns and the route had to
-- round 0.5 away. Payroll V2 preserves the reviewed value end-to-end.
-- Catalog-guard the type rewrite: ALTER TYPE takes a strong table lock even when
-- the column is already NUMERIC(7,2), and migrate:all is intentionally repeatable.
DO $$
BEGIN
  IF (
    SELECT count(*)
      FROM information_schema.columns
     WHERE table_schema = 'anvatrix'
       AND table_name = 'payroll_run_lines'
       AND column_name IN ('paid_leave_days', 'unpaid_days', 'paid_days')
       AND data_type = 'numeric'
       AND numeric_precision = 7
       AND numeric_scale = 2
  ) <> 3 THEN
    ALTER TABLE anvatrix.payroll_run_lines
      ALTER COLUMN paid_leave_days TYPE NUMERIC(7,2) USING paid_leave_days::numeric,
      ALTER COLUMN unpaid_days     TYPE NUMERIC(7,2) USING unpaid_days::numeric,
      ALTER COLUMN paid_days       TYPE NUMERIC(7,2) USING paid_days::numeric;
  END IF;
END $$;

-- Composite tenant/id keys let the new child tables enforce tenant coherence
-- structurally, in addition to RLS and route-level checks.
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_tenant_id_id
  ON anvatrix.users (tenant_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_payroll_groups_tenant_id_id
  ON anvatrix.payroll_groups (tenant_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_payroll_runs_tenant_id_id
  ON anvatrix.payroll_runs (tenant_id, id);

-- Required for the tenant/user/date-range exclusion constraint below. Neon owner
-- can install this extension; re-running is harmless.
CREATE EXTENSION IF NOT EXISTS btree_gist;

CREATE TABLE IF NOT EXISTS anvatrix.employee_compensation_versions (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id          UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  version          INTEGER NOT NULL,
  effective_from   DATE NOT NULL,
  effective_to     DATE,
  pay_basis        TEXT NOT NULL,
  rate_amount      NUMERIC(15,2) NOT NULL,
  -- Optional historical/audit snapshot only. Live payroll-group resolution is
  -- users.payroll_group_id -> branches.payroll_group_id; this value never competes
  -- with that single assignment chain.
  payroll_group_id UUID REFERENCES anvatrix.payroll_groups(id) ON DELETE SET NULL,
  reason           TEXT NOT NULL,
  source           TEXT NOT NULL DEFAULT 'manual',
  created_by       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT employee_compensation_version_positive CHECK (version > 0),
  CONSTRAINT employee_compensation_dates_check
    CHECK (effective_to IS NULL OR effective_to >= effective_from),
  CONSTRAINT employee_compensation_basis_check CHECK (pay_basis IN ('monthly','daily')),
  CONSTRAINT employee_compensation_rate_check CHECK (rate_amount > 0),
  CONSTRAINT employee_compensation_reason_check CHECK (length(btrim(reason)) BETWEEN 1 AND 1000),
  CONSTRAINT employee_compensation_source_check CHECK (source IN ('manual','legacy_user','import')),
  UNIQUE (tenant_id, user_id, version),
  UNIQUE (tenant_id, user_id, effective_from)
);

-- One open-ended version at most. The exclusion constraint additionally rejects
-- every closed/open overlap, including a backdated insert through a non-API writer.
CREATE UNIQUE INDEX IF NOT EXISTS ux_employee_compensation_open
  ON anvatrix.employee_compensation_versions (tenant_id, user_id)
  WHERE effective_to IS NULL;
CREATE INDEX IF NOT EXISTS ix_employee_compensation_resolve
  ON anvatrix.employee_compensation_versions
     (tenant_id, user_id, effective_from DESC, effective_to);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.employee_compensation_versions'::regclass
       AND conname = 'employee_compensation_tenant_user_fk'
  ) THEN
    ALTER TABLE anvatrix.employee_compensation_versions
      ADD CONSTRAINT employee_compensation_tenant_user_fk
      FOREIGN KEY (tenant_id, user_id)
      REFERENCES anvatrix.users (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.employee_compensation_versions'::regclass
       AND conname = 'employee_compensation_tenant_group_fk'
  ) THEN
    ALTER TABLE anvatrix.employee_compensation_versions
      ADD CONSTRAINT employee_compensation_tenant_group_fk
      FOREIGN KEY (tenant_id, payroll_group_id)
      REFERENCES anvatrix.payroll_groups (tenant_id, id);
  END IF;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.employee_compensation_versions'::regclass
       AND conname = 'employee_compensation_no_overlap'
  ) THEN
    ALTER TABLE anvatrix.employee_compensation_versions
      ADD CONSTRAINT employee_compensation_no_overlap
      EXCLUDE USING gist (
        tenant_id WITH =,
        user_id WITH =,
        daterange(effective_from, COALESCE(effective_to, 'infinity'::date), '[]') WITH &&
      );
  END IF;
END $$;

-- Preserve the amount the old payroll engine actually used. Do not prefer the
-- disconnected salary-structure builder, and do not infer hourly -> daily.
INSERT INTO anvatrix.employee_compensation_versions
  (tenant_id, user_id, version, effective_from, effective_to, pay_basis,
   rate_amount, payroll_group_id, reason, source, created_by)
SELECT u.tenant_id,
       u.id,
       1,
       COALESCE(u.date_of_joining, u.created_at::date, CURRENT_DATE),
       NULL,
       'monthly',
       u.monthly_salary,
       NULL,
       'Migrated from users.monthly_salary',
       'legacy_user',
       NULL
  FROM anvatrix.users u
 WHERE u.monthly_salary IS NOT NULL
   AND u.monthly_salary > 0
   AND (u.salary_type IS NULL OR u.salary_type = 'monthly')
   AND NOT EXISTS (
     SELECT 1 FROM anvatrix.employee_compensation_versions ecv
      WHERE ecv.tenant_id = u.tenant_id AND ecv.user_id = u.id
   )
ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS anvatrix.payroll_run_adjustments (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  run_id      UUID NOT NULL REFERENCES anvatrix.payroll_runs(id) ON DELETE CASCADE,
  user_id     UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE RESTRICT,
  kind        TEXT NOT NULL,
  amount      NUMERIC(15,2) NOT NULL,
  reason      TEXT NOT NULL,
  created_by  UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  updated_by  UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT payroll_run_adjustment_kind_check CHECK (kind IN (
    'incentive','other_earning','manual_fine','salary_deduction','other_deduction',
    'overtime_override','loan_recovery_override','arrears_override'
  )),
  CONSTRAINT payroll_run_adjustment_amount_check CHECK (amount >= 0),
  CONSTRAINT payroll_run_adjustment_reason_check CHECK (length(btrim(reason)) BETWEEN 1 AND 1000),
  UNIQUE (run_id, user_id, kind)
);

CREATE INDEX IF NOT EXISTS ix_payroll_run_adjustments_run
  ON anvatrix.payroll_run_adjustments (tenant_id, run_id, user_id);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.payroll_run_adjustments'::regclass
       AND conname = 'payroll_adjustment_tenant_run_fk'
  ) THEN
    ALTER TABLE anvatrix.payroll_run_adjustments
      ADD CONSTRAINT payroll_adjustment_tenant_run_fk
      FOREIGN KEY (tenant_id, run_id)
      REFERENCES anvatrix.payroll_runs (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.payroll_run_adjustments'::regclass
       AND conname = 'payroll_adjustment_tenant_user_fk'
  ) THEN
    ALTER TABLE anvatrix.payroll_run_adjustments
      ADD CONSTRAINT payroll_adjustment_tenant_user_fk
      FOREIGN KEY (tenant_id, user_id)
      REFERENCES anvatrix.users (tenant_id, id);
  END IF;
END $$;

-- Append-only audit trail. The current adjustment table is the effective state;
-- these events retain every create/update/delete value and actor so replacement
-- PUT semantics never erase payroll decision history.
CREATE TABLE IF NOT EXISTS anvatrix.payroll_run_adjustment_events (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  run_id      UUID NOT NULL REFERENCES anvatrix.payroll_runs(id) ON DELETE CASCADE,
  user_id     UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE RESTRICT,
  kind        TEXT NOT NULL,
  action      TEXT NOT NULL,
  old_amount  NUMERIC(15,2),
  old_reason  TEXT,
  new_amount  NUMERIC(15,2),
  new_reason  TEXT,
  actor_id    UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT payroll_adjustment_event_kind_check CHECK (kind IN (
    'incentive','other_earning','manual_fine','salary_deduction','other_deduction',
    'overtime_override','loan_recovery_override','arrears_override'
  )),
  CONSTRAINT payroll_adjustment_event_action_check CHECK (action IN ('create','update','delete')),
  CONSTRAINT payroll_adjustment_event_shape_check CHECK (
    (action = 'create' AND old_amount IS NULL AND new_amount IS NOT NULL)
    OR (action = 'update' AND old_amount IS NOT NULL AND new_amount IS NOT NULL)
    OR (action = 'delete' AND old_amount IS NOT NULL AND new_amount IS NULL)
  )
);

CREATE INDEX IF NOT EXISTS ix_payroll_adjustment_events_run
  ON anvatrix.payroll_run_adjustment_events
     (tenant_id, run_id, user_id, created_at, id);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.payroll_run_adjustment_events'::regclass
       AND conname = 'payroll_adjustment_event_tenant_run_fk'
  ) THEN
    ALTER TABLE anvatrix.payroll_run_adjustment_events
      ADD CONSTRAINT payroll_adjustment_event_tenant_run_fk
      FOREIGN KEY (tenant_id, run_id)
      REFERENCES anvatrix.payroll_runs (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.payroll_run_adjustment_events'::regclass
       AND conname = 'payroll_adjustment_event_tenant_user_fk'
  ) THEN
    ALTER TABLE anvatrix.payroll_run_adjustment_events
      ADD CONSTRAINT payroll_adjustment_event_tenant_user_fk
      FOREIGN KEY (tenant_id, user_id)
      REFERENCES anvatrix.users (tenant_id, id);
  END IF;
END $$;

COMMIT;
