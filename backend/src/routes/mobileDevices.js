'use strict';

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { adminPool } = require('../db');
const {
  authRequired,
  invalidatePurposeTokenRevalidation,
  signDeviceSyncToken,
  signMovementToken,
} = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const {
  ANCHOR_RENEW_STREAK_CAP,
  DEVICE_CREDENTIAL_GRACE_MINUTES,
  DEVICE_CREDENTIAL_TTL_DAYS,
  MOBILE_CAPABILITIES,
  MOBILE_PIPELINES,
  MOBILE_STATUS_CODES,
  ROTATING_CALL_TOKEN_TTL,
  anchorRenewAllowed,
  capabilitiesAllowPurpose,
  credentialFirstUseReady,
  credentialMatchKind,
  formatMobileCredential,
  mobileTableReady,
  newCredentialSecret,
  parseMobileCredential,
  upsertPipelineHealth,
} = require('../services/mobileReliability');

const router = express.Router();
const MOBILE_PURPOSES = ['call_sync', 'movement_tracking'];

function credentialRateLimitKey(req) {
  const parsed = parseMobileCredential(req.body?.device_credential);
  return parsed ? `mobile-device:${parsed.id}` : `mobile-ip:${req.ip}`;
}

const writeLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 30,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: req => req.auth?.userId || req.ip,
  message: { error: 'too_many_requests' },
});
const credentialLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 60,
  standardHeaders: true,
  legacyHeaders: false,
  // Carrier-grade NAT can put thousands of phones behind one public IP. Key a
  // valid credential-shaped request by its non-secret row id so one employee's
  // 60-second heartbeat never consumes another employee's budget. The global
  // server IP floor still bounds random-id abuse before it reaches this route.
  keyGenerator: credentialRateLimitKey,
  message: { error: 'too_many_requests' },
});

const installId = z.string().trim().min(8).max(160);
const safeCode = z.string().trim().regex(/^[a-z][a-z0-9_]{0,63}$/);
const enrollSchema = z.object({
  device_install_id: installId,
  platform: z.literal('android').default('android'),
  app_version: z.string().trim().max(40).optional(),
  capabilities: z.array(z.enum(MOBILE_CAPABILITIES)).min(1).max(4),
}).strict();
const renewSchema = z.object({
  device_credential: z.string().min(50).max(180),
  requested_purposes: z.array(z.enum(MOBILE_PURPOSES)).min(1).max(2),
  movement_session_id: z.string().uuid().optional(),
  app_version: z.string().trim().max(40).optional(),
}).strict().superRefine((value, ctx) => {
  if (value.requested_purposes.includes('movement_tracking') && !value.movement_session_id) {
    ctx.addIssue({ code: 'custom', path: ['movement_session_id'], message: 'required for movement_tracking' });
  }
});
const healthEntrySchema = z.object({
  pipeline: z.enum(MOBILE_PIPELINES),
  status_code: z.enum(MOBILE_STATUS_CODES),
  last_attempt_at: z.string().datetime({ offset: true }).nullable().optional(),
  last_success_at: z.string().datetime({ offset: true }).nullable().optional(),
  backlog_count: z.coerce.number().int().min(0).max(1000000).default(0),
  oldest_pending_at: z.string().datetime({ offset: true }).nullable().optional(),
  permission_state: safeCode.nullable().optional(),
  battery_restricted: z.boolean().default(false),
  // 23-Jul-2026 audit: the two silent background-network killers (Data Saver on metered
  // blocks every request while the worker still runs; App-Info "Restricted" blocks jobs
  // outright) — reported so admins can see WHY a phone went quiet.
  data_saver_blocked: z.boolean().default(false),
  background_restricted: z.boolean().default(false),
  provider_state: safeCode.nullable().optional(),
  worker_stop_reason: z.coerce.number().int().min(0).max(100000).nullable().optional(),
  token_expires_at: z.string().datetime({ offset: true }).nullable().optional(),
}).strict();
const healthWriteSchema = z.object({
  device_credential: z.string().min(50).max(180),
  app_version: z.string().trim().max(40).optional(),
  api_version: z.string().trim().min(1).max(40).optional(),
  boot_generation: z.coerce.number().int().min(0).max(2147483647).optional(),
  health: z.array(healthEntrySchema).min(1).max(4),
}).strict();
const healthReadSchema = z.object({ user_id: z.string().uuid().optional() }).strict();

