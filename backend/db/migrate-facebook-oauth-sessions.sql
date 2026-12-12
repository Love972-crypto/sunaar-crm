-- ============================================================================
-- Facebook OAuth sessions - durable handoff between Meta callback and CRM complete.
--
-- The callback writes encrypted Page choices here, then the CRM app reads them by
-- a short-lived result id. This avoids process-memory loss during PM2 reloads or
-- when callback/complete hit different Node workers.
--
-- OWNER runs:
--   node db/run-sql.js migrate-facebook-oauth-sessions.sql
--   npm run migrate:rls
-- The migration also applies this table's RLS/grants itself when the RLS helper
-- function already exists, so it is safe to run standalone on an existing DB.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.facebook_oauth_sessions (
  id              TEXT PRIMARY KEY CHECK (length(id) BETWEEN 16 AND 128),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id         UUID NOT NULL,
  desired_page_id TEXT,
  pages_enc       TEXT,
  status          TEXT NOT NULL DEFAULT 'started'
                    CHECK (status IN ('started', 'ready', 'processing')),
  expires_at      TIMESTAMPTZ NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Repair an older/partial table instead of letting the runtime pass a name-only
-- readiness check and then fail during OAuth. These rows are only short-lived
-- handoffs, so malformed legacy rows are safely discarded and the user can
-- restart Connect.
ALTER TABLE anvatrix.facebook_oauth_sessions
  ADD COLUMN IF NOT EXISTS id              TEXT,
  ADD COLUMN IF NOT EXISTS tenant_id       UUID,
  ADD COLUMN IF NOT EXISTS user_id         UUID,
  ADD COLUMN IF NOT EXISTS desired_page_id TEXT,
  ADD COLUMN IF NOT EXISTS pages_enc       TEXT,
  ADD COLUMN IF NOT EXISTS status          TEXT DEFAULT 'started',
  ADD COLUMN IF NOT EXISTS expires_at      TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS created_at      TIMESTAMPTZ DEFAULT now(),
  ADD COLUMN IF NOT EXISTS updated_at      TIMESTAMPTZ DEFAULT now();

-- A name-complete legacy table can still have unusable types. OAuth handoffs are
-- deliberately ephemeral, so normalize an incompatible table by discarding only
-- those handoff rows, removing dependent local constraints/indexes, and rebuilding
-- the exact contract below. This is safer than guessing casts for encrypted live
-- handoffs and makes the advertised repair path converge in one run.
DO $$
DECLARE
  object_row RECORD;
  needs_type_repair BOOLEAN;
BEGIN
  SELECT EXISTS (
    SELECT 1
      FROM information_schema.columns
     WHERE table_schema='anvatrix' AND table_name='facebook_oauth_sessions'
       AND (
         (column_name='id' AND data_type<>'text') OR
         (column_name='tenant_id' AND data_type<>'uuid') OR
         (column_name='user_id' AND data_type<>'uuid') OR
         (column_name='desired_page_id' AND data_type<>'text') OR
         (column_name='pages_enc' AND data_type<>'text') OR
         (column_name='status' AND data_type<>'text') OR
         (column_name IN ('expires_at','created_at','updated_at')
           AND data_type<>'timestamp with time zone')
       )
  ) INTO needs_type_repair;

  IF needs_type_repair THEN
    DELETE FROM anvatrix.facebook_oauth_sessions;

    FOR object_row IN
      SELECT conname
        FROM pg_constraint
       WHERE conrelid='anvatrix.facebook_oauth_sessions'::regclass
    LOOP
      EXECUTE format(
        'ALTER TABLE anvatrix.facebook_oauth_sessions DROP CONSTRAINT %I',
        object_row.conname
      );
    END LOOP;

    FOR object_row IN
      SELECT ns.nspname, idx.relname
        FROM pg_index i
        JOIN pg_class idx ON idx.oid=i.indexrelid
        JOIN pg_namespace ns ON ns.oid=idx.relnamespace
       WHERE i.indrelid='anvatrix.facebook_oauth_sessions'::regclass
    LOOP
      EXECUTE format('DROP INDEX %I.%I', object_row.nspname, object_row.relname);
    END LOOP;

    ALTER TABLE anvatrix.facebook_oauth_sessions
      ALTER COLUMN id DROP DEFAULT,
      ALTER COLUMN tenant_id DROP DEFAULT,
      ALTER COLUMN user_id DROP DEFAULT,
      ALTER COLUMN desired_page_id DROP DEFAULT,
      ALTER COLUMN pages_enc DROP DEFAULT,
      ALTER COLUMN status DROP DEFAULT,
      ALTER COLUMN expires_at DROP DEFAULT,
      ALTER COLUMN created_at DROP DEFAULT,
      ALTER COLUMN updated_at DROP DEFAULT,
      ALTER COLUMN id TYPE TEXT USING id::text,
      ALTER COLUMN tenant_id TYPE UUID USING tenant_id::text::uuid,
      ALTER COLUMN user_id TYPE UUID USING user_id::text::uuid,
      ALTER COLUMN desired_page_id TYPE TEXT USING desired_page_id::text,
      ALTER COLUMN pages_enc TYPE TEXT USING pages_enc::text,
      ALTER COLUMN status TYPE TEXT USING status::text,
      ALTER COLUMN expires_at TYPE TIMESTAMPTZ USING expires_at::text::timestamptz,
      ALTER COLUMN created_at TYPE TIMESTAMPTZ USING created_at::text::timestamptz,
      ALTER COLUMN updated_at TYPE TIMESTAMPTZ USING updated_at::text::timestamptz;
  END IF;
END $$;

-- Drop a primary key on any legacy column other than id before nullable-column
-- repair below; PostgreSQL will not DROP NOT NULL from a PK member.
DO $$
DECLARE
  constraint_row RECORD;
BEGIN
  FOR constraint_row IN
    SELECT conname
      FROM pg_constraint
     WHERE conrelid = 'anvatrix.facebook_oauth_sessions'::regclass
       AND contype = 'p'
       AND pg_get_constraintdef(oid) NOT ILIKE '%PRIMARY KEY (id)%'
  LOOP
    EXECUTE format(
      'ALTER TABLE anvatrix.facebook_oauth_sessions DROP CONSTRAINT %I',
      constraint_row.conname
    );
  END LOOP;
END $$;

UPDATE anvatrix.facebook_oauth_sessions
   SET status = COALESCE(status, 'started'),
       created_at = COALESCE(created_at, now()),
       updated_at = COALESCE(updated_at, now())
 WHERE status IS NULL OR created_at IS NULL OR updated_at IS NULL;

DELETE FROM anvatrix.facebook_oauth_sessions s
 WHERE s.id IS NULL
    OR length(s.id) NOT BETWEEN 16 AND 128
    OR s.tenant_id IS NULL
    OR s.user_id IS NULL
    OR s.expires_at IS NULL
    OR s.status NOT IN ('started', 'ready', 'processing')
    OR NOT EXISTS (SELECT 1 FROM anvatrix.tenants t WHERE t.id = s.tenant_id);

DELETE FROM anvatrix.facebook_oauth_sessions older
 USING anvatrix.facebook_oauth_sessions newer
 WHERE older.id = newer.id
   AND older.ctid < newer.ctid;

ALTER TABLE anvatrix.facebook_oauth_sessions
  ALTER COLUMN id SET NOT NULL,
  ALTER COLUMN tenant_id SET NOT NULL,
  ALTER COLUMN user_id SET NOT NULL,
  ALTER COLUMN desired_page_id DROP NOT NULL,
  ALTER COLUMN pages_enc DROP NOT NULL,
  ALTER COLUMN status SET DEFAULT 'started',
  ALTER COLUMN status SET NOT NULL,
  ALTER COLUMN expires_at SET NOT NULL,
  ALTER COLUMN created_at SET DEFAULT now(),
  ALTER COLUMN created_at SET NOT NULL,
  ALTER COLUMN updated_at SET DEFAULT now(),
  ALTER COLUMN updated_at SET NOT NULL;

DO $$
DECLARE
  constraint_row RECORD;
BEGIN
  -- Replace a legacy tenant FK that has NO ACTION/RESTRICT instead of the
  -- required cascade. Leaving it in place would make runtime readiness fail
  -- forever while CREATE TABLE IF NOT EXISTS appears to succeed.
  FOR constraint_row IN
    SELECT conname
      FROM pg_constraint
     WHERE conrelid = 'anvatrix.facebook_oauth_sessions'::regclass
       AND contype = 'f'
       AND (
         SELECT attnum FROM pg_attribute
          WHERE attrelid='anvatrix.facebook_oauth_sessions'::regclass
            AND attname='tenant_id'
       ) = ANY(conkey)
       AND NOT (
         confrelid = 'anvatrix.tenants'::regclass
         AND confdeltype = 'c'
         AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (tenant_id)%'
       )
  LOOP
    EXECUTE format(
      'ALTER TABLE anvatrix.facebook_oauth_sessions DROP CONSTRAINT %I',
      constraint_row.conname
    );
  END LOOP;

  -- Normalize id/status checks by referenced column, not by value order in
  -- pg_get_constraintdef. This catches equivalent legacy checks whose literal
  -- order differs and restrictive checks left beside a newer one.
  FOR constraint_row IN
    SELECT conname
      FROM pg_constraint
     WHERE conrelid = 'anvatrix.facebook_oauth_sessions'::regclass
       AND contype = 'c'
       AND (
         (
           SELECT attnum FROM pg_attribute
            WHERE attrelid='anvatrix.facebook_oauth_sessions'::regclass
              AND attname='status'
         ) = ANY(conkey)
         OR (
           SELECT attnum FROM pg_attribute
            WHERE attrelid='anvatrix.facebook_oauth_sessions'::regclass
              AND attname='id'
         ) = ANY(conkey)
       )
  LOOP
    EXECUTE format(
      'ALTER TABLE anvatrix.facebook_oauth_sessions DROP CONSTRAINT %I',
      constraint_row.conname
    );
  END LOOP;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.facebook_oauth_sessions'::regclass
       AND contype = 'p'
       AND pg_get_constraintdef(oid) ILIKE '%PRIMARY KEY (id)%'
  ) THEN
    ALTER TABLE anvatrix.facebook_oauth_sessions
      ADD CONSTRAINT facebook_oauth_sessions_pkey PRIMARY KEY (id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.facebook_oauth_sessions'::regclass
       AND contype = 'f'
       AND confrelid = 'anvatrix.tenants'::regclass
       AND confdeltype = 'c'
       AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (tenant_id)%'
  ) THEN
    ALTER TABLE anvatrix.facebook_oauth_sessions
      ADD CONSTRAINT facebook_oauth_sessions_tenant_id_fkey
      FOREIGN KEY (tenant_id) REFERENCES anvatrix.tenants(id) ON DELETE CASCADE;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.facebook_oauth_sessions'::regclass
       AND contype = 'c'
       AND conname='fb_oauth_sessions_id_length_check'
  ) THEN
    ALTER TABLE anvatrix.facebook_oauth_sessions
      ADD CONSTRAINT fb_oauth_sessions_id_length_check
      CHECK (length(id) BETWEEN 16 AND 128);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.facebook_oauth_sessions'::regclass
       AND contype = 'c'
       AND conname='fb_oauth_sessions_status_check'
  ) THEN
    ALTER TABLE anvatrix.facebook_oauth_sessions
      ADD CONSTRAINT fb_oauth_sessions_status_check
      CHECK (status IN ('started', 'ready', 'processing'));
  END IF;
