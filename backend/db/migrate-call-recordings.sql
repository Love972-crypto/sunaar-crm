SET search_path = anvatrix, public;

CREATE TABLE IF NOT EXISTS anvatrix.call_recordings (
  id                            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                     UUID NOT NULL REFERENCES anvatrix.tenants(id),
  call_log_id                   UUID NOT NULL REFERENCES anvatrix.call_logs(id) ON DELETE CASCADE,
  agent_user_id                 UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  customer_id                   UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  storage_key                   TEXT NOT NULL,
  file_name                     TEXT,
  content_type                  TEXT NOT NULL DEFAULT 'application/octet-stream',
  size_bytes                    INTEGER CHECK (size_bytes IS NULL OR size_bytes >= 0),
  duration_ms                   INTEGER CHECK (duration_ms IS NULL OR duration_ms >= 0),
  status                        TEXT NOT NULL DEFAULT 'pending'
                                CHECK (status IN ('pending','active','failed','deleted')),
  disclosure_required           BOOLEAN NOT NULL DEFAULT FALSE,
  disclosure_language           TEXT,
  disclosure_preamble_version   TEXT,
  disclosure_accepted_at        TIMESTAMPTZ,
  created_at                    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, call_log_id)
);

ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS agent_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL;
ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS customer_id UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL;

ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS recording_id UUID REFERENCES anvatrix.call_recordings(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS ix_call_recordings_tenant_status
  ON anvatrix.call_recordings (tenant_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_call_recordings_tenant_call
  ON anvatrix.call_recordings (tenant_id, call_log_id);
CREATE INDEX IF NOT EXISTS ix_call_recordings_tenant_agent
  ON anvatrix.call_recordings (tenant_id, agent_user_id, created_at DESC)
  WHERE agent_user_id IS NOT NULL;
