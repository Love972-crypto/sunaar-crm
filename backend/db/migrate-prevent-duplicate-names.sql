-- ============================================================================
-- WHAT THIS DOES   (run ONCE, by hand, in the Neon SQL editor — owner only)
-- ----------------------------------------------------------------------------
-- Stops duplicate NAMES and EMPLOYEE CODES from sneaking in:
--   1. Branch / department / designation / shift names become unique even across
--      letter-case + stray spaces  ("Sales", "sales", "Sales " can no longer
--      co-exist in the same parent).
--   2. Employee-code uniqueness is checked at INSERT time, so a duplicate shows
--      the friendly "already exists" error instead of silently saving nothing.
--   3. (bonus) adds the index the dashboard's lead-source chart needs.
--
-- Safe to re-run (every statement is IF-guarded / idempotent).
-- If a "could not create unique index ... duplicate key" error appears, you
-- already have case-variant duplicates — find + clean them, then re-run.
-- ============================================================================

BEGIN;

-- 1. Case-insensitive name uniqueness (folds case + trims outer whitespace).
--    Additive — the existing exact-match UNIQUE stays (redundant but harmless).
CREATE UNIQUE INDEX IF NOT EXISTS ux_branches_tenant_lname
  ON anvatrix.branches (tenant_id, lower(btrim(name)));

CREATE UNIQUE INDEX IF NOT EXISTS ux_departments_branch_lname
  ON anvatrix.departments (branch_id, lower(btrim(name)));

CREATE UNIQUE INDEX IF NOT EXISTS ux_designations_dept_lname
  ON anvatrix.designations (department_id, lower(btrim(name)));

CREATE UNIQUE INDEX IF NOT EXISTS ux_shifts_tenant_lname
  ON anvatrix.shifts (tenant_id, lower(btrim(name)));

-- 2. emp_code: make the (tenant_id, emp_code) UNIQUE check IMMEDIATE. The current
--    DEFERRABLE INITIALLY DEFERRED constraint checks at COMMIT — AFTER the response
--    is already sent — so a duplicate emp_code returns a phantom 201 then silently
--    saves nothing. A plain (immediate) UNIQUE raises 23505 at INSERT, so the
--    route's 23505 -> 409 'duplicate' mapping fires and the admin sees the error.
--    (No committed duplicates can exist today — the deferred check rejected them at
--    COMMIT — so re-adding a plain UNIQUE will not fail on existing data.)
DO $$
DECLARE c text;
BEGIN
  SELECT conname INTO c
    FROM pg_constraint
   WHERE conrelid = 'anvatrix.users'::regclass
     AND contype = 'u'
     AND condeferrable = true
     AND pg_get_constraintdef(oid) ILIKE '%emp_code%';
  IF c IS NOT NULL THEN
    EXECUTE format('ALTER TABLE anvatrix.users DROP CONSTRAINT %I', c);
    ALTER TABLE anvatrix.users
      ADD CONSTRAINT users_tenant_emp_code_key UNIQUE (tenant_id, emp_code);
    RAISE NOTICE 'emp_code unique is now immediate (was deferrable: %)', c;
  END IF;
END $$;

-- 3. (bonus) Dashboard lead-source chart index — the 30-day source query filters
--    on (tenant_id, captured_at); only (tenant_id, customer_id) existed before.
CREATE INDEX IF NOT EXISTS ix_csrc_tenant_captured
  ON anvatrix.customer_sources (tenant_id, captured_at);

COMMIT;
