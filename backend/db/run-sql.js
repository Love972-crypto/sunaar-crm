// Apply ONE ad-hoc .sql migration file with OWNER privileges (DDL needs the owner
// role — anvatrix_app can't CREATE/ALTER). Mirrors db/migrate.js, but for the one-time
// migration files instead of schema.sql/rls.sql.
//
//   node db/run-sql.js migrate-prevent-duplicate-names.sql
//   node db/run-sql.js migrate-gst-invoice-tables.sql
//   node db/run-sql.js migrate-dunning-state.sql
//
// The file path is resolved relative to db/ (or pass an absolute path). Migration
// files are idempotent, so whole-file deadlock/serialization retries are safe.
// migration-executor.js also applies the canonical search_path in the same query.
const fs = require('fs');
const path = require('path');
const { makeOwnerPool } = require('../src/db');
const logger = require('../src/logger');
const { executeMigrationSql } = require('./migration-executor');

async function main() {
  const arg = process.argv[2];
  if (!arg) {
    console.error('Usage: node db/run-sql.js <file.sql>   (relative to db/, or absolute)');
    process.exitCode = 1;
    return;
  }
  const file = path.isAbsolute(arg) ? arg : path.join(__dirname, arg);
  if (!fs.existsSync(file)) {
    console.error(`[run-sql] file not found: ${file}`);
    process.exitCode = 1;
    return;
  }

  const sql = fs.readFileSync(file, 'utf8');
  const pool = makeOwnerPool();
  try {
    await executeMigrationSql({
      pool,
      sql,
      file: path.basename(file),
      logger,
    });
    logger.info({ file: path.basename(file) }, '[run-sql] applied OK');
  } catch (e) {
    logger.error({
      file: path.basename(file),
      code: e.code,
      err: e.message,
      detail: e.detail,
      hint: e.hint,
      schema: e.schema,
      table: e.table,
      constraint: e.constraint,
      routine: e.routine,
      attempts: e.migrationAttempts,
    }, '[run-sql] failed');
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
}

if (require.main === module) main();

module.exports = { main };
