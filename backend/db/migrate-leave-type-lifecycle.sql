-- ============================================================================
-- Leave-type lifecycle hardening: COMP_OFF identity + history-safe deletion FKs
-- ============================================================================
-- afterRls: all four child tables already exist/RLS is installed, and
-- migrate-leave-types-encashable.sql has added the COMP_OFF marker columns.
--
-- Repeat contract:
--   * insert only a MISSING COMP_OFF row, inactive; never rewrite an existing policy;
--   * correct FK definitions are catalog-only no-ops;
--   * drifted named FKs are replaced once with validated tenant-coherent RESTRICT FKs;
--   * existing tenant/type mismatches stop with a clear error instead of rewriting history.
-- ============================================================================

BEGIN;
SET LOCAL search_path = anvatrix, public;

-- Composite FKs need an exact unique parent key. The assignment migration normally
-- supplies one; this guard safely converges a drifted/older install without replacing
-- any existing usable index.
DO $leave_type_parent_key$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_index AS catalog
     WHERE catalog.indrelid='anvatrix.leave_types'::regclass
       AND catalog.indisunique
       AND catalog.indisvalid
       AND catalog.indisready
       AND catalog.indimmediate
       AND catalog.indnkeyatts=2
       AND catalog.indnatts=2
       AND catalog.indpred IS NULL
       AND catalog.indexprs IS NULL
       AND (
         SELECT array_agg(attribute.attname::TEXT ORDER BY key_column.ordinality)
           FROM unnest(catalog.indkey::SMALLINT[]) WITH ORDINALITY
             AS key_column(attnum, ordinality)
           JOIN pg_attribute AS attribute
             ON attribute.attrelid=catalog.indrelid
            AND attribute.attnum=key_column.attnum
       )=ARRAY['tenant_id','id']::TEXT[]
  ) THEN
    DROP INDEX IF EXISTS anvatrix.ux_leave_types_tenant_id_id_lifecycle;
    CREATE UNIQUE INDEX ux_leave_types_tenant_id_id_lifecycle
      ON anvatrix.leave_types (tenant_id, id);
  END IF;
END
$leave_type_parent_key$;

-- System identity catch-up. Existing rows (including legacy/customized COMP_OFF rows)
-- deliberately win and are not changed here; runtime restore performs canonical repair.
INSERT INTO anvatrix.leave_types (
  tenant_id, key, name, is_paid, is_active,
  default_annual_quota, default_entitlement_amount, is_flexible_off,
  accrual_pattern, accrual_every_n_present_days,
  carry_forward_max, encashable_on_exit, is_encashable, is_compoff,
  requires_doc_above_days, gender_restriction, min_service_months
)
SELECT tenant.id, 'COMP_OFF', 'Comp Off', TRUE, FALSE,
       0, 1, FALSE, 'on_earn', NULL,
       NULL, FALSE, FALSE, TRUE, NULL, NULL, 0
  FROM anvatrix.tenants AS tenant
 WHERE NOT EXISTS (
   SELECT 1
     FROM anvatrix.leave_types AS leave_type
    WHERE leave_type.tenant_id=tenant.id AND leave_type.key='COMP_OFF'
 )
ON CONFLICT (tenant_id, key) DO NOTHING;

-- The row lock used by permanent deletion is race-safe only when every child insert
-- takes a key-share lock through these exact FKs. Detect all repairs first and lock the
-- parent before touching children; the loop order is stable and keeps monthly credits
-- after their assignment parent.
DO $leave_type_history_fks$
DECLARE
  target RECORD;
  fk_repair_needed BOOLEAN;
  fk_exact BOOLEAN;
  has_tenant_mismatch BOOLEAN;
