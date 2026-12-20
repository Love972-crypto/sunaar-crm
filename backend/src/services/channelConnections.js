'use strict';
// ============================================================================
// channel_connections — shared Meta App social account links (Day 111 · Phase 3).
// Per docs/META-SHARED-APP-DECISION.md: ONE Anvatrix Meta App serves every tenant, so the
// app-level webhook (/v1/webhooks/meta) carries the Meta ACCOUNT id (FB Page id / IG business id /
// WA phone_number_id) — NOT a tenant id. resolveByAccount() maps that account id → the owning
// tenant (+ decrypted page token) so the inbound handler can scope the work. Page tokens are
// AES-256-GCM encrypted at rest (services/encrypt.js), like the WhatsApp Cloud creds.
//
// Two access shapes, mirroring services/whatsapp.js:
//   • resolveByAccount(platform, accountId) — PRE-AUTH webhook path. adminPool + a short TTL cache
//     (a flood of guessed page ids must not drive one adminPool query + AES decrypt per request).
//   • getForTenant / upsertFacebook / disconnect — the AUTHENTICATED Connect page. adminPool with an
//     explicit tenant_id filter (the same pattern settings.js uses for tenant_comms_config).
// ============================================================================
const crypto = require('crypto');
const { adminPool } = require('../db');
const { config } = require('../config');
const { encrypt, decrypt } = require('./encrypt');

const REG = "SELECT to_regclass('anvatrix.channel_connections') AS t";
const INSTAGRAM_AUTH_VARIANT_KEY = 'instagram_auth_variant';
const INSTAGRAM_BUSINESS_AUTH = 'instagram_business';
const INSTAGRAM_PAGE_AUTH = 'facebook_page';
const SAFE_RESOLVED_INSTAGRAM_CAPABILITIES = Object.freeze([
  INSTAGRAM_AUTH_VARIANT_KEY,
  'token_expires_at',
  'token_refreshed_at',
  // Page-backed IG sends must address the linked Facebook Page on the /messages edge.
  'facebook_page_id',
]);
// Process-local and deliberately not derived from a persisted application secret. A resolved
// connection and the provider call that consumes it live in the same process, so this key only
// needs to make the stored encrypted token envelope opaque to callers. The envelope changes on
// every reconnect/refresh (AES-GCM uses a fresh IV), including when Meta returns the same plaintext
// token, which makes it a reliable no-migration connection generation fence.
const TOKEN_GENERATION_HMAC_KEY = crypto.randomBytes(32);
let _tableReadyMemo = false;
let _routingTableReadyMemo = false;

// The shared Meta webhook only needs the original routing columns. Keep this readiness contract
// deliberately narrower than tableReady(): during a rolling migration, an existing connection can
// still route safely even when newer Connect-page/readiness columns or indexes have not landed yet.
// Conversely, a missing base column must be surfaced to the webhook so it can return a retryable
// 503 instead of treating every delivery as an unknown account and acknowledging it away.
async function routingTableReady(queryable = adminPool) {
  if (queryable === adminPool && _routingTableReadyMemo) return true;
  const required = [
    'id', 'tenant_id', 'platform', 'external_account_id', 'page_token_enc', 'status',
  ];
  const { rows } = await queryable.query(
    `${REG}, (SELECT count(*)::int FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='channel_connections'
        AND column_name=ANY($1::text[])) AS required_columns`,
    [required],
  );
  const ready = !!(rows[0] && rows[0].t)
    && rows[0].required_columns === required.length;
  if (ready && queryable === adminPool) _routingTableReadyMemo = true;
  return ready;
}

// Full authenticated/admin contract: Connect-page reads and mutations need every current column plus
// both ownership indexes. Keep this strict even though the public webhook can route on the base set.
async function tableReady(queryable = adminPool) {
  if (queryable === adminPool && _tableReadyMemo) return true;
  const required = [
    'id', 'tenant_id', 'platform', 'external_account_id', 'page_token_enc', 'status', 'scopes',
    'fb_page_id', 'fb_page_name', 'ig_business_id', 'ig_username', 'subscribed_fields',
    'capabilities', 'last_error', 'last_synced_at', 'connected_by', 'created_at', 'updated_at',
  ];
  const { rows } = await queryable.query(
    `${REG}, (SELECT count(*)::int FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='channel_connections'
        AND column_name=ANY($1::text[])) AS required_columns,
      to_regclass('anvatrix.ux_channel_conn_platform_account') AS account_unique,
      to_regclass('anvatrix.ux_channel_conn_one_active_per_tenant_platform') AS active_unique`,
    [required],
  );
  const ready = !!rows[0].t
    && rows[0].required_columns === required.length
    && !!rows[0].account_unique
    && !!rows[0].active_unique;
  if (ready && queryable === adminPool) _tableReadyMemo = true;
  return ready;
}

