'use strict';
// ============================================================================
// Durable Facebook OAuth handoff store.
//
// The Meta callback lands on the API host, then the browser returns to the CRM
// and the authenticated app calls /oauth/complete. Keeping that handoff in
// process memory is brittle under PM2 reloads, process switches, and deploys.
// This table-backed store persists only short-lived encrypted Page choices.
// ============================================================================
const { adminPool } = require('../db');
const { encrypt, decrypt } = require('./encrypt');

const REQUIRED_COLUMNS = Object.freeze([
  'id', 'tenant_id', 'user_id', 'desired_page_id', 'pages_enc', 'status', 'expires_at',
  'created_at', 'updated_at',
]);
const REG = `SELECT to_regclass('anvatrix.facebook_oauth_sessions') AS t,
  (SELECT count(*)::int FROM information_schema.columns
    WHERE table_schema='anvatrix' AND table_name='facebook_oauth_sessions'
      AND column_name=ANY($1::text[])) AS required_columns,
  (SELECT count(*)::int FROM information_schema.columns
    WHERE table_schema='anvatrix' AND table_name='facebook_oauth_sessions'
      AND (
        (column_name='id' AND data_type='text' AND is_nullable='NO') OR
        (column_name='tenant_id' AND data_type='uuid' AND is_nullable='NO') OR
        (column_name='user_id' AND data_type='uuid' AND is_nullable='NO') OR
        (column_name='desired_page_id' AND data_type='text' AND is_nullable='YES') OR
        (column_name='pages_enc' AND data_type='text' AND is_nullable='YES') OR
        (column_name='status' AND data_type='text' AND is_nullable='NO'
          AND column_default ILIKE '%started%') OR
        (column_name='expires_at' AND data_type='timestamp with time zone' AND is_nullable='NO') OR
        (column_name='created_at' AND data_type='timestamp with time zone' AND is_nullable='NO'
          AND column_default ILIKE '%now()%') OR
        (column_name='updated_at' AND data_type='timestamp with time zone' AND is_nullable='NO'
          AND column_default ILIKE '%now()%')
      )) AS contract_columns,
  EXISTS (
    SELECT 1 FROM pg_indexes
     WHERE schemaname='anvatrix' AND indexname='ix_fb_oauth_sessions_expiry'
       AND indexdef ILIKE '%USING btree (expires_at)%'
  ) AS expiry_index,
  EXISTS (
    SELECT 1 FROM pg_indexes
     WHERE schemaname='anvatrix' AND indexname='ix_fb_oauth_sessions_tenant_user'
       AND indexdef ILIKE '%USING btree (tenant_id, user_id, status)%'
  ) AS tenant_user_index,
  EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid=to_regclass('anvatrix.facebook_oauth_sessions') AND contype='p'
       AND pg_get_constraintdef(oid) ILIKE '%PRIMARY KEY (id)%'
  ) AS has_primary_key,
  EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid=to_regclass('anvatrix.facebook_oauth_sessions') AND contype='f'
       AND confrelid=to_regclass('anvatrix.tenants')
       AND confdeltype='c'
       AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (tenant_id)%'
  ) AS has_tenant_fk,
  EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid=to_regclass('anvatrix.facebook_oauth_sessions') AND contype='c'
       AND conname='fb_oauth_sessions_id_length_check'
       AND pg_get_constraintdef(oid) ILIKE '%length(id)%'
       AND pg_get_constraintdef(oid) ILIKE '%16%'
       AND pg_get_constraintdef(oid) ILIKE '%128%'
  ) AS has_id_check,
  EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid=to_regclass('anvatrix.facebook_oauth_sessions') AND contype='c'
       AND conname='fb_oauth_sessions_status_check'
       AND pg_get_constraintdef(oid) ILIKE '%status%'
       AND pg_get_constraintdef(oid) ILIKE '%started%'
       AND pg_get_constraintdef(oid) ILIKE '%ready%'
       AND pg_get_constraintdef(oid) ILIKE '%processing%'
  ) AS has_status_check,
  COALESCE((SELECT relrowsecurity FROM pg_class
    WHERE oid=to_regclass('anvatrix.facebook_oauth_sessions')), FALSE) AS rls_enabled,
  COALESCE((SELECT relforcerowsecurity FROM pg_class
    WHERE oid=to_regclass('anvatrix.facebook_oauth_sessions')), FALSE) AS rls_forced,
  EXISTS (SELECT 1 FROM pg_policies
    WHERE schemaname='anvatrix' AND tablename='facebook_oauth_sessions'
      AND policyname='tenant_iso_facebook_oauth_sessions') AS tenant_policy,
  EXISTS (SELECT 1 FROM pg_policies
    WHERE schemaname='anvatrix' AND tablename='facebook_oauth_sessions'
      AND policyname='platform_all_facebook_oauth_sessions') AS platform_policy,
  COALESCE(
    has_table_privilege(
      current_user, to_regclass('anvatrix.facebook_oauth_sessions'), 'SELECT'
    )
    AND has_table_privilege(
      current_user, to_regclass('anvatrix.facebook_oauth_sessions'), 'INSERT'
    )
    AND has_table_privilege(
      current_user, to_regclass('anvatrix.facebook_oauth_sessions'), 'UPDATE'
    )
    AND has_table_privilege(
      current_user, to_regclass('anvatrix.facebook_oauth_sessions'), 'DELETE'
    ),
    FALSE
  ) AS current_role_crud`;
