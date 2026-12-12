-- ============================================================================
-- GPStacking Phase 0 — Employee out-of-branch Movement Tracking (foundation).
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-movement.sql   (this file — creates the SEVEN movement tables)
--     2) npm run migrate:rls                        (db/rls.sql FOREACH must already list all seven)
-- If migrate:rls runs FIRST it would ALTER … ENABLE RLS on tables that do not exist yet → abort, and
-- until both run the new tables have NO RLS policy = a SILENT cross-tenant leak window of GPS-PII.
-- Registered in migrate-all.js `beforeRls` (after migrate-tenant-documents.sql). Additive (new tables
-- only) — no existing table is touched, safe to run live.
--
-- MODEL (see GPStacking.md). A "movement" is NOT a parallel attendance session — it is the GPS trail of
-- an out-of-branch field trip taken DURING an on-duty (punched-in) attendance day. The employee punches
-- in AT the branch (existing attendance, geofenced), then requests → is approved → starts a trip → the
-- collector uploads a breadcrumb trail → completes/returns.
--
--   • movement_requests   — the approval artifact. `status` is the SINGLE source of truth
--       (pending → approved ; terminals rejected/cancelled). Approval is a SINGLE-approver fallback
--       (reporting_to → branch manager → admin, resolved by leave.js's leaveManagerRecipients), so the
--       approver decision is AUDIT COLUMNS on the request (decided_by/at/note) — NOT a separate
--       movement_approvals table (mirrors attendance_corrections' per-tier audit-column pattern; a
--       separate table would only earn its keep for a multi-step chain, which this is not).
--   • movement_sessions   — the trip EXECUTION. Created at /start (only after the request is approved AND
--       the employee has an open attendance row). `status` active → completed | force_stopped |
--       auto_completed. Hangs off attendance_records via attendance_record_id (ON DELETE SET NULL so a
--       point-retention purge of the parent never deletes trip history). At most ONE active session per
--       user (ux_movement_sessions_one_active) — this IS the "own active session" the movement_tracking
--       token resolves to server-side (so the token carries no session id), and it blocks double-start.
--   • movement_points     — the high-volume breadcrumb trail (child of a session). Denormalized tenant_id
--       (RLS does not inherit across FK). device_point_id makes batch ingest idempotent + partial-apply
--       safe. GPS column shape mirrors attendance_records (lat/lng/accuracy/is_mock/speed).
--   • movement_stops      — detected halts (stop-threshold / long-halt). One OPEN stop per session.
--   • movement_activity_log — append-only lifecycle audit (requested/approved/started/completed/…).
--   • movement_access_log — per-OPEN DPDP audit: who viewed whose live/history location (mirrors
--       file_access_log). Logged per view-open, NOT per point-fetch.
--   • movement_settings   — ONE row per tenant: interval / thresholds / retention / completion policy.
-- ============================================================================

-- 1) The approval request (the field-trip authorization).
CREATE TABLE IF NOT EXISTS anvatrix.movement_requests (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES anvatrix.tenants(id),
  requested_by_user_id  UUID NOT NULL REFERENCES anvatrix.users(id),
  branch_id             UUID NOT NULL REFERENCES anvatrix.branches(id),  -- snapshot @ request time (approver queue stays stable if the employee's branch later changes)
  purpose               TEXT NOT NULL,        -- why the field trip (client visit / bank / collection / site)
  planned_destination   TEXT,                 -- optional free-text destination
  planned_start_at      TIMESTAMPTZ,          -- optional planned window (informational only)
  planned_end_at        TIMESTAMPTZ,
  -- THE workflow state (single source of truth; mirrors attendance_corrections.final_status):
  --   pending → approved  (+ terminals rejected, cancelled). Execution state lives on movement_sessions.
  status                TEXT NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending','approved','rejected','cancelled')),
  -- approval decision AUDIT (single resolved approver; never the state). decision_note carries the
  -- reject reason too. decided_by ON DELETE SET NULL so removing an approver never drops the history.
  decided_by_user_id    UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  decided_at            TIMESTAMPTZ,
  decision_note         TEXT,
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT mvmt_req_purpose_len CHECK (char_length(btrim(purpose)) BETWEEN 3 AND 1000)
);
-- Approver queue (branch + status) and the employee's own request history.
CREATE INDEX IF NOT EXISTS ix_movement_requests_tenant_branch_status
  ON anvatrix.movement_requests (tenant_id, branch_id, status);
CREATE INDEX IF NOT EXISTS ix_movement_requests_tenant_user
  ON anvatrix.movement_requests (tenant_id, requested_by_user_id, created_at);

-- 2) The trip execution session (created at /start).
CREATE TABLE IF NOT EXISTS anvatrix.movement_sessions (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES anvatrix.tenants(id),
  request_id            UUID NOT NULL REFERENCES anvatrix.movement_requests(id) ON DELETE CASCADE,
  user_id               UUID NOT NULL REFERENCES anvatrix.users(id),
  branch_id             UUID NOT NULL REFERENCES anvatrix.branches(id),  -- anchor branch (snapshot @ start)
  -- the on-duty attendance day this trip hangs off. ON DELETE SET NULL so a raw-point retention purge or
  -- any attendance-row removal never orphans/deletes the trip; the watcher force-completes on parent close.
  attendance_record_id  BIGINT REFERENCES anvatrix.attendance_records(id) ON DELETE SET NULL,
  -- anchor snapshot so distance-from-branch stays stable even if the branch is later re-geolocated.
  branch_lat            NUMERIC(10,7),
  branch_lng            NUMERIC(10,7),
  -- Collector policy is snapshotted at start. Admin setting changes affect the
  -- next trip, never an already-running phone/server contract.
  effective_tracking_interval_s INTEGER NOT NULL DEFAULT 5
    CONSTRAINT movement_sessions_effective_tracking_interval_check
    CHECK (effective_tracking_interval_s BETWEEN 5 AND 600),
  effective_batch_max_points INTEGER NOT NULL DEFAULT 100
    CONSTRAINT movement_sessions_effective_batch_max_check
    CHECK (effective_batch_max_points BETWEEN 1 AND 100),
  -- THE execution state (single source of truth): active → completed | force_stopped | auto_completed.
  status                TEXT NOT NULL DEFAULT 'active'
    CHECK (status IN ('active','completed','force_stopped','auto_completed')),
  started_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  ended_at              TIMESTAMPTZ,
  end_reason            TEXT,   -- employee_completed | manager_force_stop | parent_attendance_closed | consent_revoked
  -- completion = employee-close + manager REVIEW (not approval-to-close; see movement_settings.require_completion_approval).
  completion_note       TEXT,
  reviewed_by_user_id   UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  reviewed_at           TIMESTAMPTZ,
  review_note           TEXT,
  -- denormalized trip rollup — kept BEYOND raw-point retention (so 180-day-purged trips still report).
  point_count                INTEGER NOT NULL DEFAULT 0,
  distance_m                 INTEGER NOT NULL DEFAULT 0,  -- cumulative travelled metres
  max_distance_from_branch_m INTEGER,                     -- farthest reached from the anchor branch
  last_point_at              TIMESTAMPTZ,                 -- freshness (drives the watcher's offline / long-halt scan)
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- INVARIANT: at most ONE ACTIVE session per user — the "own active session" the movement_tracking token
-- resolves to (so the token needs no session id), and a hard guard against double-start.
CREATE UNIQUE INDEX IF NOT EXISTS ux_movement_sessions_one_active
  ON anvatrix.movement_sessions (tenant_id, user_id) WHERE status = 'active';
-- A request is started at most once.
CREATE UNIQUE INDEX IF NOT EXISTS ux_movement_sessions_request
  ON anvatrix.movement_sessions (request_id);
-- Live map / branch board (active sessions for a branch) + the employee's trip history + watcher scan.
CREATE INDEX IF NOT EXISTS ix_movement_sessions_tenant_branch_status
  ON anvatrix.movement_sessions (tenant_id, branch_id, status);
CREATE INDEX IF NOT EXISTS ix_movement_sessions_tenant_user
  ON anvatrix.movement_sessions (tenant_id, user_id, started_at DESC);

-- 3) The high-volume breadcrumb trail (child of a session). BIGSERIAL like attendance_breaks.
CREATE TABLE IF NOT EXISTS anvatrix.movement_points (
  id                     BIGSERIAL PRIMARY KEY,
  tenant_id              UUID NOT NULL REFERENCES anvatrix.tenants(id),  -- DENORMALIZED for RLS (does not inherit across FK)
  movement_id            UUID NOT NULL REFERENCES anvatrix.movement_sessions(id) ON DELETE CASCADE,
  user_id                UUID NOT NULL REFERENCES anvatrix.users(id),
  -- device-supplied monotonic id per session → idempotent, PARTIAL-APPLY-safe batch ingest: a replayed
  -- batch upserts on (movement_id, device_point_id) and never double-inserts / never loses points.
  device_point_id        BIGINT NOT NULL,
  recorded_at            TIMESTAMPTZ NOT NULL,        -- when the DEVICE captured the fix (authoritative)
  lat                    NUMERIC(10,7) NOT NULL,
  lng                    NUMERIC(10,7) NOT NULL,
  gps_accuracy_m         SMALLINT,                    -- raw client accuracy (capped at 150 at compute time)
  speed_kmh              NUMERIC(7,2),                -- device speed if reported
  is_mock                BOOLEAN NOT NULL DEFAULT FALSE,  -- mock-GPS flag (mirrors attendance punch_in_is_mock)
  distance_from_branch_m INTEGER,                     -- haversine to the session's anchor branch (computed @ ingest)
  segment_distance_m     INTEGER,                     -- haversine from the previous KEPT point (trip build-up)
  created_at             TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- Primary access: a session's trail in time order (trail render + previous-point lookup at ingest).
CREATE INDEX IF NOT EXISTS ix_movement_points_movement_time
  ON anvatrix.movement_points (movement_id, recorded_at);
-- Idempotent batch upsert target (partial-apply safe).
CREATE UNIQUE INDEX IF NOT EXISTS ux_movement_points_device
  ON anvatrix.movement_points (movement_id, device_point_id);
-- Retention purge scan (the 180-day watcher deletes by tenant + age).
CREATE INDEX IF NOT EXISTS ix_movement_points_tenant_recorded
  ON anvatrix.movement_points (tenant_id, recorded_at);

-- 4) Detected halts (stop-threshold / long-halt). Child of a session.
CREATE TABLE IF NOT EXISTS anvatrix.movement_stops (
  id                     BIGSERIAL PRIMARY KEY,
  tenant_id              UUID NOT NULL REFERENCES anvatrix.tenants(id),
  movement_id            UUID NOT NULL REFERENCES anvatrix.movement_sessions(id) ON DELETE CASCADE,
  user_id                UUID NOT NULL REFERENCES anvatrix.users(id),
  lat                    NUMERIC(10,7) NOT NULL,
  lng                    NUMERIC(10,7) NOT NULL,
  started_at             TIMESTAMPTZ NOT NULL,        -- when the employee became stationary
  ended_at               TIMESTAMPTZ,                 -- NULL = still stopped here (the current halt)
  duration_minutes       INTEGER,                     -- stamped on close
  is_long_halt           BOOLEAN NOT NULL DEFAULT FALSE,  -- crossed the long-halt threshold (default 15m)
  long_halt_notified_at  TIMESTAMPTZ,                 -- watcher fire-once guard for the long-halt alert
  distance_from_branch_m INTEGER,
  created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at             TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_movement_stops_movement
  ON anvatrix.movement_stops (tenant_id, movement_id);
-- At most one OPEN stop per session (the current halt) — mirrors attendance_breaks' one-open invariant.
CREATE UNIQUE INDEX IF NOT EXISTS ux_movement_stops_one_open
  ON anvatrix.movement_stops (movement_id) WHERE ended_at IS NULL;

-- 5) Append-only lifecycle audit ledger.
CREATE TABLE IF NOT EXISTS anvatrix.movement_activity_log (
  id            BIGSERIAL PRIMARY KEY,
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id),
  request_id    UUID REFERENCES anvatrix.movement_requests(id) ON DELETE CASCADE,
  movement_id   UUID REFERENCES anvatrix.movement_sessions(id) ON DELETE CASCADE,
  actor_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,  -- who acted (NULL = system / watcher)
  action        TEXT NOT NULL,   -- requested | approved | rejected | cancelled | started | completed
                                 -- | force_stopped | auto_completed | reviewed | long_halt | gps_disabled
                                 -- | offline | resumed | consent_revoked
  detail        JSONB,           -- action-specific payload (reason, prev/next status, …)
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_movement_activity_movement
  ON anvatrix.movement_activity_log (tenant_id, movement_id, created_at);
CREATE INDEX IF NOT EXISTS ix_movement_activity_request
  ON anvatrix.movement_activity_log (tenant_id, request_id, created_at);

-- 6) Per-OPEN DPDP access audit (mirrors file_access_log): who viewed whose location, and when.
CREATE TABLE IF NOT EXISTS anvatrix.movement_access_log (
  id                  BIGSERIAL PRIMARY KEY,
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id),
  accessed_by_user_id UUID NOT NULL REFERENCES anvatrix.users(id),
  action              TEXT NOT NULL,   -- view_live | view_trail | view_history | export_report
  movement_id         UUID REFERENCES anvatrix.movement_sessions(id) ON DELETE SET NULL,  -- the trip viewed (NULL for a live-board / list open)
  target_user_id      UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,              -- whose location was viewed (DPDP)
  ip_address          INET,
  user_agent          TEXT,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_movement_access_tenant_time
  ON anvatrix.movement_access_log (tenant_id, created_at);

-- 7) Per-tenant configuration (one row per tenant; lazily seeded on first settings read/write).
CREATE TABLE IF NOT EXISTS anvatrix.movement_settings (
  tenant_id                   UUID PRIMARY KEY REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  tracking_interval_s         INTEGER NOT NULL DEFAULT 5,     -- device fix cadence (practical live default)
  stop_threshold_m            INTEGER NOT NULL DEFAULT 5,     -- movement below this = stationary
  long_halt_minutes           INTEGER NOT NULL DEFAULT 15,    -- stationary beyond this = long-halt alert
  offline_alert_minutes       INTEGER NOT NULL DEFAULT 10,    -- no points this long during an active trip = offline alert
  point_retention_days        INTEGER NOT NULL DEFAULT 180,   -- raw-point purge horizon
  batch_max_points            INTEGER NOT NULL DEFAULT 100,   -- server-enforced ingest cap
  require_completion_approval BOOLEAN NOT NULL DEFAULT FALSE, -- FALSE = optional review; TRUE = ended trip stays marked review-required (GPS still stops immediately)
  created_at                  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                  TIMESTAMPTZ NOT NULL DEFAULT now()
);
