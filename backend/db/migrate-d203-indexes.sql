-- ============================================================================
-- Day 203 — hot-query + FK-probe indexes (docs/DAY203-PLAN.md · docs/QUERY-PERF-D203.md).
-- 9 additive indexes, ZERO user-visible behavior changes. Three groups:
--
--   A. Customer SEARCH (D45-T2 ruling, additive half): the customers list runs a
--      4-way leading-wildcard ILIKE (routes/customers.js) where only `name` has a
--      trgm index — phone/email searches seq-scan the tenant's rows. Mirrors the
--      existing ix_cust_name_trgm shape: GIN (tenant_id, col gin_trgm_ops) — the
--      btree_gin extension (already installed) provides the tenant_id key.
--      The raw `email` ILIKE leg is deliberately NOT indexed or changed — any
--      consolidation there is a search-semantics product decision, not an audit's.
--
--   B. FK-PROBE coverage for customers' 6 uncovered children. Postgres enforces
--      ON DELETE CASCADE / SET NULL with internal probes shaped `WHERE <fk> = $1`
--      — NO tenant qual — so the cardinal tenant_id-first indexes CANNOT serve
--      them. The DPDP §12 erasure sweeper hard-deletes customers in production;
--      each delete probes all 6 children (found by db/audit-fk-indexes.js).
--      These lead with the FK column BY DESIGN — do not "fix" them to tenant-first.
--
--   C. The WhatsApp broadcast claim: claimOne() sweeps CROSS-tenant
--      (`status='queued' ORDER BY created_at, id FOR UPDATE SKIP LOCKED`); the
--      existing partial index leads with tenant_id and cannot serve the
--      tenant-less order. Partial on the tiny live queue — near-zero write tax.
--
-- ⚠️ Plain CREATE INDEX (NOT CONCURRENTLY — db/run-sql.js executes this file as a
--    single multi-statement query, an implicit transaction where CONCURRENTLY
--    errors 25001). A plain build BLOCKS WRITES on the table for its duration —
--    seconds at current row counts, but RUN OFF-HOURS anyway.
--
-- ROLLBACK (any one index misbehaves → one line, instant):
--   DROP INDEX IF EXISTS anvatrix.ix_cust_phone_trgm;
--   DROP INDEX IF EXISTS anvatrix.ix_cust_email_norm_trgm;
--   DROP INDEX IF EXISTS anvatrix.ix_csrc_customer_fk;
--   DROP INDEX IF EXISTS anvatrix.ix_tasks_customer_fk;
--   DROP INDEX IF EXISTS anvatrix.ix_wabr_customer_fk;
--   DROP INDEX IF EXISTS anvatrix.ix_call_logs_customer_fk;
--   DROP INDEX IF EXISTS anvatrix.ix_call_recordings_customer_fk;
--   DROP INDEX IF EXISTS anvatrix.ix_dpdp_requests_customer_fk;
--   DROP INDEX IF EXISTS anvatrix.ix_wa_broadcast_recipients_claim;
--
-- 🚩 OWNER runs (idempotent, additive, no RLS change):
--     cd backend && node db/run-sql.js migrate-d203-indexes.sql
--   Registered in db/migrate-all.js `afterRls`; verified by db/check-migrations.js.
-- ============================================================================

BEGIN;
SET LOCAL search_path = anvatrix, public;

-- A. customer search (per-tenant trgm, mirrors ix_cust_name_trgm)
CREATE INDEX IF NOT EXISTS ix_cust_phone_trgm
  ON anvatrix.customers USING GIN (tenant_id, phone_e164 gin_trgm_ops);
CREATE INDEX IF NOT EXISTS ix_cust_email_norm_trgm
  ON anvatrix.customers USING GIN (tenant_id, email_normalized gin_trgm_ops);

-- B. FK-probe coverage (erasure hard-delete path) — FK column LEADS, by design.
CREATE INDEX IF NOT EXISTS ix_csrc_customer_fk
  ON anvatrix.customer_sources (customer_id);            -- ON DELETE CASCADE
CREATE INDEX IF NOT EXISTS ix_tasks_customer_fk
  ON anvatrix.tasks (customer_id);                       -- ON DELETE CASCADE
CREATE INDEX IF NOT EXISTS ix_wabr_customer_fk
  ON anvatrix.wa_broadcast_recipients (customer_id);     -- ON DELETE CASCADE
CREATE INDEX IF NOT EXISTS ix_call_logs_customer_fk
  ON anvatrix.call_logs (customer_id);                   -- ON DELETE SET NULL
CREATE INDEX IF NOT EXISTS ix_call_recordings_customer_fk
  ON anvatrix.call_recordings (customer_id);             -- ON DELETE SET NULL
CREATE INDEX IF NOT EXISTS ix_dpdp_requests_customer_fk
  ON anvatrix.dpdp_requests (customer_id);               -- ON DELETE SET NULL

-- C. cross-tenant broadcast claim (deliberately NOT tenant-leading — sweep index,
--    same doctrine as ix_cust_sla_breach / the Day-122 dob/doa indexes)
CREATE INDEX IF NOT EXISTS ix_wa_broadcast_recipients_claim
  ON anvatrix.wa_broadcast_recipients (created_at, id)
  WHERE status = 'queued';

COMMIT;
