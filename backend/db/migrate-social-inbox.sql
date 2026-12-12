-- ============================================================================
-- Meta Social Inbox — durable Facebook/Instagram events, identities, threads,
-- messages, and at-most-once outbound operations. Additive + idempotent; OWNER
-- runs this SQL file. Agents never
-- execute production migrations.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.social_inbound_events (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES anvatrix.tenants(id),
  connection_id         UUID REFERENCES anvatrix.channel_connections(id) ON DELETE SET NULL,
  platform              TEXT NOT NULL CHECK (platform IN ('facebook','instagram')),
  event_kind            TEXT NOT NULL CHECK (event_kind IN
                           ('message','comment','reaction','mention','postback','delivery','read','echo')),
  external_event_id     TEXT NOT NULL,
  account_external_id   TEXT NOT NULL,
  actor_external_id     TEXT,
  recipient_external_id TEXT,
  external_thread_key   TEXT NOT NULL,
  occurred_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  payload               JSONB NOT NULL DEFAULT '{}'::jsonb,
  status                TEXT NOT NULL DEFAULT 'pending'
                          CHECK (status IN ('pending','processing','processed','failed','dead')),
  attempts              INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  available_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  processing_started_at TIMESTAMPTZ,
  processed_at          TIMESTAMPTZ,
  last_error            TEXT,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, platform, external_event_id)
);

CREATE INDEX IF NOT EXISTS ix_social_inbound_pending
  ON anvatrix.social_inbound_events (status, available_at, created_at)
  WHERE status IN ('pending','processing');
CREATE INDEX IF NOT EXISTS ix_social_inbound_tenant_time
  ON anvatrix.social_inbound_events (tenant_id, created_at DESC);

CREATE TABLE IF NOT EXISTS anvatrix.social_identities (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES anvatrix.tenants(id),
  platform              TEXT NOT NULL CHECK (platform IN ('facebook','instagram')),
  external_user_id      TEXT NOT NULL,
  display_name          TEXT,
  username              TEXT,
  avatar_url            TEXT,
  customer_id           UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  metadata              JSONB NOT NULL DEFAULT '{}'::jsonb,
  first_seen_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, platform, external_user_id)
);

CREATE INDEX IF NOT EXISTS ix_social_identities_customer
  ON anvatrix.social_identities (tenant_id, customer_id)
  WHERE customer_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS anvatrix.social_threads (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES anvatrix.tenants(id),
  platform              TEXT NOT NULL CHECK (platform IN ('facebook','instagram')),
  connection_id         UUID REFERENCES anvatrix.channel_connections(id) ON DELETE SET NULL,
  identity_id           UUID REFERENCES anvatrix.social_identities(id) ON DELETE SET NULL,
  customer_id           UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  external_thread_key   TEXT NOT NULL,
  channel_kind          TEXT NOT NULL CHECK (channel_kind IN ('dm','comment','mention','story_reply')),
  subject               TEXT,
  context               JSONB NOT NULL DEFAULT '{}'::jsonb,
  status                TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')),
  unread_count          INTEGER NOT NULL DEFAULT 0 CHECK (unread_count >= 0),
  last_message_preview  TEXT,
  last_message_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, platform, external_thread_key)
);

CREATE INDEX IF NOT EXISTS ix_social_threads_inbox
  ON anvatrix.social_threads (tenant_id, status, last_message_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS ix_social_threads_unread
  ON anvatrix.social_threads (tenant_id, unread_count, last_message_at DESC)
  WHERE unread_count > 0;

CREATE TABLE IF NOT EXISTS anvatrix.social_messages (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES anvatrix.tenants(id),
  connection_id         UUID REFERENCES anvatrix.channel_connections(id) ON DELETE SET NULL,
  thread_id             UUID NOT NULL REFERENCES anvatrix.social_threads(id) ON DELETE CASCADE,
  platform              TEXT NOT NULL CHECK (platform IN ('facebook','instagram')),
  external_message_id   TEXT NOT NULL,
  direction             TEXT NOT NULL CHECK (direction IN ('inbound','outbound')),
  message_type          TEXT NOT NULL CHECK (message_type IN
                           ('text','comment','reaction','mention','story_reply','postback','delivery','read','media','system')),
  body                  TEXT,
  sender_external_id    TEXT,
  recipient_external_id TEXT,
  parent_external_id    TEXT,
  media                 JSONB NOT NULL DEFAULT '[]'::jsonb,
  delivery_status       TEXT NOT NULL DEFAULT 'received'
                          CHECK (delivery_status IN ('received','pending','sent','delivered','read','failed')),
  raw_payload           JSONB NOT NULL DEFAULT '{}'::jsonb,
  sent_by_user_id       UUID,
  occurred_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, platform, external_message_id)
);

