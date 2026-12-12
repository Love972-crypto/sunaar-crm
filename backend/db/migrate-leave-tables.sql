-- ============================================================================
-- Sprint 13 / Day 61 — Leave management foundation (§7.16.2 + §7.16.3)
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-leave-tables.sql      (this file — creates the tables)
--     2) npm run migrate:rls                              (applies rls.sql with the 5 new
--                                                          tables already appended to its loop)
-- If migrate:rls runs FIRST it would ALTER … ENABLE RLS on a table that doesn't exist yet.
-- Until both run, the new tables have NO RLS policy → a SILENT cross-tenant leak window.
--
-- Fixes vs the literal §7.16.2 DDL (all verified against the live schema):
--   • leave_requests.doc_file_id → BARE UUID (anvatrix.files does not exist yet; mirrors the
--     file_access_log.file_id deferred-FK precedent). The verbatim REFERENCES would abort.
--   • holidays → two PARTIAL unique indexes instead of UNIQUE(tenant_id, branch_id, date):
--     Postgres treats NULL≠NULL, so the inline constraint lets duplicate company-wide
--     (branch_id IS NULL) holidays through, corrupting leave/attendance day math.
--   • leave_accrual_runs (no DDL in the blueprint — prose only) created here for accrual
--     idempotency, tenant-scoped (NOT the generic job_runs — no second consumer yet).
--   • users.gender added (Day-62 maternity gender_restriction reads u.gender; today it's only
--     on customers). Nullable TEXT, app/zod constrains NULL/'male'/'female' (no DB CHECK).
-- leave_balances.closing is GENERATED ALWAYS — NEVER name it in an INSERT/UPDATE column list.
-- ============================================================================

BEGIN;
SET LOCAL search_path = anvatrix, public;

-- ── Holidays ────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.holidays (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  branch_id     UUID REFERENCES anvatrix.branches(id),    -- NULL = company-wide
  date          DATE NOT NULL,
  name          TEXT NOT NULL,                            -- "Diwali", "Republic Day"
  type          TEXT NOT NULL DEFAULT 'gazetted',         -- gazetted / restricted / optional
  is_paid       BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- NULL-safe unique indexes are converged by the guarded repair block below. Keeping
-- unconditional index DDL out of the repeat path avoids taking a child-table
-- ShareLock before a possible parent-table repair.

-- ── Leave types (per-tenant config) ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.leave_types (
  id                       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  key                      TEXT NOT NULL,                   -- 'EL','CL','SL','ML','PtL','UL'
  name                     TEXT NOT NULL,
  is_paid                  BOOLEAN NOT NULL DEFAULT TRUE,
  default_annual_quota     NUMERIC(5,2) NOT NULL DEFAULT 0,
  accrual_pattern          TEXT NOT NULL DEFAULT 'monthly', -- monthly / quarterly / annual / on_join
  carry_forward_max        NUMERIC(5,2),                    -- NULL = no carry
  encashable_on_exit       BOOLEAN NOT NULL DEFAULT FALSE,
  requires_doc_above_days  NUMERIC(3,1),
  gender_restriction       TEXT,                            -- NULL / 'female' / 'male'
  min_service_months       INTEGER NOT NULL DEFAULT 0,
  created_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, key)
);

-- ── Leave balances (per user / type / financial year) ────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.leave_balances (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id       UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  leave_type_id UUID NOT NULL REFERENCES anvatrix.leave_types(id),
  fy_start_date DATE NOT NULL,                              -- e.g., 2026-04-01 (see dateUtils)
  opening       NUMERIC(5,2) NOT NULL DEFAULT 0,
  accrued       NUMERIC(5,2) NOT NULL DEFAULT 0,
  used          NUMERIC(5,2) NOT NULL DEFAULT 0,
  encashed      NUMERIC(5,2) NOT NULL DEFAULT 0,
  forfeited     NUMERIC(5,2) NOT NULL DEFAULT 0,
  closing       NUMERIC(5,2) GENERATED ALWAYS AS (opening + accrued - used - encashed - forfeited) STORED,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, leave_type_id, fy_start_date)
);

-- ── Leave requests ───────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.leave_requests (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id             UUID NOT NULL REFERENCES anvatrix.users(id),
  leave_type_id       UUID NOT NULL REFERENCES anvatrix.leave_types(id),
  from_date           DATE NOT NULL,
  to_date             DATE NOT NULL,
  is_half_day         BOOLEAN NOT NULL DEFAULT FALSE,
  half_day_session    TEXT,                                  -- 'AM' / 'PM' when half-day
  total_days          NUMERIC(5,2) NOT NULL,                 -- excludes weekly_offs + holidays
  reason              TEXT,
  status              TEXT NOT NULL DEFAULT 'pending',       -- pending/approved/rejected/cancelled/withdrawn
  approved_by_user_id UUID REFERENCES anvatrix.users(id),
  approved_at         TIMESTAMPTZ,
  rejected_reason     TEXT,
  doc_file_id         UUID,                                  -- FK → anvatrix.files(id) deferred (files module ships later)
  applied_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (to_date >= from_date),
  CHECK (NOT is_half_day OR from_date = to_date),
  CHECK (status IN ('pending','approved','rejected','cancelled','withdrawn'))
);
-- Request indexes are also converged by the guarded repair block below.

