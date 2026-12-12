-- ============================================================================
-- HRMS Phase 4 / Day 1 — per-employee attendance permissions.
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-attendance-permissions.sql  (this file — creates the table)
--     2) npm run migrate:rls                                    (rls.sql FOREACH must already list
--                                                                'employee_attendance_settings')
-- If migrate:rls runs FIRST it would ALTER … ENABLE RLS on a table that doesn't exist yet, and
-- until both run the new table has NO RLS policy → a SILENT cross-tenant leak window. Registered
-- in migrate-all.js `beforeRls` (after migrate-payslips.sql).
--
-- MODEL — employee_attendance_settings: ONE OPTIONAL row per employee that overrides the
-- (currently global) punch behaviours for that employee. The ABSENCE of a row is the baseline:
--   • A tenant with ZERO rows punches EXACTLY as today (the punch flow falls back to the existing
--     global behaviour whenever no row exists — see attendance.js punch-in/out).
--   • Column DEFAULTS reproduce today's behaviour so that even a freshly-inserted row (created when
--     an admin toggles a SINGLE flag) leaves every other flag at the baseline:
--       - mobile_attendance   DEFAULT true  → mobile punching is allowed today
--       - geofencing          DEFAULT true  → the geofence gate is enforced today
--       - auto_punch_out       DEFAULT false → the forgotten-punch sweeper does NOT auto-close today
--       - biometric_registered DEFAULT false → state flag only (no biometric device flow exists yet)
--       - attendance_method    DEFAULT 'mobile' → mobile is the only punch surface today
--
-- The admin matrix page (Day 1 step 4) reads/writes these rows; the punch flow (Day 1 step 3) reads
-- mobile_attendance / geofencing / auto_punch_out for the punching user, COALESCEing to the baseline.
-- WRITES are admin / branch_manager (own-branch, via the existing register force-scope guard);
-- the row is keyed UNIQUE on user_id so a PATCH is a single upsert target.
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.employee_attendance_settings (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- One settings row per employee. UNIQUE so the PATCH/upsert has a single conflict target and the
  -- punch flow's COALESCE read is unambiguous.
  user_id              UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  mobile_attendance    BOOLEAN NOT NULL DEFAULT TRUE,   -- baseline: mobile punching allowed
  geofencing           BOOLEAN NOT NULL DEFAULT TRUE,   -- baseline: geofence gate enforced
  auto_punch_out       BOOLEAN NOT NULL DEFAULT FALSE,  -- baseline: no auto-close
  biometric_registered BOOLEAN NOT NULL DEFAULT FALSE,  -- state flag only (no device flow yet)
  attendance_method    TEXT    NOT NULL DEFAULT 'mobile'
                         CHECK (attendance_method IN ('mobile', 'biometric', 'web', 'kiosk')),
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id)
);

-- The matrix lists rows per branch; the punch flow looks a row up by (tenant, user). The UNIQUE
-- above already indexes (tenant_id, user_id); add a plain user_id index for the punch-flow point read
-- (RLS pins tenant, so the lookup is by user_id within the policy-filtered set).
CREATE INDEX IF NOT EXISTS ix_employee_attendance_settings_user
  ON anvatrix.employee_attendance_settings (tenant_id, user_id);
