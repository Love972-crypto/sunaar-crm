'use strict';

const crypto = require('node:crypto');

const DEVICE_CREDENTIAL_TTL_DAYS = 180;
const DEVICE_CREDENTIAL_GRACE_MINUTES = 60;
const ROTATING_CALL_TOKEN_TTL = '24h';
const MOBILE_PIPELINES = Object.freeze([
  'call_metadata',
  'recording_upload',
  'movement_collection',
  'movement_upload',
]);
const MOBILE_CAPABILITIES = Object.freeze([...MOBILE_PIPELINES]);
const MOBILE_STATUS_CODES = Object.freeze([
  'healthy',
  'idle',
  'running',
  'degraded',
  'paused',
  'low_battery',
  'permission_denied',
  'network_unavailable',
  'token_expired',
  'stale_sim',
  // Audit 26-Aug-2026 (P0-2/A3). The office-SIM gate pauses ALL collection when the agent
  // has never picked a SIM, and /v1/calls/heartbeat maps that to this code. It was written
  // straight through upsertPipelineHealth (which does not validate) while being absent
  // here, so the value existed in the database but was rejected by every route that
  // enforces this enum. 'office_sim_absent' deliberately reuses 'stale_sim' above.
  'office_sim_unset',
  'gps_unavailable',
  'phone_not_communicating',
  'local_storage_full',
  'stopped_by_user',
  'error',
]);

function capabilitiesAllowPurpose(capabilities, purpose) {
  const enrolled = new Set(Array.isArray(capabilities) ? capabilities : []);
  if (purpose === 'call_sync') {
    return enrolled.has('call_metadata') || enrolled.has('recording_upload');
  }
  if (purpose === 'movement_tracking') {
    return enrolled.has('movement_collection') && enrolled.has('movement_upload');
  }
  return false;
}

function newCredentialSecret() {
  const secret = crypto.randomBytes(32).toString('base64url');
  return { secret, hash: hashCredentialSecret(secret) };
}

function hashCredentialSecret(secret) {
  return crypto.createHash('sha256').update(String(secret), 'utf8').digest('hex');
}

function formatMobileCredential(id, secret) {
  return `${id}.${secret}`;
}

function parseMobileCredential(value) {
  if (typeof value !== 'string' || value.length > 180) return null;
  const dot = value.indexOf('.');
  if (dot < 1 || value.indexOf('.', dot + 1) !== -1) return null;
  const id = value.slice(0, dot);
  const secret = value.slice(dot + 1);
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(id)) {
    return null;
  }
  if (!/^[A-Za-z0-9_-]{43}$/.test(secret)) return null;
  return { id, secret };
}

function hashesEqual(left, right) {
  if (!/^[0-9a-f]{64}$/.test(String(left || ''))
      || !/^[0-9a-f]{64}$/.test(String(right || ''))) return false;
  return crypto.timingSafeEqual(Buffer.from(left, 'hex'), Buffer.from(right, 'hex'));
}

function credentialMatchKind(row, secret, now = new Date()) {
  const presentedHash = hashCredentialSecret(secret);
  if (hashesEqual(row?.credential_hash, presentedHash)) return 'current';
  // Anchor-keep rotation: until the current secret is first SEEN on an authenticated call
  // (credential_first_used_at stamped), the previous secret remains acceptable with no time
  // bound — so a lost /renew response can never strand the install, however many rotations
  // the device missed. Once the current secret is confirmed, the grace window applies.
  // Strict === null: on a pre-migration DB the column is absent (undefined), which falls
  // back to time-window-only — exactly the legacy behavior until migrate:all runs.
  const previousWithinGrace = row?.previous_valid_until
    && new Date(row.previous_valid_until).getTime() >= now.getTime();
  const currentUnconfirmed = !!row && row.credential_first_used_at === null;
  if ((previousWithinGrace || currentUnconfirmed)
      && hashesEqual(row?.previous_credential_hash, presentedHash)) return 'previous';
  return null;
}

// A one-time-stolen anchor secret must not be redeemable forever: consecutive anchor-based
// renewals are capped, and any confirmed current-secret renewal resets the streak. Legit
// devices only grow the streak by losing the /renew RESPONSE after the server committed —
// consecutive losses beyond 2-3 are practically impossible, so 8 is pure headroom.
const ANCHOR_RENEW_STREAK_CAP = 8;
function anchorRenewAllowed(streak) {
  return Number(streak || 0) < ANCHOR_RENEW_STREAK_CAP;
}

