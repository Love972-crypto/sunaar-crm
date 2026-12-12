-- ============================================================================
-- Shared Meta webhook overflow spool.
--
-- A valid-HMAC delivery that exceeds the inline item cap must be durably accepted
-- before Meta receives a 200. The payload can span tenants, so this is an
-- app-global/platform-worker table rather than a tenant/RLS table. The normalized
-- delivery is AES-256-GCM encrypted by the runtime before INSERT; only a one-way
-- body digest, keyed connection-generation references, and operational counters
-- remain visible at rest.
--
-- OWNER runs (additive + idempotent; agents never execute migrations):
--   node db/run-sql.js migrate-meta-webhook-spool.sql
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.meta_webhook_spool (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  body_sha256           TEXT NOT NULL,
  payload_enc           TEXT NOT NULL,
  route_refs            TEXT[] NOT NULL DEFAULT '{}'::text[],
  item_count            INTEGER NOT NULL,
  cursor                INTEGER NOT NULL DEFAULT 0,
  status                TEXT NOT NULL DEFAULT 'pending',
  attempts              INTEGER NOT NULL DEFAULT 0,
  available_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  processing_started_at TIMESTAMPTZ,
  lease_token           UUID,
  last_error            TEXT,
  received_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_received_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  delivery_count        INTEGER NOT NULL DEFAULT 1,
  completed_at          TIMESTAMPTZ,
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT meta_webhook_spool_body_sha256_check
    CHECK (body_sha256 ~ '^[0-9a-f]{64}$'),
  CONSTRAINT meta_webhook_spool_item_count_check CHECK (item_count > 0),
  CONSTRAINT meta_webhook_spool_cursor_nonnegative_check CHECK (cursor >= 0),
  CONSTRAINT meta_webhook_spool_cursor_item_count_check CHECK (cursor <= item_count),
  CONSTRAINT meta_webhook_spool_status_check
    CHECK (status IN ('pending','processing','error','done','dead')),
  CONSTRAINT meta_webhook_spool_attempts_check CHECK (attempts >= 0),
  CONSTRAINT meta_webhook_spool_delivery_count_check CHECK (delivery_count >= 1),
  CONSTRAINT ux_meta_webhook_spool_content UNIQUE (body_sha256)
);

-- Converge an interrupted/earlier partial draft as well as a fresh database.
-- The encrypted-envelope facts have no safe synthetic value. In particular, a
-- keyed route manifest cannot be reconstructed safely in SQL without decrypting
-- each envelope. Abort an older non-empty draft that predates route_refs instead
-- of making Meta data-deletion callbacks falsely report complete.
DO $$
DECLARE
  has_null_manifest BOOLEAN;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema='anvatrix' AND table_name='meta_webhook_spool'
       AND column_name='route_refs'
  ) THEN
    IF EXISTS (SELECT 1 FROM anvatrix.meta_webhook_spool LIMIT 1) THEN
      RAISE EXCEPTION 'non-empty meta_webhook_spool requires an application-assisted route_refs backfill';
    END IF;
  ELSE
    EXECUTE 'SELECT EXISTS (
      SELECT 1 FROM anvatrix.meta_webhook_spool WHERE route_refs IS NULL LIMIT 1
    )' INTO has_null_manifest;
    IF has_null_manifest THEN
      RAISE EXCEPTION 'meta_webhook_spool contains a NULL route_refs manifest';
    END IF;
  END IF;
END $$;

