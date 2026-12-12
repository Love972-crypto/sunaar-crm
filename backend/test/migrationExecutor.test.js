'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { inspect } = require('node:util');

const {
  DEFAULT_MAX_ATTEMPTS,
  MIGRATION_SEARCH_PATH_SQL,
  executeMigrationSql,
  isRetryablePostgresError,
  retryDelayMs,
} = require('../db/migration-executor');
const {
  directDatabaseHost,
  directDatabaseUrl,
  ownerDatabaseEndpoint,
  runtimeSessionDatabaseEndpoint,
} = require('../src/config');

const dbDir = path.resolve(__dirname, '..', 'db');

function fakeLogger() {
  const warnings = [];
  return {
    warnings,
    warn(fields, message) {
      warnings.push({ fields, message });
    },
  };
}

function fakePool(handlers) {
  const clients = [];
  let connectCount = 0;
  return {
    clients,
    get connectCount() { return connectCount; },
    async connect() {
      const handler = handlers[connectCount] || handlers.at(-1);
      connectCount += 1;
      const queries = [];
      const client = {
        queries,
        releases: 0,
        releaseArgs: [],
        async query(sql) {
          queries.push(sql);
          return handler(sql, queries.length);
        },
        release(destroy) {
          this.releases += 1;
          this.releaseArgs.push(destroy);
        },
      };
      clients.push(client);
      return client;
    },
  };
}

