-- ============================================================================
-- Configurable Leave Policy — leave_types: is_active + earned-mode N
-- ============================================================================
-- Normal owner-run catch-up: cd backend && npm run migrate:all
-- Pure additive ALTER on leave_types. It runs before the RLS pass in
-- migrate-all.js because migrate-leave-assignments.sql snapshots these columns while backfilling.
--
--   is_active BOOL DEFAULT TRUE — soft-deactivate a policy type (mirrors shifts.is_active).
--     Existing rows all default TRUE (nothing disappears on migrate). Gates FUTURE
--     selectability only: new requests + balance chips + accrual. History/decide/muster/
--     payroll deliberately ignore it (a leave valid when taken stays valid/paid).
--   accrual_every_n_present_days INT NULL — the earned-mode divisor: with
--     accrual_pattern='per_present_days', every N present-day-credits (present/late/
--     late_fined=1, half_day=0.5 — the Attendance-V2 day-credit table) earn 1 leave,
--     evaluated month-end cumulatively from FY start (remainder carries via FLOOR).
--     NULL for every other pattern; pairing is app/zod-enforced (accrual_pattern stays
--     an unconstrained TEXT per house style — no enum CHECK retrofit).
--
-- SYS_ADJ_PL / SYS_ADJ_LWP (attendance bulk-adjust markers) need no column here: every
-- employee-facing read + the /v1/leave/types CRUD filters them by the reserved key
-- prefix (key NOT LIKE 'SYS\_%'), which works pre- AND post-migration.
-- ============================================================================

BEGIN;
SET LOCAL search_path = anvatrix, public;

-- Catalog guards keep a correct repeat run an operational no-op. Compatible drift in
-- nullability/defaults is repaired in place. An incompatible data type is stopped with
-- a clear error instead of attempting a potentially lossy coercion. This migration
-- intentionally does not impose or recreate any tenant leave policy row.
DO $leave_policy_columns$
DECLARE
  column_type TEXT;
  column_not_null BOOLEAN;
  column_default_norm TEXT;
BEGIN
  SELECT format_type(attribute.atttypid, attribute.atttypmod),
         attribute.attnotnull,
         regexp_replace(
           lower(COALESCE(pg_get_expr(attribute_default.adbin, attribute_default.adrelid), '')),
           '[()[:space:]]+', '', 'g'
         )
    INTO column_type, column_not_null, column_default_norm
    FROM pg_attribute AS attribute
    LEFT JOIN pg_attrdef AS attribute_default
      ON attribute_default.adrelid=attribute.attrelid
     AND attribute_default.adnum=attribute.attnum
   WHERE attribute.attrelid='anvatrix.leave_types'::regclass
     AND attribute.attname='is_active'
     AND attribute.attnum>0
     AND NOT attribute.attisdropped;

  IF NOT FOUND THEN
    ALTER TABLE anvatrix.leave_types
      ADD COLUMN is_active BOOLEAN NOT NULL DEFAULT TRUE;
  ELSIF column_type <> 'boolean' THEN
    RAISE EXCEPTION USING
      ERRCODE='42804',
      MESSAGE=format(
        'anvatrix.leave_types.is_active has incompatible type %s; expected boolean',
        column_type
      ),
      HINT='Correct the column type explicitly after reviewing its data, then rerun migrate:all.';
  ELSE
    IF column_default_norm <> 'true' THEN
      ALTER TABLE anvatrix.leave_types
        ALTER COLUMN is_active SET DEFAULT TRUE;
    END IF;

    IF NOT column_not_null THEN
      UPDATE anvatrix.leave_types
         SET is_active=TRUE
       WHERE is_active IS NULL;
      ALTER TABLE anvatrix.leave_types
        ALTER COLUMN is_active SET NOT NULL;
    END IF;
  END IF;

  SELECT format_type(attribute.atttypid, attribute.atttypmod),
         attribute.attnotnull,
         regexp_replace(
           lower(COALESCE(pg_get_expr(attribute_default.adbin, attribute_default.adrelid), '')),
           '[()[:space:]]+', '', 'g'
         )
    INTO column_type, column_not_null, column_default_norm
    FROM pg_attribute AS attribute
    LEFT JOIN pg_attrdef AS attribute_default
      ON attribute_default.adrelid=attribute.attrelid
     AND attribute_default.adnum=attribute.attnum
   WHERE attribute.attrelid='anvatrix.leave_types'::regclass
     AND attribute.attname='accrual_every_n_present_days'
     AND attribute.attnum>0
     AND NOT attribute.attisdropped;

  IF NOT FOUND THEN
    ALTER TABLE anvatrix.leave_types
      ADD COLUMN accrual_every_n_present_days INTEGER;
  ELSIF column_type <> 'integer' THEN
    RAISE EXCEPTION USING
      ERRCODE='42804',
      MESSAGE=format(
        'anvatrix.leave_types.accrual_every_n_present_days has incompatible type %s; expected integer',
        column_type
      ),
      HINT='Correct the column type explicitly after reviewing its data, then rerun migrate:all.';
  ELSE
    IF column_default_norm <> '' THEN
      ALTER TABLE anvatrix.leave_types
        ALTER COLUMN accrual_every_n_present_days DROP DEFAULT;
    END IF;

    IF column_not_null THEN
      ALTER TABLE anvatrix.leave_types
        ALTER COLUMN accrual_every_n_present_days DROP NOT NULL;
    END IF;
  END IF;
END
$leave_policy_columns$;

-- Guard: the earned-mode divisor must be a positive integer when set.
DO $leave_policy_constraint$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_constraint c
     WHERE c.conrelid='anvatrix.leave_types'::regclass
       AND c.conname='chk_leave_types_earned_n'
       AND c.contype='c'
       AND c.convalidated
       AND regexp_replace(
             lower(pg_get_constraintdef(c.oid)),
             '[()[:space:]]+', '', 'g'
           )='checkaccrual_every_n_present_daysisnulloraccrual_every_n_present_days>0'
  ) THEN
    IF EXISTS (
      SELECT 1 FROM pg_constraint c
       WHERE c.conrelid='anvatrix.leave_types'::regclass
         AND c.conname='chk_leave_types_earned_n'
    ) THEN
      ALTER TABLE anvatrix.leave_types
        DROP CONSTRAINT chk_leave_types_earned_n;
    END IF;
    ALTER TABLE anvatrix.leave_types
      ADD CONSTRAINT chk_leave_types_earned_n
      CHECK (accrual_every_n_present_days IS NULL OR accrual_every_n_present_days > 0);
  END IF;
END
$leave_policy_constraint$;

COMMIT;
