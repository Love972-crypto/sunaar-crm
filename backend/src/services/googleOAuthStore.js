'use strict';
// ============================================================================
// Durable Google OAuth handoff store (Day 116 · Google Sheets lead sync).
//
// Mirrors services/facebookOAuthStore.js: /oauth/start (authed) writes a 'started' session keyed by
// an opaque state id; the PUBLIC /oauth/callback validates that state (anti-CSRF), exchanges the code,
// writes the ENCRYPTED tokens to channel_connections, then markReady() flips this row to 'ready' with
// the account email; the SPA reads the result by id on /oauth/complete. Unlike the FB store this
// carries NO encrypted payload — the tokens live on channel_connections, not here. Survives PM2
// reloads / a callback+complete hitting different workers.
// ============================================================================
const { adminPool } = require('../db');

const REG = "SELECT to_regclass('anvatrix.google_oauth_sessions') AS t";
let _tableReadyMemo = false;

async function tableReady(queryable = adminPool) {
  if (_tableReadyMemo) return true;
  const { rows } = await queryable.query(REG);
  if (rows[0].t) _tableReadyMemo = true;
  return !!rows[0].t;
}

async function pruneExpired() {
  if (!(await tableReady(adminPool))) return;
  await adminPool.query("DELETE FROM anvatrix.google_oauth_sessions WHERE expires_at <= now()");
}

async function createStarted({ id, tenantId, userId, expiresAt }) {
  await adminPool.query(
    `INSERT INTO anvatrix.google_oauth_sessions
       (id, tenant_id, user_id, status, expires_at, updated_at)
     VALUES ($1, $2, $3, 'started', $4, now())
     ON CONFLICT (id) DO UPDATE SET
       tenant_id     = EXCLUDED.tenant_id,
       user_id       = EXCLUDED.user_id,
       account_email = NULL,
       last_error    = NULL,
       status        = 'started',
       expires_at    = EXCLUDED.expires_at,
       updated_at    = now()`,
    [id, tenantId, userId, expiresAt],
  );
}

async function getStarted(id) {
  if (!id || !(await tableReady(adminPool))) return null;
  const { rows } = await adminPool.query(
    `SELECT id, tenant_id, user_id, expires_at
       FROM anvatrix.google_oauth_sessions
      WHERE id = $1 AND status = 'started' AND expires_at > now()`,
    [id],
  );
  const row = rows[0];
  if (!row) return null;
  return { id: row.id, tenantId: row.tenant_id, userId: row.user_id, expiresAt: row.expires_at };
}

// Flip a started session to 'ready' (the tokens were already written to channel_connections). The
// status='started' guard makes a replayed callback a no-op.
async function markReady({ id, accountEmail = null, expiresAt }) {
  const { rowCount } = await adminPool.query(
    `UPDATE anvatrix.google_oauth_sessions
        SET status = 'ready', account_email = $2, last_error = NULL, expires_at = $3, updated_at = now()
      WHERE id = $1 AND status = 'started' AND expires_at > now()`,
    [id, accountEmail, expiresAt],
  );
  return rowCount > 0;
}

// Record a callback failure so the SPA can show a real reason instead of a silent dead-end.
async function markError({ id, error, expiresAt }) {
  if (!(await tableReady(adminPool))) return false;
  const { rowCount } = await adminPool.query(
    `UPDATE anvatrix.google_oauth_sessions
        SET status = 'error', last_error = $2, expires_at = $3, updated_at = now()
      WHERE id = $1 AND expires_at > now()`,
    [id, String(error || 'oauth_failed').slice(0, 500), expiresAt],
  );
  return rowCount > 0;
}

// The SPA reads the outcome by result id after the browser returns. Returns 'ready'/'error' state.
async function getResult(id) {
  if (!id || !(await tableReady(adminPool))) return null;
  const { rows } = await adminPool.query(
    `SELECT id, tenant_id, user_id, account_email, status, last_error, expires_at
       FROM anvatrix.google_oauth_sessions
      WHERE id = $1 AND status IN ('ready', 'error') AND expires_at > now()`,
    [id],
  );
  const row = rows[0];
  if (!row) return null;
  return {
    id: row.id,
    tenantId: row.tenant_id,
    userId: row.user_id,
    accountEmail: row.account_email,
    status: row.status,
    lastError: row.last_error,
  };
}

async function deleteSession(id) {
  if (!(await tableReady(adminPool))) return;
  await adminPool.query("DELETE FROM anvatrix.google_oauth_sessions WHERE id = $1", [id]);
}

module.exports = {
  tableReady, pruneExpired, createStarted, getStarted, markReady, markError, getResult, deleteSession,
};