BEGIN
  IF EXISTS (
    SELECT 1
      FROM (VALUES
        ('leave_requests'),
        ('leave_balances'),
        ('employee_leave_assignments'),
        ('leave_assignment_monthly_credits')
      ) AS required(table_name)
     WHERE to_regclass(format('anvatrix.%I', required.table_name)) IS NULL
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE='42P01',
      MESSAGE='leave-type lifecycle dependencies are missing',
      HINT='Run the normal migrate:all chain so leave tables and assignments exist first.';
  END IF;

  SELECT EXISTS (
    SELECT 1
      FROM (VALUES
        ('leave_requests', 'leave_requests_tenant_leave_type_fk'),
        ('leave_balances', 'leave_balances_tenant_leave_type_fk'),
        ('employee_leave_assignments', 'ela_tenant_leave_type_fk'),
        ('leave_assignment_monthly_credits', 'lamc_tenant_leave_type_fk')
      ) AS expected(table_name, constraint_name)
     WHERE NOT EXISTS (
       SELECT 1
         FROM pg_constraint AS fk
        WHERE fk.conrelid=to_regclass(format('anvatrix.%I', expected.table_name))
          AND fk.conname=expected.constraint_name
          AND fk.contype='f'
          AND fk.confrelid='anvatrix.leave_types'::regclass
          AND fk.confdeltype='r'
          AND fk.confupdtype='a'
          AND fk.confmatchtype='s'
          AND NOT fk.condeferrable
          AND NOT fk.condeferred
          AND fk.convalidated
          AND fk.conkey=ARRAY[
            (SELECT attribute.attnum FROM pg_attribute AS attribute
              WHERE attribute.attrelid=fk.conrelid AND attribute.attname='tenant_id'
                AND attribute.attnum>0 AND NOT attribute.attisdropped),
            (SELECT attribute.attnum FROM pg_attribute AS attribute
              WHERE attribute.attrelid=fk.conrelid AND attribute.attname='leave_type_id'
                AND attribute.attnum>0 AND NOT attribute.attisdropped)
          ]::SMALLINT[]
          AND fk.confkey=ARRAY[
            (SELECT attribute.attnum FROM pg_attribute AS attribute
              WHERE attribute.attrelid=fk.confrelid AND attribute.attname='tenant_id'
                AND attribute.attnum>0 AND NOT attribute.attisdropped),
            (SELECT attribute.attnum FROM pg_attribute AS attribute
              WHERE attribute.attrelid=fk.confrelid AND attribute.attname='id'
                AND attribute.attnum>0 AND NOT attribute.attisdropped)
          ]::SMALLINT[]
     )
  ) INTO fk_repair_needed;

  IF fk_repair_needed THEN
    LOCK TABLE anvatrix.leave_types IN SHARE ROW EXCLUSIVE MODE;
  END IF;

  FOR target IN
    SELECT expected.table_name, expected.constraint_name
      FROM (VALUES
        (1, 'leave_requests', 'leave_requests_tenant_leave_type_fk'),
        (2, 'leave_balances', 'leave_balances_tenant_leave_type_fk'),
        (3, 'employee_leave_assignments', 'ela_tenant_leave_type_fk'),
        (4, 'leave_assignment_monthly_credits', 'lamc_tenant_leave_type_fk')
      ) AS expected(lock_order, table_name, constraint_name)
     ORDER BY expected.lock_order
  LOOP
    SELECT EXISTS (
      SELECT 1
        FROM pg_constraint AS fk
       WHERE fk.conrelid=to_regclass(format('anvatrix.%I', target.table_name))
         AND fk.conname=target.constraint_name
         AND fk.contype='f'
         AND fk.confrelid='anvatrix.leave_types'::regclass
         AND fk.confdeltype='r'
         AND fk.confupdtype='a'
         AND fk.confmatchtype='s'
         AND NOT fk.condeferrable
         AND NOT fk.condeferred
         AND fk.convalidated
         AND fk.conkey=ARRAY[
           (SELECT attribute.attnum FROM pg_attribute AS attribute
             WHERE attribute.attrelid=fk.conrelid AND attribute.attname='tenant_id'
               AND attribute.attnum>0 AND NOT attribute.attisdropped),
           (SELECT attribute.attnum FROM pg_attribute AS attribute
             WHERE attribute.attrelid=fk.conrelid AND attribute.attname='leave_type_id'
               AND attribute.attnum>0 AND NOT attribute.attisdropped)
         ]::SMALLINT[]
         AND fk.confkey=ARRAY[
           (SELECT attribute.attnum FROM pg_attribute AS attribute
             WHERE attribute.attrelid=fk.confrelid AND attribute.attname='tenant_id'
               AND attribute.attnum>0 AND NOT attribute.attisdropped),
           (SELECT attribute.attnum FROM pg_attribute AS attribute
             WHERE attribute.attrelid=fk.confrelid AND attribute.attname='id'
               AND attribute.attnum>0 AND NOT attribute.attisdropped)
         ]::SMALLINT[]
    ) INTO fk_exact;

    IF NOT fk_exact THEN
      EXECUTE format(
        'SELECT EXISTS (
           SELECT 1
             FROM anvatrix.%I AS child
             LEFT JOIN anvatrix.leave_types AS parent
               ON parent.tenant_id=child.tenant_id AND parent.id=child.leave_type_id
            WHERE child.tenant_id IS NOT NULL AND child.leave_type_id IS NOT NULL
              AND parent.id IS NULL
         )',
        target.table_name
      ) INTO has_tenant_mismatch;

      IF has_tenant_mismatch THEN
        RAISE EXCEPTION USING
          ERRCODE='23503',
          MESSAGE=format(
            'anvatrix.%s contains tenant/leave-type mismatches',
            target.table_name
          ),
          HINT='Repair the mismatched historical rows after owner review, then rerun migrate:all.';
      END IF;

      EXECUTE format(
        'ALTER TABLE anvatrix.%I DROP CONSTRAINT IF EXISTS %I',
        target.table_name,
        target.constraint_name
      );
      EXECUTE format(
        'ALTER TABLE anvatrix.%I ADD CONSTRAINT %I '
        || 'FOREIGN KEY (tenant_id, leave_type_id) '
        || 'REFERENCES anvatrix.leave_types (tenant_id, id) MATCH SIMPLE '
        || 'ON UPDATE NO ACTION ON DELETE RESTRICT NOT DEFERRABLE NOT VALID',
        target.table_name,
        target.constraint_name
      );
      EXECUTE format(
        'ALTER TABLE anvatrix.%I VALIDATE CONSTRAINT %I',
        target.table_name,
        target.constraint_name
      );
    END IF;
  END LOOP;
END
$leave_type_history_fks$;

COMMIT;