let _tableReadyMemo = false;

async function tableReady(queryable = adminPool) {
  if (queryable === adminPool && _tableReadyMemo) return true;
  const { rows } = await queryable.query(REG, [REQUIRED_COLUMNS]);
  const row = rows[0] || {};
  const ready = !!row.t
    && row.required_columns === REQUIRED_COLUMNS.length
    && row.contract_columns === REQUIRED_COLUMNS.length
    && !!row.expiry_index
    && !!row.tenant_user_index
    && !!row.has_primary_key
    && !!row.has_tenant_fk
    && !!row.has_id_check
    && !!row.has_status_check
    && !!row.rls_enabled
    && !!row.rls_forced
    && !!row.tenant_policy
    && !!row.platform_policy
    && !!row.current_role_crud;
  if (ready && queryable === adminPool) _tableReadyMemo = true;
  return ready;
}

async function pruneExpired() {
  if (!(await tableReady(adminPool))) return;
  await adminPool.query(
    `DELETE FROM anvatrix.facebook_oauth_sessions
      WHERE expires_at <= now()`,
  );
}

async function createStarted({ id, tenantId, userId, desiredPageId = null, expiresAt }) {
  await adminPool.query(
    `INSERT INTO anvatrix.facebook_oauth_sessions
       (id, tenant_id, user_id, desired_page_id, status, expires_at, updated_at)
     VALUES ($1, $2, $3, $4, 'started', $5, now())
     ON CONFLICT (id) DO UPDATE SET
       tenant_id       = EXCLUDED.tenant_id,
       user_id         = EXCLUDED.user_id,
       desired_page_id = EXCLUDED.desired_page_id,
       pages_enc       = NULL,
       status          = 'started',
       expires_at      = EXCLUDED.expires_at,
       updated_at      = now()`,
    [id, tenantId, userId, desiredPageId, expiresAt],
  );
}

async function getStarted(id) {
  if (!(await tableReady(adminPool))) return null;
  const { rows } = await adminPool.query(
    `SELECT id, tenant_id, user_id, desired_page_id, expires_at
       FROM anvatrix.facebook_oauth_sessions
      WHERE id = $1
        AND status = 'started'
        AND expires_at > now()`,
    [id],
  );
  const row = rows[0];
  if (!row) return null;
  return {
    id: row.id,
    tenantId: row.tenant_id,
    userId: row.user_id,
    desiredPageId: row.desired_page_id,
    expiresAt: row.expires_at,
  };
}

async function markReady({ id, pages, metaUserRef = null, expiresAt }) {
  const pagesEnc = encrypt(JSON.stringify({
    pages: Array.isArray(pages) ? pages : [],
    metaUserRef: typeof metaUserRef === 'string' ? metaUserRef : null,
  }));
  const { rowCount } = await adminPool.query(
    `UPDATE anvatrix.facebook_oauth_sessions
        SET pages_enc = $2,
            status = 'ready',
            expires_at = $3,
            updated_at = now()
      WHERE id = $1
        AND status = 'started'
        AND expires_at > now()`,
    [id, pagesEnc, expiresAt],
  );
  return rowCount > 0;
}

function shapeReadyRow(row) {
  if (!row) return null;
  let pages = [];
  let metaUserRef = null;
  if (row.pages_enc) {
    const raw = decrypt(row.pages_enc);
    const parsed = JSON.parse(raw);
    // Backward compatible with results encrypted before the compliance linkage was added.
    if (Array.isArray(parsed)) {
      pages = parsed;
    } else if (parsed && typeof parsed === 'object') {
      pages = Array.isArray(parsed.pages) ? parsed.pages : [];
      metaUserRef = typeof parsed.metaUserRef === 'string' ? parsed.metaUserRef : null;
    }
  }
  return {
    id: row.id,
    tenantId: row.tenant_id,
    userId: row.user_id,
    desiredPageId: row.desired_page_id,
    pages: Array.isArray(pages) ? pages : [],
    metaUserRef,
    expiresAt: row.expires_at,
  };
}

