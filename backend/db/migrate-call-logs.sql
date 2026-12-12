SET search_path = anvatrix, public;

CREATE TABLE IF NOT EXISTS anvatrix.call_logs (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id),
  agent_user_id     UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  customer_id       UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  device_install_id TEXT NOT NULL,
  device_call_id    TEXT NOT NULL,
  raw_number        TEXT,
  phone_e164        TEXT,
  call_type         TEXT NOT NULL CHECK (call_type IN (
    'incoming','outgoing','missed','rejected','blocked','voicemail','unknown'
  )),
  occurred_at       TIMESTAMPTZ NOT NULL,
  duration_seconds  INTEGER NOT NULL DEFAULT 0 CHECK (duration_seconds >= 0),
  cached_name       TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, agent_user_id, device_install_id, device_call_id)
);

CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_agent_time
  ON anvatrix.call_logs (tenant_id, agent_user_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_customer_time
  ON anvatrix.call_logs (tenant_id, customer_id, occurred_at DESC)
  WHERE customer_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_phone_time
  ON anvatrix.call_logs (tenant_id, phone_e164, occurred_at DESC)
  WHERE phone_e164 IS NOT NULL;
