SET search_path = anvatrix, public;

-- ============================================================================
-- Call-sync heartbeats (Sprint 19, Day 93 — sync reliability monitoring)
-- ----------------------------------------------------------------------------
-- One row per (tenant, agent, device_install_id). The Flutter CallSyncScheduler
-- fires a lightweight POST /v1/calls/heartbeat on every foreground entry that
-- clears the permission+battery gate — BEFORE the "no new calls" early-return —
-- so a steady-state agent (nothing new to sync) still proves the app is alive.
--
-- last_seen_at  : SERVER-stamped (now()) on every heartbeat / successful sync.
--                 Never a client timestamp — a wrong device clock must not be
--                 able to clear or trip the 24h "not syncing" flag.
-- last_success_at: stamped only by POST /v1/calls/sync on a committed success.
-- last_status   : coarse, PII-free enum the client derives from its snapshot
--                 (no raw exception text / phone numbers are ever persisted — DPDP).
--
-- The admin "sync health" view aggregates the LATEST device per agent
-- (DISTINCT ON agent_user_id ORDER BY last_seen_at DESC), so a reinstall / phone
-- swap (which mints a new device_install_id) does not permanently false-flag the
-- agent — the old device row simply stops advancing while the new one keeps the
-- agent's MAX(last_seen_at) fresh.
--
-- Tenant-scoped: this table MUST be in the db/rls.sql FOREACH array (it is) so
-- anvatrix_app only ever sees its own tenant's rows. Idempotent (IF NOT EXISTS).
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.call_sync_heartbeats (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id),
  agent_user_id     UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  device_install_id TEXT NOT NULL,
  last_seen_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_success_at   TIMESTAMPTZ,
  last_status       TEXT NOT NULL DEFAULT 'ok'
                      CHECK (last_status IN ('ok','low_battery_skip','permission_denied','network','token_expired','error')),
  app_version       TEXT,
  platform          TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, agent_user_id, device_install_id)
);

-- The admin sync-health query is rooted on users LEFT JOIN (latest heartbeat per
-- agent). Index supports the DISTINCT ON (agent_user_id) ... ORDER BY last_seen_at DESC.
CREATE INDEX IF NOT EXISTS ix_call_sync_hb_tenant_agent_seen
  ON anvatrix.call_sync_heartbeats (tenant_id, agent_user_id, last_seen_at DESC);