END $$;

DO $$
BEGIN
  IF to_regclass('anvatrix.ix_fb_oauth_sessions_expiry') IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM pg_indexes
        WHERE schemaname='anvatrix' AND indexname='ix_fb_oauth_sessions_expiry'
          AND indexdef ILIKE '%USING btree (expires_at)%'
     ) THEN
    DROP INDEX anvatrix.ix_fb_oauth_sessions_expiry;
  END IF;

  IF to_regclass('anvatrix.ix_fb_oauth_sessions_tenant_user') IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM pg_indexes
        WHERE schemaname='anvatrix' AND indexname='ix_fb_oauth_sessions_tenant_user'
          AND indexdef ILIKE '%USING btree (tenant_id, user_id, status)%'
     ) THEN
    DROP INDEX anvatrix.ix_fb_oauth_sessions_tenant_user;
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS ix_fb_oauth_sessions_expiry
  ON anvatrix.facebook_oauth_sessions (expires_at);

CREATE INDEX IF NOT EXISTS ix_fb_oauth_sessions_tenant_user
  ON anvatrix.facebook_oauth_sessions (tenant_id, user_id, status);

DO $$
DECLARE
  has_app BOOLEAN;
  has_platform BOOLEAN;
  has_tenant_fn BOOLEAN;
