-- ============================================================================
-- Day 49 (T3) — employee CSV import support.
--   • users.import_run_id   — tag rows created by a bulk employee import (so an undo
--     can soft-deactivate exactly that batch; users use is_active=FALSE, never a hard
--     DELETE, so no FK cascades).
--   • import_runs.entity_type — discriminate 'customers' (lead import, the existing
--     default) from 'users' (employee import); the undo/list branches on it.
--
-- ADDITIVE + idempotent (ADD COLUMN IF NOT EXISTS). anvatrix.users + import_runs are both
-- RLS-enabled; a nullable column / a defaulted column needs no rls.sql change. OWNER-HAND:
--   cd backend && node db/run-sql.js migrate-users-import.sql
-- ============================================================================
ALTER TABLE anvatrix.users        ADD COLUMN IF NOT EXISTS import_run_id UUID;
ALTER TABLE anvatrix.import_runs  ADD COLUMN IF NOT EXISTS entity_type TEXT NOT NULL DEFAULT 'customers';

CREATE INDEX IF NOT EXISTS ix_users_import_run ON anvatrix.users (tenant_id, import_run_id)
  WHERE import_run_id IS NOT NULL;
