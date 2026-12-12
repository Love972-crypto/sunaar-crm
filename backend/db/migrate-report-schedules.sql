-- ════════════════════════════════════════════════════════════════════════════════
-- Day 177 — Scheduled email reports.
--
-- A tenant admin schedules a CRM report (funnel / agent-productivity / sla-breach / source-performance)
-- to be emailed to chosen IN-TENANT recipients on a daily / weekly / monthly cadence. The
-- reportScheduleSweeper (in-process, adminPool — mirrors reminderSweeper/slaSweeper) claims each DUE
-- active schedule, computes the report, emails it as a CSV attachment via mail.send() (attachments are
-- already supported — see sendInvoiceEmail), then advances next_run_at. NO new email infra.
--
-- Recipients are stored as in-tenant user ids (emails resolved at send time, so a changed email or a
-- deactivated user is handled live). format='csv' in V1 (server-side PDF is a follow-up).
--
-- OWNER RUN ORDER:
--   1) cd backend && node db/run-sql.js migrate-report-schedules.sql
--   2) npm run migrate:rls          (rls.sql now lists 'report_schedules' — applies tenant isolation)
--   3) restart the backend          (so the new sweeper starts)
-- This migration is ADDITIVE (a new table only) — no existing table is touched, safe to run live.
-- ════════════════════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS anvatrix.report_schedules (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  report_key         TEXT NOT NULL,                 -- funnel | agent_productivity | sla_breach | source_performance
  cadence            TEXT NOT NULL,                 -- daily | weekly | monthly
  recipient_user_ids UUID[] NOT NULL DEFAULT '{}',  -- in-tenant users; emails resolved at send time
  format             TEXT NOT NULL DEFAULT 'csv',   -- csv (V1)
  is_active          BOOLEAN NOT NULL DEFAULT TRUE,
  next_run_at        TIMESTAMPTZ NOT NULL,          -- when the sweeper should next send (UTC)
  last_run_at        TIMESTAMPTZ,
  last_status        TEXT,                          -- sent | error | no_recipients
  last_error         TEXT,                          -- short reason on the last failure (ops visibility)
  attempts           INTEGER NOT NULL DEFAULT 0,    -- consecutive failures since the last success (backoff/sideline)
  created_by         UUID,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Sweeper hot path: the oldest due, active schedule. Partial index keeps inactive rows out.
CREATE INDEX IF NOT EXISTS ix_report_schedules_due ON anvatrix.report_schedules (next_run_at) WHERE is_active;
-- Admin list per tenant (newest first).
CREATE INDEX IF NOT EXISTS ix_report_schedules_tenant ON anvatrix.report_schedules (tenant_id, created_at DESC);
