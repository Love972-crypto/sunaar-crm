-- ============================================================================
-- WhatsApp campaign outcome durability.
--
-- Preserves the non-PII campaign/recipient delivery ledger when a customer is
-- hard-deleted, and stores Meta receipt outcomes independently of the mutable
-- customer_communications row. Name/phone are intentionally NOT snapshotted;
-- recipient reporting resolves them from customers while that record exists.
--
-- OWNER runs (do not run from application code):
--   node db/run-sql.js migrate-wa-broadcast-outcomes.sql
--
-- Additive + idempotent. The tables already have tenant RLS; no rls.sql change.
-- ============================================================================

BEGIN;

ALTER TABLE anvatrix.wa_broadcast_jobs
  ADD COLUMN IF NOT EXISTS delivered_count       INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS read_count            INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS unknown_count         INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS delivery_failed_count INTEGER NOT NULL DEFAULT 0;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_constraint
     WHERE conrelid = 'anvatrix.wa_broadcast_jobs'::regclass
       AND conname = 'wa_broadcast_jobs_outcome_counts_chk'
  ) THEN
    ALTER TABLE anvatrix.wa_broadcast_jobs
      ADD CONSTRAINT wa_broadcast_jobs_outcome_counts_chk CHECK (
        delivered_count >= 0 AND read_count >= 0
        AND unknown_count >= 0 AND delivery_failed_count >= 0
      );
  END IF;
END $$;

ALTER TABLE anvatrix.wa_broadcast_recipients
  ADD COLUMN IF NOT EXISTS delivery_status       TEXT,
  ADD COLUMN IF NOT EXISTS delivered_at          TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS read_at               TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS delivery_failed_at    TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS delivery_error_code   TEXT,
  ADD COLUMN IF NOT EXISTS delivery_error_detail TEXT;

ALTER TABLE anvatrix.wa_broadcast_recipients
  ALTER COLUMN customer_id DROP NOT NULL;

-- Replace every FK carried by customer_id, regardless of its historical name.
-- This prevents an older ON DELETE CASCADE constraint surviving beside SET NULL.
DO $$
DECLARE
  fk RECORD;
BEGIN
  FOR fk IN
    SELECT DISTINCT c.conname
      FROM pg_constraint c
      JOIN pg_attribute a
        ON a.attrelid = c.conrelid
       AND a.attnum = ANY(c.conkey)
     WHERE c.conrelid = 'anvatrix.wa_broadcast_recipients'::regclass
       AND c.contype = 'f'
       AND a.attname = 'customer_id'
  LOOP
    EXECUTE format(
      'ALTER TABLE anvatrix.wa_broadcast_recipients DROP CONSTRAINT %I',
      fk.conname
    );
  END LOOP;
END $$;

ALTER TABLE anvatrix.wa_broadcast_recipients
  ADD CONSTRAINT wa_broadcast_recipients_customer_id_fkey
  FOREIGN KEY (customer_id) REFERENCES anvatrix.customers(id) ON DELETE SET NULL;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_constraint
     WHERE conrelid = 'anvatrix.wa_broadcast_recipients'::regclass
       AND conname = 'wa_broadcast_recipients_delivery_status_chk'
  ) THEN
    ALTER TABLE anvatrix.wa_broadcast_recipients
      ADD CONSTRAINT wa_broadcast_recipients_delivery_status_chk CHECK (
        delivery_status IS NULL
        OR delivery_status IN ('sent', 'delivered', 'read', 'failed')
      );
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS ix_wa_broadcast_recipients_external
  ON anvatrix.wa_broadcast_recipients (tenant_id, external_id)
  WHERE external_id IS NOT NULL;

-- Backfill the latest known provider outcome. Historic receipt timestamps were
-- stored only as provider metadata, so they remain NULL rather than inventing a
-- timestamp. New receipts populate the exact delivered/read/failed fields.
UPDATE anvatrix.wa_broadcast_recipients r
   SET delivery_status = cc.status::text
  FROM anvatrix.customer_communications cc
 WHERE r.delivery_status IS NULL
   AND r.tenant_id = cc.tenant_id
   AND r.comm_id = cc.id
   AND cc.direction = 'outbound'
   AND cc.status::text IN ('sent', 'delivered', 'read', 'failed');

UPDATE anvatrix.wa_broadcast_recipients
   SET delivery_status = 'sent'
 WHERE delivery_status IS NULL
   AND status = 'sent';

WITH outcome AS (
  SELECT job_id,
         COUNT(*) FILTER (WHERE delivery_status IN ('delivered', 'read'))::int AS delivered,
         COUNT(*) FILTER (WHERE delivery_status = 'read')::int AS read,
         COUNT(*) FILTER (
           WHERE status = 'sent' AND COALESCE(delivery_status, 'sent') = 'sent'
         )::int AS unknown,
         COUNT(*) FILTER (
           WHERE status = 'sent' AND delivery_status = 'failed'
         )::int AS delivery_failed
    FROM anvatrix.wa_broadcast_recipients
   GROUP BY job_id
)
UPDATE anvatrix.wa_broadcast_jobs j
   SET delivered_count = GREATEST(j.delivered_count, outcome.delivered),
       read_count = GREATEST(j.read_count, outcome.read),
       unknown_count = GREATEST(j.unknown_count, outcome.unknown),
       delivery_failed_count = GREATEST(j.delivery_failed_count, outcome.delivery_failed),
       updated_at = now()
  FROM outcome
 WHERE j.id = outcome.job_id
   AND (j.delivered_count, j.read_count, j.unknown_count, j.delivery_failed_count)
       IS DISTINCT FROM
       (GREATEST(j.delivered_count, outcome.delivered),
        GREATEST(j.read_count, outcome.read),
        GREATEST(j.unknown_count, outcome.unknown),
        GREATEST(j.delivery_failed_count, outcome.delivery_failed));

COMMIT;
