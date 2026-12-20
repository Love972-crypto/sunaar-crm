'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const {
  MIGRATION_FILE_RE,
  afterRls,
  assertMigrationManifest,
  beforeRls,
  buildMigrationPlan,
  discoverDbFiles,
  executeMigrationPlan,
} = require('../db/migrate-all');
const { summarizeMigrationRows } = require('../db/check-migrations');

const dbDir = path.resolve(__dirname, '..', 'db');
// Migrations authored but deliberately kept OUT of the chain live here, so discoverDbFiles()
// (which lists files only, never subdirectories) cannot see them and migrate:all cannot run
// them. Their contract is still guarded — parking a file is not a reason to stop testing it.
const pendingDir = path.resolve(__dirname, '..', 'db', 'pending');

function assertManifestFailure(fn, field, expected) {
  assert.throws(fn, (error) => {
    assert.equal(error.code, 'MIGRATION_MANIFEST_INVALID');
    assert.deepEqual(error.audit[field], expected);
    return true;
  });
}

describe('migrate:all manifest', () => {
  it('registers every checked-in migration exactly once', () => {
    const availableFiles = discoverDbFiles(dbDir);
    const audit = assertMigrationManifest({ availableFiles });

    assert.equal(audit.ok, true);
    assert.equal(audit.registeredMigrationCount, audit.migrationCount);
    assert.equal(audit.plannedSqlCount, beforeRls.length + afterRls.length);
    assert.equal(audit.supportingSqlCount, 1);
    assert.equal(afterRls.filter((file) => file === 'seed-document-types.sql').length, 1);
  });

  it('rejects a new migration that was not registered', () => {
    assertManifestFailure(
      () => assertMigrationManifest({
        before: ['migrate-a.sql'],
        after: [],
        availableFiles: ['migrate-a.sql', 'migrate-new.sql'],
      }),
      'unlistedFiles',
      ['migrate-new.sql'],
    );
  });

  it('rejects a stale or mistyped manifest entry', () => {
    assertManifestFailure(
      () => assertMigrationManifest({
        before: ['migrate-a.sql', 'migrate-missing.sql'],
        after: [],
        availableFiles: ['migrate-a.sql'],
      }),
      'missingFiles',
      ['migrate-missing.sql'],
    );
  });

  it('rejects duplicates across the before-RLS and after-RLS phases', () => {
    assertManifestFailure(
      () => assertMigrationManifest({
        before: ['migrate-a.sql'],
        after: ['migrate-a.sql'],
        availableFiles: ['migrate-a.sql'],
      }),
      'duplicates',
      ['migrate-a.sql'],
    );
  });

  it('aborts on manifest drift before starting any child process', () => {
    let spawnCalls = 0;
    const availableFiles = [...discoverDbFiles(dbDir), 'migrate-unregistered-test.sql'];

    assertManifestFailure(
      () => executeMigrationPlan({
        availableFiles,
        spawnSyncImpl: () => {
          spawnCalls += 1;
          return { status: 0 };
        },
      }),
      'unlistedFiles',
      ['migrate-unregistered-test.sql'],
    );
    assert.equal(spawnCalls, 0);
  });

  it('executes every planned step exactly once on the success path', (t) => {
    t.mock.method(console, 'log', () => {});
    const calls = [];
    executeMigrationPlan({
      availableFiles: discoverDbFiles(dbDir),
      spawnSyncImpl: (_node, args) => {
        calls.push([...args]);
        return { status: 0 };
      },
    });
    assert.deepEqual(calls, buildMigrationPlan().map((step) => step.args));
  });

  it('stops at the first failed child and preserves its exit code', (t) => {
    t.mock.method(console, 'log', () => {});
    const calls = [];
    const failAt = 2;
    assert.throws(
      () => executeMigrationPlan({
        availableFiles: discoverDbFiles(dbDir),
        spawnSyncImpl: (_node, args) => {
          calls.push([...args]);
          return { status: calls.length - 1 === failAt ? 23 : 0 };
        },
      }),
      (error) => {
        assert.equal(error.exitCode, 23);
        return true;
      },
    );
    assert.deepEqual(calls, buildMigrationPlan().slice(0, failAt + 1).map((step) => step.args));
  });

  it('keeps base schema, before-RLS migrations, RLS, and after-RLS migrations in order', () => {
    const plan = buildMigrationPlan();
    const rlsIndexes = plan
      .map((step, index) => ({ step, index }))
      .filter(({ step }) => step.args[0] === 'db/run-sql.js' && step.args[1] === 'rls.sql')
      .map(({ index }) => index);
    const [rlsIndex] = rlsIndexes;

    assert.equal(rlsIndexes.length, 1);
    assert.deepEqual(plan[0].args, ['db/migrate.js']);
    assert.deepEqual(plan.slice(1, rlsIndex).map((step) => step.args[1]), beforeRls);
    assert.deepEqual(
      plan.slice(rlsIndex + 1, rlsIndex + 1 + afterRls.length).map((step) => step.args[1]),
      afterRls,
    );
    assert.deepEqual(plan.at(-1).args, ['db/check-migrations.js', '--strict']);

    const plannedMigrations = plan
      .filter((step) => step.args[0] === 'db/run-sql.js' && MIGRATION_FILE_RE.test(step.args[1]))
      .map((step) => step.args[1])
      .sort();
    const diskMigrations = discoverDbFiles(dbDir).filter((file) => MIGRATION_FILE_RE.test(file));
    assert.deepEqual(plannedMigrations, diskMigrations);
  });

  it('routes every SQL child through the shared migration executor', () => {
    for (const runner of ['migrate.js', 'run-sql.js']) {
      const source = fs.readFileSync(path.join(dbDir, runner), 'utf8');
      assert.match(source, /require\('\.\/migration-executor'\)/);
      assert.match(source, /executeMigrationSql\(/);
    }
  });

  it('runs leave policy before assignments without force-seeding tenant policy rows', () => {
    const file = 'migrate-leave-policy.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();
    assert.equal(beforeRls.filter((name) => name === file).length, 1);
    assert.ok(beforeRls.indexOf(file) < beforeRls.indexOf('migrate-leave-assignments.sql'));
    assert.match(sql, /^--[\s\S]*?BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.doesNotMatch(sql, /INSERT INTO anvatrix\.leave_types/i);
    assert.match(sql, /COMMIT;$/);
  });

  it('registers leave-type lifecycle hardening once after encashable in after-RLS', () => {
    const file = 'migrate-leave-type-lifecycle.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();

    assert.equal(beforeRls.includes(file), false);
    assert.equal(afterRls.filter((name) => name === file).length, 1);
    assert.ok(
      afterRls.indexOf(file) > afterRls.indexOf('migrate-leave-types-encashable.sql'),
      'lifecycle migration must run after COMP_OFF marker columns exist',
    );
    assert.match(sql, /^--[\s\S]*?BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(sql, /INSERT INTO anvatrix\.leave_types/);
    assert.match(sql, /'COMP_OFF', 'Comp Off', TRUE, FALSE/);
    assert.match(sql, /ON CONFLICT \(tenant_id, key\) DO NOTHING/);
    assert.match(sql, /COMMIT;$/);
  });

  it('rejects transaction-forbidden commands from the registered migration chain', () => {
    const forbidden = /^\s*(?:(?:CREATE|DROP|REINDEX)\s+(?:UNIQUE\s+)?INDEX\s+CONCURRENTLY|VACUUM\b|ALTER\s+SYSTEM\b|(?:CREATE|DROP)\s+DATABASE\b)/im;
    for (const file of discoverDbFiles(dbDir).filter((name) => MIGRATION_FILE_RE.test(name))) {
      const executableLines = fs.readFileSync(path.join(dbDir, file), 'utf8')
        .split(/\r?\n/)
        .filter((line) => !/^\s*--/.test(line))
        .join('\n');
      assert.doesNotMatch(executableLines, forbidden, `${file} must remain transaction-compatible`);
    }
  });

  // D-339 — the DSR response deadline. The point of this test is NOT that the column
  // exists; it is that the migration REFUSES to choose the window. The design asserted
  // "We answer within 30 days" three times and three passes removed it because nothing
  // tracked such a window (audit class 290, D-304, D-307). A DEFAULT here would put the
  // same unfounded promise back, in a place nobody reads.
  // The check whose absence let a broken chain ship. rls.sql runs BETWEEN beforeRls
  // and afterRls, so a migration that CREATES a table rls.sql enables RLS on must be
  // registered beforeRls. migrate-ai-budget-reservations.sql was in afterRls, and on a
  // database that had not reached it the whole run died at rls.sql with 42P01
  // "relation anvatrix.ai_budget_reservations does not exist" — taking every later
  // migration with it (D-340). Nothing checked the two lists against rls.sql.
  it('registers every table rls.sql needs BEFORE rls, never after', () => {
    const rls = fs.readFileSync(path.join(dbDir, 'rls.sql'), 'utf8');
    const rlsTables = new Set([...rls.matchAll(/'([a-z_]+)'/g)].map((m) => m[1]));
    // Tables the BASE schema already creates are not the migrations' responsibility.
    const schema = fs.readFileSync(path.join(dbDir, 'schema.sql'), 'utf8');
    const baseTables = new Set(
      [...schema.matchAll(/CREATE TABLE IF NOT EXISTS anvatrix\.([a-z_]+)/g)].map((m) => m[1])
    );
    const offenders = [];
    for (const file of afterRls) {
      const full = path.join(dbDir, file);
      if (!fs.existsSync(full)) continue;
      const sql = fs.readFileSync(full, 'utf8');
      for (const m of sql.matchAll(/CREATE TABLE IF NOT EXISTS anvatrix\.([a-z_]+)/g)) {
        const table = m[1];
        if (rlsTables.has(table) && !baseTables.has(table)) offenders.push(`${file} creates ${table}`);
      }
    }
    assert.deepEqual(
      offenders,
      [],
      'these afterRls migrations create a table rls.sql needs — rls.sql runs first and will fail 42P01'
    );
  });

  it('registers the DSR due_at migration after RLS and promises no window of its own', () => {
    const file = 'migrate-dpdp-due-at.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();

    // Additive work on an already-RLS-enabled table -> afterRls, exactly once.
    assert.equal(afterRls.filter((name) => name === file).length, 1);
    assert.equal(beforeRls.includes(file), false);
    // It ALTERs dpdp_requests, so it must run after the table is created.
    assert.ok(beforeRls.includes('migrate-dpdp-requests.sql'));

    // The transaction must wrap every EXECUTABLE line. A header comment before
    // BEGIN is fine and is how migrate-dpdp-requests.sql itself is written, so
    // strip comments before anchoring rather than demanding BEGIN at byte 0.
    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line) && line.trim() !== '')
      .join('\n');
    assert.match(executable, /^BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(executable, /COMMIT;$/);

    // Idempotent: a repeat run on a correct schema must be a no-op.
    assert.match(executable, /ADD COLUMN IF NOT EXISTS due_at/);
    assert.match(executable, /DROP CONSTRAINT IF EXISTS dpdp_requests_due_after_created_chk/);
    assert.match(executable, /CREATE INDEX IF NOT EXISTS ix_dpdp_requests_due_open/);

    // The column must not carry a window. No DEFAULT, and no NOT NULL that would
    // force callers to invent one.
    // Scope these to the COLUMN DEFINITION. A partial index legitimately says
    // `WHERE due_at IS NOT NULL`, and the header comment legitimately says the
    // column has no default — neither is the column asserting a window.
    const addColumn = (executable.match(/ADD COLUMN IF NOT EXISTS due_at[^;]*/i) || [''])[0];
    assert.ok(addColumn, 'the migration must add due_at');
    assert.doesNotMatch(addColumn, /DEFAULT/i, 'due_at must not default to a window nobody agreed');
    assert.doesNotMatch(addColumn, /NOT NULL/i, 'due_at must stay nullable — no deadline is promised by default');
    // And no interval literal smuggling a number in.
    assert.doesNotMatch(executable, /interval\s*'\s*\d+\s*day/i, 'the response window is a business decision, not a schema constant');

    // No backfill: historical rows keep NULL rather than acquiring an invented deadline.
    assert.doesNotMatch(executable, /^\s*UPDATE\s+anvatrix\.dpdp_requests/im);
  });

  it('registers the tenant audit log before RLS, and it chooses no retention window', () => {
    const file = 'migrate-tenant-audit-log.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();
    const rls = fs.readFileSync(path.join(dbDir, 'rls.sql'), 'utf8');

    // NEW tenant-scoped table -> named in the rls.sql FOREACH -> beforeRls, exactly once.
    // D-340 is the entry that exists because this rule was broken and the whole chain stopped.
    assert.equal(beforeRls.filter((name) => name === file).length, 1);
    assert.equal(afterRls.includes(file), false);
    assert.match(rls, /'tenant_audit_log'/, 'a tenant-scoped table missing from rls.sql is a silent cross-tenant leak');
    // The backfill SELECTs from domain_events, so that migration must run first.
    assert.ok(beforeRls.indexOf('migrate-domain-events.sql') < beforeRls.indexOf(file));

    // Comments are not SQL. Scoping to executable lines is the correction D-339 had to make
    // three times, and this migration talks ABOUT retention and SECURITY DEFINER in its header.
    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line) && line.trim() !== '')
      .join('\n');
    assert.match(executable, /^BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(executable, /COMMIT;$/);

    // Idempotent in all three of its parts: table, trigger, backfill.
    assert.match(executable, /CREATE TABLE IF NOT EXISTS anvatrix\.tenant_audit_log/);
    assert.match(executable, /DROP TRIGGER IF EXISTS trg_domain_events_audit_capture/);
    assert.match(executable, /ON CONFLICT \(id, occurred_at\) DO NOTHING/);

    // A partitioned table's PRIMARY KEY must include the partition key, and the DEFAULT
    // partition is what stops the first INSERT failing before any range partition exists.
    assert.match(executable, /PARTITION BY RANGE \(occurred_at\)/);
    assert.match(executable, /PARTITION OF anvatrix\.tenant_audit_log DEFAULT/);
    assert.match(executable, /PRIMARY KEY \(id, occurred_at\)/);

    // The trigger is the reason no producer can bypass the trail: eventBus.insertEvent() is
    // not the only writer — timeTriggerSweeper.js INSERTs into domain_events directly.
    assert.match(executable, /AFTER INSERT ON anvatrix\.domain_events/);
    // SECURITY INVOKER (the default) so rls.sql policies apply to the projection too.
    assert.doesNotMatch(executable, /SECURITY\s+DEFINER/i, 'the capture trigger must not write past RLS');

    // THE POINT OF THE ENTRY: storage first, number later (Q-AUDIT, owner 6-Sep-2026).
    // No window may be smuggled in as a schema constant, a purge, or a column default.
    assert.doesNotMatch(executable, /interval\s*'\s*\d+\s*(day|month|year)/i, 'the retention window is a business decision, not a schema constant');
    assert.doesNotMatch(executable, /\bDELETE\s+FROM\b|\bTRUNCATE\b/i, 'this migration must not purge anything');
    assert.doesNotMatch(executable, /DEFAULT\s+now\(\)\s*[+-]/i, 'no time-shifting default may imply a window');
  });

  it('gives every partition its own RLS policy, because a parent policy is not inherited', () => {
    // ENABLE ROW LEVEL SECURITY is not recursive and a parent policy applies only when the scan
    // is routed THROUGH the parent, so a query naming anvatrix.foo_default sees every tenant.
    // Measured on the live catalogue before this pass was written: customer_communications_default
    // had relrowsecurity=false and zero policies (partitioned since Day 71), and
    // tenant_audit_log_default was created the same way.
    const rls = fs.readFileSync(path.join(dbDir, 'rls.sql'), 'utf8');

    assert.match(rls, /CREATE POLICY tenant_iso_part_/, 'partitions need their own tenant policy');
    assert.match(rls, /ENABLE ROW LEVEL SECURITY', p\.part/, 'and RLS enabled on the partition itself');
    assert.match(rls, /FORCE\s+ROW LEVEL SECURITY', p\.part/, 'FORCE too, matching the parent pass');

    // Driven off pg_inherits, never a hand-maintained name list - a partition added later must be
    // covered with no edit to this file. A literal partition name here would be the bug.
    assert.match(rls, /FROM pg_inherits i/, 'the pass must enumerate partitions from the catalogue');
    assert.doesNotMatch(rls, /'customer_communications_default'/, 'no hard-coded partition names');
    assert.doesNotMatch(rls, /'tenant_audit_log_default'/, 'no hard-coded partition names');

    // Only partitions that actually carry tenant_id: a policy referencing a missing column would
    // make every statement against such a table error instead of filter.
    assert.match(rls, /attname = 'tenant_id'/, 'restrict the pass to tenant-scoped partitions');

    // The platform role gets the same treatment it gets on parents, or cross-tenant jobs break.
    assert.match(rls, /CREATE POLICY platform_all_part_/, 'the platform role needs its partition policy too');
  });

  // D-357 — the 400-day window D-344 deliberately refused to choose. This test is the counterpart
  // of the one above: that one guards that the STORAGE migration promises nothing, this one guards
  // that the RETENTION migration keeps every promise it does make.
  it('converts the audit log to monthly partitions before RLS, keeping the DEFAULT and the rows', () => {
    const file = 'migrate-tenant-audit-log-partitions.sql';
    // PARKED: db/pending/ — see D-359. Read from there, and assert it is NOT in the chain.
    const sql = fs.readFileSync(path.join(pendingDir, file), 'utf8').trim();
    assert.equal(beforeRls.includes(file), false, 'a parked migration must not be registered');
    assert.equal(afterRls.includes(file), false, 'a parked migration must not be registered');

    // WHEN this is un-parked, beforeRls is load-bearing and not habit: RLS is NOT inherited by a
    // partition while ALTER DEFAULT PRIVILEGES hands each new one arwd to anvatrix_app, and rls.sql's
    // partition pass runs BETWEEN the two lists — so in afterRls the ~20 partitions it creates would
    // be readable across tenants until someone next ran migrate:rls.
    //
    // It is parked because it CALLS anvatrix.apply_partition_rls(regclass), which rls.sql defines and
    // which therefore does not exist yet when beforeRls runs. Registered, it raises 42883 and stops the
    // chain — the D-340 failure again. The precondition for un-parking is that the function exist before
    // this migration runs, and this asserts the dependency rather than the placement.
    assert.match(sql, /apply_partition_rls/, "the parked migration depends on the rls.sql helper");
    assert.ok(beforeRls.includes('migrate-tenant-audit-log.sql'),
      'the table it converts is created before RLS, which is where this must eventually sit too');

    // Comments are not SQL. This file talks at length ABOUT dropping, deleting and truncating.
    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line) && line.trim() !== '')
      .join('\n');
    assert.match(executable, /^BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(executable, /COMMIT;$/);

    // A timestamptz partition bound is parsed in the SESSION TimeZone: the same literal is a
    // different instant under GMT and under Asia/Kolkata, which would silently offset every bound
    // by 5h30m and open a gap that routes rows into the default forever.
    assert.match(executable, /SET LOCAL TimeZone = 'UTC';/, 'bounds must not depend on the operator session TimeZone');
    // Every step takes ACCESS EXCLUSIVE on tenant_audit_log. Without a lock_timeout it can queue
    // behind a running audit CSV export, and the app pool (max 10, statement_timeout 0) drains.
    assert.match(executable, /SET LOCAL lock_timeout = '5s';/);

    // The DEFAULT partition must exist at COMMIT or trg_domain_events_audit_capture starts aborting
    // the PRODUCER's transaction — an ordinary business write — with 'no partition ... found for row'.
    const detach = executable.indexOf('DETACH PARTITION anvatrix.tenant_audit_log_default');
    const attach = executable.indexOf('ATTACH PARTITION anvatrix.tenant_audit_log_default DEFAULT');
    assert.ok(detach > -1 && attach > detach, 'the default must be re-attached after being detached, before COMMIT');

    // Rows are moved, never discarded on faith: the delete is joined to the parent so only rows
    // PROVEN to have been copied are removed, and a TRUNCATE would bypass exactly that proof.
    assert.doesNotMatch(executable, /\bTRUNCATE\b/i, 'the default must never be emptied on faith');
    assert.match(executable, /ON CONFLICT \(id, occurred_at\) DO NOTHING/, 'the move must be re-runnable');
    assert.match(executable, /DELETE FROM anvatrix\.tenant_audit_log_default d\r?\n\s*USING anvatrix\.tenant_audit_log p/);

    // Existence is keyed on the PARSED BOUND, never the name: CREATE TABLE IF NOT EXISTS ... PARTITION
    // OF silently skips when ANY relation of that name exists, including one attached with different
    // bounds, and that divergence would never be visible.
    assert.doesNotMatch(executable, /CREATE TABLE IF NOT EXISTS anvatrix\.%I PARTITION OF/);
    assert.match(executable, /partition_range_bounds\(c\.oid\)/, 'the guard must compare bounds, not names');

    // The bound parser accepts a partition bound ONLY when it holds exactly two quoted literals.
    // The first draft spelled the shape out as LIKE ...(''%'') TO (''%'')... and its own comment
    // claimed that survived a future release adding an explicit cast to each literal. Run against
    // the server, it did not — the cast form was rejected. Counting quotes accepts both renderings
    // and still refuses DEFAULT, MINVALUE/MAXVALUE and a multi-column range key, whose fields 2 and
    // 4 are NOT the two bounds and would otherwise be read as if they were.
    const SHAPE = "(length(b) - length(replace(b, '''', ''))) <> 4";
    assert.ok(executable.includes(SHAPE), 'the bound parser must pin the shape by counting quotes');
    const checks = fs.readFileSync(path.join(dbDir, 'check-migrations.js'), 'utf8');
    assert.ok(checks.includes("(length(bound) - length(replace(bound, '''', ''))) = 4"),
      'the probe must use the same shape test as the migration, or the two disagree about what a range partition is');

    // A guard written with a backslash inside a template literal has shipped dead in this repo
    // before. The bound parsing here uses split_part on the quote character precisely to avoid it.
    assert.equal(sql.includes(String.fromCharCode(92)), false, 'no backslash may appear anywhere in this migration');
  });

  it('makes the audit-partition DDL primitives un-aimable, and keeps them away from the tenant role', () => {
    const file = 'migrate-tenant-audit-log-partitions.sql';
    // PARKED: db/pending/ — see D-359. The contract is still guarded while it waits.
    const sql = fs.readFileSync(path.join(pendingDir, file), 'utf8');
    assert.equal(beforeRls.includes(file) || afterRls.includes(file), false,
      'a parked migration must not be in the chain');

    // The MAINTENANCE half reaches DDL through SECURITY DEFINER, because neither runtime role can
    // do DDL and creating next month is both safe and mandatory. The DROP half does NOT: the owner
    // split them on 7-Sep-2026 (D-360), so dropping is SECURITY INVOKER, granted to nobody, and run
    // by the owner. Both halves are still written to be un-aimable — numbers only, no relation name.
    // It takes NUMBERS ONLY: no relation name, so no caller can choose the victim.
    assert.match(sql, /CREATE OR REPLACE FUNCTION anvatrix\.tenant_audit_log_drop_expired\(\r?\n\s*keep_days INT DEFAULT 400,\r?\n\s*max_drops INT DEFAULT 3\)/);
    // And it floors the window itself, so a caller cannot shorten retention even by lying.
    // EVERY function that accepts keep_days must floor it, not just one of them: the first version
    // of this assertion matched anywhere in the file, so removing the floor from the DROP function
    // alone left it green. Counting both sides is what makes it break.
    const takesKeepDays = (sql.match(/keep_days INT DEFAULT 400/g) || []).length;
    const floorsKeepDays = (sql.match(/greatest\(COALESCE\(keep_days, 400\), 400\)/g) || []).length;
    assert.ok(takesKeepDays >= 3, 'expected span, expired and drop to take keep_days');
    assert.equal(floorsKeepDays, takesKeepDays,
      'a function that accepts keep_days without flooring it at 400 can be told to shorten retention');
    // The default partition is never a drop candidate, twice over.
    assert.match(sql, /IS DISTINCT FROM 'DEFAULT'/, 'the selector must exclude the default by BOUND');
    assert.match(sql, /CONTINUE WHEN r\.p_name = 'tenant_audit_log_default'/, 'and the drop must refuse it by NAME');
    // Third refusal, independent of the selector: a range end that is not already past the cutoff
    // never reaches DROP, so a change to the selector alone cannot widen what is destroyed.
    assert.match(sql, /CONTINUE WHEN r\.p_end IS NULL OR r\.p_end > cutoff;/);
    // Measured, not asserted: the partition is re-counted immediately before the DROP and skipped if
    // it holds a single in-window row.
    assert.match(sql, /count\(\*\) FILTER \(WHERE occurred_at >= \$1\)/);

    // CREATE FUNCTION grants EXECUTE to PUBLIC by default. On a SECURITY DEFINER function that
    // drops audit partitions as the table owner, a missing REVOKE is the whole vulnerability.
    for (const fn of [
      'anvatrix.tenant_audit_log_ensure_range(TIMESTAMPTZ, TIMESTAMPTZ)',
      'anvatrix.tenant_audit_log_ensure_partitions(INT, INT)',
      'anvatrix.tenant_audit_log_expired_partitions(INT)',
      'anvatrix.tenant_audit_log_drop_expired(INT, INT)',
    ]) {
      assert.ok(sql.includes(`REVOKE ALL ON FUNCTION ${fn} FROM PUBLIC;`), `${fn} must not stay PUBLIC-executable`);
    }
    assert.doesNotMatch(sql, /GRANT EXECUTE ON FUNCTION[^\n]*TO anvatrix_app/,
      'the tenant role has no business creating or dropping partitions');
    // Every SECURITY DEFINER function pins its own search_path, or the definer runs whatever a
    // caller put in front of it.
    // Comment lines first: this file explains SECURITY DEFINER at length, and a prose mention is
    // not a function definition.
    const secdefExecutable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line))
      .join('\n');
    const secdefBlocks = secdefExecutable.split('SECURITY DEFINER').slice(1);
    assert.ok(secdefBlocks.length >= 2, 'the maintenance wrappers must run as the owner');
    for (const body of secdefBlocks) {
      assert.match(body.slice(0, 200), /SET search_path = anvatrix, pg_catalog, pg_temp/);
      assert.match(body.slice(0, 200), /SET TimeZone = 'UTC'/);
    }

    // THE SPLIT (D-360), asserted where it actually lives. The drop must not run as the owner and
    // must not be reachable by any runtime role: that absence is the guarantee, not a flag.
    const dropDecl = secdefExecutable.slice(
      secdefExecutable.indexOf('CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_drop_expired')
    ).slice(0, 400);
    assert.ok(!dropDecl.includes('SECURITY DEFINER'),
      'the drop must be SECURITY INVOKER — only the owner may run it, and the owner already owns the tables');
    assert.ok(!secdefExecutable.includes('GRANT EXECUTE ON FUNCTION anvatrix.tenant_audit_log_drop_expired'),
      'granting the drop to any role recreates the deletion primitive the split removed');

    // ...while the half the job legitimately needs is still granted to the platform role.
    assert.ok(secdefExecutable.includes('GRANT EXECUTE ON FUNCTION anvatrix.tenant_audit_log_ensure_partitions(INT, INT) TO anvatrix_platform_app'),
      'the maintenance half must stay reachable, or the horizon runs out and rows fall into the default');
  });

  it('computes its own cutoff from numbers, so no caller can aim it at a date', () => {
    const sql = fs.readFileSync(path.join(pendingDir, 'migrate-tenant-audit-log-partitions.sql'), 'utf8');
    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line))
      .join('\n');

    // The review flagged that the drop re-derives its victim list from a SECOND now(), rather than
    // taking the one the caller validated. The obvious fix — pass the cutoff in — would be worse:
    // a caller-supplied timestamp is a caller-CHOSEN one, and un-aimability is the property that
    // makes this function safe to expose at all. So the divergence is accepted and bounded
    // (oldest-first, bounds re-checked, rows re-counted) and THIS is what gets guarded.
    assert.match(executable,
      /CREATE OR REPLACE FUNCTION anvatrix\.tenant_audit_log_drop_expired\(\r?\n\s*keep_days INT DEFAULT 400,\r?\n\s*max_drops INT DEFAULT 3\)/,
      'the drop must take two integers and nothing else');

    const decl = executable.slice(
      executable.indexOf('CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_drop_expired')
    );
    const signature = decl.slice(0, decl.indexOf(')') + 1);
    assert.ok(!/TIMESTAMP|DATE|TEXT|regclass|name/i.test(signature),
      'a timestamp or a relation name in the signature would make the drop aimable');
  });

  it('writes a tenant partition policy that actually filters, in the one place that writes it', () => {
    const rls = fs.readFileSync(path.join(dbDir, 'rls.sql'), 'utf8');

    // Every partition policy in the schema is written by anvatrix.apply_partition_rls(), so this
    // is the single edit that could turn isolation off everywhere at once. The existing probes
    // only assert the policy EXISTS — a policy reading USING (true) satisfies all of them while
    // showing every tenant's rows to anyone who names the partition directly.
    const fn = rls.slice(rls.indexOf('CREATE OR REPLACE FUNCTION anvatrix.apply_partition_rls'));
    const body = fn.slice(0, fn.indexOf('$fn$;') + 5);

    const tenantPolicy = body.slice(body.indexOf('CREATE POLICY tenant_iso_part_'));
    const tenantOnly = tenantPolicy.slice(0, tenantPolicy.indexOf('$f$,'));
    assert.match(tenantOnly, /USING \(tenant_id = anvatrix\.current_tenant_id\(\)\)/,
      'the tenant partition policy must FILTER on the caller tenant, not admit everything');
    assert.match(tenantOnly, /WITH CHECK \(tenant_id = anvatrix\.current_tenant_id\(\)\)/,
      'and must stop a write attributing a row to another tenant');
    assert.ok(!/USING \(true\)/.test(tenantOnly),
      'USING (true) on the TENANT policy is the whole vulnerability this pass exists to close');

    // The platform policy is legitimately USING (true) — cross-tenant jobs need it. Asserting it
    // here keeps the two from being confused by a later edit that "simplifies" one into the other.
    assert.match(body.slice(body.indexOf('CREATE POLICY platform_all_part_')), /USING \(true\) WITH CHECK \(true\)/,
      'the platform policy is deliberately unrestricted; it must stay separate from the tenant one');
  });

  it('drops a contiguous prefix, so a budgeted run can never open a gap', () => {
    const sql = fs.readFileSync(path.join(pendingDir, 'migrate-tenant-audit-log-partitions.sql'), 'utf8');
    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line))
      .join('\n');

    // The selector had no ORDER BY, so pg_inherits returned expired partitions in catalogue order.
    // drop_expired() stops at its budget (3), so an arbitrary three of five expired months could be
    // dropped — leaving a HOLE. That month would then route to the DEFAULT partition forever, where
    // a DROP-based retention can never reach it, and the 400-day claim quietly becomes false.
    assert.ok(
      executable.includes('ORDER BY ord.hi NULLS LAST'),
      'the expired selector must return oldest-first, or a capped run can leave a gap (D-361)'
    );

    // The ordering only helps if the DROP consumes this selector rather than scanning again. If it
    // ever grows its own pg_inherits query, this guard silently stops covering it.
    assert.ok(
      executable.includes('FROM anvatrix.tenant_audit_log_expired_partitions(keep) AS e'),
      'the drop must consume the one ordered selector, not re-scan the catalogue'
    );
    // Scoped to the DROP's own body. pg_inherits is enumerated in six places in this file — the
    // creator, the verification, the RLS pass — and only the drop growing its own scan would bypass
    // the ordered selector. A file-wide count would just be measuring the wrong thing.
    const dropBody = executable.slice(
      executable.indexOf('CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_drop_expired')
    );
    const dropOnly = dropBody.slice(0, dropBody.indexOf('$fn$;') + 5);
    assert.ok(!dropOnly.includes('FROM pg_inherits'),
      'the drop must not enumerate partitions itself — that scan would not inherit the order');
  });

  it('never re-creates a month retention has already dropped', () => {
    const sql = fs.readFileSync(path.join(pendingDir, 'migrate-tenant-audit-log-partitions.sql'), 'utf8');
    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line))
      .join('\n');

    // partition_span() anchors the start on the OLDEST SURVIVING ROW, and it must: the one-time
    // conversion needs somewhere to route every existing row, however old. So the conversion calls
    // it unfloored...
    assert.ok(
      executable.includes('PERFORM anvatrix.tenant_audit_log_ensure_range(span.lo, span.hi);'),
      'the conversion must keep the full reach, or old rows have nowhere to go'
    );

    // ...and the RUNTIME maintainer must NOT. A month already outside the window can never receive
    // a row (every insert carries now()), so creating it only hands the next retention run something
    // to drop again — and with a per-run cap there is nearly always an older backlog to anchor on,
    // so the two halves chase each other forever. greatest() may only move the start forward.
    assert.ok(
      executable.includes(
        "greatest(span.lo, date_trunc('month', now() - make_interval(days => keep)))"
      ),
      'runtime maintenance must floor the span at the retention cutoff (D-361)'
    );
  });

  it('keeps ONE definition of the per-partition policies, and calls it from all three places', () => {
    // rls.sql's pass covers a partition only on its NEXT RUN, and only the owner runs migrations.
    // A partition created at runtime by the retention sweeper would otherwise be born with
    // relrowsecurity=false and zero policies while default privileges already made it readable.
    const rls = fs.readFileSync(path.join(dbDir, 'rls.sql'), 'utf8');
    const mig = fs.readFileSync(path.join(pendingDir, 'migrate-tenant-audit-log-partitions.sql'), 'utf8');

    assert.match(rls, /CREATE OR REPLACE FUNCTION anvatrix\.apply_partition_rls\(part_oid regclass\)/,
      'the policy text belongs in the file that owns the policy vocabulary, so migrate:rls stays self-contained');
    assert.match(rls, /PERFORM anvatrix\.apply_partition_rls\(p\.part_oid\);/,
      "rls.sql's own pass must go through the shared function, not a second copy of the policy text");
    assert.match(rls, /REVOKE ALL ON FUNCTION anvatrix\.apply_partition_rls\(regclass\) FROM PUBLIC;/);
    // Exactly one CREATE POLICY tenant_iso_part_ in the repo's SQL: two would be the divergence this
    // refactor exists to prevent.
    assert.equal((rls.match(/CREATE POLICY tenant_iso_part_/g) || []).length, 1);
    assert.doesNotMatch(mig, /CREATE POLICY/, 'the migration must call the shared function, never re-state the policy');
    assert.match(mig, /PERFORM anvatrix\.apply_partition_rls\(p_oid\);/);
    // And the runtime entry point REFUSES to create a partition when that function is absent.
    assert.match(mig, /apply_partition_rls\(regclass\)'\) IS NULL THEN\r?\n\s*RAISE EXCEPTION/);
  });

  it('keeps personal data out of the audit projection, at the trigger and in what is stored', () => {
    const file = 'migrate-tenant-audit-log-scrub.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();

    // Additive work on an already-RLS-enabled table -> afterRls, exactly once, and after the
    // migration that creates the function it replaces.
    assert.equal(afterRls.filter((n) => n === file).length, 1);
    assert.equal(beforeRls.includes(file), false);
    assert.ok(beforeRls.includes('migrate-tenant-audit-log.sql'), 'the table migration runs before RLS');

    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line) && line.trim() !== '')
      .join('\n');
    assert.match(executable, /^BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(executable, /COMMIT;$/);

    // CREATE OR REPLACE, never DROP: the trigger binding created by D-344 must survive, or the
    // projection silently stops being written and the audit screen goes blank.
    assert.match(executable, /CREATE OR REPLACE FUNCTION anvatrix\.tenant_audit_log_capture/);
    assert.doesNotMatch(executable, /DROP\s+TRIGGER/i, 'the capture trigger binding must not be dropped');

    // ONE definition of "PII-shaped key", used by both the trigger and the scrub. Two copies
    // would drift, and the half that drifted would be the half nobody reads.
    assert.match(executable, /CREATE OR REPLACE FUNCTION anvatrix\.audit_payload_key_is_pii/);
    const uses = executable.match(/anvatrix\.audit_payload_key_is_pii\(/g) || [];
    assert.ok(uses.length >= 3, 'the predicate must be defined once and used by the trigger AND the scrub');

    // The names that matter. email/guardian_email were the two real producers (both since fixed);
    // the rest are the shapes a future one is most likely to reach for.
    for (const k of ['email', 'phone', 'mobile', 'address', 'guardian', 'aadhaar', 'passport']) {
      assert.ok(executable.includes(k), 'the PII predicate must cover ' + k);
    }

    // The scrub is WHERE-guarded, so on a database that never stored such a key it updates zero
    // rows and rewrites nothing.
    assert.match(executable, /UPDATE anvatrix\.tenant_audit_log/);
    assert.match(executable, /WHERE EXISTS \(/, 'the scrub must not rewrite every row unconditionally');

    // And it must not become a retention window by the back door.
    assert.doesNotMatch(executable, /\bDELETE\s+FROM\b|\bTRUNCATE\b/i, 'a scrub redacts, it does not delete rows');
    assert.doesNotMatch(executable, /interval\s*'\s*\d+\s*(day|month|year)/i, 'no retention window may ride along');
  });

  it('registers lead conversions before RLS as one repeat-safe transaction, with its probes', () => {
    const file = 'migrate-lead-conversions.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();
    assert.equal(beforeRls.filter(name => name === file).length, 1);
    assert.equal(afterRls.includes(file), false);
    assert.match(sql, /^BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(sql, /COMMIT;$/);
    // Additive and repeat-safe: one guarded table, guarded indexes, nothing dropped or rewritten.
    assert.match(sql, /CREATE TABLE IF NOT EXISTS anvatrix\.lead_conversions/);
    assert.equal((sql.match(/CREATE TABLE /g) || []).length, 1);
    assert.equal((sql.match(/CREATE INDEX /g) || []).length,
      (sql.match(/CREATE INDEX IF NOT EXISTS /g) || []).length);
    const statements = sql.replace(/--[^\n]*/g, '');
    assert.doesNotMatch(statements, /^\s*(DROP|TRUNCATE|DELETE|UPDATE|ALTER|INSERT)\b/m);
    // The lead and the company take their conversions with them; a removed showroom does not.
    assert.match(sql, /customer_id\s+UUID NOT NULL REFERENCES anvatrix\.customers\(id\) ON DELETE CASCADE/);
    assert.match(sql, /tenant_id\s+UUID NOT NULL REFERENCES anvatrix\.tenants\(id\) ON DELETE CASCADE/);
    assert.match(sql, /branch_id\s+UUID REFERENCES anvatrix\.branches\(id\) ON DELETE SET NULL/);
    assert.match(sql, /CHECK \(conversion_type IN \('kitty', 'purchase', 'both'\)\)/);

    // Tenant sales data → must be in the RLS table list, and probed for RLS ON + FORCED + policy.
    const rls = fs.readFileSync(path.join(dbDir, 'rls.sql'), 'utf8');
    assert.match(rls, /'lead_conversions'/);
    const probes = fs.readFileSync(path.join(dbDir, 'check-migrations.js'), 'utf8');
    for (const probe of [
      "'table  lead_conversions'",
      "lead_conversions_type_chk",
      "'lead_conversions_customer_id_fkey', 'c'",
      "'lead_conversions_branch_id_fkey', 'n'",
      "'ix_lead_conversions_customer'",
      "'ix_lead_conversions_tenant_created'",
      'relforcerowsecurity',
      'tenant_iso_lead_conversions',
    ]) {
      assert.ok(probes.includes(probe), `check-migrations.js is missing the probe: ${probe}`);
    }
  });

  it('registers the mobile reliability foundation before RLS with an exact transaction contract', () => {
    const file = 'migrate-mobile-reliability.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();
    assert.equal(beforeRls.filter(name => name === file).length, 1);
    assert.equal(afterRls.includes(file), false);
    assert.ok(beforeRls.indexOf(file) > beforeRls.indexOf('migrate-movement.sql'));
    assert.match(sql, /^BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(sql, /CREATE TABLE IF NOT EXISTS anvatrix\.mobile_device_credentials/);
    assert.match(sql, /CREATE TABLE IF NOT EXISTS anvatrix\.mobile_pipeline_health/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS device_call_id_v2 TEXT/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS collector_state TEXT/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS alert_state TEXT NOT NULL DEFAULT 'healthy'/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS api_version TEXT/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS boot_generation BIGINT/);
    assert.match(sql, /ADD CONSTRAINT mobile_pipeline_health_alert_coherence_check/);
    assert.match(sql, /CREATE INDEX IF NOT EXISTS ix_mobile_pipeline_health_call_alerts/);
    assert.match(sql, /ALTER COLUMN collector_state SET DEFAULT 'collector_pending'/);
    assert.match(sql, /SET collector_state=CASE WHEN status='active' THEN 'collector_pending' ELSE NULL END\s+WHERE collector_state='pending'/);
    assert.match(sql, /VALIDATE CONSTRAINT movement_sessions_collector_state_check/);
    assert.match(sql, /COMMIT;$/);

    const rls = fs.readFileSync(path.join(dbDir, 'rls.sql'), 'utf8');
    for (const table of ['mobile_device_credentials', 'mobile_pipeline_health']) {
      assert.match(rls, new RegExp(`'${table}'`));
    }
  });

  it('probes every mobile reliability column type/null/default plus exact FK, RLS and grants', () => {
    const checker = fs.readFileSync(path.join(dbDir, 'check-migrations.js'), 'utf8');
    assert.match(checker, /const columnContractIs = async/);
    assert.match(checker, /format_type\(a\.atttypid,a\.atttypmod\)=\$3/);
    assert.match(checker, /a\.attnotnull=\$4/);
    assert.match(checker, /pg_get_expr\(d\.adbin,d\.adrelid\)/);

    const exactColumns = {
      mobile_device_credentials: [
        'id', 'tenant_id', 'user_id', 'device_install_id', 'platform', 'credential_hash',
        'previous_credential_hash', 'previous_valid_until', 'token_version', 'capabilities',
        'status', 'expires_at', 'last_used_at', 'revoked_at', 'revoke_reason', 'app_version',
        'created_at', 'updated_at',
      ],
      mobile_pipeline_health: [
        'id', 'tenant_id', 'user_id', 'device_install_id', 'pipeline', 'heartbeat_at',
        'last_attempt_at', 'last_success_at', 'status_code', 'backlog_count',
        'oldest_pending_at', 'permission_state', 'battery_restricted', 'provider_state',
        'worker_stop_reason', 'token_expires_at', 'app_version', 'api_version',
        'boot_generation', 'platform', 'alert_state',
        'degraded_since', 'employee_alerted_at', 'manager_alerted_at', 'created_at', 'updated_at',
      ],
      call_logs: ['device_call_id_v2', 'legacy_device_call_id'],
      movement_sessions: [
        'collector_state', 'collector_started_at', 'collector_last_heartbeat_at',
        'collector_failure_code', 'collector_device_install_id',
      ],
    };
    for (const [table, columns] of Object.entries(exactColumns)) {
      assert.match(checker, new RegExp(`${table}: \\[`));
      for (const column of columns) {
        assert.match(checker, new RegExp(`\\['${column}',`), `${table}.${column} exact contract`);
      }
    }

    for (const fk of [
      'mobile_device_credentials_tenant_id_fkey',
      'mobile_device_credentials_user_id_fkey',
      'mobile_pipeline_health_tenant_id_fkey',
      'mobile_pipeline_health_user_id_fkey',
    ]) {
      assert.match(checker, new RegExp(fk));
    }
    assert.match(checker, /foreignKeyContractIs\(fk\)/);
    assert.match(checker, /roles::text\[\]=ARRAY\['anvatrix_app'\]::text\[\]/);
    assert.match(checker, /roles::text\[\]=ARRAY\['anvatrix_platform_app'\]::text\[\]/);
    assert.match(checker, /exact tenant-app CRUD only/);
    assert.match(checker, /exact platform-app CRUD only/);
    assert.match(checker, /PUBLIC table privileges/);
  });
});

describe('strict migration report', () => {
  it('does not fail strict mode for optional performance observations', () => {
    assert.deepEqual(
      summarizeMigrationRows([
        ['required migration', true],
        ['pg_stat_statements installed', false, 'warning'],
        ['pg_stat_statements rows', false, 'warning'],
      ]),
      { missing: 0, warnings: 2 },
    );
    assert.deepEqual(
      summarizeMigrationRows([['required migration', false], ['optional observation', false, 'warning']]),
      { missing: 1, warnings: 1 },
    );

    const checker = fs.readFileSync(path.join(dbDir, 'check-migrations.js'), 'utf8');
    assert.match(checker, /pg_stat_statements installed', pss, 'warning'/);
    assert.match(checker, /pg_stat_statements rows[\s\S]*st\.n > 0, 'warning'/);
  });
});

describe('repeat-run SQL safety', () => {
  it('runs the historical webhook fan-out backfill only when the marker column is first created', () => {
    const sql = fs.readFileSync(path.join(dbDir, 'migrate-webhook-deliveries.sql'), 'utf8');
    const deliveryTableAt = sql.indexOf('CREATE TABLE IF NOT EXISTS anvatrix.webhook_deliveries');
    const markerAt = sql.indexOf("pg_advisory_xact_lock(hashtextextended('anvatrix:migrate-webhook-deliveries'");
    const markerBlock = sql.slice(markerAt, deliveryTableAt);
    const guarded = markerBlock.match(
      /IF NOT EXISTS\s*\([\s\S]*?column_name\s*=\s*'webhook_fanned_at'[\s\S]*?\)\s*THEN([\s\S]*?)END IF;/i,
    );

    assert.ok(markerAt >= 0 && markerAt < deliveryTableAt, 'domain marker DDL must precede delivery-table DDL');
    assert.ok(guarded, 'first-install marker guard must exist');
    assert.match(guarded[1], /ALTER TABLE anvatrix\.domain_events ADD COLUMN webhook_fanned_at/i);
    assert.match(guarded[1], /UPDATE anvatrix\.domain_events SET webhook_fanned_at\s*=\s*now\(\)/i);
    assert.equal(
      (sql.match(/UPDATE\s+anvatrix\.domain_events\s+SET\s+webhook_fanned_at\s*=/gi) || []).length,
      1,
    );
    assert.doesNotMatch(sql, /LOCK TABLE\s+anvatrix\.domain_events\s+IN ACCESS EXCLUSIVE MODE/i);
  });

  it('keeps every repeatable consent constraint at the exact current source superset', () => {
    const expectedSources = [
      'bulk_import', 'google_sheets', 'system', 'ui', 'web_form', 'webhook', 'whatsapp_stop',
    ];
    for (const file of ['migrate-lead-forms.sql', 'migrate-google-sheets.sql', 'migrate-lead-webhooks.sql']) {
      const sql = fs.readFileSync(path.join(dbDir, file), 'utf8');
      const definition = sql.match(
        /ADD CONSTRAINT consent_audit_log_source_check\s+CHECK\s*\(source IN\s*\(([^)]+)\)\)\s+NOT VALID\s*;/i,
      );
      const dropAt = sql.indexOf('DROP CONSTRAINT IF EXISTS consent_audit_log_source_check');

      assert.ok(definition, `${file} must add the repeat-safe NOT VALID constraint`);
      assert.ok(dropAt >= 0 && dropAt < definition.index, `${file} must drop the old constraint before adding it`);
      const sources = [...definition[1].matchAll(/'([^']+)'/g)].map((match) => match[1]).sort();
      assert.deepEqual(sources, expectedSources, `${file} must retain the complete source set`);
    }
  });

  it('registers the call hangup-clock columns after RLS and never rewrites occurred_at', () => {
    const file = 'migrate-call-logs-call-timing.sql';
    const sql = fs.readFileSync(path.join(dbDir, file), 'utf8').trim();
    assert.equal(afterRls.filter((name) => name === file).length, 1);
    assert.equal(beforeRls.includes(file), false);
    assert.ok(afterRls.indexOf(file) > afterRls.indexOf('migrate-call-logs-recording-expected.sql'));

    const executable = sql
      .split(/\r?\n/)
      .filter((line) => !/^\s*--/.test(line) && line.trim() !== '')
      .join('\n');
    assert.match(executable, /^BEGIN;\r?\nSET LOCAL search_path = anvatrix, public;/);
    assert.match(executable, /COMMIT;$/);
    assert.match(executable, /ADD COLUMN IF NOT EXISTS started_at TIMESTAMPTZ/);
    assert.match(executable, /ADD COLUMN IF NOT EXISTS ended_at TIMESTAMPTZ/);
    assert.match(executable, /ADD COLUMN IF NOT EXISTS connected_at TIMESTAMPTZ/);
    assert.match(executable, /ADD COLUMN IF NOT EXISTS timing_source TEXT/);
    assert.match(executable, /DROP CONSTRAINT IF EXISTS call_logs_call_timing_range_check/);
    assert.match(executable, /DROP CONSTRAINT IF EXISTS call_logs_timing_source_check/);
    assert.match(executable, /'phone_state', 'call_log_inferred'/);
    assert.doesNotMatch(executable, /occurred_at/);
    assert.doesNotMatch(executable, /^\s*UPDATE\s+anvatrix\.call_logs/im);
  });
});
