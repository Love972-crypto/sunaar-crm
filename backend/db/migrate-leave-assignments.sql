-- ============================================================================
-- Employee leave assignments -- explicit, effective-dated leave eligibility
-- ============================================================================
-- Owner-run, idempotent. This file creates a NEW tenant-scoped table, so it is
-- registered in migrate-all.js before the RLS pass and in db/rls.sql.
--
-- `default_entitlement_amount` is the amount credited PER accrual cycle:
--   monthly -> days per month (4 means 4, never 48 / 12 in the new contract)
--   annual/on_join -> days for that grant
--   per_present_days/on_earn -> 1 per earned unit
--
-- Existing active employees are assigned every currently-visible leave type so
-- applying this migration cannot make an installed tenant lose leave access.
-- New leave types remain unassigned until an admin explicitly assigns them.
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS btree_gist;

-- Older installed databases may not have reached migrate-users-hr-columns.sql
-- yet. The assignment backfill uses DOJ, so establish this nullable prerequisite
-- here as well; the original migration remains an idempotent no-op later.
ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS date_of_joining DATE;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='anvatrix' AND table_name='leave_types'
       AND column_name='is_active'
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='anvatrix' AND table_name='leave_types'
       AND column_name='accrual_every_n_present_days'
  ) THEN
    RAISE EXCEPTION
      'migrate-leave-policy.sql must run before migrate-leave-assignments.sql';
  END IF;
END $$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM anvatrix.leave_types
     WHERE accrual_pattern='per_present_days'
       AND COALESCE(accrual_every_n_present_days, 0) <= 0
  ) THEN
    RAISE EXCEPTION
      'repair leave_types per_present_days rows with a positive accrual_every_n_present_days first';
  END IF;
END $$;

ALTER TABLE anvatrix.leave_types
  ADD COLUMN IF NOT EXISTS default_entitlement_amount NUMERIC(7,2),
  ADD COLUMN IF NOT EXISTS is_flexible_off BOOLEAN NOT NULL DEFAULT FALSE;

-- Preserve legacy semantics at cut-over. The old monthly field stored an annual
-- total; the new field stores the direct monthly amount.
UPDATE anvatrix.leave_types
   SET default_entitlement_amount = CASE
         WHEN accrual_pattern = 'monthly' THEN ROUND(default_annual_quota / 12.0, 2)
         WHEN accrual_pattern = 'quarterly' THEN ROUND(default_annual_quota / 4.0, 2)
         WHEN accrual_pattern IN ('per_present_days', 'on_earn') THEN 1
         ELSE default_annual_quota
       END
 WHERE default_entitlement_amount IS NULL;

-- Earned-by-attendance is deliberately one leave day per completed N-day unit.
-- Keep that meaning structural so a UI/API value can never promise "2 per unit"
-- while the earned sweeper grants one.
UPDATE anvatrix.leave_types
   SET default_entitlement_amount = 1
 WHERE accrual_pattern = 'per_present_days'
   AND default_entitlement_amount IS DISTINCT FROM 1::numeric;

ALTER TABLE anvatrix.leave_types
  ALTER COLUMN default_entitlement_amount SET DEFAULT 0,
  ALTER COLUMN default_entitlement_amount SET NOT NULL;

ALTER TABLE anvatrix.leave_types
  DROP CONSTRAINT IF EXISTS chk_leave_types_entitlement_amount;
ALTER TABLE anvatrix.leave_types
  ADD CONSTRAINT chk_leave_types_entitlement_amount
  CHECK (default_entitlement_amount >= 0 AND default_entitlement_amount <= 365);

ALTER TABLE anvatrix.leave_types
  DROP CONSTRAINT IF EXISTS chk_leave_types_earned_entitlement;
ALTER TABLE anvatrix.leave_types
  ADD CONSTRAINT chk_leave_types_earned_entitlement
  CHECK (accrual_pattern <> 'per_present_days' OR default_entitlement_amount = 1);

ALTER TABLE anvatrix.leave_types
  DROP CONSTRAINT IF EXISTS chk_leave_types_monthly_entitlement;
ALTER TABLE anvatrix.leave_types
  ADD CONSTRAINT chk_leave_types_monthly_entitlement
  CHECK (accrual_pattern <> 'monthly' OR default_entitlement_amount <= 31);

ALTER TABLE anvatrix.leave_types
  DROP CONSTRAINT IF EXISTS chk_leave_types_flexible_off;
ALTER TABLE anvatrix.leave_types
  ADD CONSTRAINT chk_leave_types_flexible_off
  CHECK (NOT is_flexible_off OR (is_paid AND accrual_pattern = 'monthly'));

