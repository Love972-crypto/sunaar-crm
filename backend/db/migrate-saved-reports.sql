-- ════════════════════════════════════════════════════════════════════════════════
-- Day 176 — Custom (saved) lead reports.
--
-- A saved definition over the leads/customers entity: chosen COLUMNS + FILTERS + an optional GROUP-BY,
-- re-runnable and exportable. The query is built from a SERVER-CONTROLLED column catalog with
-- parameterised values (src/services/customReportQuery.js) — the user only stores column KEYS + filter
-- VALUES, so a definition can never inject SQL. Admin-only, whole-tenant.
--
-- OWNER RUN ORDER:
--   1) cd backend && node db/run-sql.js migrate-saved-reports.sql
--   2) npm run migrate:rls        (rls.sql now lists 'saved_reports')
--   3) restart the backend
-- Additive (a new table only) — safe to run live.
-- ════════════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.saved_reports (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,
  entity      TEXT NOT NULL DEFAULT 'leads',       -- 'leads' (V1)
  columns     TEXT[] NOT NULL DEFAULT '{}',         -- column KEYS from the catalog (validated on run)
  filters     JSONB NOT NULL DEFAULT '[]'::jsonb,   -- [{ "column": key, "op": eq|in|gte|lte|contains, "value": ... }]
  group_by    TEXT,                                 -- a groupable column key (optional)
  created_by  UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_saved_reports_tenant ON anvatrix.saved_reports (tenant_id, created_at DESC);