-- Exact connection-generation attribution is message-scoped. A thread can be
-- reused after the same Page/account reconnects, so its mutable connection_id
-- cannot safely identify which authorization created an older message.
ALTER TABLE anvatrix.social_messages
  ADD COLUMN IF NOT EXISTS connection_id UUID;

-- Existing installs may predate the per-message story-reply activity type.
ALTER TABLE anvatrix.social_messages
  DROP CONSTRAINT IF EXISTS social_messages_message_type_check,
  ADD CONSTRAINT social_messages_message_type_check CHECK (message_type IN
    ('text','comment','reaction','mention','story_reply','postback','delivery','read','media','system'));

CREATE INDEX IF NOT EXISTS ix_social_messages_thread_time
  ON anvatrix.social_messages (tenant_id, thread_id, occurred_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS ix_social_messages_connection
  ON anvatrix.social_messages (connection_id)
  WHERE connection_id IS NOT NULL;

-- Irreversible Meta mutations need a fence that commits BEFORE the provider call.
-- Request-transaction idempotency is insufficient here: a process/client abort can
-- roll that transaction back after Meta accepted the send. This ledger deliberately
-- provides at-most-once dispatch. A stuck 'sending' operation becomes 'uncertain'
-- and is never auto-retried with the same key.
CREATE TABLE IF NOT EXISTS anvatrix.social_outbound_operations (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  thread_id             UUID NOT NULL REFERENCES anvatrix.social_threads(id) ON DELETE CASCADE,
  idempotency_key       TEXT NOT NULL CHECK (length(idempotency_key) BETWEEN 8 AND 255),
  request_hash          TEXT NOT NULL,
  action_kind           TEXT NOT NULL CHECK (action_kind IN ('reply','like')),
  status                TEXT NOT NULL DEFAULT 'sending'
                          CHECK (status IN ('sending','sent','rejected','uncertain')),
  request_payload       JSONB NOT NULL DEFAULT '{}'::jsonb,
  provider_response     JSONB,
  external_message_id   TEXT,
  response_code         INTEGER,
  response_body         JSONB,
  sent_by_user_id       UUID,
  attempts              INTEGER NOT NULL DEFAULT 1 CHECK (attempts >= 1),
  sending_started_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at          TIMESTAMPTZ,
  materialized_at       TIMESTAMPTZ,
  materialize_attempts  INTEGER NOT NULL DEFAULT 0 CHECK (materialize_attempts >= 0),
  materialize_after     TIMESTAMPTZ NOT NULL DEFAULT now(),
  materialize_last_error TEXT,
  materialize_dead_at   TIMESTAMPTZ,
  last_error            TEXT,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT ux_social_outbound_idempotency UNIQUE (tenant_id, idempotency_key)
);

-- Repair an in-session/partially-applied earlier revision of this migration.
ALTER TABLE anvatrix.social_outbound_operations
  ADD COLUMN IF NOT EXISTS materialize_attempts INTEGER NOT NULL DEFAULT 0
    CHECK (materialize_attempts >= 0),
  ADD COLUMN IF NOT EXISTS materialize_after TIMESTAMPTZ NOT NULL DEFAULT now(),
  ADD COLUMN IF NOT EXISTS materialize_last_error TEXT,
  ADD COLUMN IF NOT EXISTS materialize_dead_at TIMESTAMPTZ;

DROP INDEX IF EXISTS anvatrix.ix_social_outbound_reconcile;
CREATE INDEX IF NOT EXISTS ix_social_outbound_reconcile
  ON anvatrix.social_outbound_operations (materialize_after, completed_at, id)
  WHERE status='sent' AND action_kind='reply' AND materialized_at IS NULL
    AND materialize_dead_at IS NULL;

-- Preserve the tenant's conversation/audit history when an admin disconnects
-- or reconnects a Meta account. Existing installs may carry the earlier CASCADE
-- constraints, so repair them idempotently in the same owner-run migration.
ALTER TABLE anvatrix.social_inbound_events
  DROP CONSTRAINT IF EXISTS social_inbound_events_connection_id_fkey,
  ADD CONSTRAINT social_inbound_events_connection_id_fkey
    FOREIGN KEY (connection_id) REFERENCES anvatrix.channel_connections(id) ON DELETE SET NULL;
ALTER TABLE anvatrix.social_threads
  DROP CONSTRAINT IF EXISTS social_threads_connection_id_fkey,
  ADD CONSTRAINT social_threads_connection_id_fkey
    FOREIGN KEY (connection_id) REFERENCES anvatrix.channel_connections(id) ON DELETE SET NULL;
ALTER TABLE anvatrix.social_messages
  DROP CONSTRAINT IF EXISTS social_messages_connection_id_fkey,
  ADD CONSTRAINT social_messages_connection_id_fkey
    FOREIGN KEY (connection_id) REFERENCES anvatrix.channel_connections(id) ON DELETE SET NULL;

COMMIT;
