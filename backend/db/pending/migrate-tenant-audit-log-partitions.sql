-- Tenant audit log: a 400-day window, delivered as MONTHLY RANGE PARTITIONS (owner decision, 7-Sep-2026).
--
-- WHY THIS EXISTS. D-344 gave the tenant audit trail its own storage and deliberately chose no
-- retention window ("pehle table theek karo, phir number"). The owner has now fixed the number:
-- KEEP 400 DAYS - thirteen months, a full year plus one, so a year-on-year comparison always has
-- both sides. This is the other half of D-344: the window, and the machinery that enforces it.
--
-- WHAT 400 ACTUALLY DELIVERS - SAID OUT LOUD RATHER THAN LEFT TO BE DISCOVERED. Retention is
-- enforced by DROPPING whole monthly partitions, and a partition may only be dropped once its
-- ENTIRE range is older than the cutoff. So the delivered window is 400 to 431 DAYS, not exactly
-- 400: the oldest kept month is only retired at the end of the month in which it ages out. That is
-- the deliberate trade for a DROP (a catalogue operation, near-free at any size) over a DELETE sweep
-- (a growing scan plus heap bloat on the one table that must never be slow to write). If exactly-400
-- is ever required it needs a tail DELETE or finer partitions, and that is a NEW decision - D-344
-- set the precedent of writing down what a migration refuses to promise.
--
-- WHY A SEQUENCE AND NOT JUST "CREATE THE PARTITIONS". Postgres will not let you define a range
-- partition that overlaps rows already sitting in the DEFAULT partition: "The default partition
-- can't contain any rows that would need to be moved to the new partition, and will be scanned to
-- verify that none are present." tenant_audit_log is DEFAULT-only today and its default holds every
-- row, so the Jun/Jul/Aug/Sep partitions cannot be created until those rows are out of it. The
-- lighter escapes do not exist here: ALTER TABLE ... SPLIT PARTITION / MERGE PARTITIONS were
-- reverted before PG 17 and are absent from this server (18.6 - probed live, both are syntax
-- errors), and DETACH ... CONCURRENTLY is forbidden while the table has a default partition AND
-- cannot run in a transaction block, which db/migration-executor.js always creates by sending the
-- whole file as one simple-query message. So: DETACH the populated default, create the ranges
-- against an empty parent, let the parent ROUTE the rows back, empty the default, RE-ATTACH it.
-- All inside one transaction - which is also why this file has no half-applied state of its own.
--
-- THE DEFAULT PARTITION IS NOT TIDINESS, IT IS WHAT KEEPS WRITES ALIVE. The trail is filled by
-- trg_domain_events_audit_capture, an AFTER INSERT trigger on domain_events. If a row's occurred_at
-- matches no partition and there is no default, the INSERT raises "no partition of relation found
-- for row" INSIDE that trigger - which aborts the PRODUCER's transaction, i.e. an ordinary business
-- write, not just the audit screen. So the default is re-attached before COMMIT, always, and the
-- retention sweeper is forbidden from ever dropping it.
--
-- RE-RUNNABLE, AND CONVERGENT FROM A HALF-APPLIED STATE. Steady state (default attached and empty)
-- takes the cheap path: no detach at all, just create whatever months are missing. Default attached
-- WITH rows (today, and again if the horizon is ever exhausted): the full dance. Default already
-- detached (only reachable by a hand-run partial): the move + re-attach half. Existence is keyed on
-- the PARSED partition BOUND, never on the name - `CREATE TABLE IF NOT EXISTS x PARTITION OF ...`
-- silently skips when ANY relation named x exists, including one attached with different bounds,
-- and that divergence would never be seen. A same-named non-partition raises a directive instead.
--
-- beforeRls, AND THAT IS THE WHOLE REASON THE PARTITIONS ARE SAFE. rls.sql runs BETWEEN beforeRls
-- and afterRls (db/migrate-all.js buildMigrationPlan), and RLS is NOT inherited by partitions while
-- ALTER DEFAULT PRIVILEGES hands each new one arwd to anvatrix_app automatically - a partition with
-- privileges and no tenant_iso policy returns EVERY tenant's audit rows to a query that names it
-- directly. Registered in afterRls, the ~20 partitions created below would sit unprotected until
-- someone next ran migrate:rls. Registered in beforeRls, rls.sql's catalogue-driven pass covers
-- every one of them in the same `npm run migrate:all`. This file ALSO calls
-- anvatrix.apply_partition_rls() itself whenever that function already exists, so an established
-- database is protected the instant each partition is created; on the very first migrate:all of a
-- brand-new database the function does not exist yet and a NOTICE says so - at that moment nothing
-- in the schema has RLS (rls.sql has never run) and nothing is serving traffic, so there is no
-- window to lose. AFTER migrate-tenant-audit-log.sql: this converts the table that one creates.
--
-- LOCKS. Every step here takes ACCESS EXCLUSIVE on tenant_audit_log and holds it to COMMIT, so from
-- the first statement until COMMIT every read of the audit screen AND every business write that
-- emits a domain event blocks. At 137 rows that is tens of milliseconds. `SET LOCAL lock_timeout`
-- below is the guard that matters: the app pool is max 10 with statement_timeout 0 (src/config.js
-- dbBase max, and statementTimeoutMs default 0), so an ACCESS EXCLUSIVE lock queued behind a running
-- audit CSV export would exhaust the pool and 500 the whole API, not just /v1/audit-log. Failing
-- fast with 55P03 and re-running beats holding that queue. migration-executor.js retries only 40001
-- and 40P01, so a lock timeout stops the run loudly and the operator re-runs it.
--
-- AT SCALE. Only the row move is O(n); DETACH, CREATE, ATTACH and DROP are catalogue operations. At
-- 137 rows the whole thing fits comfortably in one transaction. If this table ever reaches millions
-- of rows before the conversion runs, the INSERT..SELECT must be lifted OUT of this transaction
-- (the default stays detached across several batches) - the sequence is otherwise unchanged. Today's
-- measured rate is 2.11 events/day, so the cheapest moment to convert is now.