-- Composite keys let the assignment table prove tenant coherence itself. The
-- users index is shared with Payroll V2; both migrations use the same idempotent
-- name so either owner-run order is safe.
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_tenant_id_id
  ON anvatrix.users (tenant_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_leave_types_tenant_id_id
  ON anvatrix.leave_types (tenant_id, id);

CREATE TABLE IF NOT EXISTS anvatrix.employee_leave_assignments (
  id                           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                    UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id                      UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  leave_type_id                UUID NOT NULL REFERENCES anvatrix.leave_types(id) ON DELETE RESTRICT,
  effective_from               DATE NOT NULL,
  effective_to                 DATE,
  entitlement_amount           NUMERIC(7,2) NOT NULL,
  accrual_pattern              TEXT NOT NULL,
  accrual_every_n_present_days INTEGER,
  is_flexible_off              BOOLEAN NOT NULL DEFAULT FALSE,
  assignment_source            TEXT NOT NULL DEFAULT 'manual',
  assigned_by_user_id          UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  ended_by_user_id             UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  cancelled_at                 TIMESTAMPTZ,
  cancelled_by_user_id         UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  end_reason                   TEXT,
  created_at                   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (effective_to IS NULL OR effective_to >= effective_from),
  CHECK (entitlement_amount >= 0 AND entitlement_amount <= 365),
  CHECK (accrual_pattern IN ('monthly','quarterly','annual','on_join','per_present_days','on_earn')),
  CHECK (
    (accrual_pattern = 'per_present_days' AND accrual_every_n_present_days > 0)
    OR
    (accrual_pattern <> 'per_present_days' AND accrual_every_n_present_days IS NULL)
  ),
  CHECK (NOT is_flexible_off OR accrual_pattern = 'monthly'),
  CHECK (assignment_source IN ('manual','bulk','legacy_backfill','system'))
);

-- Also makes a partial/early owner run converge to the final shape.
ALTER TABLE anvatrix.employee_leave_assignments
  ADD COLUMN IF NOT EXISTS cancelled_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS cancelled_by_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL;

UPDATE anvatrix.employee_leave_assignments
   SET entitlement_amount = 1,
       updated_at = now()
 WHERE accrual_pattern = 'per_present_days'
   AND entitlement_amount IS DISTINCT FROM 1::numeric;

ALTER TABLE anvatrix.employee_leave_assignments
  DROP CONSTRAINT IF EXISTS chk_ela_earned_entitlement;
ALTER TABLE anvatrix.employee_leave_assignments
  ADD CONSTRAINT chk_ela_earned_entitlement
  CHECK (accrual_pattern <> 'per_present_days' OR entitlement_amount = 1);

ALTER TABLE anvatrix.employee_leave_assignments
  DROP CONSTRAINT IF EXISTS chk_ela_monthly_entitlement;
ALTER TABLE anvatrix.employee_leave_assignments
  ADD CONSTRAINT chk_ela_monthly_entitlement
  CHECK (accrual_pattern <> 'monthly' OR entitlement_amount <= 31);

-- An earlier draft used an unconditional UNIQUE over effective_from. A safely
-- cancelled never-effective row must not block a corrected replacement period,
-- so remove that exact legacy shape if it exists and replace it with a partial
-- unique index over non-cancelled rows below.
DO $$
DECLARE
  old_unique TEXT;
BEGIN
  SELECT conname INTO old_unique
    FROM pg_constraint
   WHERE conrelid = 'anvatrix.employee_leave_assignments'::regclass
     AND contype = 'u'
     AND pg_get_constraintdef(oid) =
       'UNIQUE (tenant_id, user_id, leave_type_id, effective_from)'
   LIMIT 1;
  IF old_unique IS NOT NULL THEN
    EXECUTE format('ALTER TABLE anvatrix.employee_leave_assignments DROP CONSTRAINT %I', old_unique);
  END IF;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.employee_leave_assignments'::regclass
       AND conname = 'ela_tenant_user_fk'
  ) THEN
    ALTER TABLE anvatrix.employee_leave_assignments
      ADD CONSTRAINT ela_tenant_user_fk
      FOREIGN KEY (tenant_id, user_id)
      REFERENCES anvatrix.users (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.employee_leave_assignments'::regclass
       AND conname = 'ela_tenant_leave_type_fk'
  ) THEN
    ALTER TABLE anvatrix.employee_leave_assignments
      ADD CONSTRAINT ela_tenant_leave_type_fk
      FOREIGN KEY (tenant_id, leave_type_id)
      REFERENCES anvatrix.leave_types (tenant_id, id);
  END IF;