-- ── Accrual-run idempotency (§7.16.3 — one row per tenant/FY/month) ───────────────
CREATE TABLE IF NOT EXISTS anvatrix.leave_accrual_runs (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  fy_start_date DATE NOT NULL,
  accrual_month DATE NOT NULL,                              -- first-of-month, branch-local
  processed_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, fy_start_date, accrual_month)
);

-- ── Repeat-safe legacy repairs ────────────────────────────────────────────────────
-- Older installations may lack users.gender or the tenant-delete cascades. Do not
-- issue ALTER TABLE merely because this repeatable file ran: even ADD COLUMN IF NOT
-- EXISTS and unconditional DROP+ADD acquire heavyweight locks on an already-correct
-- schema. That used to deadlock with tenant provisioning (tenants → users) because
-- this file locked users → tenants. When repair is actually needed, lock the parent
-- first and then converge only the missing/wrong catalog objects.
DO $migration$
DECLARE
  target RECORD;
  gender_missing BOOLEAN;
  gender_data_type TEXT;
  gender_is_nullable TEXT;
  gender_default TEXT;
  gender_is_generated TEXT;
  fk_repair_needed BOOLEAN;
BEGIN
  SELECT data_type, is_nullable, column_default, is_generated
    INTO gender_data_type, gender_is_nullable, gender_default, gender_is_generated
    FROM information_schema.columns
   WHERE table_schema = 'anvatrix'
     AND table_name = 'users'
     AND column_name = 'gender';

  gender_missing := gender_data_type IS NULL;
  IF NOT gender_missing AND NOT (
    gender_data_type = 'text'
    AND gender_is_nullable = 'YES'
    AND gender_default IS NULL
    AND gender_is_generated = 'NEVER'
  ) THEN
    RAISE EXCEPTION 'anvatrix.users.gender contract drift: type=%, nullable=%, default=%, generated=%',
      gender_data_type, gender_is_nullable, gender_default, gender_is_generated
      USING ERRCODE = '42804';
  END IF;

  SELECT EXISTS (
    SELECT 1
      FROM (VALUES
        ('holidays',       'holidays_tenant_id_fkey'),
        ('leave_types',    'leave_types_tenant_id_fkey'),
        ('leave_balances', 'leave_balances_tenant_id_fkey'),
        ('leave_requests', 'leave_requests_tenant_id_fkey')
      ) AS expected(table_name, constraint_name)
     WHERE NOT EXISTS (
       SELECT 1
         FROM pg_constraint AS c
        WHERE c.conrelid = to_regclass(format('anvatrix.%I', expected.table_name))
          AND c.conname = expected.constraint_name
          AND c.contype = 'f'
          AND c.confrelid = 'anvatrix.tenants'::regclass
          AND c.confdeltype = 'c'
          AND c.confupdtype = 'a'
          AND c.confmatchtype = 's'
          AND NOT c.condeferrable
          AND NOT c.condeferred
          AND c.convalidated
          AND c.conkey = ARRAY[(
            SELECT a.attnum
              FROM pg_attribute AS a
             WHERE a.attrelid = c.conrelid
               AND a.attname = 'tenant_id'
               AND NOT a.attisdropped
          )]::SMALLINT[]
          AND c.confkey = ARRAY[(
            SELECT a.attnum
              FROM pg_attribute AS a
             WHERE a.attrelid = c.confrelid
               AND a.attname = 'id'
               AND NOT a.attisdropped
          )]::SMALLINT[]
     )
  ) INTO fk_repair_needed;

  IF gender_missing OR fk_repair_needed THEN
    LOCK TABLE anvatrix.tenants IN SHARE ROW EXCLUSIVE MODE;
  END IF;

  IF gender_missing AND NOT EXISTS (
    SELECT 1
      FROM information_schema.columns
     WHERE table_schema = 'anvatrix'
       AND table_name = 'users'
       AND column_name = 'gender'
  ) THEN
    ALTER TABLE anvatrix.users ADD COLUMN gender TEXT;
  END IF;

  -- Exact index contract: table, name, uniqueness, ordered key columns, normalized
  -- predicate, and canonical DDL. Correct indexes cause catalog reads only; missing,
  -- invalid, or drifted definitions converge once and then disappear from repeat work.
  FOR target IN
    SELECT *
      FROM (VALUES
        ('holidays', 'uq_holidays_company', TRUE, ARRAY['tenant_id','date']::TEXT[],
          'branch_idisnull',
          'CREATE UNIQUE INDEX uq_holidays_company ON anvatrix.holidays (tenant_id, date) WHERE branch_id IS NULL'),
        ('holidays', 'uq_holidays_branch', TRUE, ARRAY['tenant_id','branch_id','date']::TEXT[],
          'branch_idisnotnull',
          'CREATE UNIQUE INDEX uq_holidays_branch ON anvatrix.holidays (tenant_id, branch_id, date) WHERE branch_id IS NOT NULL'),
        ('leave_requests', 'ix_lr_user_status_date', FALSE,
          ARRAY['tenant_id','user_id','status','from_date']::TEXT[], '',
          'CREATE INDEX ix_lr_user_status_date ON anvatrix.leave_requests (tenant_id, user_id, status, from_date)'),
        ('leave_requests', 'ix_lr_pending_approval', FALSE,
          ARRAY['tenant_id','status']::TEXT[], 'status=''pending''::text',
          'CREATE INDEX ix_lr_pending_approval ON anvatrix.leave_requests (tenant_id, status) WHERE status = ''pending''')
      ) AS expected(table_name, index_name, is_unique, key_columns, predicate_norm, ddl)
  LOOP
    IF NOT EXISTS (
      SELECT 1
        FROM pg_class AS idx
        JOIN pg_index AS catalog ON catalog.indexrelid = idx.oid
        JOIN pg_am AS access_method ON access_method.oid = idx.relam
       WHERE idx.oid = to_regclass(format('anvatrix.%I', target.index_name))
         AND catalog.indrelid = to_regclass(format('anvatrix.%I', target.table_name))
         AND access_method.amname = 'btree'
         AND catalog.indisvalid
         AND catalog.indisready
         AND catalog.indisunique = target.is_unique
         AND catalog.indnkeyatts = cardinality(target.key_columns)
         AND catalog.indnatts = cardinality(target.key_columns)
         AND (SELECT array_agg(attribute.attname::TEXT ORDER BY key_column.ordinality)
                FROM unnest(catalog.indkey::SMALLINT[]) WITH ORDINALITY AS key_column(attnum, ordinality)
                JOIN pg_attribute AS attribute
                  ON attribute.attrelid = catalog.indrelid
                 AND attribute.attnum = key_column.attnum
               WHERE key_column.ordinality <= catalog.indnkeyatts) = target.key_columns
         AND NOT EXISTS (
           SELECT 1
             FROM unnest(
               catalog.indkey::SMALLINT[],
               catalog.indclass::OID[],
               catalog.indcollation::OID[],
               catalog.indoption::SMALLINT[]
             ) WITH ORDINALITY AS index_key(
               attnum, opclass_oid, collation_oid, option_bits, ordinality
             )
             JOIN pg_attribute AS attribute
               ON attribute.attrelid = catalog.indrelid
              AND attribute.attnum = index_key.attnum
             JOIN pg_opclass AS opclass ON opclass.oid = index_key.opclass_oid
            WHERE index_key.ordinality <= catalog.indnkeyatts
              AND (
                NOT opclass.opcdefault
                OR index_key.collation_oid <> attribute.attcollation
                OR index_key.option_bits <> 0
              )
         )
         AND COALESCE(
           regexp_replace(
             lower(pg_get_expr(catalog.indpred, catalog.indrelid)),
             '[()[:space:]]+',
             '',
             'g'
           ),
           ''
         ) = target.predicate_norm
    ) THEN
      EXECUTE format('DROP INDEX IF EXISTS anvatrix.%I', target.index_name);
      EXECUTE target.ddl;
    END IF;
  END LOOP;

  FOR target IN
    SELECT *
      FROM (VALUES
        ('holidays',       'holidays_tenant_id_fkey'),
        ('leave_types',    'leave_types_tenant_id_fkey'),
        ('leave_balances', 'leave_balances_tenant_id_fkey'),
        ('leave_requests', 'leave_requests_tenant_id_fkey')
      ) AS expected(table_name, constraint_name)
  LOOP
    IF NOT EXISTS (
      SELECT 1
        FROM pg_constraint AS c
       WHERE c.conrelid = to_regclass(format('anvatrix.%I', target.table_name))
         AND c.conname = target.constraint_name
         AND c.contype = 'f'
         AND c.confrelid = 'anvatrix.tenants'::regclass
         AND c.confdeltype = 'c'
         AND c.confupdtype = 'a'
         AND c.confmatchtype = 's'
         AND NOT c.condeferrable
         AND NOT c.condeferred
         AND c.convalidated
         AND c.conkey = ARRAY[(
           SELECT a.attnum
             FROM pg_attribute AS a
            WHERE a.attrelid = c.conrelid
              AND a.attname = 'tenant_id'
              AND NOT a.attisdropped
         )]::SMALLINT[]
         AND c.confkey = ARRAY[(
           SELECT a.attnum
             FROM pg_attribute AS a
            WHERE a.attrelid = c.confrelid
              AND a.attname = 'id'
              AND NOT a.attisdropped
         )]::SMALLINT[]
    ) THEN
      EXECUTE format(
        'ALTER TABLE anvatrix.%I DROP CONSTRAINT IF EXISTS %I',
        target.table_name,
        target.constraint_name
      );
      EXECUTE format(
        'ALTER TABLE anvatrix.%I ADD CONSTRAINT %I FOREIGN KEY (tenant_id) REFERENCES anvatrix.tenants(id) MATCH SIMPLE ON UPDATE NO ACTION ON DELETE CASCADE NOT DEFERRABLE NOT VALID',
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
$migration$;

COMMIT;