function uniqueCapabilities(values) {
  return [...new Set(values)].sort();
}

function tokenUser(row) {
  return {
    id: row.user_id,
    tenant_id: row.tenant_id,
    branch_id: row.branch_id,
    role: row.role,
    token_version: row.live_token_version,
  };
}

async function credentialRow(db, credential, { lock = false } = {}) {
  const parsed = parseMobileCredential(credential);
  if (!parsed) return { parsed: null, row: null, match: null };
  const { rows } = await db.query(
    `SELECT d.*, u.branch_id, u.role, u.is_active, u.is_crm_user,
            u.token_version AS live_token_version
       FROM anvatrix.mobile_device_credentials d
       JOIN anvatrix.users u ON u.id=d.user_id AND u.tenant_id=d.tenant_id
      WHERE d.id=$1
      ${lock ? 'FOR UPDATE OF d' : ''}`,
    [parsed.id]
  );
  const row = rows[0] || null;
  return { parsed, row, match: row ? credentialMatchKind(row, parsed.secret) : null };
}

async function movementCollectorColumnsReady(db) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n
       FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='movement_sessions'
        AND column_name IN ('collector_device_install_id','collector_state')`
  );
  return rows[0]?.n === 2;
}

function credentialUsable(authn) {
  const row = authn.row;
  return !!(row
    && authn.match
    && row.status === 'active'
    && row.is_active === true
    && Number(row.token_version) === Number(row.live_token_version)
    && new Date(row.expires_at).getTime() > Date.now());
}

function callCapabilityAllowed(row) {
  const caps = new Set(row.capabilities || []);
  return row.is_crm_user === true
    && row.role !== 'super_admin'
    && (caps.has('call_metadata') || caps.has('recording_upload'));
}

function effectiveEnrollmentCapabilities(user, requested, existing = []) {
  let capabilities = uniqueCapabilities([...existing, ...requested]);
  if (user.is_crm_user !== true || user.role === 'super_admin') {
    capabilities = capabilities.filter(capability => (
      capability !== 'call_metadata' && capability !== 'recording_upload'
    ));
  }
  if (user.role === 'super_admin') {
    capabilities = capabilities.filter(capability => !capability.startsWith('movement_'));
  }
  return capabilities;
}

// writeLimiter sits AFTER authRequired so its per-user key exists — before auth it would
// silently key on req.ip, pooling a whole office NAT into one 30/min budget.
router.post('/enroll', authRequired, writeLimiter, tenantContext, async (req, res, next) => {
  const parsed = enrollSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await mobileTableReady(req.db, 'mobile_device_credentials'))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const user = (await req.db.query(
      `SELECT id AS user_id, tenant_id, branch_id, role, token_version AS live_token_version,
              is_active, is_crm_user
         FROM anvatrix.users WHERE id=$1 AND tenant_id=$2`,
      [req.auth.userId, req.auth.tenantId]
    )).rows[0];
    if (!user || user.is_active !== true) return res.status(403).json({ error: 'user_inactive' });
    // authRequired intentionally avoids a DB hit for ordinary 15-minute access
    // tokens. Enrollment is different: it mints a 180-day credential plus
    // background purpose tokens, so a pre-logout/password-reset access token
    // must never resurrect a revoked installation during its remaining TTL.
    if (Number(req.auth.tokenVersion) !== Number(user.live_token_version)) {
      return res.status(401).json({ error: 'token_revoked' });
    }
    const capabilities = uniqueCapabilities(parsed.data.capabilities);
    const wantsCalls = capabilities.includes('call_metadata') || capabilities.includes('recording_upload');
    if (wantsCalls && !callCapabilityAllowed({ ...user, capabilities })) {
      return res.status(403).json({ error: 'crm_call_tracking_disabled' });
    }
    if (user.role === 'super_admin' && capabilities.some(c => c.startsWith('movement_'))) {
      return res.status(403).json({ error: 'owner_cannot_track' });
    }

    // Serialize additive enrollment with both another enroll and /renew. The
    // row lock preserves the most recently committed capability set; the
    // advisory lock also covers the first insert where no row exists yet.
    await req.db.query(
      'SELECT pg_advisory_xact_lock(hashtext($1))',
      [`mobile-enroll:${req.auth.tenantId}:${req.auth.userId}:${parsed.data.device_install_id}`]
    );
    const existing = (await req.db.query(
      `SELECT capabilities
         FROM anvatrix.mobile_device_credentials
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
        FOR UPDATE`,
      [req.auth.tenantId, req.auth.userId, parsed.data.device_install_id]
    )).rows[0];
    const effectiveCapabilities = effectiveEnrollmentCapabilities(
      user,
      capabilities,
      existing?.capabilities || []
    );

    const issued = newCredentialSecret();
    // Pre-migration DBs lack credential_first_used_at; the probe keeps this deployable
    // before the owner runs migrate:all (anchor-keep semantics activate with the column).
    const firstUseReady = await credentialFirstUseReady(req.db);
    const row = (await req.db.query(
      `INSERT INTO anvatrix.mobile_device_credentials AS d
         (tenant_id, user_id, device_install_id, platform, credential_hash,
          previous_credential_hash, previous_valid_until, token_version,
          capabilities, status, expires_at, revoked_at, revoke_reason, app_version, updated_at)
       VALUES ($1,$2,$3,$4,$5,NULL,NULL,$6,$7,'active',
               now() + ($8::int * interval '1 day'),NULL,NULL,$9,now())
       ON CONFLICT (tenant_id, user_id, device_install_id)
       DO UPDATE SET platform=EXCLUDED.platform,
                     credential_hash=EXCLUDED.credential_hash,
                     previous_credential_hash=CASE
                       WHEN d.status='active' THEN d.credential_hash ELSE NULL END,
                     previous_valid_until=CASE
                       WHEN d.status='active'
                         THEN now() + ($10::int * interval '1 minute')
                       ELSE NULL END,
                     token_version=EXCLUDED.token_version,
                     capabilities=EXCLUDED.capabilities,
                     status='active', expires_at=EXCLUDED.expires_at,
                     ${firstUseReady
    // Enrollment is explicit foreground authority: block ANCHOR-based renewals until the
    // enrolled secret is confirmed by one current-match /renew (which resets the streak).
    // A stale background renewal holding the pre-enroll secret can therefore never orphan
    // a fresh login's credential; a legit worker always renews with the enrolled secret.
    ? `credential_first_used_at=NULL, previous_renew_streak=${ANCHOR_RENEW_STREAK_CAP},`
    : ''}
                     revoked_at=NULL, revoke_reason=NULL,
                     app_version=COALESCE(EXCLUDED.app_version,d.app_version),
                     updated_at=now()
       RETURNING id, expires_at`,
      [req.auth.tenantId, req.auth.userId, parsed.data.device_install_id,
        parsed.data.platform, issued.hash, user.live_token_version, effectiveCapabilities,
        DEVICE_CREDENTIAL_TTL_DAYS, parsed.data.app_version || null,
        DEVICE_CREDENTIAL_GRACE_MINUTES]
    )).rows[0];
    const purposeTokens = {};
    if (callCapabilityAllowed({ ...user, capabilities: effectiveCapabilities })) {
      purposeTokens.call_sync = signDeviceSyncToken(tokenUser(user), {
        expiresIn: ROTATING_CALL_TOKEN_TTL,
        deviceInstallId: parsed.data.device_install_id,
      });
    }
    return res.status(201).json({
      credential_id: row.id,
      device_credential: formatMobileCredential(row.id, issued.secret),
      credential_expires_at: row.expires_at,
      capabilities: effectiveCapabilities,
      purpose_tokens: purposeTokens,
      purpose_token_expires_in_seconds: 24 * 60 * 60,
      purpose_token_expiry_seconds: {
        call_sync: purposeTokens.call_sync ? 24 * 60 * 60 : null,
        movement_tracking: null,
      },
    });
  } catch (error) {
    return next(error);
  }
});

router.post('/renew', credentialLimiter, async (req, res, next) => {
  const parsed = renewSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const client = await adminPool.connect().catch(next);
  if (!client) return undefined;
  let settled = false;
  try {
    await client.query('BEGIN');
    if (!(await mobileTableReady(client, 'mobile_device_credentials'))) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(503).json({ error: 'not_migrated' });
    }
    // Serialize with /enroll for the same install (an enrollment committing mid-rotation
    // would be silently overwritten). Lock ORDER must match /enroll — advisory THEN row —
    // so identify the install with an unlocked pre-read, take the advisory lock, and only
    // then lock + re-authenticate the row (it may have rotated while unlocked).
    const preview = await credentialRow(client, parsed.data.device_credential);
    if (!credentialUsable(preview)) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(401).json({ error: 'invalid_device_credential' });
    }
    await client.query(
      'SELECT pg_advisory_xact_lock(hashtext($1))',
      [`mobile-enroll:${preview.row.tenant_id}:${preview.row.user_id}:${preview.row.device_install_id}`]
    );
    const authn = await credentialRow(client, parsed.data.device_credential, { lock: true });
    if (!credentialUsable(authn)) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(401).json({ error: 'invalid_device_credential' });
    }
    const row = authn.row;
    // Cap consecutive anchor-based renewals: a one-time-stolen anchor secret would otherwise
    // stay redeemable forever (each anchor renewal orphans the live device and keeps the new
    // secret unconfirmed). Past the cap, the install re-enrolls on its next foreground open.
    if (authn.match === 'previous' && !anchorRenewAllowed(row.previous_renew_streak)) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(401).json({ error: 'invalid_device_credential' });
    }
    const purposes = new Set(parsed.data.requested_purposes);
    if (purposes.has('call_sync') && !callCapabilityAllowed(row)) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(403).json({ error: 'call_sync_not_allowed' });
    }
    let movementSession = null;
    if (purposes.has('movement_tracking')) {
      if (!capabilitiesAllowPurpose(row.capabilities, 'movement_tracking')) {
        await client.query('ROLLBACK'); settled = true;
        return res.status(403).json({ error: 'movement_tracking_not_allowed' });
      }
      if (!(await movementCollectorColumnsReady(client))) {
        await client.query('ROLLBACK'); settled = true;
        return res.status(503).json({ error: 'not_migrated' });
      }
      // Serialize with start/reconcile/control and claim an unbound rolling-
      // upgrade session for this installation. A credential from a second phone
      // must never mint a token that can write into the first phone's trip.
      await client.query(
        'SELECT pg_advisory_xact_lock(hashtext($1))',
        [`movement:${row.tenant_id}:${row.user_id}`]
      );
      movementSession = (await client.query(
        `UPDATE anvatrix.movement_sessions
            SET collector_device_install_id=COALESCE(collector_device_install_id,$4),
                updated_at=CASE WHEN collector_device_install_id IS NULL THEN now() ELSE updated_at END
          WHERE id=$1 AND tenant_id=$2 AND user_id=$3 AND status='active'
            AND (collector_device_install_id IS NULL OR collector_device_install_id=$4)
        RETURNING id, collector_device_install_id`,
        [parsed.data.movement_session_id, row.tenant_id, row.user_id, row.device_install_id]
      )).rows[0];
      if (!movementSession) {
        const active = (await client.query(
          `SELECT collector_device_install_id
             FROM anvatrix.movement_sessions
            WHERE id=$1 AND tenant_id=$2 AND user_id=$3 AND status='active'`,
          [parsed.data.movement_session_id, row.tenant_id, row.user_id]
        )).rows[0];
        await client.query('ROLLBACK'); settled = true;
        return res.status(409).json({
          error: active ? 'collector_device_mismatch' : 'session_not_active',
        });
      }
    }

    const issued = newCredentialSecret();
    // Anchor-keep rotation. Presenting the CURRENT secret proves the device received it, so
    // the anchor advances to it. Presenting the PREVIOUS secret means the last mint was lost
    // in flight — mint again but keep the anchor, so any number of consecutive lost /renew
    // responses stays recoverable. Every mint starts unconfirmed (first_used_at=NULL), which
    // keeps the anchor acceptable beyond the grace window until the new secret is first used.
    // Pre-migration DBs lack the column; the probe keeps /renew deployable before migrate:all.
    const firstUseReady = await credentialFirstUseReady(client);
    const updated = (await client.query(
      `UPDATE anvatrix.mobile_device_credentials
          SET previous_credential_hash=CASE
                WHEN $6 THEN credential_hash ELSE previous_credential_hash END,
              previous_valid_until=now() + ($2::int * interval '1 minute'),
              credential_hash=$3,
              ${firstUseReady ? `credential_first_used_at=NULL,
              previous_renew_streak=CASE
                WHEN $6 THEN 0 ELSE previous_renew_streak+1 END,` : ''}
              expires_at=now() + ($4::int * interval '1 day'),
              last_used_at=now(), app_version=COALESCE($5,app_version), updated_at=now()
        WHERE id=$1 RETURNING expires_at`,
      [row.id, DEVICE_CREDENTIAL_GRACE_MINUTES, issued.hash,
        DEVICE_CREDENTIAL_TTL_DAYS, parsed.data.app_version || null,
        authn.match === 'current']
    )).rows[0];
    const purposeTokens = {};
    if (purposes.has('call_sync')) {
      purposeTokens.call_sync = signDeviceSyncToken(tokenUser(row), {
        expiresIn: ROTATING_CALL_TOKEN_TTL,
        deviceInstallId: row.device_install_id,
      });
    }
    if (movementSession) {
      purposeTokens.movement_tracking = signMovementToken(
        tokenUser(row), movementSession.id, { deviceInstallId: row.device_install_id }
      );
    }
    await client.query('COMMIT'); settled = true;
    return res.json({
      credential_id: row.id,
      device_credential: formatMobileCredential(row.id, issued.secret),
      credential_expires_at: updated.expires_at,
      purpose_tokens: purposeTokens,
      purpose_token_expires_in_seconds: 24 * 60 * 60,
      purpose_token_expiry_seconds: {
        call_sync: purposeTokens.call_sync ? 24 * 60 * 60 : null,
        movement_tracking: purposeTokens.movement_tracking ? 2 * 24 * 60 * 60 : null,
      },
      previous_credential_grace_seconds: DEVICE_CREDENTIAL_GRACE_MINUTES * 60,
    });
  } catch (error) {
    if (!settled) await client.query('ROLLBACK').catch(() => {});
    return next(error);
  } finally {
    client.release();
  }
});

router.post('/health', credentialLimiter, async (req, res, next) => {
  const parsed = healthWriteSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const client = await adminPool.connect().catch(next);
  if (!client) return undefined;
  let settled = false;
  try {
    await client.query('BEGIN');
    if (!(await mobileTableReady(client, 'mobile_device_credentials'))
        || !(await mobileTableReady(client, 'mobile_pipeline_health'))) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(503).json({ error: 'not_migrated' });
    }
    // Lock through all four upserts so explicit logout/account switch cannot
    // revoke the row between authentication and a later "healthy" write.
    const authn = await credentialRow(client, parsed.data.device_credential, { lock: true });
    if (!credentialUsable(authn)) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(401).json({ error: 'invalid_device_credential' });
    }
    const row = authn.row;
    const capabilities = new Set(row.capabilities || []);
    if (parsed.data.health.some(entry => !capabilities.has(entry.pipeline))) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(403).json({ error: 'pipeline_not_enrolled' });
    }
    // First authenticated use of the CURRENT secret confirms the device stored it; from
    // here the previous (anchor) secret is only honored inside its grace window. The column
    // probe keeps this deployable on a pre-migration DB.
    if (await credentialFirstUseReady(client)) {
      await client.query(
        `UPDATE anvatrix.mobile_device_credentials
            SET last_used_at=now(),
                credential_first_used_at=CASE
                  WHEN $3 THEN COALESCE(credential_first_used_at, now())
                  ELSE credential_first_used_at END,
                app_version=COALESCE($2,app_version), updated_at=now()
          WHERE id=$1`,
        [row.id, parsed.data.app_version || null, authn.match === 'current']
      );
    } else {
      await client.query(
        `UPDATE anvatrix.mobile_device_credentials
            SET last_used_at=now(), app_version=COALESCE($2,app_version), updated_at=now()
          WHERE id=$1`,
        [row.id, parsed.data.app_version || null]
      );
    }
    for (const entry of parsed.data.health) {
      // eslint-disable-next-line no-await-in-loop
      await upsertPipelineHealth(client, {
        tenantId: row.tenant_id,
        userId: row.user_id,
        deviceInstallId: row.device_install_id,
        pipeline: entry.pipeline,
        statusCode: entry.status_code,
        lastAttemptAt: entry.last_attempt_at || null,
        lastSuccessAt: entry.last_success_at || null,
        backlogCount: entry.backlog_count,
        oldestPendingAt: entry.oldest_pending_at || null,
        permissionState: entry.permission_state || null,
        batteryRestricted: entry.battery_restricted,
        dataSaverBlocked: entry.data_saver_blocked,
        backgroundRestricted: entry.background_restricted,
        providerState: entry.provider_state || null,
        workerStopReason: entry.worker_stop_reason ?? null,
        tokenExpiresAt: entry.token_expires_at || null,
        appVersion: parsed.data.app_version || null,
        apiVersion: parsed.data.api_version || null,
        bootGeneration: parsed.data.boot_generation ?? null,
      });
    }
    await client.query('COMMIT'); settled = true;
    return res.json({ ok: true, server_time: new Date().toISOString() });
  } catch (error) {
    if (!settled) await client.query('ROLLBACK').catch(() => {});
    return next(error);
  } finally {
    client.release();
  }
});

router.get('/health', authRequired, writeLimiter, tenantContext, async (req, res, next) => {
  const parsed = healthReadSchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
  try {
    if (!(await mobileTableReady(req.db, 'mobile_pipeline_health'))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const params = [req.auth.tenantId];
    const where = ['h.tenant_id=$1'];
    if (req.auth.role === 'super_admin' || req.auth.role === 'admin') {
      if (parsed.data.user_id) { params.push(parsed.data.user_id); where.push(`h.user_id=$${params.length}`); }
    } else if (req.auth.role === 'manager' && req.auth.branchId) {
      params.push(req.auth.branchId); where.push(`u.branch_id=$${params.length}`);
      if (parsed.data.user_id) { params.push(parsed.data.user_id); where.push(`h.user_id=$${params.length}`); }
    } else {
      params.push(req.auth.userId); where.push(`h.user_id=$${params.length}`);
    }
    const { rows } = await req.db.query(
      `SELECT h.device_install_id, h.pipeline, h.heartbeat_at, h.last_attempt_at,
              h.last_success_at, effective.status_code, h.backlog_count, h.oldest_pending_at,
              CASE WHEN h.oldest_pending_at IS NULL THEN 0
                   ELSE GREATEST(0, EXTRACT(EPOCH FROM (now()-h.oldest_pending_at))::int)
               END AS backlog_age_seconds,
              CASE WHEN effective.status_code IN ('healthy','idle','running') THEN NULL
                   ELSE effective.status_code END AS reason_code,
              h.permission_state, h.battery_restricted, h.data_saver_blocked,
              h.background_restricted, h.provider_state,
              h.worker_stop_reason, h.token_expires_at, h.app_version,
              h.api_version, h.boot_generation, h.platform,
              h.user_id, u.name AS user_name, u.emp_code
         FROM anvatrix.mobile_pipeline_health h
         JOIN anvatrix.users u ON u.id=h.user_id AND u.tenant_id=h.tenant_id
         LEFT JOIN anvatrix.movement_settings ms ON ms.tenant_id=h.tenant_id
         LEFT JOIN LATERAL (
           SELECT CASE
             WHEN h.status_code NOT IN ('healthy','idle','running','network_unavailable','error')
               THEN h.status_code
             WHEN h.pipeline IN ('call_metadata','recording_upload')
                  AND h.heartbeat_at < now() - interval '60 minutes'
               THEN 'phone_not_communicating'
             WHEN h.pipeline IN ('movement_collection','movement_upload')
                  AND h.heartbeat_at < now() - make_interval(
                    mins => GREATEST(3, COALESCE(ms.offline_alert_minutes,10))
                  )
               THEN 'phone_not_communicating'
             ELSE h.status_code
           END AS status_code
         ) effective ON true
        WHERE ${where.join(' AND ')}
        ORDER BY h.heartbeat_at DESC, h.pipeline`,
      params
    );
    return res.json({ items: rows });
  } catch (error) {
    return next(error);
  }
});

router.delete('/:deviceInstallId', authRequired, writeLimiter, tenantContext, async (req, res, next) => {
  const parsedId = installId.safeParse(req.params.deviceInstallId);
  if (!parsedId.success) return res.status(400).json({ error: 'invalid_device_install_id' });
  try {
    if (!(await mobileTableReady(req.db, 'mobile_device_credentials'))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const result = await req.db.query(
      `UPDATE anvatrix.mobile_device_credentials
          SET status='revoked', revoked_at=now(), revoke_reason='explicit_logout', updated_at=now()
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3 AND status='active'
        RETURNING id`,
      [req.auth.tenantId, req.auth.userId, parsedId.data]
    );
    if (await mobileTableReady(req.db, 'mobile_pipeline_health')) {
      await req.db.query(
        `UPDATE anvatrix.mobile_pipeline_health SET status_code='paused', updated_at=now()
          WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3`,
        [req.auth.tenantId, req.auth.userId, parsedId.data]
      );
    }
    // Drop this process's bound-token revalidation cache so the revoked install
    // loses background access immediately, not after the cache TTL.
    if (result.rowCount > 0) {
      req.afterCommit.push(() => invalidatePurposeTokenRevalidation(req.auth.userId));
    }
    return res.json({ ok: true, revoked: result.rowCount > 0 });
  } catch (error) {
    return next(error);
  }
});

Object.defineProperty(router, '__test', {
  value: Object.freeze({
    credentialUsable,
    callCapabilityAllowed,
    effectiveEnrollmentCapabilities,
    enrollSchema,
    renewSchema,
    healthWriteSchema,
    credentialRateLimitKey,
    movementCollectorColumnsReady,
    uniqueCapabilities,
  }),
});

module.exports = router;