-- NULL body_sha256/payload_enc/item_count likewise abort at the NOT NULL checks
-- below rather than discarding or forging a delivery. Operational fields can be
-- repaired deterministically.
ALTER TABLE anvatrix.meta_webhook_spool
  ADD COLUMN IF NOT EXISTS id                    UUID DEFAULT gen_random_uuid(),
  ADD COLUMN IF NOT EXISTS body_sha256           TEXT,
  ADD COLUMN IF NOT EXISTS payload_enc           TEXT,
  ADD COLUMN IF NOT EXISTS route_refs            TEXT[] DEFAULT '{}'::text[],
  ADD COLUMN IF NOT EXISTS item_count            INTEGER,
  ADD COLUMN IF NOT EXISTS cursor                INTEGER DEFAULT 0,
  ADD COLUMN IF NOT EXISTS status                TEXT DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS attempts              INTEGER DEFAULT 0,
  ADD COLUMN IF NOT EXISTS available_at          TIMESTAMPTZ DEFAULT now(),
  ADD COLUMN IF NOT EXISTS processing_started_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS lease_token           UUID,
  ADD COLUMN IF NOT EXISTS last_error            TEXT,
  ADD COLUMN IF NOT EXISTS received_at           TIMESTAMPTZ DEFAULT now(),
  ADD COLUMN IF NOT EXISTS last_received_at      TIMESTAMPTZ DEFAULT now(),
  ADD COLUMN IF NOT EXISTS delivery_count        INTEGER DEFAULT 1,
  ADD COLUMN IF NOT EXISTS completed_at          TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS updated_at            TIMESTAMPTZ DEFAULT now();

ALTER TABLE anvatrix.meta_webhook_spool
  ALTER COLUMN id SET DEFAULT gen_random_uuid(),
  ALTER COLUMN route_refs SET DEFAULT '{}'::text[],
  ALTER COLUMN cursor SET DEFAULT 0,
  ALTER COLUMN status SET DEFAULT 'pending',
  ALTER COLUMN attempts SET DEFAULT 0,
  ALTER COLUMN available_at SET DEFAULT now(),
  ALTER COLUMN received_at SET DEFAULT now(),
  ALTER COLUMN last_received_at SET DEFAULT now(),
  ALTER COLUMN delivery_count SET DEFAULT 1,
  ALTER COLUMN updated_at SET DEFAULT now();

ALTER TABLE anvatrix.meta_webhook_spool
  ALTER COLUMN body_sha256 DROP DEFAULT,
  ALTER COLUMN payload_enc DROP DEFAULT,
  ALTER COLUMN item_count DROP DEFAULT,
  ALTER COLUMN processing_started_at DROP DEFAULT,
  ALTER COLUMN lease_token DROP DEFAULT,
  ALTER COLUMN last_error DROP DEFAULT,
  ALTER COLUMN completed_at DROP DEFAULT;

UPDATE anvatrix.meta_webhook_spool
   SET id=COALESCE(id,gen_random_uuid()),
       cursor=COALESCE(cursor,0),
       status=COALESCE(status,'pending'),
       attempts=COALESCE(attempts,0),
       available_at=COALESCE(available_at,now()),
       received_at=COALESCE(received_at,now()),
       last_received_at=COALESCE(last_received_at,received_at,now()),
       delivery_count=COALESCE(delivery_count,1),
       updated_at=COALESCE(updated_at,now())
 WHERE id IS NULL OR cursor IS NULL OR status IS NULL OR attempts IS NULL
    OR available_at IS NULL OR received_at IS NULL OR last_received_at IS NULL
    OR delivery_count IS NULL OR updated_at IS NULL;

ALTER TABLE anvatrix.meta_webhook_spool
  ALTER COLUMN id SET NOT NULL,
  ALTER COLUMN body_sha256 SET NOT NULL,
  ALTER COLUMN payload_enc SET NOT NULL,
  ALTER COLUMN route_refs SET NOT NULL,
  ALTER COLUMN item_count SET NOT NULL,
  ALTER COLUMN cursor SET NOT NULL,
  ALTER COLUMN status SET NOT NULL,
  ALTER COLUMN attempts SET NOT NULL,
  ALTER COLUMN available_at SET NOT NULL,
  ALTER COLUMN received_at SET NOT NULL,
  ALTER COLUMN last_received_at SET NOT NULL,
  ALTER COLUMN delivery_count SET NOT NULL,
  ALTER COLUMN updated_at SET NOT NULL;

