// Applies db/schema.sql to the configured database. With `--rls`, also applies
// db/rls.sql (deliberate, separate step — see that file's header).
//
//   npm run migrate        → schema only
//   npm run migrate:rls    → schema + RLS
//
// Both files are idempotent, so re-running is safe. The shared migration executor
// supplies the canonical search_path and bounded deadlock/serialization retries.
const fs = require('fs');
const path = require('path');
const { makeOwnerPool } = require('../src/db');
const logger = require('../src/logger');
const { executeMigrationSql } = require('./migration-executor');

async function applyFile(pool, file) {
  const sql = fs.readFileSync(path.join(__dirname, file), 'utf8');
  await executeMigrationSql({ pool, sql, file, logger });
  logger.info({ file }, '[migrate] applied');
}

async function main() {
  const withRls = process.argv.includes('--rls');
  // Schema + RLS DDL require owner privileges (CREATE/ALTER/GRANT/CREATE POLICY);
  // anvatrix_app cannot run these. Open the owner pool on demand, for this CLI run only.
  const pool = makeOwnerPool();
  try {
    await applyFile(pool, 'schema.sql');
    if (withRls) await applyFile(pool, 'rls.sql');
    logger.info({ rls: withRls }, '[migrate] done');
  } catch (e) {
    logger.error({
      code: e.code,
      err: e.message,
      detail: e.detail,
      hint: e.hint,
      schema: e.schema,
      table: e.table,
      constraint: e.constraint,
      routine: e.routine,
      attempts: e.migrationAttempts,
    }, '[migrate] failed');
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
}

if (require.main === module) main();

module.exports = { applyFile, main };
