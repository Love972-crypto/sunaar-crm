BEGIN;
SET LOCAL search_path = anvatrix, public;

-- Android background reliability foundation.  This migration is expand-only:
-- legacy call-sync JWTs and every V1 endpoint remain valid while V2-capable
-- clients enroll an installation-bound rotating credential.
SELECT pg_advisory_xact_lock(
  hashtextextended('anvatrix:migrate-mobile-reliability:v1', 0)
);

CREATE TABLE IF NOT EXISTS anvatrix.mobile_device_credentials (
  id                       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id                  UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  device_install_id        TEXT NOT NULL,
  platform                 TEXT NOT NULL DEFAULT 'android',
  credential_hash          TEXT NOT NULL,
  previous_credential_hash TEXT,
  previous_valid_until     TIMESTAMPTZ,
  token_version            INTEGER NOT NULL,
  capabilities             TEXT[] NOT NULL,
  status                   TEXT NOT NULL DEFAULT 'active',
  expires_at               TIMESTAMPTZ NOT NULL DEFAULT (now() + interval '180 days'),
  last_used_at             TIMESTAMPTZ,
  credential_first_used_at TIMESTAMPTZ,
  previous_renew_streak    INTEGER NOT NULL DEFAULT 0,
  revoked_at               TIMESTAMPTZ,
  revoke_reason            TEXT,
  app_version              TEXT,
  created_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT mobile_device_credentials_device_id_check
    CHECK (char_length(device_install_id) BETWEEN 8 AND 160),
  CONSTRAINT mobile_device_credentials_platform_check
    CHECK (platform IN ('android')),
  CONSTRAINT mobile_device_credentials_hash_check
    CHECK (credential_hash ~ '^[0-9a-f]{64}$'),
  CONSTRAINT mobile_device_credentials_previous_hash_check
    CHECK (previous_credential_hash IS NULL OR previous_credential_hash ~ '^[0-9a-f]{64}$'),
  CONSTRAINT mobile_device_credentials_previous_pair_check
    CHECK ((previous_credential_hash IS NULL) = (previous_valid_until IS NULL)),
  CONSTRAINT mobile_device_credentials_token_version_check
    CHECK (token_version >= 1),
  CONSTRAINT mobile_device_credentials_capabilities_check
    CHECK (
      cardinality(capabilities) BETWEEN 1 AND 4
      AND capabilities <@ ARRAY[
        'call_metadata', 'recording_upload', 'movement_collection', 'movement_upload'
      ]::TEXT[]
    ),
  CONSTRAINT mobile_device_credentials_status_check
    CHECK (status IN ('active', 'revoked')),
  CONSTRAINT mobile_device_credentials_revoke_state_check
    CHECK (
      (status = 'active' AND revoked_at IS NULL)
      OR (status = 'revoked' AND revoked_at IS NOT NULL)
    ),
  CONSTRAINT mobile_device_credentials_user_device_key
    UNIQUE (tenant_id, user_id, device_install_id)
);

CREATE INDEX IF NOT EXISTS ix_mobile_device_credentials_active_expiry
  ON anvatrix.mobile_device_credentials (expires_at, tenant_id, user_id)
  WHERE status = 'active';

