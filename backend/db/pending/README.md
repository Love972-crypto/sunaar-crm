# Parked migrations — authored, NOT part of the chain

Files here are deliberately outside `backend/db/` so `discoverDbFiles()` (migrate-all.js:428, which
lists files only, never subdirectories) does not see them and `npm run migrate:all` cannot run them.

Their contract is still guarded: `test/migrateAll.test.js` reads them from here and asserts, among
other things, that they are **not** registered in the chain.

## migrate-tenant-audit-log-partitions.sql — parked 7 September 2026

Converts `anvatrix.tenant_audit_log` from default-partition-only to monthly RANGE partitions, so the
owner's 400-day retention can be a near-free `DROP` instead of a `DELETE` sweep on a table that only
grows.

### The design, settled

**The two halves are split (`D-360`).** The background job creates the partitions the coming months
need and *reports* which ones have fallen outside the window; **dropping is the owner's**, run with
`npm run audit:drop-expired` (dry run by default, `-- --yes` to act).

That split is a **privilege, not a flag**: `tenant_audit_log_drop_expired()` is `SECURITY INVOKER` and
granted to no runtime role, so the server cannot drop an audit partition whatever its config says.
There is deliberately no env var that turns dropping on. Forgetting to run the command keeps too much
data, which for an accountability record is the safe direction.

### Every issue the review raised is now closed (`D-361`)

| issue | resolution |
|---|---|
| maintenance re-created the month retention had just dropped | the runtime maintainer floors its span at the retention cutoff; only the one-time conversion still reaches back to the oldest row, because it must route those rows somewhere |
| a budgeted run could leave a **gap** in the middle | the expired selector is now `ORDER BY ord.hi NULLS LAST` — oldest-first, so a capped run always takes a contiguous prefix and can never open a hole |
| nothing asserted the partition policy **predicate** | two guards: a source assertion that `apply_partition_rls()` writes `USING (tenant_id = anvatrix.current_tenant_id())` for the tenant role, and a live probe reading `pg_policy` across every partition in the schema |
| the drop re-derived its victim list from a second `now()` | accepted and **bounded**, not "fixed": passing a cutoff in would make the function *aimable*, which is the property that makes it safe to expose at all. The divergence can only add a month that is still entirely outside the window, still taken oldest-first. The owner command now prints when the dropped set differs from what it listed, and a test asserts the signature takes two integers and nothing else |
| `partition_range_bounds()` and `partition_span()` were `GRANT`ed but never `REVOKE`d from `PUBLIC` | all six functions are now revoked |
| the probes reported 8 MISSING on every database, turning `migrate:all --strict` red | gated on the conversion actually existing |

Every one of those guards was **broken on purpose and watched to fail**, then restored.

### A claim that was wrong, corrected

This file first said the migration would raise `42883` and stop the chain, because it calls
`anvatrix.apply_partition_rls(regclass)` — defined in `rls.sql`, which runs *after* `beforeRls`. **That
was wrong.** Every call site is guarded (`IF to_regprocedure(...) IS NOT NULL THEN … ELSE RAISE
NOTICE`), and the file says so itself: *"partitions created without policies; rls.sql runs next in
migrate:all and covers them."* See the correction in `D-359`.

The real ordering caveat is narrower: run this file **on its own** and its partitions exist without
policies until someone runs `npm run migrate:rls`. Under a whole-chain `migrate:all` it self-heals at
the `rls.sql` step.

### Why it is still parked

**One reason, and it is not a defect in the file.** This migration has **never been parsed by
PostgreSQL** — 578 lines of DDL and a data move that no agent may execute (`AGENTS.md` reserves that to
the owner) and that cannot be validated without running. A syntax error would abort the chain on the
owner's next `migrate:all`.

Everything that *could* be checked without a database has been: registration, transaction contract,
idempotency, ordering, privileges, policy text, and the refusal to choose a window.

### Deferred by the owner, 9 September 2026

Asked whether to rehearse and un-park now or later, the owner chose **later**, and gave the reason:
*"kyoki db already kaam kr rha h"* — the database is working. That is the right call and it is
recorded rather than re-litigated:

- The benefit is not due yet. The table holds **137 rows / 0 bytes**, and the first month cannot be
  dropped until roughly **4 August 2027**. Partitioning buys nothing until then.
- Nothing degrades while it waits. `npm run migrate:all` stays safe to run any time — this file is
  outside `backend/db/`, so the chain cannot see it and cannot be broken by it.
- The only cost of waiting is that the rehearsal below has to be done before un-parking, whenever
  that happens.

### The rehearsal, when someone picks this up

**Do not un-park by running it against the live database.** The point of the exercise is that this
SQL has never been parsed by PostgreSQL; the first parse should happen somewhere disposable.

Neon branching gives that for free — a branch is copy-on-write, so it costs no storage and touches
no production data.

1. In the Neon console, **Branches → New Branch**. Parent must be the branch the application
   actually uses, which is **not** necessarily the one marked `Default` — check `DATABASE_URL` in the
   server's `.env` and match its `ep-…` host against the branch list. Choose **"Branch data and
   schema"**: this migration MOVES DATA, so a schema-only branch would not exercise the half most
   likely to fail.
2. Copy the new branch's connection string.
3. **Preflight — prove where it would run before running anything.** The owner pool resolves its
   endpoint through `ownerDatabaseEndpoint()` in `src/config.js`, which prefers
   `DATABASE_URL_UNPOOLED`, then `PGHOST_UNPOOLED`, then `PGHOST`, and only then derives a direct
   host from `DATABASE_URL`. Overriding `DATABASE_URL` alone is therefore **not** enough if any of
   the others is set:

   ```bash
   cd backend && DATABASE_URL='<branch-url>' DATABASE_URL_UNPOOLED='<branch-url>' \
     PGHOST= PGHOST_UNPOOLED= \
     node -e "require('dotenv').config(); const c=require('./src/config').config.dbOwner; \
       console.log('would run against:', (c.host || String(c.connectionString)).replace(/:[^:@]+@/, ':***@'))"
   ```

   It must print the **new** branch's host. If it prints the live one, stop — the override did not take.
4. Only then, with the same overrides, run `npm run migrate:all`. The overrides live for that one
   command: no `.env` edit, no process restart, and the running server stays pointed at production.
5. Green → un-park as described below. Red → the error is the deliverable; fix the SQL and repeat.
6. Delete the branch afterwards.

**Un-parking is the owner's call.** To do it: move the file back to `backend/db/`, register it in
`beforeRls` immediately after `migrate-tenant-audit-log.sql`, and run `npm run migrate:all`. The tests
in `migrateAll.test.js` that currently assert it is *not* in the chain will need inverting in the same
change — they are written to make that a deliberate edit rather than a silent one.

See `D-357`, `D-359`, `D-360` and `D-361` in `docs/programme/UI-REBUILD-DECISION-LOG.md`.