END $$;

-- Prevent two simultaneously-effective policy rows for the same employee/type.
-- The range is inclusive at both API boundaries; PostgreSQL canonicalizes DATE
-- ranges so Jan-31 followed by Feb-01 remains adjacent, not overlapping. A
-- never-effective soft cancellation remains in history but leaves the active
-- range set. Rebuild is intentional so an early draft run converges safely.
ALTER TABLE anvatrix.employee_leave_assignments
  DROP CONSTRAINT IF EXISTS ex_employee_leave_assignment_dates;
ALTER TABLE anvatrix.employee_leave_assignments
  ADD CONSTRAINT ex_employee_leave_assignment_dates
  EXCLUDE USING gist (
    tenant_id WITH =,
    user_id WITH =,
    leave_type_id WITH =,
    daterange(effective_from, effective_to, '[]') WITH &&
  ) WHERE (cancelled_at IS NULL);

-- An employee may have at most one payroll-flexible-off contract on a date,
-- even when two admins concurrently assign different flexible leave types.
ALTER TABLE anvatrix.employee_leave_assignments
  DROP CONSTRAINT IF EXISTS ex_employee_flexible_off_assignment_dates;
ALTER TABLE anvatrix.employee_leave_assignments
  ADD CONSTRAINT ex_employee_flexible_off_assignment_dates
  EXCLUDE USING gist (
    tenant_id WITH =,
    user_id WITH =,
    daterange(effective_from, effective_to, '[]') WITH &&
  ) WHERE (is_flexible_off AND cancelled_at IS NULL);

CREATE UNIQUE INDEX IF NOT EXISTS ux_ela_effective_start_active
  ON anvatrix.employee_leave_assignments
     (tenant_id, user_id, leave_type_id, effective_from)
  WHERE cancelled_at IS NULL;

-- Structural keys for the narrow monthly-credit audit ledger below.
CREATE UNIQUE INDEX IF NOT EXISTS ux_ela_tenant_id_id
  ON anvatrix.employee_leave_assignments (tenant_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_leave_accrual_runs_tenant_id_id
  ON anvatrix.leave_accrual_runs (tenant_id, id);

-- Exactly-once accounting fence for monthly assignment credits. This is
-- intentionally NOT a general grant/expiry ledger: it records only the amount
-- a monthly assignment contributed to one already-claimed accrual month. A
-- future soft-cancel reverses the still-available portion and records any
-- legally consumed portion retained in the aggregate balance.
CREATE TABLE IF NOT EXISTS anvatrix.leave_assignment_monthly_credits (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                 UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  assignment_id             UUID NOT NULL,
  accrual_run_id             UUID NOT NULL,
  user_id                    UUID NOT NULL,
  leave_type_id              UUID NOT NULL,
  fy_start_date              DATE NOT NULL,
  accrual_month              DATE NOT NULL,
  credited_amount            NUMERIC(7,2) NOT NULL,
  source                     TEXT NOT NULL,
  posted_by_user_id          UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  posted_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
  reversed_amount            NUMERIC(7,2) NOT NULL DEFAULT 0,
  retained_consumed_amount   NUMERIC(7,2) NOT NULL DEFAULT 0,
  reversed_by_user_id        UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  reversed_at                TIMESTAMPTZ,
  reversal_reason            TEXT,
  UNIQUE (tenant_id, assignment_id, accrual_month),
  CHECK (EXTRACT(DAY FROM accrual_month) = 1),
  CHECK (credited_amount > 0),
  CHECK (source IN ('sweeper','assignment_catchup')),
  CHECK (reversed_amount >= 0 AND retained_consumed_amount >= 0),
  CHECK (
    (reversed_at IS NULL AND reversed_amount = 0 AND retained_consumed_amount = 0)
    OR
    (reversed_at IS NOT NULL
      AND reversed_amount + retained_consumed_amount = credited_amount)
  )
);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.leave_assignment_monthly_credits'::regclass
       AND conname = 'lamc_tenant_assignment_fk'
  ) THEN
    ALTER TABLE anvatrix.leave_assignment_monthly_credits
      ADD CONSTRAINT lamc_tenant_assignment_fk
      FOREIGN KEY (tenant_id, assignment_id)
      REFERENCES anvatrix.employee_leave_assignments (tenant_id, id) ON DELETE CASCADE;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.leave_assignment_monthly_credits'::regclass
       AND conname = 'lamc_tenant_run_fk'
  ) THEN
    ALTER TABLE anvatrix.leave_assignment_monthly_credits
      ADD CONSTRAINT lamc_tenant_run_fk
      FOREIGN KEY (tenant_id, accrual_run_id)
      REFERENCES anvatrix.leave_accrual_runs (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.leave_assignment_monthly_credits'::regclass
       AND conname = 'lamc_tenant_user_fk'
  ) THEN
    ALTER TABLE anvatrix.leave_assignment_monthly_credits
      ADD CONSTRAINT lamc_tenant_user_fk
      FOREIGN KEY (tenant_id, user_id)
      REFERENCES anvatrix.users (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.leave_assignment_monthly_credits'::regclass
       AND conname = 'lamc_tenant_leave_type_fk'
  ) THEN
    ALTER TABLE anvatrix.leave_assignment_monthly_credits
      ADD CONSTRAINT lamc_tenant_leave_type_fk
      FOREIGN KEY (tenant_id, leave_type_id)
      REFERENCES anvatrix.leave_types (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.leave_assignment_monthly_credits'::regclass
       AND conname = 'lamc_tenant_posted_by_fk'
  ) THEN
    ALTER TABLE anvatrix.leave_assignment_monthly_credits
      ADD CONSTRAINT lamc_tenant_posted_by_fk
      FOREIGN KEY (tenant_id, posted_by_user_id)
      REFERENCES anvatrix.users (tenant_id, id);
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.leave_assignment_monthly_credits'::regclass
       AND conname = 'lamc_tenant_reversed_by_fk'
  ) THEN
    ALTER TABLE anvatrix.leave_assignment_monthly_credits
      ADD CONSTRAINT lamc_tenant_reversed_by_fk
      FOREIGN KEY (tenant_id, reversed_by_user_id)
      REFERENCES anvatrix.users (tenant_id, id);
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS ix_lamc_run
  ON anvatrix.leave_assignment_monthly_credits (tenant_id, accrual_run_id);
