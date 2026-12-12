-- ============================================================================
-- Day 141 — DPDP Data Subject Request (DSR) register (Sprint 29 · W29 · §DPDP rights).
-- A tenant-scoped intake/management register for the DPDP rights a data principal
-- (a customer/lead) can exercise against the tenant (the Data Fiduciary):
--   • access      — "give me a copy of my data"
--   • correction  — "fix/erase-from-correction my data"
--   • erasure     — "delete my data" (§DPDP right to erasure)
--
-- This CRM has NO customer-facing login (customers are leads stored by tenants), so
-- a DSR is RECORDED by the fiduciary's staff (or transcribed from an email/letter the
-- principal sent) — the auditable register the DPDP Act requires the fiduciary to keep.
-- An 'erasure' row APPROVED here (status='in_progress' by an admin) is the work-list the
-- Day-147 right-to-erasure sweeper drains: it hard-deletes the linked customer_id and
-- audit-logs the deletion, then flips the row to 'completed'.
--
-- 🚩 OWNER runs (additive / idempotent — safe to re-run):
--     node db/run-sql.js migrate-dpdp-requests.sql
--     npm run migrate:rls   ← REQUIRED: dpdp_requests is a NEW tenant-scoped table
--                             appended to the db/rls.sql FOREACH array (OMISSION = a
--                             SILENT cross-tenant leak of one tenant's DSR register).
--   Registered in db/migrate-all.js `beforeRls`, AFTER migrate-automation-runs.sql.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS anvatrix.dpdp_requests (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  -- The matched data principal, when the request maps to a stored customer row. ON DELETE
  -- SET NULL (not CASCADE): a completed erasure deletes the customer but the DSR row must
  -- SURVIVE as the audit trail that the erasure happened (DPDP accountability).
  customer_id     UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  request_type    TEXT NOT NULL CHECK (request_type IN ('access','correction','erasure')),
  -- Who filed it (free text — the principal may not be a stored customer yet / at all).
  subject_name    TEXT,
  subject_email   TEXT,
  subject_phone   TEXT,
  details         TEXT,                                    -- what the principal asked for
  status          TEXT NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending','in_progress','completed','rejected')),
  requested_by    UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,  -- staff who logged it
  resolved_by     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,  -- staff who closed it
  resolved_at     TIMESTAMPTZ,
  resolution_note TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Per-tenant admin list (newest first).
CREATE INDEX IF NOT EXISTS ix_dpdp_requests_tenant_created
  ON anvatrix.dpdp_requests (tenant_id, created_at DESC);

-- The Day-147 erasure sweeper's claim predicate: approved erasure rows with a customer to
-- delete. Partial index keeps the cross-tenant scan tight (only actionable rows).
CREATE INDEX IF NOT EXISTS ix_dpdp_requests_erasure_due
  ON anvatrix.dpdp_requests (tenant_id, created_at)
  WHERE request_type = 'erasure' AND status = 'in_progress' AND customer_id IS NOT NULL;

COMMIT;