// Pre-auth resolve cache keyed by `${platform}:${accountId}`. Same DoS rationale as whatsapp.js
// _cfgCache. Disabled under the test suite so a test that mutates a connection reads through.
const CACHE_TTL_MS = 60 * 1000;
const CACHE_MAX = 10000; // bound memory so a guessed-id flood can't grow the map unboundedly
const _cache = new Map(); // key -> { row, exp } ; row may be null ("no connection")

function _invalidateAccount(platform, accountId) {
  _cache.delete(`${platform}:${accountId}`);
}

function invalidateResolvedAccounts(rows = []) {
  for (const row of rows) {
    if (!row || !row.platform || !row.external_account_id) continue;
    _invalidateAccount(row.platform, row.external_account_id);
  }
}

function _asCapabilities(value) {
  return value && typeof value === 'object' && !Array.isArray(value) ? value : {};
}

function _instagramAuthVariant(capabilities) {
  return _asCapabilities(capabilities)[INSTAGRAM_AUTH_VARIANT_KEY]
    === INSTAGRAM_BUSINESS_AUTH
    ? INSTAGRAM_BUSINESS_AUTH
    : INSTAGRAM_PAGE_AUTH;
}

function _safeResolvedCapabilities(platform, capabilities) {
  if (platform !== 'instagram') return {};
  const source = _asCapabilities(capabilities);
  const safe = {};
  for (const key of SAFE_RESOLVED_INSTAGRAM_CAPABILITIES) {
    if (source[key] != null) safe[key] = source[key];
  }
  safe[INSTAGRAM_AUTH_VARIANT_KEY] = _instagramAuthVariant(source);
  return safe;
}

function _tokenGeneration(row) {
  if (!row || !row.page_token_enc) return null;
  const hmac = crypto.createHmac('sha256', TOKEN_GENERATION_HMAC_KEY);
  for (const part of [
    row.tenant_id,
    row.id,
    row.platform,
    row.external_account_id,
    row.page_token_enc,
  ]) {
    const bytes = Buffer.from(String(part == null ? '' : part), 'utf8');
    const length = Buffer.allocUnsafe(4);
    length.writeUInt32BE(bytes.length);
    hmac.update(length);
    hmac.update(bytes);
  }
  return hmac.digest('base64url');
}

function _sameTokenGeneration(expected, row) {
  if (typeof expected !== 'string' || !expected) return false;
  const actual = _tokenGeneration(row);
  if (!actual) return false;
  const expectedBytes = Buffer.from(expected, 'utf8');
  const actualBytes = Buffer.from(actual, 'utf8');
  return expectedBytes.length === actualBytes.length
    && crypto.timingSafeEqual(expectedBytes, actualBytes);
}

function _shapeResolved(row) {
  const capabilities = _safeResolvedCapabilities(row.platform, row.capabilities);
  const resolved = {
    tenantId: row.tenant_id,
    connectionId: row.id,
    platform: row.platform,
    externalAccountId: row.external_account_id,
    pageToken: row.page_token_enc ? decrypt(row.page_token_enc) : null,
    status: row.status,
    authVariant: row.platform === 'instagram'
      ? capabilities[INSTAGRAM_AUTH_VARIANT_KEY]
      : null,
    capabilities,
  };
  // This is an internal concurrency capability, not connection data. Keep it non-enumerable so it
  // cannot leak through object spreading, JSON responses, or routine structured logging.
  Object.defineProperty(resolved, 'tokenGeneration', {
    value: _tokenGeneration(row),
    enumerable: false,
    configurable: false,
    writable: false,
  });
  return resolved;
}