describe('migration SQL executor', () => {
  it('derives a direct Neon endpoint for owner migration connections', () => {
    assert.equal(
      directDatabaseHost('ep-blue-pooler.ap-southeast-1.aws.neon.tech'),
      'ep-blue.ap-southeast-1.aws.neon.tech',
    );
    assert.equal(directDatabaseHost('localhost'), 'localhost');
    assert.equal(
      directDatabaseHost('db-pooler.internal.example'),
      'db-pooler.internal.example',
    );

    const direct = new URL(directDatabaseUrl(
      'postgresql://owner:p-pooler@ep-blue-pooler.ap-southeast-1.aws.neon.tech/db?sslmode=require',
    ));
    assert.equal(direct.hostname, 'ep-blue.ap-southeast-1.aws.neon.tech');
    assert.equal(direct.password, 'p-pooler');

    assert.deepEqual(ownerDatabaseEndpoint({
      DATABASE_URL_UNPOOLED: 'postgresql://owner:secret@explicit.example:6543/owner_db',
      PGHOST_UNPOOLED: 'explicit-host.example',
      PGHOST: 'ep-shared-pooler.ap-southeast-1.aws.neon.tech',
      DATABASE_URL: 'postgresql://app:secret@fallback.example/app_db',
    }), {
      connectionString: 'postgresql://owner:secret@explicit.example:6543/owner_db',
      host: undefined,
    });
    assert.deepEqual(ownerDatabaseEndpoint({
      PGHOST_UNPOOLED: 'db-pooler.internal.example',
      PGHOST: 'ep-shared-pooler.ap-southeast-1.aws.neon.tech',
    }), {
      connectionString: undefined,
      host: 'db-pooler.internal.example',
    });
    assert.deepEqual(ownerDatabaseEndpoint({
      PGHOST: 'ep-shared-pooler.ap-southeast-1.aws.neon.tech',
    }), {
      connectionString: undefined,
      host: 'ep-shared.ap-southeast-1.aws.neon.tech',
    });
  });

  it('derives a direct Meta session endpoint without inheriting owner credentials', () => {
    const explicit = runtimeSessionDatabaseEndpoint({
      DATABASE_URL_UNPOOLED:
        'postgresql://neondb_owner:owner-secret@ep-direct.ap-southeast-1.aws.neon.tech/db',
      PGHOST: 'ep-pooled-pooler.ap-southeast-1.aws.neon.tech',
    }, {
      connectionString:
        'postgresql://anvatrix_platform_app:runtime-secret@ep-pooled-pooler.ap-southeast-1.aws.neon.tech/db',
      host: 'ep-pooled-pooler.ap-southeast-1.aws.neon.tech',
      user: 'anvatrix_platform_app',
      password: 'runtime-secret',
    });
    const explicitUrl = new URL(explicit.connectionString);
    assert.equal(explicit.host, undefined);
    assert.equal(explicitUrl.hostname, 'ep-direct.ap-southeast-1.aws.neon.tech');
    assert.equal(explicitUrl.username, 'anvatrix_platform_app');
    assert.equal(explicitUrl.password, 'runtime-secret');

    assert.deepEqual(runtimeSessionDatabaseEndpoint({
      PGHOST_UNPOOLED: 'ep-explicit-pooler.ap-southeast-1.aws.neon.tech',
    }, {
      host: 'ep-fallback-pooler.ap-southeast-1.aws.neon.tech',
      user: 'anvatrix_platform_app',
      password: 'runtime-secret',
    }), {
      connectionString: undefined,
      host: 'ep-explicit.ap-southeast-1.aws.neon.tech',
    });

    assert.deepEqual(runtimeSessionDatabaseEndpoint({}, {
      host: 'ep-fallback-pooler.ap-southeast-1.aws.neon.tech',
      user: 'anvatrix_platform_app',
      password: 'runtime-secret',
    }), {
      connectionString: undefined,
      host: 'ep-fallback.ap-southeast-1.aws.neon.tech',
    });

    const ownerSecret = 'OWNER_SECRET_SHOULD_NOT_LOG';
    assert.throws(
      () => runtimeSessionDatabaseEndpoint({
        DATABASE_URL_UNPOOLED:
          `postgresql://neondb_owner:${ownerSecret}@/db?host=ep-direct.neon.tech`,
      }, {
        user: 'anvatrix_platform_app',
        password: 'runtime-secret',
      }),
      (error) => error
        && error.code === 'invalid_meta_session_database_url'
        && !inspect(error).includes(ownerSecret),
    );
  });

  it('applies search_path and the SQL file in one protocol query', async () => {
    const pool = fakePool([async () => ({ rows: [] })]);
    const logger = fakeLogger();

    await executeMigrationSql({
      pool,
      sql: 'SELECT 1;',
      file: 'migrate-example.sql',
      logger,
      sleepFn: async () => {},
      random: () => 0,
    });

    assert.equal(pool.connectCount, 1);
    assert.deepEqual(pool.clients[0].queries, [
      `${MIGRATION_SEARCH_PATH_SQL};\nSELECT 1;`,
    ]);
    assert.equal(pool.clients[0].releases, 1);
    assert.deepEqual(logger.warnings, []);
  });

  for (const code of ['40P01', '40001']) {
    it(`retries transient PostgreSQL ${code} after rollback and a new pool checkout`, async () => {
      const failure = Object.assign(new Error('transient database conflict'), {
        code,
        detail: 'test detail',
      });
      const pool = fakePool([
        async (sql) => {
          if (sql !== 'ROLLBACK') throw failure;
          return { rows: [] };
        },
        async () => ({ rows: [] }),
      ]);
      const logger = fakeLogger();
      const sleeps = [];

      await executeMigrationSql({
        pool,
        sql: 'SELECT 1;',
        file: 'migrate-example.sql',
        logger,
        sleepFn: async (delayMs) => sleeps.push(delayMs),
        random: () => 0,
      });

      const wrapped = `${MIGRATION_SEARCH_PATH_SQL};\nSELECT 1;`;
      assert.equal(pool.connectCount, 2);
      assert.deepEqual(pool.clients.map((client) => client.queries), [
        [wrapped, 'ROLLBACK'],
        [wrapped],
      ]);
      assert.deepEqual(pool.clients.map((client) => client.releases), [1, 1]);
      assert.deepEqual(sleeps, [500]);
      assert.equal(logger.warnings.length, 1);
      assert.deepEqual(logger.warnings[0].fields, {
        file: 'migrate-example.sql',
        code,
        err: 'transient database conflict',
        detail: 'test detail',
        hint: undefined,
        table: undefined,
        constraint: undefined,
        attempt: 1,
        maxAttempts: DEFAULT_MAX_ATTEMPTS,
        retryInMs: 500,
      });
    });
  }

  it('does not retry deterministic SQL errors', async () => {
    const failure = Object.assign(new Error('syntax error'), { code: '42601' });
    const pool = fakePool([async (sql) => {
      if (sql !== 'ROLLBACK') throw failure;
      return { rows: [] };
    }]);
    const logger = fakeLogger();
    const sleeps = [];

    await assert.rejects(
      executeMigrationSql({
        pool,
        sql: 'BROKEN SQL;',
        file: 'migrate-broken.sql',
        logger,
        sleepFn: async (delayMs) => sleeps.push(delayMs),
        random: () => 0,
      }),
      (error) => error === failure && error.migrationAttempts === 1,
    );

    assert.equal(pool.connectCount, 1);
    assert.deepEqual(pool.clients[0].queries, [
      `${MIGRATION_SEARCH_PATH_SQL};\nBROKEN SQL;`,
      'ROLLBACK',
    ]);
    assert.equal(pool.clients[0].releases, 1);
    assert.deepEqual(sleeps, []);
    assert.deepEqual(logger.warnings, []);
  });

  it('destroys a failed client when rollback cannot normalize it', async () => {
    const failure = Object.assign(new Error('deadlock detected'), { code: '40P01' });
    const rollbackFailure = Object.assign(new Error('connection lost'), { code: '08006' });
    const pool = fakePool([
      async (sql) => {
        if (sql === 'ROLLBACK') throw rollbackFailure;
        throw failure;
      },
      async () => ({ rows: [] }),
    ]);
    const logger = fakeLogger();

    await executeMigrationSql({
      pool,
      sql: 'SELECT 1;',
      file: 'migrate-example.sql',
      logger,
      sleepFn: async () => {},
      random: () => 0,
    });

    assert.equal(pool.connectCount, 2);
    assert.deepEqual(pool.clients[0].queries, [
      `${MIGRATION_SEARCH_PATH_SQL};\nSELECT 1;`,
      'ROLLBACK',
    ]);
    assert.deepEqual(pool.clients[0].releaseArgs, [true]);
    assert.deepEqual(pool.clients[1].releaseArgs, [false]);
  });

  it('stops after the bounded retry limit and preserves the original error', async () => {
    const failure = Object.assign(new Error('deadlock detected'), { code: '40P01' });
    const handler = async (sql) => {
      if (sql !== 'ROLLBACK') throw failure;
      return { rows: [] };
    };
    const pool = fakePool([handler]);
    const logger = fakeLogger();
    const sleeps = [];

    await assert.rejects(
      executeMigrationSql({
        pool,
        sql: 'SELECT 1;',
        file: 'migrate-example.sql',
        logger,
        sleepFn: async (delayMs) => sleeps.push(delayMs),
        random: () => 0,
      }),
      (error) => error === failure && error.migrationAttempts === DEFAULT_MAX_ATTEMPTS,
    );

    assert.equal(pool.connectCount, DEFAULT_MAX_ATTEMPTS);
    assert.deepEqual(sleeps, [500, 1000, 2000]);
    assert.deepEqual(logger.warnings.map(({ fields }) => fields.attempt), [1, 2, 3]);
    for (const client of pool.clients) {
      assert.equal(client.releases, 1);
      assert.equal(client.queries.at(-1), 'ROLLBACK');
    }
  });

  it('uses a capped exponential delay with bounded jitter', () => {
    assert.deepEqual([1, 2, 3, 4, 9].map((attempt) => retryDelayMs(attempt, () => 0)), [
      500, 1000, 2000, 4000, 4000,
    ]);
    assert.ok(retryDelayMs(9, () => 0.999999) < 5000);
    assert.equal(isRetryablePostgresError({ code: '40P01' }), true);
    assert.equal(isRetryablePostgresError({ code: '40001' }), true);
    assert.equal(isRetryablePostgresError({ code: '42704' }), false);
  });
});