-- Anchor-keep rotation: a rotated secret the device never confirmed receiving must not
-- strand the install. NULL here means "current secret not yet seen on any authenticated
-- call", and while NULL the previous (anchor) secret stays acceptable beyond its window.
-- previous_renew_streak counts consecutive anchor-based renewals so a one-time-stolen
-- anchor secret cannot be redeemed forever (capped server-side; resets on any confirmed
-- current-secret renewal). Converge additively for tables created before these shipped.
ALTER TABLE anvatrix.mobile_device_credentials
  ADD COLUMN IF NOT EXISTS credential_first_used_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS previous_renew_streak INTEGER NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS anvatrix.mobile_pipeline_health (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id            UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  device_install_id  TEXT NOT NULL,
  pipeline           TEXT NOT NULL,
  heartbeat_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_attempt_at    TIMESTAMPTZ,
  last_success_at    TIMESTAMPTZ,
  status_code        TEXT NOT NULL DEFAULT 'healthy',
  backlog_count      INTEGER NOT NULL DEFAULT 0,
  oldest_pending_at  TIMESTAMPTZ,
  permission_state   TEXT,
  battery_restricted BOOLEAN NOT NULL DEFAULT FALSE,
  provider_state     TEXT,
  worker_stop_reason INTEGER,
  token_expires_at   TIMESTAMPTZ,
  app_version        TEXT,
  api_version        TEXT,
  boot_generation    BIGINT,
  platform           TEXT NOT NULL DEFAULT 'android',
  alert_state        TEXT NOT NULL DEFAULT 'healthy',
  degraded_since     TIMESTAMPTZ,
  employee_alerted_at TIMESTAMPTZ,
  manager_alerted_at TIMESTAMPTZ,
  nudged_at          TIMESTAMPTZ,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT mobile_pipeline_health_device_id_check
    CHECK (char_length(device_install_id) BETWEEN 8 AND 160),
  CONSTRAINT mobile_pipeline_health_pipeline_check
    CHECK (pipeline IN (
      'call_metadata', 'recording_upload', 'movement_collection', 'movement_upload'
    )),
  CONSTRAINT mobile_pipeline_health_status_code_check
    CHECK (status_code ~ '^[a-z][a-z0-9_]{0,63}$'),
  CONSTRAINT mobile_pipeline_health_backlog_check
    CHECK (backlog_count >= 0),
  CONSTRAINT mobile_pipeline_health_permission_state_check
    CHECK (permission_state IS NULL OR permission_state ~ '^[a-z][a-z0-9_]{0,63}$'),
  CONSTRAINT mobile_pipeline_health_provider_state_check
    CHECK (provider_state IS NULL OR provider_state ~ '^[a-z][a-z0-9_]{0,63}$'),
  CONSTRAINT mobile_pipeline_health_platform_check
    CHECK (platform IN ('android')),
  CONSTRAINT mobile_pipeline_health_api_version_check
    CHECK (api_version IS NULL OR char_length(api_version) BETWEEN 1 AND 40),
  CONSTRAINT mobile_pipeline_health_boot_generation_check
    CHECK (boot_generation IS NULL OR boot_generation >= 0),
  CONSTRAINT mobile_pipeline_health_alert_state_check
    CHECK (alert_state IN ('healthy', 'degraded')),
  CONSTRAINT mobile_pipeline_health_alert_coherence_check
    CHECK (
      (alert_state = 'healthy'
        AND degraded_since IS NULL
        AND employee_alerted_at IS NULL
        AND manager_alerted_at IS NULL)
      OR (alert_state = 'degraded' AND degraded_since IS NOT NULL)
    ),
  CONSTRAINT mobile_pipeline_health_user_device_pipeline_key
    UNIQUE (tenant_id, user_id, device_install_id, pipeline)
);

-- A prior deployment may already have created the reliability table before
-- the alert transition columns shipped. Converge that state additively.
ALTER TABLE anvatrix.mobile_pipeline_health
  ADD COLUMN IF NOT EXISTS alert_state TEXT NOT NULL DEFAULT 'healthy',
  ADD COLUMN IF NOT EXISTS degraded_since TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS employee_alerted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS manager_alerted_at TIMESTAMPTZ,
  -- Silent FCM sync-nudge fire-once marker; re-arms when heartbeat_at passes it.
  ADD COLUMN IF NOT EXISTS nudged_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS api_version TEXT,
  ADD COLUMN IF NOT EXISTS boot_generation BIGINT;

UPDATE anvatrix.mobile_pipeline_health
   SET alert_state='healthy'
 WHERE alert_state IS NULL;
UPDATE anvatrix.mobile_pipeline_health
   SET degraded_since=COALESCE(degraded_since,heartbeat_at)
 WHERE alert_state='degraded' AND degraded_since IS NULL;
UPDATE anvatrix.mobile_pipeline_health
   SET degraded_since=NULL, employee_alerted_at=NULL, manager_alerted_at=NULL
 WHERE alert_state='healthy'
   AND (degraded_since IS NOT NULL
        OR employee_alerted_at IS NOT NULL
        OR manager_alerted_at IS NOT NULL);