// Resolve a Meta payload account id → { tenantId, connectionId, platform, externalAccountId,
// pageToken, status }, or null when no connection matches. Used by the public shared-app webhook.
async function resolveByAccount(platform, accountId, queryable = adminPool, { fresh = false } = {}) {
  if (!platform || !accountId) return null;
  const key = `${platform}:${accountId}`;
  const cacheable = queryable === adminPool && !config.isTest && !fresh;
  if (cacheable) {
    const hit = _cache.get(key);
    if (hit && hit.exp > Date.now()) return hit.row ? _shapeResolved(hit.row) : null;
  }
  let row = null;
  if (await routingTableReady(queryable)) {
    const { rows } = await queryable.query(
      `SELECT c.id, c.tenant_id, c.platform, c.external_account_id, c.page_token_enc, c.status,
              COALESCE(to_jsonb(c)->'capabilities', '{}'::jsonb) AS capabilities
         FROM anvatrix.channel_connections c
        WHERE c.platform = $1 AND c.external_account_id = $2
          AND c.status IN ('active','token_expired')`,
      [platform, accountId],
    );
    row = rows.length ? rows[0] : null;
  }
  if (cacheable) {
    if (_cache.size >= CACHE_MAX) _cache.clear(); // simple bound: dump on overflow
    _cache.set(key, { row, exp: Date.now() + CACHE_TTL_MS });
  }
  return row ? _shapeResolved(row) : null;
}

// ── Tenant-facing (authenticated Connect page) ───────────────────────────────

// The raw row for a tenant's connection on one platform, or null. Never decrypts the token — the
// route shapes it to a masked boolean.
async function getForTenant(tenantId, platform, queryable = adminPool) {
  if (!(await tableReady(queryable))) return null;
  const { rows } = await queryable.query(
    `SELECT id, platform, external_account_id, fb_page_id, fb_page_name, page_token_enc, ig_business_id,
            ig_username, status, scopes, subscribed_fields, capabilities, last_error, last_synced_at,
            created_at, updated_at
       FROM anvatrix.channel_connections
      WHERE tenant_id = $1 AND platform = $2
      ORDER BY (status = 'active') DESC, updated_at DESC
      LIMIT 1`,
    [tenantId, platform],
  );
  return rows[0] || null;
}

// Connect (or update) a tenant's Facebook Page. The Page id is the routing key
// (external_account_id) — UNIQUE across tenants, so the ON CONFLICT ... WHERE refuses to let one
// tenant hijack a Page already claimed by another (returns ok:false → the route 409s). Returns
// { ok } where ok is false ONLY when the Page belongs to a different tenant.
async function _upsertFacebook(queryable, tenantId, {
  pageId,
  pageName = null,
  pageToken,
  connectedBy,
  scopes = [],
  subscribedFields = [],
  capabilities = {},
  lastError = null,
}) {
  const r = await queryable.query(
    `WITH owner AS (
       SELECT tenant_id FROM anvatrix.channel_connections
        WHERE platform='facebook' AND external_account_id=$2
     ), retired AS (
       UPDATE anvatrix.channel_connections
          SET status='revoked',page_token_enc=NULL,external_account_id='revoked:' || id::text,
              updated_at=now()
        WHERE tenant_id=$1 AND platform='facebook' AND external_account_id<>$2
          AND status IN ('active','token_expired')
          AND NOT EXISTS (SELECT 1 FROM owner WHERE tenant_id<>$1)
     )
     INSERT INTO anvatrix.channel_connections
       (tenant_id, platform, external_account_id, fb_page_id, fb_page_name, page_token_enc, status,
        connected_by, scopes, subscribed_fields, capabilities, last_error, updated_at)
     VALUES ($1, 'facebook', $2, $2, $3, $4, 'active', $5, $6::jsonb, $7::jsonb,
             $8::jsonb, $9, now())
     ON CONFLICT (platform, external_account_id) DO UPDATE SET
       fb_page_id     = EXCLUDED.fb_page_id,
       fb_page_name   = COALESCE(EXCLUDED.fb_page_name, anvatrix.channel_connections.fb_page_name),
       page_token_enc = COALESCE(EXCLUDED.page_token_enc, anvatrix.channel_connections.page_token_enc),
       status         = 'active',
       connected_by   = EXCLUDED.connected_by,
       scopes         = EXCLUDED.scopes,
       subscribed_fields = EXCLUDED.subscribed_fields,
       capabilities   = anvatrix.channel_connections.capabilities || EXCLUDED.capabilities,
       last_error     = EXCLUDED.last_error,
       updated_at     = now()
     WHERE anvatrix.channel_connections.tenant_id = $1
       AND NOT EXISTS (SELECT 1 FROM owner WHERE tenant_id<>$1)`,
    [tenantId, pageId, pageName, pageToken ? encrypt(pageToken) : null, connectedBy || null,
      JSON.stringify(scopes), JSON.stringify(subscribedFields), JSON.stringify(capabilities),
      lastError],
  );
  return { ok: r.rowCount > 0 };
}