ALTER TABLE anvatrix.meta_webhook_spool
  ALTER COLUMN processing_started_at DROP NOT NULL,
  ALTER COLUMN lease_token DROP NOT NULL,
  ALTER COLUMN last_error DROP NOT NULL,
  ALTER COLUMN completed_at DROP NOT NULL;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.meta_webhook_spool'::regclass AND contype='p'
  ) THEN
    ALTER TABLE anvatrix.meta_webhook_spool
      ADD CONSTRAINT meta_webhook_spool_pkey PRIMARY KEY (id);
  ELSIF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.meta_webhook_spool'::regclass AND contype='p'
       AND pg_get_constraintdef(oid) ILIKE '%PRIMARY KEY (id)%'
  ) THEN
    RAISE EXCEPTION 'meta_webhook_spool has an incompatible primary key';
  END IF;
END $$;

ALTER TABLE anvatrix.meta_webhook_spool
  DROP CONSTRAINT IF EXISTS ux_meta_webhook_spool_content,
  DROP CONSTRAINT IF EXISTS meta_webhook_spool_body_sha256_check,
  DROP CONSTRAINT IF EXISTS meta_webhook_spool_item_count_check,
  DROP CONSTRAINT IF EXISTS meta_webhook_spool_cursor_nonnegative_check,
  DROP CONSTRAINT IF EXISTS meta_webhook_spool_cursor_item_count_check,
  DROP CONSTRAINT IF EXISTS meta_webhook_spool_status_check,
  DROP CONSTRAINT IF EXISTS meta_webhook_spool_attempts_check,
  DROP CONSTRAINT IF EXISTS meta_webhook_spool_delivery_count_check;

ALTER TABLE anvatrix.meta_webhook_spool
  ADD CONSTRAINT meta_webhook_spool_body_sha256_check
    CHECK (body_sha256 ~ '^[0-9a-f]{64}$'),
  ADD CONSTRAINT meta_webhook_spool_item_count_check CHECK (item_count > 0),
  ADD CONSTRAINT meta_webhook_spool_cursor_nonnegative_check CHECK (cursor >= 0),
  ADD CONSTRAINT meta_webhook_spool_cursor_item_count_check CHECK (cursor <= item_count),
  ADD CONSTRAINT meta_webhook_spool_status_check
    CHECK (status IN ('pending','processing','error','done','dead')),
  ADD CONSTRAINT meta_webhook_spool_attempts_check CHECK (attempts >= 0),
  ADD CONSTRAINT meta_webhook_spool_delivery_count_check CHECK (delivery_count >= 1),
  ADD CONSTRAINT ux_meta_webhook_spool_content UNIQUE (body_sha256);

DROP INDEX IF EXISTS anvatrix.ix_meta_webhook_spool_claim;
CREATE INDEX ix_meta_webhook_spool_claim
  ON anvatrix.meta_webhook_spool (status, available_at, processing_started_at, received_at)
  WHERE status IN ('pending','processing','error');

DROP INDEX IF EXISTS anvatrix.ix_meta_webhook_spool_terminal_cleanup;
CREATE INDEX ix_meta_webhook_spool_terminal_cleanup
  ON anvatrix.meta_webhook_spool (status, completed_at, updated_at, id)
  WHERE status='done';

DROP INDEX IF EXISTS anvatrix.ix_meta_webhook_spool_route_refs;
CREATE INDEX ix_meta_webhook_spool_route_refs
  ON anvatrix.meta_webhook_spool USING GIN (route_refs);

-- This table is intentionally RLS-free and reachable only by the platform
-- worker role. Converge a partial/staging draft that was accidentally RLS-enabled.
ALTER TABLE anvatrix.meta_webhook_spool DISABLE ROW LEVEL SECURITY;

-- This table intentionally has no tenant_id: one signed Meta delivery may contain
-- multiple Pages/Instagram accounts. Only the cross-tenant runtime role may touch
-- it. Never grant the tenant application role access.
DO $$
BEGIN
  REVOKE ALL ON TABLE anvatrix.meta_webhook_spool FROM PUBLIC;
  IF to_regrole('anvatrix_app') IS NOT NULL THEN
    EXECUTE 'REVOKE ALL ON TABLE anvatrix.meta_webhook_spool FROM anvatrix_app';
  END IF;
  IF to_regrole('anvatrix_platform_app') IS NOT NULL THEN
    GRANT SELECT, INSERT, UPDATE, DELETE
      ON TABLE anvatrix.meta_webhook_spool TO anvatrix_platform_app;
  END IF;
END $$;

COMMIT;
