-- ============================================================================
-- HRMS Attendance Register - effective-dated employee shift assignments.
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER:
--     1) node db/run-sql.js migrate-user-shift-assignments.sql
--     2) npm run migrate:rls
--
-- MODEL:
--   One row means "from effective_from onward, this employee uses shift_id" until a
--   later row for the same employee supersedes it. Attendance register/report rows
--   resolve the latest row whose effective_from <= attendance date and fall back to
--   users.shift_id when no history exists, preserving old tenants exactly as-is.
-- ============================================================================

CREATE TABLE IF NOT EXISTS anvatrix.user_shift_assignments (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id        UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  shift_id       UUID NOT NULL REFERENCES anvatrix.shifts(id) ON DELETE RESTRICT,
  effective_from DATE NOT NULL,
  created_by     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, effective_from)
);

CREATE INDEX IF NOT EXISTS ix_user_shift_assignments_lookup
  ON anvatrix.user_shift_assignments (tenant_id, user_id, effective_from DESC);

CREATE INDEX IF NOT EXISTS ix_user_shift_assignments_shift
  ON anvatrix.user_shift_assignments (tenant_id, shift_id, effective_from DESC);