describe('repeatable migration SQL contracts', () => {
  it('keeps extension-dependent D203 indexes inside the required search path', () => {
    const sql = fs.readFileSync(path.join(dbDir, 'migrate-d203-indexes.sql'), 'utf8');
    assert.match(sql, /BEGIN;\s+SET LOCAL search_path = anvatrix, public;/);
  });

  it('keeps leave policy tenant-authored and repeat-safe', () => {
    const sql = fs.readFileSync(path.join(dbDir, 'migrate-leave-policy.sql'), 'utf8');
    assert.match(sql, /BEGIN;\s+SET LOCAL search_path = anvatrix, public;/);
    assert.match(sql, /format_type\(attribute\.atttypid, attribute\.atttypmod\)/);
    assert.match(sql, /attribute\.attrelid='anvatrix\.leave_types'::regclass/);
    assert.match(sql, /IF NOT FOUND THEN\s+ALTER TABLE anvatrix\.leave_types\s+ADD COLUMN is_active BOOLEAN NOT NULL DEFAULT TRUE;/);
    assert.match(sql, /IF column_default_norm <> 'true' THEN\s+ALTER TABLE anvatrix\.leave_types\s+ALTER COLUMN is_active SET DEFAULT TRUE;/);
    assert.match(sql, /IF NOT column_not_null THEN\s+UPDATE anvatrix\.leave_types\s+SET is_active=TRUE\s+WHERE is_active IS NULL;\s+ALTER TABLE anvatrix\.leave_types\s+ALTER COLUMN is_active SET NOT NULL;/);
    assert.match(sql, /IF NOT FOUND THEN\s+ALTER TABLE anvatrix\.leave_types\s+ADD COLUMN accrual_every_n_present_days INTEGER;/);
    assert.match(sql, /IF column_default_norm <> '' THEN\s+ALTER TABLE anvatrix\.leave_types\s+ALTER COLUMN accrual_every_n_present_days DROP DEFAULT;/);
    assert.match(sql, /IF column_not_null THEN\s+ALTER TABLE anvatrix\.leave_types\s+ALTER COLUMN accrual_every_n_present_days DROP NOT NULL;/);
    assert.match(sql, /ELSIF column_type <> 'boolean' THEN\s+RAISE EXCEPTION USING\s+ERRCODE='42804'/);
    assert.match(sql, /ELSIF column_type <> 'integer' THEN\s+RAISE EXCEPTION USING\s+ERRCODE='42804'/);
    assert.doesNotMatch(sql, /ALTER COLUMN (?:is_active|accrual_every_n_present_days) TYPE/i,
      'incompatible types must not be coerced automatically');
    assert.match(sql, /pg_get_constraintdef/);
    assert.match(sql, /c\.convalidated/);
    assert.doesNotMatch(sql, /INSERT INTO anvatrix\.leave_types/i,
      'repeat migration must not recreate a company leave type');
    assert.match(sql, /COMMIT;\s*$/);

    const checker = fs.readFileSync(path.join(dbDir, 'check-migrations.js'), 'utf8');
    assert.match(checker, /leave_types\.is_active exact boolean\/not-null\/default-true/);
    assert.match(checker, /leave_types\.accrual_every_n_present_days exact nullable integer/);
    assert.match(checker, /chk_leave_types_earned_n exact validated positive-or-null check/);
  });

  it('converges COMP_OFF identity and exact non-cascading leave history FKs', () => {
    const sql = fs.readFileSync(
      path.join(dbDir, 'migrate-leave-type-lifecycle.sql'),
      'utf8',
    );
    assert.match(sql, /BEGIN;\s+SET LOCAL search_path = anvatrix, public;/);
    assert.match(sql, /INSERT INTO anvatrix\.leave_types[\s\S]*'COMP_OFF', 'Comp Off', TRUE, FALSE/);
    assert.match(sql, /WHERE NOT EXISTS \([\s\S]*leave_type\.tenant_id=tenant\.id[\s\S]*leave_type\.key='COMP_OFF'/);
    assert.match(sql, /ON CONFLICT \(tenant_id, key\) DO NOTHING/);

    const seedEnd = sql.indexOf('DO $leave_type_history_fks$');
    assert.ok(seedEnd > 0, 'history-FK repair block must follow the identity catch-up');
    const seedSql = sql.slice(sql.indexOf('INSERT INTO anvatrix.leave_types'), seedEnd);
    assert.doesNotMatch(seedSql, /DO UPDATE/i, 'existing tenant policy must win');
    assert.doesNotMatch(seedSql, /UPDATE\s+anvatrix\.leave_types/i,
      'catch-up must not rewrite an existing COMP_OFF row');

    for (const constraint of [
      'leave_requests_tenant_leave_type_fk',
      'leave_balances_tenant_leave_type_fk',
      'ela_tenant_leave_type_fk',
      'lamc_tenant_leave_type_fk',
    ]) {
      assert.match(sql, new RegExp(constraint), constraint);
    }
    for (const exactCatalogGuard of [
      /FROM pg_constraint AS fk/,
      /fk\.contype='f'/,
      /fk\.confrelid='anvatrix\.leave_types'::regclass/,
      /fk\.confdeltype='r'/,
      /fk\.confupdtype='a'/,
      /fk\.confmatchtype='s'/,
      /NOT fk\.condeferrable/,
      /NOT fk\.condeferred/,
      /fk\.convalidated/,
      /fk\.conkey=ARRAY\[/,
      /fk\.confkey=ARRAY\[/,
    ]) {
      assert.match(sql, exactCatalogGuard);
    }
    assert.match(sql, /LOCK TABLE anvatrix\.leave_types IN SHARE ROW EXCLUSIVE MODE/);
    assert.match(sql, /FOREIGN KEY \(tenant_id, leave_type_id\)/);
    assert.match(sql, /REFERENCES anvatrix\.leave_types \(tenant_id, id\) MATCH SIMPLE/);
    assert.match(sql, /ON UPDATE NO ACTION ON DELETE RESTRICT NOT DEFERRABLE NOT VALID/);
    assert.match(sql, /VALIDATE CONSTRAINT %I/);
    assert.match(sql, /ERRCODE='23503'/);
    assert.match(sql, /COMMIT;\s*$/);

    const checker = fs.readFileSync(path.join(dbDir, 'check-migrations.js'), 'utf8');
    assert.match(checker, /compositeForeignKeyContractIs/);
    assert.match(checker, /key='COMP_OFF'/);
    assert.match(checker, /NOT EXISTS \(/);
    for (const constraint of [
      'leave_requests_tenant_leave_type_fk',
      'leave_balances_tenant_leave_type_fk',
      'ela_tenant_leave_type_fk',
      'lamc_tenant_leave_type_fk',
    ]) {
      assert.match(checker, new RegExp(constraint), `${constraint} exact checker probe`);
    }
    assert.match(checker, /fk\.confdeltype=\$6/);
    assert.match(checker, /deleteAction: 'r'/);
    assert.match(checker, /convalidated/);
    assert.match(checker, /NOT fk\.condeferrable/);
  });

  it('makes the leave legacy repair a catalog-guarded repeat-run no-op', () => {
    const sql = fs.readFileSync(path.join(dbDir, 'migrate-leave-tables.sql'), 'utf8');
    assert.match(sql, /BEGIN;\s+SET LOCAL search_path = anvatrix, public;/);
    assert.match(sql, /fk_repair_needed BOOLEAN/);
    assert.match(sql, /c\.confdeltype = 'c'/);
    assert.match(sql, /c\.confupdtype = 'a'/);
    assert.match(sql, /c\.confmatchtype = 's'/);
    assert.match(sql, /c\.convalidated/);
    assert.match(sql, /catalog\.indisvalid/);
    assert.match(sql, /opclass\.opcdefault/);
    assert.match(sql, /LOCK TABLE anvatrix\.tenants IN SHARE ROW EXCLUSIVE MODE/);
    assert.doesNotMatch(sql, /ADD COLUMN IF NOT EXISTS gender/);
    assert.doesNotMatch(sql, /CREATE (UNIQUE )?INDEX IF NOT EXISTS/);
    assert.doesNotMatch(sql, /ALTER TABLE anvatrix\.holidays\s+DROP CONSTRAINT/);
    assert.match(sql, /COMMIT;\s*$/);

    const checker = fs.readFileSync(path.join(dbDir, 'check-migrations.js'), 'utf8');
    for (const invariant of [
      'users.gender',
      'holidays_tenant_id_fkey',
      'leave_types_tenant_id_fkey',
      'leave_balances_tenant_id_fkey',
      'leave_requests_tenant_id_fkey',
    ]) {
      assert.match(checker, new RegExp(invariant));
    }
    assert.match(checker, /foreignKeyContractIs/);
    assert.match(checker, /users\.gender exact nullable plain text/);
    assert.match(checker, /indexContractIs/);
  });
});