CREATE INDEX IF NOT EXISTS ix_lamc_assignment_open_reversal
  ON anvatrix.leave_assignment_monthly_credits (tenant_id, assignment_id, accrual_month)
  WHERE reversed_at IS NULL;

CREATE INDEX IF NOT EXISTS ix_ela_user_effective
  ON anvatrix.employee_leave_assignments
     (tenant_id, user_id, effective_from DESC, effective_to);
CREATE INDEX IF NOT EXISTS ix_ela_type_effective
  ON anvatrix.employee_leave_assignments
     (tenant_id, leave_type_id, effective_from DESC, effective_to);
DROP INDEX IF EXISTS anvatrix.ix_ela_current;
CREATE INDEX ix_ela_current
  ON anvatrix.employee_leave_assignments (tenant_id, leave_type_id, user_id)
  WHERE effective_to IS NULL AND cancelled_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_ela_assigned_by
  ON anvatrix.employee_leave_assignments (assigned_by_user_id)
  WHERE assigned_by_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_ela_ended_by
  ON anvatrix.employee_leave_assignments (ended_by_user_id)
  WHERE ended_by_user_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_ela_cancelled_by
  ON anvatrix.employee_leave_assignments (cancelled_by_user_id)
  WHERE cancelled_by_user_id IS NOT NULL;

-- Compatibility backfill. `NOT EXISTS` intentionally wins over an INSERT
-- conflict target: if an admin already created/ended any assignment for the
-- employee/type, re-running this migration must never resurrect it.
INSERT INTO anvatrix.employee_leave_assignments
  (tenant_id, user_id, leave_type_id, effective_from, entitlement_amount,
   accrual_pattern, accrual_every_n_present_days, is_flexible_off,
   assignment_source)
SELECT u.tenant_id,
       u.id,
       lt.id,
       COALESCE(u.date_of_joining, DATE '1900-01-01'),
       lt.default_entitlement_amount,
       lt.accrual_pattern,
       CASE WHEN lt.accrual_pattern = 'per_present_days'
            THEN lt.accrual_every_n_present_days ELSE NULL END,
       lt.is_flexible_off,
       'legacy_backfill'
  FROM anvatrix.users u
  JOIN anvatrix.leave_types lt ON lt.tenant_id = u.tenant_id
 WHERE u.is_active = TRUE
   AND u.role <> 'super_admin'
   AND lt.is_active = TRUE
   AND lt.key NOT LIKE 'SYS\_%'
   AND NOT EXISTS (
     SELECT 1
       FROM anvatrix.employee_leave_assignments ela
      WHERE ela.tenant_id = u.tenant_id
        AND ela.user_id = u.id
        AND ela.leave_type_id = lt.id
   )
ON CONFLICT DO NOTHING;

COMMIT;