async function upsertFacebook(tenantId, values, queryable = adminPool) {
  const result = await _upsertFacebook(queryable, tenantId, values);
  _cache.clear();
  _invalidateAccount('facebook', values.pageId);
  return result;
}

async function updateFacebookReadiness(tenantId, pageId, {
  subscribedFields = [],
  capabilities = {},
  lastError = null,
}, queryable = adminPool) {
  await queryable.query(
    `UPDATE anvatrix.channel_connections
        SET subscribed_fields = $3::jsonb,
            capabilities = capabilities || $4::jsonb,
            last_error = $5,
            last_synced_at = CASE WHEN $5::text IS NULL THEN now() ELSE last_synced_at END,
            updated_at = now()
      WHERE tenant_id = $1 AND platform = 'facebook' AND external_account_id = $2`,
    [tenantId, pageId, JSON.stringify(subscribedFields), JSON.stringify(capabilities), lastError],
  );
  _invalidateAccount('facebook', pageId);
}

async function _upsertInstagram(queryable, tenantId, {
  businessId,
  username = null,
  pageToken,
  connectedBy,
  scopes = [],
  subscribedFields = [],
  capabilities = {},
  lastError = null,
}) {
  if (!businessId) return { ok: false };
  const requestedCapabilities = _asCapabilities(capabilities);
  const authVariant = _instagramAuthVariant(requestedCapabilities);
  const normalizedCapabilities = {
    ...requestedCapabilities,
    [INSTAGRAM_AUTH_VARIANT_KEY]: authVariant,
  };
  const r = await queryable.query(
    `WITH owner AS (
       SELECT tenant_id FROM anvatrix.channel_connections
        WHERE platform='instagram' AND external_account_id=$2
     ), retired AS (
       UPDATE anvatrix.channel_connections
          SET status='revoked',page_token_enc=NULL,external_account_id='revoked:' || id::text,
              updated_at=now()
        WHERE tenant_id=$1 AND platform='instagram' AND external_account_id<>$2
          AND status IN ('active','token_expired')
          AND NOT EXISTS (SELECT 1 FROM owner WHERE tenant_id<>$1)
     )
     INSERT INTO anvatrix.channel_connections
       (tenant_id, platform, external_account_id, ig_business_id, ig_username, page_token_enc,
        status, connected_by, scopes, subscribed_fields, capabilities, last_error, last_synced_at,
        updated_at)
     VALUES ($1, 'instagram', $2, $2, $3, $4, 'active', $5, $6::jsonb, $7::jsonb, $8::jsonb, $9,
             NULL, now())
     ON CONFLICT (platform, external_account_id) DO UPDATE SET
       ig_business_id = EXCLUDED.ig_business_id,
       ig_username = COALESCE(EXCLUDED.ig_username, anvatrix.channel_connections.ig_username),
       page_token_enc = COALESCE(EXCLUDED.page_token_enc, anvatrix.channel_connections.page_token_enc),
       status = 'active', connected_by = EXCLUDED.connected_by, scopes = EXCLUDED.scopes,
       subscribed_fields = EXCLUDED.subscribed_fields,
       capabilities = (
         CASE
           WHEN EXCLUDED.capabilities->>'instagram_auth_variant' = 'instagram_business'
             THEN (
               CASE
                 WHEN COALESCE(
                        anvatrix.channel_connections.capabilities->>'instagram_auth_variant',
                        'facebook_page'
                      ) IS DISTINCT FROM 'instagram_business'
                   THEN COALESCE(anvatrix.channel_connections.capabilities, '{}'::jsonb)
                     - 'history_backfill'
                 ELSE COALESCE(anvatrix.channel_connections.capabilities, '{}'::jsonb)
               END
             )
               - 'facebook_page_id' - 'facebook_page_name' - 'page_tasks' - 'page_task_ready'
           ELSE (
             CASE
               WHEN COALESCE(
                      anvatrix.channel_connections.capabilities->>'instagram_auth_variant',
                      'facebook_page'
                    ) IS DISTINCT FROM 'facebook_page'
                 THEN COALESCE(anvatrix.channel_connections.capabilities, '{}'::jsonb)
                   - 'history_backfill'
               ELSE COALESCE(anvatrix.channel_connections.capabilities, '{}'::jsonb)
             END
           )
               - 'instagram_profile_id' - 'instagram_oauth_subject'
               - 'token_expires_at' - 'token_refreshed_at'
         END
       ) || EXCLUDED.capabilities,
       last_error = EXCLUDED.last_error,
       last_synced_at = anvatrix.channel_connections.last_synced_at, updated_at = now()
     WHERE anvatrix.channel_connections.tenant_id = $1
       AND NOT EXISTS (SELECT 1 FROM owner WHERE tenant_id<>$1)`,
    [tenantId, businessId, username, pageToken ? encrypt(pageToken) : null, connectedBy || null,
      JSON.stringify(scopes), JSON.stringify(subscribedFields), JSON.stringify(normalizedCapabilities),
      lastError],
  );
  return { ok: r.rowCount > 0 };
}