BEGIN;
SET LOCAL search_path = anvatrix, public;
-- LOAD-BEARING, and non-obvious. A timestamptz partition bound is parsed in the SESSION TimeZone:
-- verified on this server, '2026-06-01' is 2026-06-01T00:00Z under GMT and 2026-05-31T18:30Z under
-- Asia/Kolkata. A sweeper running under a different TimeZone than this migration would create bounds
-- offset by 5h30m - an overlap error at best, a silent gap that routes rows to the default at worst.
-- Pinned here AND on every function below, so neither end can drift.
SET LOCAL TimeZone = 'UTC';
SET LOCAL lock_timeout = '5s';

-- ── Bound parsing: never guess a partition's range from its NAME ───────────────────────────────
-- Returns the parsed [lo, hi) of a RANGE partition, or (NULL, NULL) for anything it cannot read -
-- DEFAULT, MINVALUE/MAXVALUE, a list/hash bound, or a shape a future PostgreSQL prints differently.
-- NULL is the safe answer because every caller treats "unknown bound" as "never expired".
-- split_part on the quote character is used deliberately instead of a regular expression: this
-- codebase has shipped dead checks whose backslashes were eaten by a template literal, so the house
-- rule is to write guards with no backslash in them at all. Splitting
--   FOR VALUES FROM ('2026-06-01 00:00:00+00') TO ('2026-07-01 00:00:00+00')
-- on a single quote puts the lower bound in field 2 and the upper bound in field 4.
--
-- THE SHAPE GUARD IS A QUOTE COUNT, and that is not decoration. An earlier draft matched
-- LIKE 'FOR VALUES FROM (''%'') TO (''%'')%' and claimed in this very comment that it would survive
-- a future release rendering each literal with an explicit ::timestamp with time zone cast. Run
-- against the live server, it did not: the cast form was REJECTED. Counting quotes accepts both
-- renderings and still rejects everything whose field 2 and field 4 would not be the two bounds:
-- DEFAULT (no quotes), FROM (MINVALUE) TO ('...') and FROM ('...') TO (MAXVALUE) (two), a
-- multi-column range key (eight), and any FOR VALUES IN / WITH bound (prefix mismatch). The cast in
-- the EXCEPTION block below is the last line of defence for anything that slips through: it answers
-- NULL, and every caller reads NULL as "never expired".
CREATE OR REPLACE FUNCTION anvatrix.partition_range_bounds(
  part_oid regclass,
  OUT lo TIMESTAMPTZ,
  OUT hi TIMESTAMPTZ)
LANGUAGE plpgsql
STABLE
SET search_path = anvatrix, pg_catalog, pg_temp
-- A timestamptz bound literal always carries its offset, so this is belt to the braces - but the
-- whole family pins UTC, and one function that does not is the one a later edit forgets about.
SET TimeZone = 'UTC'
AS $fn$
DECLARE
  b TEXT;
