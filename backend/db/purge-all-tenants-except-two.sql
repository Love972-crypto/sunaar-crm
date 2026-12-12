-- ============================================================================
-- DANGER — KEEP-ONLY-TWO-TENANTS DATA PURGE  (one-time, IRREVERSIBLE)
-- ============================================================================
-- Permanently DELETES all tenant-scoped rows EXCEPT the two keep-tenants below,
-- then removes every other tenant from anvatrix.tenants. Tables are NOT dropped —
-- only the data inside them is deleted.
--
-- ⚠️⚠️  THIS CANNOT BE UNDONE.  Before you run it for real:
--   0. TAKE A BACKUP (Neon branch / PITR snapshot, or pg_dump). Do NOT skip this.
--   1. Stop the backend (no writes mid-purge).
--   2. Run the file ONCE as-is — it ends in ROLLBACK, so NOTHING changes; you only
--      see the per-tenant dry-run report + the "only 2 tenants remain" check.
--   3. When the numbers look right, change the final `ROLLBACK;` to `COMMIT;` and
--      run again to apply.
--
--   psql "$DATABASE_URL" -f backend/db/purge-all-tenants-except-two.sql
--
-- HOW IT WORKS
--   • It deletes non-keep rows from EVERY anvatrix table that has a `tenant_id`
--     column (discovered at runtime from information_schema — so it matches the
--     REAL live schema, not a guess), looping in passes so foreign-key ordering
--     resolves itself.
--   • Rows with tenant_id = NULL (platform/global rows, e.g. platform refresh
--     tokens) are PRESERVED.
--
-- WHAT IS PRESERVED (no tenant_id → shared app config / platform layer):
--   subscription_plans, industry_templates, messaging_rate_cards,
--   invoice_counters, platform_users, platform_audit_log, otp_verifications,
--   and any other table without a tenant_id column.
--   👉 If you ALSO want any of these wiped, say so — they are kept on purpose
--      (deleting plans/templates/rate-cards would break the app for the kept
--      tenants too).
-- ============================================================================

\set ON_ERROR_STOP on

BEGIN;

-- ── The two tenants to KEEP (single source of truth) ─────────────────────────
CREATE TEMP TABLE _keep (id uuid) ON COMMIT DROP;
INSERT INTO _keep (id) VALUES
  ('b32a675f-847c-406a-a855-e5f8f5e6a241'),
  ('de5cec38-4e4a-4c62-8664-d6d86f596752');

-- ── DRY-RUN REPORT #1: what exists now, per tenant (KEEP = the two above) ─────
SELECT t.id,
       t.slug,
       t.name,
       (k.id IS NOT NULL)                                                          AS keep,
       (SELECT count(*) FROM anvatrix.users     u WHERE u.tenant_id     = t.id)    AS users,
       (SELECT count(*) FROM anvatrix.customers c WHERE c.tenant_id     = t.id)    AS customers,
       (SELECT count(*) FROM anvatrix.call_logs l WHERE l.tenant_id     = t.id)    AS call_logs
  FROM anvatrix.tenants t
  LEFT JOIN _keep k ON k.id = t.id
 ORDER BY keep DESC, t.slug;

-- ── THE PURGE ────────────────────────────────────────────────────────────────
DO $$
DECLARE
  keep uuid[] := ARRAY(SELECT id FROM _keep);
  t    text;
  pass int := 0;
  deleted_total bigint;
  n    bigint;
BEGIN
  -- Guard: BOTH keep-tenants must exist. A typo'd / missing id here would mean the
  -- purge wipes everything — so refuse to run unless both are present.
  IF (SELECT count(*) FROM anvatrix.tenants WHERE id = ANY(keep)) <> (SELECT count(*) FROM _keep) THEN
    RAISE EXCEPTION 'Aborting: one or both keep-tenants are not present in anvatrix.tenants';
  END IF;

  -- Delete non-keep rows from every anvatrix table that has a tenant_id column.
  -- Repeat in passes: a delete blocked by a not-yet-deleted child (FK) this pass
  -- succeeds on a later pass once that child is gone.
  LOOP
    pass := pass + 1;
    deleted_total := 0;
    FOR t IN
      SELECT c.table_name
        FROM information_schema.columns c
        JOIN information_schema.tables tb
          ON tb.table_schema = c.table_schema
         AND tb.table_name   = c.table_name
       WHERE c.table_schema = 'anvatrix'
         AND c.column_name  = 'tenant_id'
         AND tb.table_type  = 'BASE TABLE'
    LOOP
      BEGIN
        EXECUTE format(
          'DELETE FROM anvatrix.%I WHERE tenant_id IS NOT NULL AND tenant_id <> ALL($1)', t
        ) USING keep;
        GET DIAGNOSTICS n = ROW_COUNT;
        deleted_total := deleted_total + n;
      EXCEPTION WHEN foreign_key_violation THEN
        NULL; -- a child elsewhere still references these rows; clear it next pass
      END;
    END LOOP;
    EXIT WHEN deleted_total = 0;
    IF pass > 50 THEN
      RAISE EXCEPTION 'Aborting: could not resolve FK ordering after % passes (data left intact)', pass;
    END IF;
  END LOOP;

  -- Finally drop the other tenants themselves (their child rows are gone now).
  DELETE FROM anvatrix.tenants WHERE id <> ALL(keep);

  RAISE NOTICE 'Purge complete in % pass(es). Remaining tenants: %',
    pass, (SELECT count(*) FROM anvatrix.tenants);
END $$;

-- ── DRY-RUN REPORT #2: tenants left AFTER the purge (must be exactly the two) ──
SELECT id, slug, name FROM anvatrix.tenants ORDER BY slug;

-- ── APPLY OR ABORT ───────────────────────────────────────────────────────────
-- Default is ROLLBACK so the first run is a safe no-op dry run (the reports +
-- NOTICE print, but NOTHING is persisted). After reviewing, change to COMMIT;
-- and re-run to apply for real.
ROLLBACK;
-- COMMIT;