BEGIN
  has_app := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_app');
  has_platform := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_platform_app');
  has_tenant_fn := to_regprocedure('anvatrix.current_tenant_id()') IS NOT NULL;

  IF has_app THEN
    GRANT SELECT, INSERT, UPDATE, DELETE ON anvatrix.facebook_oauth_sessions TO anvatrix_app;
  END IF;
  IF has_platform THEN
    GRANT SELECT, INSERT, UPDATE, DELETE ON anvatrix.facebook_oauth_sessions TO anvatrix_platform_app;
  END IF;

  IF has_app AND has_tenant_fn THEN
    ALTER TABLE anvatrix.facebook_oauth_sessions ENABLE ROW LEVEL SECURITY;
    ALTER TABLE anvatrix.facebook_oauth_sessions FORCE ROW LEVEL SECURITY;
    DROP POLICY IF EXISTS tenant_iso_facebook_oauth_sessions ON anvatrix.facebook_oauth_sessions;
    CREATE POLICY tenant_iso_facebook_oauth_sessions
      ON anvatrix.facebook_oauth_sessions
      FOR ALL TO anvatrix_app
      USING (tenant_id = anvatrix.current_tenant_id())
      WITH CHECK (tenant_id = anvatrix.current_tenant_id());

    IF has_platform THEN
      DROP POLICY IF EXISTS platform_all_facebook_oauth_sessions ON anvatrix.facebook_oauth_sessions;
      CREATE POLICY platform_all_facebook_oauth_sessions
        ON anvatrix.facebook_oauth_sessions
        FOR ALL TO anvatrix_platform_app
        USING (true)
        WITH CHECK (true);
    END IF;
  END IF;
END $$;

COMMIT;