BEGIN
  lo := NULL;
  hi := NULL;
  SELECT pg_get_expr(c.relpartbound, c.oid) INTO b FROM pg_class c WHERE c.oid = part_oid;
  IF b IS NULL
     OR b NOT LIKE 'FOR VALUES FROM (%'
     OR (length(b) - length(replace(b, '''', ''))) <> 4 THEN
    RETURN;
  END IF;
  BEGIN
    lo := split_part(b, '''', 2)::TIMESTAMPTZ;
    hi := split_part(b, '''', 4)::TIMESTAMPTZ;
  EXCEPTION WHEN others THEN
    lo := NULL;
    hi := NULL;
  END;
END;
$fn$;

REVOKE ALL ON FUNCTION anvatrix.partition_range_bounds(regclass) FROM PUBLIC;

COMMENT ON FUNCTION anvatrix.partition_range_bounds(regclass) IS
  'Parsed [lo, hi) of a RANGE partition, or (NULL, NULL) when the bound cannot be read (DEFAULT, MINVALUE/MAXVALUE, an unexpected shape). Callers MUST treat NULL as "never expired" (D-357).';

-- ── The span this table must cover ─────────────────────────────────────────────────────────────
-- ONE definition of "which months must exist", shared by the conversion below and by the runtime
-- maintenance the sweeper drives, so the two can never disagree about the horizon or the floor.
--
--   hi = this month + ahead_months. A spare empty partition costs nothing; running out is expensive
--        to undo, because once rows for month M land in the default, CREATE PARTITION for M starts
--        failing and only the full move dance fixes it.
--   lo = the month of the retention cutoff, pushed EARLIER if data older than that still exists.
--        The floor stops a re-run from resurrecting months the sweeper deliberately dropped; the
--        push stops the conversion from having nowhere to route a genuinely old row, which would
--        raise "no partition of relation found for row" with the default detached. Covering an
--        over-age month is harmless - the sweeper drops it on its next tick.
CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_partition_span(
  keep_days INT DEFAULT 400,
  ahead_months INT DEFAULT 6,
  OUT lo TIMESTAMPTZ,
  OUT hi TIMESTAMPTZ)
LANGUAGE plpgsql
STABLE
SET search_path = anvatrix, pg_catalog, pg_temp
SET TimeZone = 'UTC'
AS $fn$
DECLARE
  keep   INT := greatest(COALESCE(keep_days, 400), 400);
  ahead  INT := least(greatest(COALESCE(ahead_months, 6), 3), 12);
  oldest TIMESTAMPTZ;
  d_min  TIMESTAMPTZ;
BEGIN
  SELECT min(occurred_at) INTO oldest FROM anvatrix.tenant_audit_log;
  -- Read the default even when it is DETACHED (mid-conversion, or after a hand-run partial), or the
  -- span could exclude rows that would then have nowhere to go.
  IF to_regclass('anvatrix.tenant_audit_log_default') IS NOT NULL THEN
    EXECUTE 'SELECT min(occurred_at) FROM anvatrix.tenant_audit_log_default' INTO d_min;
    oldest := least(oldest, d_min);
  END IF;
  lo := least(
          date_trunc('month', COALESCE(oldest, now())),
          date_trunc('month', now() - make_interval(days => keep)));
  hi := date_trunc('month', now()) + make_interval(months => ahead);
END;
$fn$;

REVOKE ALL ON FUNCTION anvatrix.tenant_audit_log_partition_span(INT, INT) FROM PUBLIC;

COMMENT ON FUNCTION anvatrix.tenant_audit_log_partition_span(INT, INT) IS
  'The months tenant_audit_log must cover: from the retention-cutoff month (or earlier, if older data still exists) through this month plus ahead_months. Shared by migrate-tenant-audit-log-partitions.sql and tenant_audit_log_ensure_partitions() so the horizon has one definition (D-357).';

-- ── Create every missing month in a span ───────────────────────────────────────────────────────
-- Takes explicit bounds, so it is the OWNER's entry point only: EXECUTE is revoked from PUBLIC and
-- no runtime role is granted it. Runtime maintenance goes through
-- tenant_audit_log_ensure_partitions(), which computes its own bounds and cannot be pointed
-- anywhere.
CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_ensure_range(lo TIMESTAMPTZ, hi TIMESTAMPTZ)
RETURNS TEXT[]
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = anvatrix, pg_catalog, pg_temp
SET TimeZone = 'UTC'
SET lock_timeout = '5s'
AS $fn$
DECLARE
  m       TIMESTAMPTZ;
  part    TEXT;
  made    TEXT[] := ARRAY[]::TEXT[];
  created BOOLEAN;
  p_oid   regclass;
  has_rls BOOLEAN;
BEGIN
  IF lo IS NULL OR hi IS NULL OR lo > hi THEN
    RAISE EXCEPTION 'tenant_audit_log_ensure_range: bad span [%, %]', lo, hi;
  END IF;
  m := date_trunc('month', lo);
  WHILE m <= hi LOOP
    part := 'tenant_audit_log_' || to_char(m, 'YYYY_MM');
    created := FALSE;
    -- Keyed on the PARSED BOUND, never on the name.
    IF NOT EXISTS (
      SELECT 1
        FROM pg_inherits i
        JOIN pg_class c ON c.oid = i.inhrelid
        CROSS JOIN LATERAL anvatrix.partition_range_bounds(c.oid) AS b
       WHERE i.inhparent = 'anvatrix.tenant_audit_log'::regclass
         AND b.lo = m
         AND b.hi = m + interval '1 month'
    ) THEN
      IF to_regclass('anvatrix.' || quote_ident(part)) IS NOT NULL THEN
        RAISE EXCEPTION
          'anvatrix.% already exists but is not the % partition of tenant_audit_log - resolve it by hand before re-running',
          part, to_char(m, 'YYYY-MM');
      END IF;
      EXECUTE format(
        'CREATE TABLE anvatrix.%I PARTITION OF anvatrix.tenant_audit_log FOR VALUES FROM (%L) TO (%L)',
        part, m, m + interval '1 month');
      made := made || part;
      created := TRUE;
    END IF;

    -- RLS is the one thing a partition does NOT inherit, while SELECT/INSERT/UPDATE/DELETE arrive on
    -- their own through ALTER DEFAULT PRIVILEGES. Apply it on creation, and REPAIR any partition
    -- found without a tenant policy - so this converges rather than only ever being correct once.
    p_oid := to_regclass('anvatrix.' || quote_ident(part));
    has_rls := EXISTS (
      SELECT 1 FROM pg_class c
       WHERE c.oid = p_oid AND c.relrowsecurity AND c.relforcerowsecurity
         AND EXISTS (SELECT 1 FROM pg_policy pol
                       JOIN pg_roles r ON r.oid = ANY (pol.polroles)
                      WHERE pol.polrelid = c.oid AND r.rolname = 'anvatrix_app'));
    IF NOT has_rls THEN
      IF to_regprocedure('anvatrix.apply_partition_rls(regclass)') IS NOT NULL THEN
        PERFORM anvatrix.apply_partition_rls(p_oid);
      ELSIF created THEN
        RAISE NOTICE
          'anvatrix.% created WITHOUT policies: anvatrix.apply_partition_rls() does not exist yet. Under `npm run migrate:all` rls.sql runs next and covers it. If you ran this file on its own, run `npm run migrate:rls` now.',
          part;
      END IF;
    END IF;

    m := m + interval '1 month';
  END LOOP;
  RETURN made;
END;
$fn$;

REVOKE ALL ON FUNCTION anvatrix.tenant_audit_log_ensure_range(TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC;

COMMENT ON FUNCTION anvatrix.tenant_audit_log_ensure_range(TIMESTAMPTZ, TIMESTAMPTZ) IS
  'Creates every missing monthly partition in [lo, hi] and applies anvatrix.apply_partition_rls() to each. OWNER ONLY - it takes explicit bounds. Runtime maintenance goes through tenant_audit_log_ensure_partitions(), which takes none (D-357).';

-- ── Runtime entry point 1 of 2: keep the horizon stocked ───────────────────────────────────────
-- Granted to anvatrix_platform_app because neither runtime role can do DDL of its own (verified:
-- has_schema_privilege(..., 'anvatrix', 'CREATE') is FALSE for both, and the long-running server
-- never opens the owner pool - src/config.js dbOwner is "DDL + bootstrap ONLY ... only CLI scripts").
-- SECURITY DEFINER is therefore the only way an in-process sweeper can maintain the horizon at all.
-- What keeps that safe: it accepts NO relation name, it computes its own span, it clamps its own
-- arguments, and CREATE is not a destructive verb. The destructive half is a SEPARATE function with
-- a separate flag.
--
-- REFUSES to create a partition when apply_partition_rls() is missing. At runtime, unlike during the
-- first migrate:all, an unprotected partition is a live cross-tenant read path: default privileges
-- make it immediately SELECTable by anvatrix_app while it carries no tenant_iso policy. Loud
-- refusal is the correct outcome; a silently unprotected partition is not.
CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_ensure_partitions(
  keep_days INT DEFAULT 400,
  ahead_months INT DEFAULT 6)
RETURNS TEXT[]
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = anvatrix, pg_catalog, pg_temp
SET TimeZone = 'UTC'
SET lock_timeout = '5s'
AS $fn$
DECLARE
  -- Floored here as well as inside partition_span(). Every function in this file that accepts
  -- keep_days floors it, so no single edit can quietly shorten the window through one of them.
  keep INT := greatest(COALESCE(keep_days, 400), 400);
  span RECORD;
BEGIN
  -- Two instances racing CREATE TABLE gives one of them an error, not a no-op. Key 4457/1 is the
  -- horizon lock; 4457/2 below is the drop lock. Session-independent, transaction-scoped, released
  -- automatically. try_ rather than a blocking wait: whoever lost simply comes back next tick.
  IF NOT pg_try_advisory_xact_lock(4457, 1) THEN
    RETURN ARRAY[]::TEXT[];
  END IF;
  IF to_regprocedure('anvatrix.apply_partition_rls(regclass)') IS NULL THEN
    RAISE EXCEPTION
      'anvatrix.apply_partition_rls() is missing - run `npm run migrate:rls`. Refusing to create an audit partition that anvatrix_app could read across tenants.';
  END IF;
  SELECT * INTO span FROM anvatrix.tenant_audit_log_partition_span(keep, ahead_months);

  -- FLOOR THE START AT THE RETENTION CUTOFF. partition_span() reaches back to the oldest surviving
  -- row because the CONVERSION must have somewhere to route every existing row, however old. At
  -- runtime that reach is not just useless but actively harmful: a month already outside the window
  -- will never receive a row (every insert carries now()), and creating it hands the next retention
  -- run something to drop again. With the per-run cap of 3 there is almost always an older backlog
  -- to anchor on, so the two halves would chase each other indefinitely — create, drop, create.
  --
  -- greatest(), not least(): the floor may only move the start FORWARD. If the span already begins
  -- inside the window (the ordinary steady state) this changes nothing.
  RETURN anvatrix.tenant_audit_log_ensure_range(
    greatest(span.lo, date_trunc('month', now() - make_interval(days => keep))),
    span.hi);
END;
$fn$;

REVOKE ALL ON FUNCTION anvatrix.tenant_audit_log_ensure_partitions(INT, INT) FROM PUBLIC;

COMMENT ON FUNCTION anvatrix.tenant_audit_log_ensure_partitions(INT, INT) IS
  'Runtime partition maintenance for tenant_audit_log: ensures every month from the RETENTION CUTOFF through this month + ahead_months exists, each with its RLS policies. The start is floored at the cutoff so it can never re-create a month retention has already dropped - partition_span() reaches further back only so the one-time conversion can route old rows (D-361). Takes NO relation name. Granted to anvatrix_platform_app.';

-- ── Which partitions are entirely outside the window ───────────────────────────────────────────
-- READ-ONLY, and the SINGLE definition of "expired", used by the dry-run logging in
-- src/jobs/tenantAuditRetentionSweeper.js AND by the drop below, so the thing that reports and the
-- thing that deletes can never disagree. Three independent reasons a partition is never returned:
--   • its bound is DEFAULT - the default is what keeps the capture trigger alive;
--   • its bound could not be parsed - unknown is treated as in-window;
--   • its range END is not already past the cutoff - the range end, not the start, because a
--     partition whose range merely BEGINS before the cutoff still holds in-window rows.
-- keep_days is floored at 400 here as well as in config, so no caller can shorten the window.
CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_expired_partitions(keep_days INT DEFAULT 400)
RETURNS TABLE (part TEXT, range_end TIMESTAMPTZ)
LANGUAGE plpgsql
STABLE
SET search_path = anvatrix, pg_catalog, pg_temp
SET TimeZone = 'UTC'
AS $fn$
DECLARE
  keep   INT := greatest(COALESCE(keep_days, 400), 400);
  cutoff TIMESTAMPTZ := now() - make_interval(days => keep);
  r      RECORD;
  b      RECORD;
BEGIN
  -- ORDERED OLDEST-FIRST, and that is load-bearing rather than tidy. drop_expired() stops at its
  -- budget, so an unordered list lets a capped run drop an arbitrary subset and leave a HOLE in the
  -- middle of the range. That month would then route to the DEFAULT partition forever, where a
  -- DROP-based retention can never reach it. A contiguous prefix cannot do that at any budget.
  --
  -- The join is LEFT LATERAL so an unparseable bound still reaches the CONTINUE guards below
  -- rather than being filtered out silently here; NULLS LAST keeps it last in line either way.
  FOR r IN
    SELECT c.oid AS part_oid, c.relname
      FROM pg_inherits i
      JOIN pg_class c ON c.oid = i.inhrelid
      LEFT JOIN LATERAL anvatrix.partition_range_bounds(c.oid) ord ON true
     WHERE i.inhparent = 'anvatrix.tenant_audit_log'::regclass
       AND pg_get_expr(c.relpartbound, c.oid) IS DISTINCT FROM 'DEFAULT'
     ORDER BY ord.hi NULLS LAST
  LOOP
    SELECT * INTO b FROM anvatrix.partition_range_bounds(r.part_oid);
    CONTINUE WHEN b.hi IS NULL;
    CONTINUE WHEN b.hi > cutoff;
    part := r.relname;
    range_end := b.hi;
    RETURN NEXT;
  END LOOP;
END;
$fn$;

REVOKE ALL ON FUNCTION anvatrix.tenant_audit_log_expired_partitions(INT) FROM PUBLIC;

COMMENT ON FUNCTION anvatrix.tenant_audit_log_expired_partitions(INT) IS
  'Monthly partitions of tenant_audit_log whose ENTIRE range is older than now() - keep_days (floored at 400), OLDEST FIRST. The ORDER is part of the contract, not a convenience: drop_expired() stops at its budget, so an unordered list lets a capped run take an arbitrary subset and leave a gap that routes that month to the default forever (D-361). Never the DEFAULT partition and never an unparseable bound. Single definition shared by the sweeper report, the owner command and tenant_audit_log_drop_expired().';

-- ── Runtime entry point 2 of 2: the destructive half ───────────────────────────────────────────
-- This is a deletion primitive on the audit trail, so it is written to be un-aimable:
--   • it takes NO relation name - the caller cannot choose the victim;
--   • it computes the cutoff internally from a keep_days it floors at 400, the same way
--     callLogRetentionSweeper clamps its window to [30, 3650], so a typo cannot shorten retention;
--   • it drops at most max_drops partitions per call, clamped to [1, 12];
--   • before each DROP it re-reads the partition and refuses if it holds ANY row at or after the
--     cutoff. The bound arithmetic already proves that impossible; the row check is what makes
--     "never touches a partition that could hold an in-window row" a measurement rather than an
--     argument, on the one table where being wrong is unrecoverable.
-- DROP TABLE takes ACCESS EXCLUSIVE on the parent, which collides with all three read sites in
-- src/routes/auditLog.js (list, count+offset, CSV export). The function-level lock_timeout means it
-- gives up in 3s and retries next tick rather than queueing in front of a running export.
CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_drop_expired(
  keep_days INT DEFAULT 400,
  max_drops INT DEFAULT 3)
RETURNS TABLE (part TEXT, dropped_rows BIGINT)
LANGUAGE plpgsql
-- SECURITY INVOKER (the default), deliberately. SECURITY DEFINER exists so a NON-owner can do
-- owner work; after the owner's split of 7-Sep-2026 only the owner runs this, and the owner
-- already owns these tables. Dropping the mode removes the primitive rather than mitigating it:
-- there is now no role in the system that can drop an audit partition without being the owner.
-- The MAINTENANCE half stays SECURITY DEFINER, because creating a partition ahead of time is
-- not destructive and the job genuinely needs it.
SET search_path = anvatrix, pg_catalog, pg_temp
SET TimeZone = 'UTC'
SET lock_timeout = '3s'
AS $fn$
DECLARE
  keep    INT := greatest(COALESCE(keep_days, 400), 400);
  budget  INT := least(greatest(COALESCE(max_drops, 3), 1), 12);
  -- ITS OWN cutoff, from ITS OWN now(), and that is deliberate rather than an oversight.
  -- The caller (the owner command) lists candidates first, so there are two now() calls and the
  -- sets can differ by one month at the instant the cutoff crosses a boundary. Passing a cutoff
  -- in would remove that gap and cost far more than it saves: a caller-supplied timestamp is a
  -- caller-CHOSEN one, which is exactly the "aimable" primitive this function is written not to
  -- be. Numbers only, floored, computed inside.
  --
  -- The divergence is safe in both directions. A month that became expired between the two calls
  -- is still entirely outside the window and is still taken oldest-first, so no gap opens; a month
  -- that did not is simply not dropped this run. The owner command prints what was ACTUALLY
  -- dropped, by name, and says so when that differs from what it listed.
  cutoff  TIMESTAMPTZ := now() - make_interval(days => keep);
  r       RECORD;
  n_total BIGINT;
  n_stray BIGINT;
  n_done  INT := 0;
BEGIN
  IF NOT pg_try_advisory_xact_lock(4457, 2) THEN
    RETURN;
  END IF;
  -- Aliased to p_name / p_end on purpose. `part` is an OUT parameter of THIS function, and a loop
  -- over a query that also has a column called `part` is exactly the shape that makes plpgsql's
  -- variable/column resolution worth not relying on.
  FOR r IN SELECT e.part AS p_name, e.range_end AS p_end
             FROM anvatrix.tenant_audit_log_expired_partitions(keep) AS e LOOP
    EXIT WHEN n_done >= budget;
    -- Belt to the braces in expired_partitions: the default is never dropped, whatever its bound
    -- expression comes back as.
    CONTINUE WHEN r.p_name = 'tenant_audit_log_default';
    -- One scan, two numbers: the exact row count that is about to be destroyed (returned to the
    -- caller so the deletion leaves a named, counted record in the log), and whether ANY of them is
    -- inside the window. The bound arithmetic already makes the second impossible - which is exactly
    -- why it is worth measuring rather than asserting, on a table where being wrong is unrecoverable.
    EXECUTE format(
      'SELECT count(*), count(*) FILTER (WHERE occurred_at >= $1) FROM anvatrix.%I', r.p_name)
      INTO n_total, n_stray USING cutoff;
    IF n_stray > 0 THEN
      RAISE WARNING
        'tenant_audit_log_drop_expired: % holds % row(s) inside the %-day window - NOT dropped',
        r.p_name, n_stray, keep;
      CONTINUE;
    END IF;
    -- Third and last refusal: a range end that is not already past the cutoff never reaches DROP,
    -- whatever the selector said.
    CONTINUE WHEN r.p_end IS NULL OR r.p_end > cutoff;
    EXECUTE format('DROP TABLE anvatrix.%I', r.p_name);
    n_done := n_done + 1;
    part := r.p_name;
    dropped_rows := n_total;
    RETURN NEXT;
  END LOOP;
END;
$fn$;

REVOKE ALL ON FUNCTION anvatrix.tenant_audit_log_drop_expired(INT, INT) FROM PUBLIC;

COMMENT ON FUNCTION anvatrix.tenant_audit_log_drop_expired(INT, INT) IS
  'DROPs monthly partitions of tenant_audit_log whose entire range is older than now() - keep_days (floored at 400), at most max_drops per call, never the DEFAULT, and never one that still holds an in-window row. Takes no relation name. OWNER ONLY: SECURITY INVOKER and granted to no role — run it with npm run audit:drop-expired. The background job creates partitions and reports what is due; it cannot drop (D-360).';

-- Grants, guarded so this file still applies on a database where RLS roles were never created.
-- anvatrix_app gets NOTHING here: the tenant role has no business creating or dropping partitions.
--
-- NEITHER DOES anvatrix_platform_app get tenant_audit_log_drop_expired. Owner decision, 7-Sep-2026:
-- the two halves are split. The background job may CREATE partitions ahead (harmless, and its
-- failure mode is keeping too much data) and may READ which ones are expired so it can report
-- them; only the owner may DROP. That is a privilege boundary, not a feature flag — a flag can be
-- flipped by one env var, a missing GRANT cannot.
DO $g$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_platform_app') THEN
    EXECUTE 'GRANT EXECUTE ON FUNCTION anvatrix.partition_range_bounds(regclass) TO anvatrix_platform_app';
    EXECUTE 'GRANT EXECUTE ON FUNCTION anvatrix.tenant_audit_log_partition_span(INT, INT) TO anvatrix_platform_app';
    EXECUTE 'GRANT EXECUTE ON FUNCTION anvatrix.tenant_audit_log_ensure_partitions(INT, INT) TO anvatrix_platform_app';
    EXECUTE 'GRANT EXECUTE ON FUNCTION anvatrix.tenant_audit_log_expired_partitions(INT) TO anvatrix_platform_app';
  END IF;
END $g$;

-- ── The conversion ─────────────────────────────────────────────────────────────────────────────
-- One block, because the safety argument is "no row lost" and that is only checkable against a
-- baseline captured before anything moves - which has to live in the same scope as the verification
-- that reads it. An interruption anywhere rolls back to a fully attached, populated default.
DO $convert$
DECLARE
  keep_days CONSTANT INT := 400;   -- owner decision, 7-Sep-2026. Mirrored by config.tenantAuditRetention.retentionDays.
  horizon   CONSTANT INT := 6;     -- months pre-created ahead. Mirrored by config.tenantAuditRetention.aheadMonths.
  baseline    BIGINT;
  after_count BIGINT;
  left_over   BIGINT;
  attached    BOOLEAN;
  span        RECORD;
  n_bad       INT;
BEGIN
  -- Distinct (id, occurred_at) across the parent AND the default, so the baseline is correct whether
  -- the default is currently attached (its rows are already in the parent count, UNION dedupes them)
  -- or detached (they are added), and correct again if a previous hand-run left rows in both.
  SELECT count(*) INTO baseline FROM (
    SELECT id, occurred_at FROM anvatrix.tenant_audit_log
    UNION
    SELECT id, occurred_at FROM anvatrix.tenant_audit_log_default
  ) u;

  attached := EXISTS (
    SELECT 1 FROM pg_inherits
     WHERE inhparent = 'anvatrix.tenant_audit_log'::regclass
       AND inhrelid  = 'anvatrix.tenant_audit_log_default'::regclass);

  -- Detach ONLY when the default actually holds rows. In steady state (empty default) the whole
  -- dance is skipped and the parent never loses its default for an instant - and creating a range
  -- against an empty default is free, because the verification scan finds nothing.
  IF attached AND EXISTS (SELECT 1 FROM anvatrix.tenant_audit_log_default) THEN
    ALTER TABLE anvatrix.tenant_audit_log DETACH PARTITION anvatrix.tenant_audit_log_default;
    attached := FALSE;
  END IF;

  SELECT * INTO span FROM anvatrix.tenant_audit_log_partition_span(keep_days, horizon);
  PERFORM anvatrix.tenant_audit_log_ensure_range(span.lo, span.hi);

  IF NOT attached THEN
    -- Routed by the parent, which by construction has a target for every row: span.lo was pushed
    -- back to the oldest occurred_at in the detached default. ON CONFLICT is the idempotency lever
    -- and it works because a partitioned table's PK must include the partition key, so the PK this
    -- table already has is a usable arbiter - re-running the move costs nothing.
    INSERT INTO anvatrix.tenant_audit_log
      (id, tenant_id, event_type, entity_type, entity_id, actor_user_id, source, payload, occurred_at)
    SELECT id, tenant_id, event_type, entity_type, entity_id, actor_user_id, source, payload, occurred_at
      FROM anvatrix.tenant_audit_log_default
    ON CONFLICT (id, occurred_at) DO NOTHING;

    -- ATTACH ... DEFAULT requires the table to hold no row belonging to an existing partition, so it
    -- must be emptied first. A TRUNCATE would be faster and is exactly the wrong instinct - it
    -- deletes on faith. The USING join removes only rows PROVEN to be in the parent, so if the move
    -- above dropped anything, those rows stay put and the ATTACH below fails loudly instead of
    -- quietly discarding audit history.
    DELETE FROM anvatrix.tenant_audit_log_default d
     USING anvatrix.tenant_audit_log p
     WHERE p.id = d.id AND p.occurred_at = d.occurred_at;

    -- Re-attaching the SAME table rather than creating a fresh one keeps the tenant_iso_part_ /
    -- platform_all_part_ policies and the FORCE RLS flags D-351 already put on it, so this
    -- conversion cannot regress D-351 on the very table D-351 was written for.
    ALTER TABLE anvatrix.tenant_audit_log
      ATTACH PARTITION anvatrix.tenant_audit_log_default DEFAULT;
  END IF;

  IF to_regprocedure('anvatrix.apply_partition_rls(regclass)') IS NOT NULL THEN
    PERFORM anvatrix.apply_partition_rls('anvatrix.tenant_audit_log_default'::regclass);
  END IF;

  -- ── Verification, inside the transaction, so any doubt rolls the whole conversion back ───────
  SELECT count(*) INTO after_count FROM anvatrix.tenant_audit_log;
  IF after_count <> baseline THEN
    RAISE EXCEPTION 'tenant_audit_log row count changed during conversion: % before, % after', baseline, after_count;
  END IF;

  SELECT count(*) INTO left_over FROM anvatrix.tenant_audit_log_default;
  IF left_over <> 0 THEN
    RAISE EXCEPTION '% row(s) left in tenant_audit_log_default - retention would never reach them', left_over;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_inherits
     WHERE inhparent = 'anvatrix.tenant_audit_log'::regclass
       AND inhrelid  = 'anvatrix.tenant_audit_log_default'::regclass) THEN
    RAISE EXCEPTION 'tenant_audit_log has no DEFAULT partition - the capture trigger would abort business writes';
  END IF;

  -- No gap anywhere in the span. A missing month does not error, it silently routes that month's
  -- rows into the default forever - where a DROP-based retention can never reach them.
  SELECT count(*) INTO n_bad
    FROM generate_series(span.lo, span.hi, interval '1 month') AS g(m)
   WHERE NOT EXISTS (
     SELECT 1
       FROM pg_inherits i
       JOIN pg_class c ON c.oid = i.inhrelid
       CROSS JOIN LATERAL anvatrix.partition_range_bounds(c.oid) AS b
      WHERE i.inhparent = 'anvatrix.tenant_audit_log'::regclass
        AND b.lo = g.m
        AND b.hi = g.m + interval '1 month');
  IF n_bad > 0 THEN
    RAISE EXCEPTION '% month(s) between % and % have no partition', n_bad, span.lo, span.hi;
  END IF;

  -- Policies, not merely relrowsecurity: a partition with FORCE RLS and ZERO policies passes an
  -- "RLS is on" check while denying anvatrix_app entirely, and one with only platform_all_ passes it
  -- while leaking across tenants to the platform role's queries alone. Skipped only on a database
  -- where rls.sql has never run - in migrate:all it runs next, and check-migrations.js re-asserts
  -- this at the end of the same command.
  IF to_regprocedure('anvatrix.apply_partition_rls(regclass)') IS NOT NULL THEN
    SELECT count(*) INTO n_bad
      FROM pg_inherits i
      JOIN pg_class c ON c.oid = i.inhrelid
     WHERE i.inhparent = 'anvatrix.tenant_audit_log'::regclass
       AND (NOT c.relrowsecurity
         OR NOT c.relforcerowsecurity
         OR NOT EXISTS (SELECT 1 FROM pg_policy pol
                          JOIN pg_roles r ON r.oid = ANY (pol.polroles)
                         WHERE pol.polrelid = c.oid AND r.rolname = 'anvatrix_app'));
    IF n_bad > 0 THEN
      RAISE EXCEPTION '% tenant_audit_log partition(s) without RLS + a tenant_iso policy', n_bad;
    END IF;
  ELSE
    RAISE NOTICE 'apply_partition_rls() absent - partitions created without policies; rls.sql runs next in migrate:all and covers them.';
  END IF;
END $convert$;

-- The old comment said no window was defined here on purpose. It is defined now, and leaving the
-- reassuring sentence in place would make the table's own documentation the most misleading thing
-- about it.
COMMENT ON TABLE anvatrix.tenant_audit_log IS
  'Durable tenant-facing audit trail. Projection of domain_events, which is a work queue the schema designates as purgeable. Retention: 400 days (D-357), enforced by DROPping whole monthly partitions - so the delivered window is 400-431 days, never less than 400. Partition maintenance and the drop live in src/jobs/tenantAuditRetentionSweeper.js; the DEFAULT partition must always exist or the capture trigger aborts business writes.';

COMMIT;