// `processing` is intentionally terminal for this short-lived handoff. Once a
// completion has started, provider/database side effects may already have
// happened even if the caller never received the response. Reclaiming that
// result would therefore replay an ambiguous save. The user can start a fresh
// OAuth flow immediately; pruneExpired removes this row after its existing TTL.
async function getReady(id, queryable = adminPool) {
  if (!(await tableReady(queryable))) return null;
  const { rows } = await queryable.query(
    `SELECT id, tenant_id, user_id, desired_page_id, pages_enc, expires_at
       FROM anvatrix.facebook_oauth_sessions
      WHERE id = $1
        AND status = 'ready'
        AND expires_at > now()`,
    [id],
  );
  return shapeReadyRow(rows[0]);
}

async function getResultState(id, queryable = adminPool) {
  if (!(await tableReady(queryable))) return null;
  const { rows } = await queryable.query(
    `SELECT tenant_id,user_id,status,expires_at
       FROM anvatrix.facebook_oauth_sessions
      WHERE id=$1`,
    [id],
  );
  const row = rows[0];
  return row ? {
    tenantId: row.tenant_id,
    userId: row.user_id,
    status: row.status,
    expiresAt: row.expires_at,
  } : null;
}

async function claimReady({ id, tenantId, userId }, queryable = adminPool) {
  if (!(await tableReady(queryable))) return null;
  const { rows } = await queryable.query(
    `UPDATE anvatrix.facebook_oauth_sessions
        SET status='processing',updated_at=now()
      WHERE id=$1 AND tenant_id=$2 AND user_id=$3 AND expires_at>now()
        AND status='ready'
      RETURNING id,tenant_id,user_id,desired_page_id,pages_enc,expires_at`,
    [id, tenantId, userId],
  );
  return shapeReadyRow(rows[0]);
}

async function releaseClaim(id, tenantId, userId, queryable = adminPool) {
  const { rowCount } = await queryable.query(
    `UPDATE anvatrix.facebook_oauth_sessions
        SET status='ready',updated_at=now()
      WHERE id=$1 AND tenant_id=$2 AND user_id=$3
        AND status='processing' AND expires_at>now()`,
    [id, tenantId, userId],
  );
  return rowCount > 0;
}

async function deleteSession(id) {
  if (!(await tableReady(adminPool))) return;
  await adminPool.query(
    `DELETE FROM anvatrix.facebook_oauth_sessions
      WHERE id = $1`,
    [id],
  );
}

// Complete only the claim owned by this authenticated tenant/user. Keeping the
// generic callback cleanup separate prevents a stale completion from deleting a
// newer claimant's handoff.
async function deleteClaimedSession(id, tenantId, userId, queryable = adminPool) {
  const { rowCount } = await queryable.query(
    `DELETE FROM anvatrix.facebook_oauth_sessions
      WHERE id=$1 AND tenant_id=$2 AND user_id=$3 AND status='processing'`,
    [id, tenantId, userId],
  );
  return rowCount > 0;
}

// Ready/processing OAuth handoffs are encrypted and short lived. Scan only those rows after a valid
// Meta signed_request, decrypt in-process, and delete exact ids whose keyed user reference matches.
// A malformed ciphertext throws so a compliance callback fails closed instead of claiming deletion.
async function deleteByMetaUserRef(metaUserRef, queryable = adminPool) {
  if (!metaUserRef || !(await tableReady(queryable))) return 0;
  const { rows } = await queryable.query(
    `SELECT id,pages_enc
       FROM anvatrix.facebook_oauth_sessions
      WHERE pages_enc IS NOT NULL AND status IN ('ready','processing')`,
  );
  const ids = [];
  for (const row of rows) {
    const shaped = shapeReadyRow({
      ...row,
      tenant_id: null,
      user_id: null,
      desired_page_id: null,
      expires_at: null,
    });
    if (shaped.metaUserRef === metaUserRef) ids.push(row.id);
  }
  if (!ids.length) return 0;
  const out = await queryable.query(
    `DELETE FROM anvatrix.facebook_oauth_sessions WHERE id=ANY($1::text[])`,
    [ids],
  );
  return out.rowCount;
}

module.exports = {
  tableReady,
  pruneExpired,
  createStarted,
  getStarted,
  markReady,
  getReady,
  getResultState,
  claimReady,
  releaseClaim,
  deleteSession,
  deleteClaimedSession,
  deleteByMetaUserRef,
};