ALTER TABLE anvatrix.mobile_pipeline_health
  ALTER COLUMN alert_state SET DEFAULT 'healthy',
  ALTER COLUMN alert_state SET NOT NULL;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.mobile_pipeline_health'::regclass
       AND conname='mobile_pipeline_health_alert_state_check'
       AND (pg_get_constraintdef(oid) NOT LIKE '%healthy%'
            OR pg_get_constraintdef(oid) NOT LIKE '%degraded%')
  ) THEN
    ALTER TABLE anvatrix.mobile_pipeline_health
      DROP CONSTRAINT mobile_pipeline_health_alert_state_check;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.mobile_pipeline_health'::regclass
       AND conname='mobile_pipeline_health_alert_state_check'
  ) THEN
    ALTER TABLE anvatrix.mobile_pipeline_health
      ADD CONSTRAINT mobile_pipeline_health_alert_state_check
      CHECK (alert_state IN ('healthy', 'degraded')) NOT VALID;
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.mobile_pipeline_health'::regclass
       AND conname='mobile_pipeline_health_alert_coherence_check'
       AND (pg_get_constraintdef(oid) NOT LIKE '%degraded_since%'
            OR pg_get_constraintdef(oid) NOT LIKE '%employee_alerted_at%'
            OR pg_get_constraintdef(oid) NOT LIKE '%manager_alerted_at%')
  ) THEN
    ALTER TABLE anvatrix.mobile_pipeline_health
      DROP CONSTRAINT mobile_pipeline_health_alert_coherence_check;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.mobile_pipeline_health'::regclass
       AND conname='mobile_pipeline_health_alert_coherence_check'
  ) THEN
    ALTER TABLE anvatrix.mobile_pipeline_health
      ADD CONSTRAINT mobile_pipeline_health_alert_coherence_check
      CHECK (
        (alert_state = 'healthy'
          AND degraded_since IS NULL
          AND employee_alerted_at IS NULL
          AND manager_alerted_at IS NULL)
        OR (alert_state = 'degraded' AND degraded_since IS NOT NULL)
      ) NOT VALID;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.mobile_pipeline_health'::regclass
       AND conname='mobile_pipeline_health_api_version_check'
  ) THEN
    ALTER TABLE anvatrix.mobile_pipeline_health
      ADD CONSTRAINT mobile_pipeline_health_api_version_check
      CHECK (api_version IS NULL OR char_length(api_version) BETWEEN 1 AND 40) NOT VALID;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='anvatrix.mobile_pipeline_health'::regclass
       AND conname='mobile_pipeline_health_boot_generation_check'
  ) THEN
    ALTER TABLE anvatrix.mobile_pipeline_health
      ADD CONSTRAINT mobile_pipeline_health_boot_generation_check
      CHECK (boot_generation IS NULL OR boot_generation >= 0) NOT VALID;
  END IF;
END $$;

ALTER TABLE anvatrix.mobile_pipeline_health
  VALIDATE CONSTRAINT mobile_pipeline_health_alert_state_check;
ALTER TABLE anvatrix.mobile_pipeline_health
  VALIDATE CONSTRAINT mobile_pipeline_health_alert_coherence_check;
ALTER TABLE anvatrix.mobile_pipeline_health
  VALIDATE CONSTRAINT mobile_pipeline_health_api_version_check;
ALTER TABLE anvatrix.mobile_pipeline_health
  VALIDATE CONSTRAINT mobile_pipeline_health_boot_generation_check;

CREATE INDEX IF NOT EXISTS ix_mobile_pipeline_health_tenant_pipeline_seen
  ON anvatrix.mobile_pipeline_health (tenant_id, pipeline, heartbeat_at DESC);
CREATE INDEX IF NOT EXISTS ix_mobile_pipeline_health_tenant_user_seen
  ON anvatrix.mobile_pipeline_health (tenant_id, user_id, heartbeat_at DESC);
CREATE INDEX IF NOT EXISTS ix_mobile_pipeline_health_call_alerts
  ON anvatrix.mobile_pipeline_health (alert_state, degraded_since, tenant_id, user_id)
  WHERE pipeline = 'call_metadata';

-- V2 call identities coexist with the original device_call_id.  Existing rows
-- stay untouched; the first V2 sighting may attach an alias, while a second V2
-- event sharing a collided legacy id receives its own row.
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS device_call_id_v2 TEXT,
  ADD COLUMN IF NOT EXISTS legacy_device_call_id TEXT;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.call_logs'::regclass
       AND conname = 'call_logs_device_call_id_v2_check'
  ) THEN
    ALTER TABLE anvatrix.call_logs
      ADD CONSTRAINT call_logs_device_call_id_v2_check
      CHECK (device_call_id_v2 IS NULL OR char_length(device_call_id_v2) BETWEEN 8 AND 160)
      NOT VALID;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.call_logs'::regclass
       AND conname = 'call_logs_legacy_device_call_id_check'
  ) THEN
    ALTER TABLE anvatrix.call_logs
      ADD CONSTRAINT call_logs_legacy_device_call_id_check
      CHECK (legacy_device_call_id IS NULL OR char_length(legacy_device_call_id) BETWEEN 6 AND 160)
      NOT VALID;
  END IF;
END $$;

ALTER TABLE anvatrix.call_logs
  VALIDATE CONSTRAINT call_logs_device_call_id_v2_check;
ALTER TABLE anvatrix.call_logs
  VALIDATE CONSTRAINT call_logs_legacy_device_call_id_check;