async function upsertInstagram(tenantId, values, queryable = adminPool) {
  const result = await _upsertInstagram(queryable, tenantId, values);
  _cache.clear();
  _invalidateAccount('instagram', values.businessId);
  return result;
}

async function updateInstagramReadiness(tenantId, businessId, {
  subscribedFields = [],
  lastError = null,
}, queryable = adminPool) {
  await queryable.query(
    `UPDATE anvatrix.channel_connections
        SET subscribed_fields=$3::jsonb,
            last_error=$4,
            last_synced_at=CASE WHEN $4::text IS NULL THEN now() ELSE last_synced_at END,
            updated_at=now()
      WHERE tenant_id=$1 AND platform='instagram' AND external_account_id=$2`,
    [tenantId, businessId, JSON.stringify(subscribedFields), lastError],
  );
  _invalidateAccount('instagram', businessId);
}

function _requiredIsoDate(value, field) {
  const parsed = value instanceof Date ? value : new Date(value);
  if (!value || !Number.isFinite(parsed.getTime())) {
    const error = new TypeError(`${field}_invalid`);
    error.code = `${field}_invalid`;
    throw error;
  }
  return parsed.toISOString();
}

// Persist a refreshed token only for a connection that was created through
// Instagram Business Login. The connection-id guard lets a refresh worker
// avoid writing a token into a newer reconnect generation.
async function rotateInstagramDirectToken(tenantId, businessId, {
  accessToken,
  expiresAt,
  refreshedAt = new Date(),
  connectionId = null,
} = {}, queryable = adminPool) {
  if (!tenantId || !businessId || typeof accessToken !== 'string' || !accessToken) {
    const error = new TypeError('instagram_token_rotation_invalid');
    error.code = 'instagram_token_rotation_invalid';
    throw error;
  }
  const expiresAtIso = _requiredIsoDate(expiresAt, 'instagram_token_expiry');
  const refreshedAtIso = _requiredIsoDate(refreshedAt, 'instagram_token_refresh_time');
  const { rows, rowCount } = await queryable.query(
    `UPDATE anvatrix.channel_connections
        SET page_token_enc=$3,
            capabilities=COALESCE(capabilities, '{}'::jsonb) || jsonb_build_object(
              'token_expires_at', $4::text,
              'token_refreshed_at', $5::text
            ),
            status='active',updated_at=now()
      WHERE tenant_id=$1 AND platform='instagram' AND external_account_id=$2
        AND status IN ('active','token_expired')
        AND capabilities->>'instagram_auth_variant'='instagram_business'
        AND ($6::uuid IS NULL OR id=$6::uuid)
      RETURNING id`,
    [
      tenantId,
      String(businessId),
      encrypt(accessToken),
      expiresAtIso,
      refreshedAtIso,
      connectionId || null,
    ],
  );
  _invalidateAccount('instagram', String(businessId));
  return { ok: rowCount > 0, connectionId: rows[0] ? rows[0].id : null };
}