// One-way latch: both anchor-keep columns ship together in migrate-mobile-reliability.sql
// and are never dropped. Lets the writes deploy BEFORE the owner runs migrate:all.
let _anchorColumnsSeen = false;
async function credentialFirstUseReady(db) {
  if (_anchorColumnsSeen) return true;
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='mobile_device_credentials'
        AND column_name IN ('credential_first_used_at','previous_renew_streak')`
  );
  if (rows[0]?.n === 2) _anchorColumnsSeen = true;
  return _anchorColumnsSeen;
}

async function mobileTableReady(db, table) {
  if (!['mobile_device_credentials', 'mobile_pipeline_health'].includes(table)) return false;
  const { rows } = await db.query(`SELECT to_regclass('anvatrix.${table}') AS t`);
  return rows[0]?.t != null;
}

async function upsertPipelineHealth(db, {
  tenantId,
  userId,
  deviceInstallId,
  pipeline,
  statusCode = 'healthy',
  lastAttemptAt = null,
  lastSuccessAt = null,
  backlogCount = 0,
  oldestPendingAt = null,
  permissionState = null,
  batteryRestricted = false,
  dataSaverBlocked = false,
  backgroundRestricted = false,
  providerState = null,
  workerStopReason = null,
  tokenExpiresAt = null,
  appVersion = null,
  apiVersion = null,
  bootGeneration = null,
  platform = 'android',
}) {
  await db.query(
    `INSERT INTO anvatrix.mobile_pipeline_health AS h
       (tenant_id, user_id, device_install_id, pipeline, heartbeat_at,
        last_attempt_at, last_success_at, status_code, backlog_count,
        oldest_pending_at, permission_state, battery_restricted, data_saver_blocked,
        background_restricted, provider_state,
        worker_stop_reason, token_expires_at, app_version, api_version,
        boot_generation, platform, updated_at)
     VALUES ($1,$2,$3,$4,now(),$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,now())
     ON CONFLICT (tenant_id, user_id, device_install_id, pipeline)
     DO UPDATE SET
       heartbeat_at=now(),
       last_attempt_at=COALESCE(EXCLUDED.last_attempt_at, h.last_attempt_at),
       last_success_at=COALESCE(EXCLUDED.last_success_at, h.last_success_at),
       status_code=EXCLUDED.status_code,
       backlog_count=EXCLUDED.backlog_count,
       oldest_pending_at=EXCLUDED.oldest_pending_at,
       permission_state=EXCLUDED.permission_state,
       battery_restricted=EXCLUDED.battery_restricted,
       data_saver_blocked=EXCLUDED.data_saver_blocked,
       background_restricted=EXCLUDED.background_restricted,
       provider_state=EXCLUDED.provider_state,
       worker_stop_reason=EXCLUDED.worker_stop_reason,
       token_expires_at=COALESCE(EXCLUDED.token_expires_at, h.token_expires_at),
       app_version=COALESCE(EXCLUDED.app_version, h.app_version),
       api_version=COALESCE(EXCLUDED.api_version, h.api_version),
       boot_generation=COALESCE(EXCLUDED.boot_generation, h.boot_generation),
       platform=EXCLUDED.platform,
       updated_at=now()`,
    [tenantId, userId, deviceInstallId, pipeline, lastAttemptAt, lastSuccessAt,
      statusCode, backlogCount, oldestPendingAt, permissionState, batteryRestricted,
      dataSaverBlocked, backgroundRestricted,
      providerState, workerStopReason, tokenExpiresAt, appVersion, apiVersion,
      bootGeneration, platform]
  );
}

async function revokeMobileDeviceCredentials(db, {
  tenantId,
  userId,
  reason,
  healthStatus = 'token_expired',
}) {
  let revoked = 0;
  if (await mobileTableReady(db, 'mobile_device_credentials')) {
    const result = await db.query(
      `UPDATE anvatrix.mobile_device_credentials
          SET status='revoked', revoked_at=now(), revoke_reason=$3,
              previous_credential_hash=NULL, previous_valid_until=NULL,
              updated_at=now()
        WHERE tenant_id=$1 AND user_id=$2 AND status='active'`,
      [tenantId, userId, reason]
    );
    revoked = result.rowCount;
  }
  if (await mobileTableReady(db, 'mobile_pipeline_health')) {
    await db.query(
      `UPDATE anvatrix.mobile_pipeline_health
          SET status_code=$3, updated_at=now()
        WHERE tenant_id=$1 AND user_id=$2`,
      [tenantId, userId, healthStatus]
    );
  }
  return revoked;
}

module.exports = {
  DEVICE_CREDENTIAL_TTL_DAYS,
  DEVICE_CREDENTIAL_GRACE_MINUTES,
  ROTATING_CALL_TOKEN_TTL,
  MOBILE_CAPABILITIES,
  MOBILE_PIPELINES,
  MOBILE_STATUS_CODES,
  ANCHOR_RENEW_STREAK_CAP,
  anchorRenewAllowed,
  capabilitiesAllowPurpose,
  credentialFirstUseReady,
  credentialMatchKind,
  formatMobileCredential,
  hashCredentialSecret,
  mobileTableReady,
  newCredentialSecret,
  parseMobileCredential,
  revokeMobileDeviceCredentials,
  upsertPipelineHealth,
};
