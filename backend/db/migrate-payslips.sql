-- ============================================================================
-- Sprint 31-32 / HRMS Phase 3 (Payroll) — Day 1 — Payslips (generated PDF records)
-- ============================================================================
-- Owner-hand, idempotent. Vipin runs this BY HAND; the agent never executes DDL.
-- RUN ORDER IS LOAD-BEARING — MUST run AFTER migrate-payroll-runs.sql (payslips.run_line_id FKs
-- anvatrix.payroll_run_lines, created there):
--     1) node db/run-sql.js migrate-payroll-groups.sql
--     2) node db/run-sql.js migrate-payroll-group-assignment.sql
--     3) node db/run-sql.js migrate-payroll-runs.sql
--     4) node db/run-sql.js migrate-payslips.sql   (this file)
--     5) npm run migrate:rls   ← REQUIRED: payslips is a NEW tenant-scoped table holding salary-PII
--                                pointers (a private R2 key to a payslip PDF), appended to the
--                                db/rls.sql FOREACH array — OMITTING IT IS A SILENT CROSS-TENANT
--                                LEAK. If migrate:rls runs before it exists it aborts the RLS step.
--   Registered in db/migrate-all.js `beforeRls` (after migrate-payroll-runs.sql).
--
-- MODEL (hrms.md §2.6 / §5.4, Day 8):
--   • ONE row per generated payslip PDF. The PDF (pdfkit → R2, Day 8 services/payslipPdf.js) is
--     stored PRIVATE under tenant/<tenantId>/payslip/<userId>/<uuid>.pdf; pdf_r2_key is that key.
--   • run_line_id is the SOURCE line (the frozen numbers the PDF rendered from). ON DELETE SET NULL
--     so purging a run never deletes the payslip RECORD — the issued PDF is a document of record.
--   • user_id is ON DELETE CASCADE: a payslip belongs to an employee; removing the employee removes
--     their payslip pointers (the R2 object is reaped separately).
--   • UNIQUE(tenant_id, run_line_id) makes generation IDEMPOTENT — re-generating a run's payslips
--     REPLACES (upserts) the row for each line rather than duplicating (Day-8 generate is re-runnable).
-- No money columns here (the figures live on payroll_run_lines + its snapshot; this table only
-- records the artifact + where it lives).
-- ============================================================================

BEGIN;

-- ── Payslip (one row per generated PDF) ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.payslips (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id       UUID NOT NULL REFERENCES anvatrix.users(id)   ON DELETE CASCADE,
  -- Soft link to the frozen source line: SET NULL so purging a run never deletes the payslip record.
  run_line_id   UUID REFERENCES anvatrix.payroll_run_lines(id) ON DELETE SET NULL,
  period_month  TEXT,                                     -- e.g. '2026-06' (self-service month filter)
  pdf_r2_key    TEXT,                                     -- tenant/<tenantId>/payslip/<userId>/<uuid>.pdf (PRIVATE)
  published_at  TIMESTAMPTZ,                              -- when made visible to the employee
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- Idempotent re-generate: one payslip per source line per tenant (Day-8 generate upserts on this).
  UNIQUE (tenant_id, run_line_id)
);

-- Self-service + admin listing path (GET /v1/payslips, GET /v1/users/:id/payslips) by employee.
CREATE INDEX IF NOT EXISTS ix_payslips_user
  ON anvatrix.payslips (tenant_id, user_id);

COMMIT;