// A Meta disconnect keeps a token-free tombstone so a later signed compliance callback can still
// resolve the app-scoped authorizer. Google has no Meta callback and remains a hard delete.
async function disconnect(tenantId, platform, queryable = adminPool) {
  if (!(await tableReady(queryable))) return;
  const { rows } = platform === 'facebook' || platform === 'instagram'
    ? await queryable.query(
      `UPDATE anvatrix.channel_connections
          SET status='revoked',page_token_enc=NULL,external_account_id='revoked:' || id::text,
              last_error='disconnected_by_admin',updated_at=now()
        WHERE tenant_id=$1 AND platform=$2 AND status IN ('active','token_expired')
        RETURNING CASE WHEN platform='facebook' THEN fb_page_id ELSE ig_business_id END
          AS external_account_id`,
      [tenantId, platform],
    )
    : await queryable.query(
      `DELETE FROM anvatrix.channel_connections
        WHERE tenant_id=$1 AND platform=$2
        RETURNING external_account_id`,
      [tenantId, platform],
    );
  for (const row of rows) _invalidateAccount(platform, row.external_account_id);
}

async function markStatusByAccount(platform, accountId, status, lastError = null, {
  tenantId = null,
  connectionId = null,
  tokenGeneration = null,
  afterUpdate = null,
} = {}, queryable = adminPool) {
  // A provider response can arrive after a reconnect, token refresh, disconnect/reclaim, or
  // cross-tenant transfer. Missing generation context must therefore fail closed instead of
  // falling back to the historical global (platform, account) update.
  if (!platform || !accountId || !tenantId || !connectionId || !tokenGeneration) {
    return { ok: false, stale: true };
  }
  if (!(await tableReady(queryable))) return { ok: false, stale: true };

  // A checked-out pool client ALSO has a connect() method, so `connect` alone cannot tell a
  // pool from a client: calling it on a client the caller already holds throws pg's "Client has
  // already been connected" and the status never moves. A checked-out client is recognised by
  // release(); it is used as-is and stays the caller's to release.
  const isCheckedOutClient = typeof queryable.release === 'function';
  const client = !isCheckedOutClient && typeof queryable.connect === 'function'
    ? await queryable.connect()
    : queryable;
  const release = client !== queryable && typeof client.release === 'function'
    ? () => client.release()
    : null;
  let began = false;
  try {
    await client.query('BEGIN');
    began = true;
    const { rows } = await client.query(
      `SELECT id,tenant_id,platform,external_account_id,page_token_enc
         FROM anvatrix.channel_connections
        WHERE tenant_id=$1 AND id=$2 AND platform=$3 AND external_account_id=$4
          AND status='active'
        FOR UPDATE`,
      [tenantId, connectionId, platform, String(accountId)],
    );
    const current = rows[0] || null;
    if (!current || !_sameTokenGeneration(tokenGeneration, current)) {
      await client.query('COMMIT');
      began = false;
      return { ok: false, stale: true };
    }

    const result = await client.query(
      `UPDATE anvatrix.channel_connections
          SET status=$5,last_error=$6,updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND platform=$3 AND external_account_id=$4
          AND status='active' AND page_token_enc=$7
        RETURNING id`,
      [
        tenantId,
        connectionId,
        platform,
        String(accountId),
        status,
        lastError,
        current.page_token_enc,
      ],
    );
    if (result.rowCount > 0 && typeof afterUpdate === 'function') {
      await afterUpdate(client, current);
    }
    await client.query('COMMIT');
    began = false;
    return { ok: result.rowCount > 0, stale: result.rowCount === 0 };
  } catch (error) {
    if (began) await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    if (release) release();
    _invalidateAccount(platform, accountId);
  }
}

// ── Google (Day 116 · Google Sheets lead sync) ───────────────────────────────
// Google is POLLED, not webhook-routed, so we never resolve an account id → tenant. The connection
// is keyed by a SYNTHETIC, tenant-scoped external_account_id = 'google:'+tenantId — this reuses the
// global UNIQUE(platform, external_account_id) routing index without ever letting two tenants collide
// on a real Google account id. The short-lived access token reuses page_token_enc; the refresh token
// + expiry are NET-NEW (refresh_token_enc, token_expires_at), all AES-256-GCM at rest.

function _googleExtId(tenantId) {
  return `google:${tenantId}`;
}