CREATE UNIQUE INDEX IF NOT EXISTS ux_call_logs_device_v2
  ON anvatrix.call_logs (tenant_id, agent_user_id, device_install_id, device_call_id_v2)
  WHERE device_call_id_v2 IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_call_logs_legacy_device_alias
  ON anvatrix.call_logs (tenant_id, agent_user_id, device_install_id, legacy_device_call_id)
  WHERE legacy_device_call_id IS NOT NULL;

-- Collector lifecycle is deliberately separate from the trip's business
-- status.  Historical sessions remain NULL and are interpreted from their
-- existing terminal status; newly-created sessions default to collector_pending.
ALTER TABLE anvatrix.movement_sessions
  ADD COLUMN IF NOT EXISTS collector_state TEXT,
  ADD COLUMN IF NOT EXISTS collector_started_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS collector_last_heartbeat_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS collector_failure_code TEXT,
  ADD COLUMN IF NOT EXISTS collector_device_install_id TEXT;

-- Converge an early/partially-applied draft of this migration without rewriting
-- already-correct rows or the column default on every normal catch-up run.
DO $$
DECLARE current_default TEXT;
BEGIN
  SELECT pg_get_expr(d.adbin, d.adrelid)
    INTO current_default
    FROM pg_attribute a
    JOIN pg_attrdef d ON d.adrelid=a.attrelid AND d.adnum=a.attnum
   WHERE a.attrelid='anvatrix.movement_sessions'::regclass
     AND a.attname='collector_state' AND NOT a.attisdropped;
  IF current_default IS DISTINCT FROM '''collector_pending''::text' THEN
    ALTER TABLE anvatrix.movement_sessions
      ALTER COLUMN collector_state SET DEFAULT 'collector_pending';
  END IF;
END $$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.movement_sessions'::regclass
       AND conname = 'movement_sessions_collector_state_check'
       AND (
         pg_get_constraintdef(oid) NOT LIKE '%collector_pending%'
         OR replace(pg_get_constraintdef(oid),'collector_pending','') LIKE '%''pending''%'
         OR pg_get_constraintdef(oid) NOT LIKE '%running%'
         OR pg_get_constraintdef(oid) NOT LIKE '%degraded%'
         OR pg_get_constraintdef(oid) NOT LIKE '%failed%'
         OR pg_get_constraintdef(oid) NOT LIKE '%stopped%'
       )
  ) THEN
    ALTER TABLE anvatrix.movement_sessions
      DROP CONSTRAINT movement_sessions_collector_state_check;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.movement_sessions'::regclass
       AND conname = 'movement_sessions_collector_state_check'
  ) THEN
    ALTER TABLE anvatrix.movement_sessions
      ADD CONSTRAINT movement_sessions_collector_state_check
      CHECK (collector_state IS NULL OR collector_state IN (
        'collector_pending', 'running', 'degraded', 'failed', 'stopped'
      )) NOT VALID;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.movement_sessions'::regclass
       AND conname = 'movement_sessions_collector_failure_code_check'
  ) THEN
    ALTER TABLE anvatrix.movement_sessions
      ADD CONSTRAINT movement_sessions_collector_failure_code_check
      CHECK (collector_failure_code IS NULL OR collector_failure_code ~ '^[a-z][a-z0-9_]{0,63}$')
      NOT VALID;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid = 'anvatrix.movement_sessions'::regclass
       AND conname = 'movement_sessions_collector_device_id_check'
  ) THEN
    ALTER TABLE anvatrix.movement_sessions
      ADD CONSTRAINT movement_sessions_collector_device_id_check
      CHECK (
        collector_device_install_id IS NULL
        OR char_length(collector_device_install_id) BETWEEN 8 AND 160
      ) NOT VALID;
  END IF;
END $$;

-- Active sessions need native reconciliation after deploy. Historical terminal
-- sessions stay NULL and are interpreted from their existing business status.
UPDATE anvatrix.movement_sessions
   SET collector_state=CASE WHEN status='active' THEN 'collector_pending' ELSE NULL END
 WHERE collector_state='pending';
UPDATE anvatrix.movement_sessions
   SET collector_state='collector_pending'
 WHERE collector_state IS NULL AND status='active';

ALTER TABLE anvatrix.movement_sessions
  VALIDATE CONSTRAINT movement_sessions_collector_state_check;
ALTER TABLE anvatrix.movement_sessions
  VALIDATE CONSTRAINT movement_sessions_collector_failure_code_check;
ALTER TABLE anvatrix.movement_sessions
  VALIDATE CONSTRAINT movement_sessions_collector_device_id_check;

CREATE INDEX IF NOT EXISTS ix_movement_sessions_collector_health
  ON anvatrix.movement_sessions (tenant_id, collector_state, collector_last_heartbeat_at)
  WHERE status = 'active';

COMMIT;
