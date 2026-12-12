const { Pool } = require('pg');
const { config } = require('./config');
const logger = require('./logger');

// Prefer explicit PG* fields (the .env keeps these parsed out for Neon); fall
// back to a single connection string. SSL is auto-detected in config — Neon
// requires TLS, local Postgres does not.
// Build a node-pg pool config from one of config's DB identity descriptors.
// Prefers discrete host/port fields (how Neon is wired in .env); falls back to a
// single connection string. SSL is auto-detected in config — Neon requires TLS.
function buildPoolConfig(dbConf) {
  const ssl = dbConf.ssl ? { rejectUnauthorized: false } : false;
  const cfg = dbConf.host
    ? {
        host: dbConf.host,
        port: dbConf.port,
        database: dbConf.database,
        user: dbConf.user,
        password: dbConf.password,
        max: dbConf.max,
        ssl,
      }
    : { connectionString: dbConf.connectionString, max: dbConf.max, ssl };
  // Day 79 (load hardening): without connectionTimeoutMillis, node-pg waits FOREVER for a free
  // connection — under a webhook burst, callers past `max` queue indefinitely (the original
  // connection still held), the request hangs until the BSP's own HTTP timeout retries, and every
  // sweeper sharing this pool stalls too. Bound it so exhaustion fast-fails cleanly. statement_timeout
  // caps a single wedged query. Both are opt-in per identity (the owner/migration pool sets neither).
  if (dbConf.connTimeoutMs) cfg.connectionTimeoutMillis = dbConf.connTimeoutMs;
  if (dbConf.statementTimeoutMs) cfg.statement_timeout = dbConf.statementTimeoutMs;
  if (dbConf.applicationName) cfg.application_name = dbConf.applicationName;
  return cfg;
}

// Runtime pools for the running server (Finalblueprint §6.5):
//   pool      → anvatrix_app, the RLS-enforced role. withTenant()/tenantContext
//               connect here; every query is filtered to app.tenant_id once
//               db/rls.sql is applied.
//   adminPool → anvatrix_platform_app, the cross-tenant/admin identity for pre-auth /
//               token / cross-tenant / platform_users queries that have NO tenant
//               context. It sees all rows via permissive platform_all_* RLS policies
//               (NOT the BYPASSRLS attribute — Neon's non-superuser owner can't grant
//               that). NEVER use this inside a tenant request handler.
// Pre-cutover both resolve to the same owner creds (which have BYPASSRLS), so
// behaviour is unchanged until the dedicated roles + env vars exist.
const pool = new Pool(buildPoolConfig(config.db));
const adminPool = new Pool(buildPoolConfig(config.dbAdmin));
// Meta ownership/subscription workflows use session-scoped advisory locks across
// bounded provider calls. They MUST use the direct endpoint: Neon's transaction
// pooler can run acquire/unlock on different PostgreSQL backends and strand the
// lock. Keeping this separate also prevents lock contention from starving auth.
const metaSessionPool = new Pool(buildPoolConfig(config.dbMetaSession));

pool.on('error', (err) => {
  logger.error({ err: err.message }, '[pg] unexpected error on idle app client');
});
adminPool.on('error', (err) => {
  logger.error({ err: err.message }, '[pg] unexpected error on idle admin client');
});
metaSessionPool.on('error', (err) => {
  logger.error({ err: err.message }, '[pg] unexpected error on idle Meta session client');
});

// Owner-role pool (neondb_owner) for DDL + bootstrap. Created ON DEMAND by CLI
// scripts (migrate / seed) only — the long-running server must never hold owner
// creds. Callers own the returned pool's lifecycle (end() it when done).
function makeOwnerPool() {
  return new Pool(buildPoolConfig(config.dbOwner));
}

// Autocommit query on the RLS-enforced app pool. Safe ONLY for non-tenant reads
// (health, schema checks). Tenant data goes through withTenant()/req.db; pre-auth
// or cross-tenant work goes through adminQuery()/adminPool.
function query(text, params) {
  return pool.query(text, params);
}

// Autocommit query on the cross-tenant admin pool — for pre-auth / cross-tenant work.
function adminQuery(text, params) {
  return adminPool.query(text, params);
}

// Run `fn(client)` inside a transaction with RLS tenant context set. Every
// statement run on `client` sees only the given tenant's rows once db/rls.sql
// is applied. We use set_config(name, value, is_local => true) — the transaction-
// local form (equivalent to SET LOCAL), mandatory under pgBouncer/Neon pooling to
// avoid leaking context across multiplexed connections (Finalblueprint §5.3). A
// plain `SET LOCAL app.x = $1` can't be parameterized (it's a utility statement),
// so set_config() with a bind param is the correct equivalent — do NOT revert.
async function withTenant({ tenantId, userId, role }, fn) {
  if (!tenantId) throw new Error('withTenant: tenantId is required');
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query("SELECT set_config('app.tenant_id', $1, true)", [tenantId]);
    if (userId) await client.query("SELECT set_config('app.user_id', $1, true)", [userId]);
    if (role) await client.query("SELECT set_config('app.role', $1, true)", [role]);
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (e) {
    try {
      await client.query('ROLLBACK');
    } catch {
      /* ignore rollback failure */
    }
    throw e;
  } finally {
    client.release();
  }
}

module.exports = {
  pool,
  adminPool,
  metaSessionPool,
  query,
  adminQuery,
  withTenant,
  makeOwnerPool,
};