// Connect (or reconnect) a tenant's Google account. A reconnect (prompt=consent) yields a fresh
// refresh token, so we overwrite it. Returns { ok }.
async function upsertGoogle(tenantId, { accessToken, refreshToken, tokenExpiresAt, accountEmail, connectedBy, scopes = [] }) {
  const extId = _googleExtId(tenantId);
  const r = await adminPool.query(
    `INSERT INTO anvatrix.channel_connections
       (tenant_id, platform, external_account_id, page_token_enc, refresh_token_enc, token_expires_at,
        account_email, status, connected_by, scopes, updated_at)
     VALUES ($1, 'google', $2, $3, $4, $5, $6, 'active', $7, $8::jsonb, now())
     ON CONFLICT (platform, external_account_id) DO UPDATE SET
       page_token_enc    = COALESCE(EXCLUDED.page_token_enc, anvatrix.channel_connections.page_token_enc),
       refresh_token_enc = COALESCE(EXCLUDED.refresh_token_enc, anvatrix.channel_connections.refresh_token_enc),
       token_expires_at  = EXCLUDED.token_expires_at,
       account_email     = COALESCE(EXCLUDED.account_email, anvatrix.channel_connections.account_email),
       status            = 'active',
       connected_by      = EXCLUDED.connected_by,
       scopes            = EXCLUDED.scopes,
       updated_at        = now()
     WHERE anvatrix.channel_connections.tenant_id = $1`,
    [tenantId, extId, accessToken ? encrypt(accessToken) : null, refreshToken ? encrypt(refreshToken) : null,
      tokenExpiresAt || null, accountEmail || null, connectedBy || null, JSON.stringify(scopes || [])],
  );
  _invalidateAccount('google', extId);
  return { ok: r.rowCount > 0 };
}

// The tenant's Google connection with DECRYPTED tokens — for the sweeper + routes (refresh-before-use).
async function getGoogleConnection(tenantId) {
  if (!(await tableReady(adminPool))) return null;
  const { rows } = await adminPool.query(
    `SELECT id, page_token_enc, refresh_token_enc, token_expires_at, account_email, status, scopes
       FROM anvatrix.channel_connections
      WHERE tenant_id = $1 AND platform = 'google'`,
    [tenantId],
  );
  const row = rows[0];
  if (!row) return null;
  return {
    connectionId: row.id,
    accessToken: row.page_token_enc ? decrypt(row.page_token_enc) : null,
    refreshToken: row.refresh_token_enc ? decrypt(row.refresh_token_enc) : null,
    tokenExpiresAt: row.token_expires_at,
    accountEmail: row.account_email,
    status: row.status,
    scopes: row.scopes,
  };
}

// Persist a refreshed access token + new expiry (no refresh-token change). Clears any prior
// 'token_expired' status since the token is healthy again.
async function persistGoogleAccessToken(tenantId, { accessToken, tokenExpiresAt }) {
  await adminPool.query(
    `UPDATE anvatrix.channel_connections
        SET page_token_enc = $2, token_expires_at = $3, status = 'active', updated_at = now()
      WHERE tenant_id = $1 AND platform = 'google'`,
    [tenantId, accessToken ? encrypt(accessToken) : null, tokenExpiresAt || null],
  );
  _invalidateAccount('google', _googleExtId(tenantId));
}

// Flip the Google connection status (e.g. 'token_expired' on a dead refresh token → Connect-page banner).
async function markGoogleStatus(tenantId, status) {
  await adminPool.query(
    `UPDATE anvatrix.channel_connections SET status = $2, updated_at = now()
      WHERE tenant_id = $1 AND platform = 'google'`,
    [tenantId, status],
  );
  _invalidateAccount('google', _googleExtId(tenantId));
}

module.exports = {
  INSTAGRAM_AUTH_VARIANT_KEY,
  INSTAGRAM_BUSINESS_AUTH,
  INSTAGRAM_PAGE_AUTH,
  routingTableReady,
  tableReady,
  invalidateResolvedAccounts,
  resolveByAccount,
  getForTenant,
  upsertFacebook,
  updateFacebookReadiness,
  upsertInstagram,
  updateInstagramReadiness,
  rotateInstagramDirectToken,
  disconnect,
  markStatusByAccount,
  upsertGoogle,
  getGoogleConnection,
  persistGoogleAccessToken,
  markGoogleStatus,
};
