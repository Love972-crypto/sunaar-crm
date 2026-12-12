// ============================================================================
// Device call-log sync (Sprint 17, Day 82)
// ============================================================================
// POST /v1/calls/sync
//   - accepts the latest device call-log rows from the signed-in user's device
//   - dedupes by (tenant_id, agent_user_id, device_call_id) — device_install_id is NOT part of the
//     identity (a reinstall mints a new one for the same physical call), only a diagnostic column
//   - links known phone numbers to EXISTING customers (so the call shows on their timeline)
//   - NEVER auto-creates a lead from a call. Call logs are an activity record only — what
//     the agent did from the office number. A user promotes a number to a lead manually
//     ("Add as lead"); unknown numbers are stored with customer_id = NULL.

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { adminPool } = require('../db');
const logger = require('../logger');
const { authRequired, callSyncAuth, requireRole, signDeviceSyncToken } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const { applyScope, effectiveScopeKind } = require('../middleware/scope');
const { normalizePhone } = require('../services/normalize');
const r2 = require('../services/r2');
const recordingTranscode = require('../services/recordingTranscode');
const realtime = require('../services/realtime');
const { callTypeSchema, isRecordableCallType } = require('../services/callTypeProtocol');
const {
  recordingDisclosureRequired,
  recordingDisclosurePreamble,
  recordingDisclosureAutoAttest,
  recordingRetentionDays,
} = require('../services/compliance');
const { COACHING_EVENTS, notifyCoaching } = require('../services/notify');
const { mobileTableReady, upsertPipelineHealth } = require('../services/mobileReliability');
const { markLeadWorked } = require('../services/leadWorkState');

const router = express.Router();
const v2Router = express.Router();

// Day 93 — per-USER limiters for the sync-reliability endpoints (heartbeat is a frequent
// foreground ping, throttled client-side too; the reads return small status/health payloads).
// Keyed per user, not IP — a shared office NAT must not pool the whole branch into one bucket.
const heartbeatLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30, standardHeaders: true, legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId ?? req.ip,
  message: { error: 'too_many_requests' },
});
const syncReadLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 60, standardHeaders: true, legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId ?? req.ip,
  message: { error: 'too_many_requests' },
});
// Day 96 — per-USER limiter for the recording-upload handshake (upload-url / confirm /
// multipart init+part-url+complete). Each multipart/init opens a REAL billable R2 session,
// so an unthrottled loop would accrue cost; cap the burst. Keyed per user (not IP) so a
// shared office NAT is not pooled into one bucket. Generous vs heartbeat — a single large
// recording legitimately fires init + N part-urls + complete in one pass.
const uploadLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120, standardHeaders: true, legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId ?? req.ip,
  message: { error: 'too_many_requests' },
});
const callSyncWriteLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 20,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId ?? req.ip,
  message: { error: 'too_many_requests' },
});
const SYNC_STALE_HOURS = 1;
// Day 94 — per-customer Calls list page size (small under the test suite so keyset
// pagination is cheap to exercise), mirroring messages.js THREAD_PAGE.
const CALL_PAGE = config.isTest ? 5 : 30;
const MAX_DEVICE_CLOCK_SKEW_MS = 5 * 60 * 1000;
const MIN_DISCLOSURE_RECORDING_MS = 3000;
const MAX_RECORDING_BYTES = 200 * 1024 * 1024;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ALLOWED_RECORDING_TYPES = new Set([
  'audio/aac',
  'audio/amr',
  'audio/mp4',
  'audio/mpeg',
  'audio/ogg',
  'audio/wav',
  'audio/x-wav',
  'audio/3gpp',
  'video/3gpp',
]);

const recordingSchema = z
  .object({
    file_name: z.string().trim().min(1).max(220),
    timestamp_ms: z.coerce.number().int().min(0),
    size_bytes: z.coerce.number().int().min(0).max(MAX_RECORDING_BYTES),
    mime_type: z.string().trim().min(3).max(120).default('application/octet-stream'),
    matched_delta_ms: z.coerce.number().int().min(0).max(60 * 60 * 1000).default(0),
    duration_ms: z.coerce.number().int().min(0).max(24 * 60 * 60 * 1000).nullable().optional(),
    disclosure_preamble_version: z.string().trim().min(1).max(80).optional(),
    disclosure_language: z.enum(['en', 'hi']).optional().default('en'),
    disclosure_accepted_at: z.string().trim().min(1).max(80).optional(),
  })
  .strict();

const syncSchema = z
  .object({
    device_install_id: z.string().trim().min(8).max(160),
    calls: z
      .array(
        z
          .object({
            device_call_id: z.string().trim().min(6).max(160),
            number: z.string().trim().max(80).optional().default(''),
            type: callTypeSchema,
            duration_seconds: z.coerce.number().int().min(0).max(24 * 60 * 60).default(0),
            date_ms: z.coerce.number().int().min(0),
            cached_name: z.string().trim().max(160).nullable().optional(),
            recording: recordingSchema.optional(),
            recording_blocked_reason: z.enum(['disclosure_too_short', 'source_file_missing']).optional(),
            started_at_ms: z.coerce.number().int().min(0).optional(),
            ended_at_ms: z.coerce.number().int().min(0).optional(),
            connected_at_ms: z.coerce.number().int().min(0).optional(),
            timing_source: z.enum(['phone_state', 'call_log_inferred']).optional(),
          })
          .strict()
      )
      .max(1000),
  })
  .strict();

const syncV2EventSchema = z.object({
  event_id: z.string().trim().min(8).max(160),
  legacy_device_call_id: z.string().trim().min(6).max(160),
  number: z.string().trim().max(80).optional().default(''),
  type: callTypeSchema,
  duration_seconds: z.coerce.number().int().min(0).max(24 * 60 * 60).default(0),
  date_ms: z.coerce.number().int().min(0),
  cached_name: z.string().trim().max(160).nullable().optional(),
  recording: recordingSchema.optional(),
  recording_blocked_reason: z.enum(['disclosure_too_short', 'source_file_missing']).optional(),
  started_at_ms: z.coerce.number().int().min(0).optional(),
  ended_at_ms: z.coerce.number().int().min(0).optional(),
  connected_at_ms: z.coerce.number().int().min(0).optional(),
  timing_source: z.enum(['phone_state', 'call_log_inferred']).optional(),
}).strict();

// Event validation is intentionally per-row: one malformed call receives a
// terminal acknowledgement without blocking otherwise valid events in a batch.
const syncV2EnvelopeSchema = z.object({
  batch_id: z.string().trim().min(8).max(160),
  device_install_id: z.string().trim().min(8).max(160),
  calls: z.array(z.unknown()).max(100),
}).strict();

async function callLogsTableReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.call_logs') AS t");
  return rows[0] && rows[0].t != null;
}

async function callRecordingsTableReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.call_recordings') AS t");
  return rows[0] && rows[0].t != null;
}

async function heartbeatTableReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.call_sync_heartbeats') AS t");
  return rows[0] && rows[0].t != null;
}

async function callV2ColumnsReady(db) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='call_logs'
        AND column_name IN ('device_call_id_v2','legacy_device_call_id')`
  );
  return rows[0]?.n === 2;
}

async function recordingExpectedColumnReady(db) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='call_logs'
        AND column_name IN ('recording_expected_at','recording_missing_reason')`
  );
  return rows[0]?.n === 2;
}

async function callTimingColumnsReady(db) {
  const { rows } = await db.query(
    `SELECT count(*)::int AS n FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='call_logs'
        AND column_name IN ('started_at','ended_at','connected_at','timing_source')`
  );
  return rows[0]?.n === 4;
}

async function callTimingSelectCols(db) {
  if (await callTimingColumnsReady(db)) {
    return 'cl.started_at, cl.ended_at, cl.connected_at, cl.timing_source';
  }
  return `NULL::timestamptz AS started_at, NULL::timestamptz AS ended_at, NULL::timestamptz AS connected_at, NULL::text AS timing_source`;
}

// Promised-but-unfulfilled recordings for this agent, oldest first. /sync persists the
// device's recording claim as call_logs.recording_expected_at; this sweep re-offers any
// claim that never produced an active recording, so a device whose upload jobs died
// (force-stop, app-data clear, reinstall) is told again instead of both sides waiting
// forever. The 10-minute grace keeps a fresh in-flight upload out of the answer; a
// 'pending' row past it is a stalled upload whose /upload-url and /multipart re-entry
// are idempotent, so re-offering is safe. Scoped to the agent (not the install): the
// dedupe identity is (tenant, agent, device_call_id), so a reinstalled device can
// fulfill promises made by its predecessor; it simply ignores ids it cannot map.
async function wantedRecordings(db, tenantId, agentUserId) {
  if (!(await recordingExpectedColumnReady(db))) return [];
  const { rows } = await db.query(
    `SELECT cl.id AS call_id, cl.device_call_id
       FROM anvatrix.call_logs cl
      WHERE cl.tenant_id = $1
        AND cl.agent_user_id = $2
        AND cl.recording_expected_at IS NOT NULL
        AND cl.recording_expected_at < now() - interval '10 minutes'
        AND cl.recording_missing_reason IS NULL
        AND NOT EXISTS (
              SELECT 1 FROM anvatrix.call_recordings r
               WHERE r.tenant_id = cl.tenant_id
                 AND r.call_log_id = cl.id
                 AND r.status IN ('active','deleted'))
      ORDER BY cl.recording_expected_at ASC
      LIMIT 25`,
    [tenantId, agentUserId]
  );
  return rows.map((r) => ({ call_id: r.call_id, device_call_id: r.device_call_id }));
}

// A recording just went 'active': close the reconciliation loop. Clears the promise so
// the wanted sweep stops re-offering, and stamps server-observed recording_upload health
// (mirroring how /movement/points/batch stamps movement_upload) so the alert sweeper can
// tell a device whose uploads work from one whose metadata syncs while uploads are dead.
// Best-effort: a failure here must never turn a completed upload into a client-visible error.
async function stampRecordingFulfilled(req, callLogId) {
  try {
    if (await recordingExpectedColumnReady(req.db)) {
      await req.db.query(
        `UPDATE anvatrix.call_logs
            SET recording_expected_at = NULL, recording_missing_reason = NULL
          WHERE tenant_id = $1 AND id = $2`,
        [req.auth.tenantId, callLogId]
      );
    }
    if (req.auth.deviceInstallId && (await mobileTableReady(req.db, 'mobile_pipeline_health'))) {
      await upsertPipelineHealth(req.db, {
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        deviceInstallId: req.auth.deviceInstallId,
        pipeline: 'recording_upload',
        statusCode: 'healthy',
        lastAttemptAt: new Date().toISOString(),
        lastSuccessAt: new Date().toISOString(),
      });
    }
  } catch (err) {
    logger.warn({ err: err.message, callLogId }, '[calls] recording fulfillment stamp failed');
  }
}

async function callTrackingAllowed(db, req, { lockUser = false } = {}) {
  const { rows } = await db.query(
    `SELECT is_active, is_crm_user, token_version
       FROM anvatrix.users
      WHERE tenant_id = $1 AND id = $2
      LIMIT 1
      ${lockUser ? 'FOR SHARE' : ''}`,
    [req.auth.tenantId, req.auth.userId],
  );
  return rows[0]?.is_active === true
    && rows[0]?.is_crm_user === true
    && Number(rows[0]?.token_version) === Number(req.auth.tokenVersion);
}

// Recording upload is a privileged write pipeline, even for the two GET
// handshake/status endpoints. Re-check the live user row inside the request
// transaction and hold a share lock until commit so an admin CRM-disable and an
// upload cannot cross in an unchecked TOCTOU window. Installation-bound tokens
// must additionally retain the explicit recording_upload capability; the
// generic call_sync token is also used by metadata-only collectors.
async function recordingWriteEligibility(db, req) {
  if (!(await callTrackingAllowed(db, req, { lockUser: true }))) {
    return { allowed: false, status: 403, error: 'crm_call_tracking_disabled' };
  }
  if (!req.auth.isDeviceSync || !req.auth.deviceInstallId) {
    return { allowed: true };
  }
  const { rows } = await db.query(
    `SELECT 1
       FROM anvatrix.mobile_device_credentials
      WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
        AND status='active' AND token_version=$4 AND expires_at>now()
        AND 'recording_upload'=ANY(capabilities)
      LIMIT 1
      FOR SHARE`,
    [req.auth.tenantId, req.auth.userId, req.auth.deviceInstallId, req.auth.tokenVersion]
  );
  if (!rows[0]) {
    return { allowed: false, status: 403, error: 'recording_upload_not_allowed' };
  }
  return { allowed: true };
}

async function requireRecordingWriteEligibility(req, res, next) {
  try {
    const result = await recordingWriteEligibility(req.db, req);
    if (!result.allowed) return res.status(result.status).json({ error: result.error });
    return next();
  } catch (error) {
    return next(error);
  }
}

// Day 94 — the coaching flag (call_logs.is_important) + quick-notes (call_notes) ship
// in one owner-hand migration. Probe BOTH so the flag/notes routes 503 'not_migrated'
// (never 500 on a missing column/table) until the owner has applied it. Uses the fast
// pg_catalog form (not information_schema) and caches once ready — an owner-hand migration
// is a one-way door, and the process is restarted after migrating (mirrors messages.js'
// hasHeaderMediaColumn cache). While NOT ready it re-probes cheaply each call.
let _coachingReady;
async function callCoachingReady(db) {
  if (_coachingReady === true) return true;
  const { rows } = await db.query(
    `SELECT to_regclass('anvatrix.call_notes') AS notes,
            EXISTS(
              SELECT 1 FROM pg_catalog.pg_attribute
               WHERE attrelid = to_regclass('anvatrix.call_logs')
                 AND attname = 'is_important' AND NOT attisdropped
            ) AS flag`
  );
  const ready = !!(rows[0] && rows[0].notes != null && rows[0].flag === true);
  if (ready) _coachingReady = true;
  return ready;
}

// Day 96 — the resumable multipart upload adds a single nullable column
// (call_recordings.multipart_upload_id) in an owner-hand migration. callRecordingsTableReady
// only probes TABLE existence (to_regclass), so it returns true the moment the table exists
// — it would let a multipart route 500 on the missing column instead of 503-ing cleanly.
// Probe the COLUMN (pg_attribute, fast pg_catalog form, cached once true — the process is
// restarted after migrating) so /multipart/* return 'not_migrated' until the owner applies it.
let _multipartReady;
async function callRecordingMultipartReady(db) {
  if (_multipartReady === true) return true;
  const { rows } = await db.query(
    `SELECT EXISTS(
              SELECT 1 FROM pg_catalog.pg_attribute
               WHERE attrelid = to_regclass('anvatrix.call_recordings')
                 AND attname = 'multipart_upload_id' AND NOT attisdropped
            ) AS ok`
  );
  const ready = !!(rows[0] && rows[0].ok === true);
  if (ready) _multipartReady = true;
  return ready;
}

// Day 97 — the retention sweep adds call_recordings.expires_at in an owner-hand migration.
// The two confirm sites stamp expires_at only when the column exists, so a not-yet-migrated
// DB keeps confirming recordings (expires_at stays absent) instead of 500-ing on a live write
// path. Same cached pg_attribute probe as callRecordingMultipartReady.
let _expiresAtReady;
async function expiresAtColumnReady(db) {
  if (_expiresAtReady === true) return true;
  const { rows } = await db.query(
    `SELECT EXISTS(
              SELECT 1 FROM pg_catalog.pg_attribute
               WHERE attrelid = to_regclass('anvatrix.call_recordings')
                 AND attname = 'expires_at' AND NOT attisdropped
            ) AS ok`
  );
  const ready = !!(rows[0] && rows[0].ok === true);
  if (ready) _expiresAtReady = true;
  return ready;
}

// Build the `expires_at = …` SET fragment for a confirm UPDATE that flips a recording to
// 'active'. Returns '' (no stamp) when the column isn't migrated yet. For an EXEMPT tenant
// (recordingRetentionDays → null, e.g. regulated industries) it explicitly stamps NULL so a
// re-confirm is idempotent. Otherwise it appends a placeholder and pushes the day count onto
// [params] — the caller's bind array — so expires_at = now() + N days. nextIndex is the 1-based
// position the new placeholder will occupy (params.length + 1 at call time).
function expiryStampClause(call, ready, params) {
  if (!ready) return '';
  const days = recordingRetentionDays(call);
  if (days == null) return ', expires_at = NULL';
  params.push(days);
  return `, expires_at = now() + ($${params.length}::int * interval '1 day')`;
}

// Day 93 — coarse, PII-free device self-report. NEVER carries raw error text / phone numbers.
// Audit 26-Aug-2026 (P0-2): 'office_sim_unset' / 'office_sim_absent' were added because the
// office-SIM gate PAUSES all collection (bg_sync_allowed=false, zero calls captured) while the
// client reported plain 'ok' — so a phone that had never synced a single call sat in the
// dashboard as healthy and never entered the degraded/alert ladder. Both map to non-healthy,
// non-suppressed pipeline statuses below, so the sweeper treats them as the outage they are.
// APPEND-ONLY: this is a strict enum and an older APK still sends 'ok'.
const HEARTBEAT_STATUSES = [
  'ok',
  'low_battery_skip',
  'permission_denied',
  'network',
  'token_expired',
  'error',
  'office_sim_unset',
  'office_sim_absent',
];
const heartbeatSchema = z
  .object({
    device_install_id: z.string().trim().min(8).max(160),
    status: z.enum(HEARTBEAT_STATUSES).optional().default('ok'),
    app_version: z.string().trim().max(40).optional(),
    platform: z.string().trim().max(40).optional(),
  })
  .strict();

const syncHealthSchema = z.object({ branch_id: z.string().uuid().optional() }).strict();

async function fetchTenantCompliance(db, tenantId) {
  const { rows } = await db.query(
    `SELECT industry, settings FROM anvatrix.tenants WHERE id = $1`,
    [tenantId]
  );
  return rows[0] || { industry: null, settings: {} };
}

async function findCustomerByPhone(db, tenantId, phoneE164) {
  const { rows } = await db.query(
    `SELECT id
       FROM anvatrix.customers
      WHERE tenant_id = $1
        AND phone_e164 = $2
        AND deleted_at IS NULL
      LIMIT 1`,
    [tenantId, phoneE164]
  );
  return rows[0] || null;
}

async function touchCustomerFromCall(db, tenantId, customerId, call) {
  const occurredAt = new Date(call.date_ms);
  await db.query(
    `UPDATE anvatrix.customers
        SET first_contacted_at = COALESCE(first_contacted_at, $3),
            last_contacted_at = GREATEST(COALESCE(last_contacted_at, $3), $3),
            last_engaged_at = GREATEST(COALESCE(last_engaged_at, $3), $3),
            updated_at = now()
      WHERE tenant_id = $1
        AND id = $2
        AND deleted_at IS NULL`,
    [tenantId, customerId, occurredAt]
  );
}

async function findExistingCallLog(db, req, deviceCallId) {
  // device_install_id is DELIBERATELY not in the WHERE: the dedupe identity is
  // (tenant, agent, device_call_id), so a reinstalled device (new device_install_id) still finds its
  // own prior row and keeps its customer link instead of re-deriving it.
  const { rows } = await db.query(
    `SELECT id, customer_id
       FROM anvatrix.call_logs
      WHERE tenant_id = $1
        AND agent_user_id = $2
        AND device_call_id = $3
      LIMIT 1`,
    [req.auth.tenantId, req.auth.userId, deviceCallId]
  );
  return rows[0] || null;
}

async function upsertCallLog(db, req, deviceInstallId, call, phone, customerId) {
  const occurredAt = new Date(call.date_ms);
  // call.type is the exact Android CallLog.Calls.TYPE supplied by the device.
  const { rows } = await db.query(
    `INSERT INTO anvatrix.call_logs AS cl
       (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
        raw_number, phone_e164, call_type, occurred_at, duration_seconds, cached_name)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
     ON CONFLICT (tenant_id, agent_user_id, device_call_id)
     DO UPDATE SET
       customer_id = COALESCE(cl.customer_id, EXCLUDED.customer_id),
       phone_e164 = COALESCE(cl.phone_e164, EXCLUDED.phone_e164),
       -- device_install_id is NOT part of the identity (a reinstall mints a new one for the same
       -- physical call, whose device_call_id is stable) — so refresh it here to whatever install last
       -- synced this call, purely for diagnostics.
       device_install_id = EXCLUDED.device_install_id,
       -- device_call_id = sha256(number|date_ms|type), so two DISTINCT calls to the same
       -- number in the same millisecond bucket collapse onto one row. Take GREATEST so a
       -- collision (or a re-read that lost the connected-call duration) can never SHORTEN a
       -- real call — the stored duration only ever grows.
       duration_seconds = GREATEST(cl.duration_seconds, EXCLUDED.duration_seconds),
       -- Android CallLog.Calls.TYPE is authoritative. Re-sync updates the existing deduped row so
       -- a direction fixed by the device/provider heals in place (incoming <-> outgoing included).
       call_type = EXCLUDED.call_type,
       cached_name = COALESCE(EXCLUDED.cached_name, cl.cached_name),
       updated_at = now()
     RETURNING cl.id, (xmax = 0) AS inserted`,
    [
      req.auth.tenantId,
      req.auth.userId,
      customerId,
      deviceInstallId,
      call.device_call_id,
      call.number || null,
      phone ? phone.e164 : null,
      call.type,
      occurredAt,
      call.duration_seconds,
      call.cached_name || null,
    ]
  );
  return rows[0];
}

const CALL_SYNC_TIMING_SQL = `
UPDATE anvatrix.call_logs cl
   SET started_at = t.started_at,
       ended_at = t.ended_at,
       connected_at = t.connected_at,
       timing_source = t.timing_source,
       updated_at = now()
  FROM jsonb_to_recordset($3::jsonb) AS t(
    id uuid,
    started_at timestamptz,
    ended_at timestamptz,
    connected_at timestamptz,
    timing_source text
  )
 WHERE cl.tenant_id = $1
   AND cl.agent_user_id = $2
   AND cl.id = t.id
   AND t.started_at IS NOT NULL
   AND t.ended_at IS NOT NULL
   AND t.ended_at >= t.started_at`;

function callTimingPayload(callLogId, call) {
  const startedMs = Number(call.started_at_ms);
  const endedMs = Number(call.ended_at_ms);
  if (!Number.isFinite(startedMs) || !Number.isFinite(endedMs) || endedMs < startedMs) {
    return null;
  }
  const source = call.timing_source === 'call_log_inferred' ? 'call_log_inferred' : 'phone_state';
  let connectedAt = null;
  if (call.connected_at_ms != null) {
    const connectedMs = Number(call.connected_at_ms);
    if (Number.isFinite(connectedMs) && connectedMs >= startedMs && connectedMs <= endedMs) {
      connectedAt = new Date(connectedMs).toISOString();
    }
  }
  return {
    id: callLogId,
    started_at: new Date(startedMs).toISOString(),
    ended_at: new Date(endedMs).toISOString(),
    connected_at: connectedAt,
    timing_source: source,
  };
}

async function applyCallLogTiming(db, { tenantId, userId, items }) {
  if (!items.length) return;
  if (!(await callTimingColumnsReady(db))) return;
  await db.query(CALL_SYNC_TIMING_SQL, [tenantId, userId, JSON.stringify(items)]);
}

function callTimingItemsFromV2(events, persistedRows) {
  const byInput = new Map(events.map((event) => [event.inputIndex, event.call]));
  const items = [];
  for (const row of persistedRows) {
    const call = byInput.get(Number(row.input_index));
    if (!call) continue;
    const item = callTimingPayload(row.call_id, call);
    if (item) items.push(item);
  }
  return items;
}

function callReportDisplayStartAt(call) {
  return call.started_at || call.occurred_at;
}

function callReportDisplayEndAt(call) {
  if (call.ended_at) return new Date(call.ended_at);
  const durationSeconds = Math.max(0, Math.trunc(Number(call.duration_seconds) || 0));
  if (durationSeconds <= 0) return null;
  return new Date(new Date(call.occurred_at).getTime() + durationSeconds * 1000);
}

// V2 sync is deliberately one bounded set operation. The previous implementation
// performed customer lookup + legacy lookup + row update/insert + customer touch for
// every event (up to 100), making a reconnect storm an N+1 workload. This statement:
//   * matches all phone numbers once;
//   * claims each exact historical V1 row at most once, in input order;
//   * inserts/updates each V2 identity once; and
//   * aggregates customer contact timestamps once per customer.
// The per-device advisory lock held by the route serializes competing batches for the
// same installation. V1 and V2 remain expand-only and coexist during rollout.
const CALL_SYNC_V2_BATCH_SQL = `
WITH input_raw AS MATERIALIZED (
  SELECT *
    FROM jsonb_to_recordset($4::jsonb) AS i(
      input_index integer,
      event_id text,
      legacy_device_call_id text,
      raw_number text,
      phone_e164 text,
      call_type text,
      occurred_at timestamptz,
      duration_seconds integer,
      cached_name text,
      recordable boolean
    )
),
input_ranked AS MATERIALIZED (
  SELECT i.*,
         row_number() OVER (PARTITION BY i.event_id ORDER BY i.input_index) AS event_rank
    FROM input_raw i
),
customer_matches AS MATERIALIZED (
  SELECT DISTINCT ON (c.phone_e164) c.phone_e164, c.id
    FROM anvatrix.customers c
    JOIN (SELECT DISTINCT phone_e164
            FROM input_ranked
           WHERE phone_e164 IS NOT NULL) p
      ON p.phone_e164 = c.phone_e164
   WHERE c.tenant_id = $1
     AND c.deleted_at IS NULL
   ORDER BY c.phone_e164, c.id
),
input AS MATERIALIZED (
  SELECT i.*, cm.id AS matched_customer_id
    FROM input_ranked i
    LEFT JOIN customer_matches cm ON cm.phone_e164 = i.phone_e164
),
event_values AS MATERIALIZED (
  SELECT i.event_id,
         min(i.input_index) AS first_input_index,
         (array_agg(i.legacy_device_call_id ORDER BY i.input_index))[1]
           AS legacy_device_call_id,
         (array_agg(i.raw_number ORDER BY i.input_index))[1] AS raw_number,
         (array_agg(i.phone_e164 ORDER BY i.input_index))[1]
           AS legacy_match_phone_e164,
         (array_agg(i.phone_e164 ORDER BY i.input_index)
            FILTER (WHERE i.phone_e164 IS NOT NULL))[1] AS phone_e164,
         (array_agg(i.matched_customer_id ORDER BY i.input_index)
            FILTER (WHERE i.matched_customer_id IS NOT NULL))[1] AS matched_customer_id,
         (array_agg(i.call_type ORDER BY i.input_index DESC))[1] AS call_type,
         (array_agg(i.call_type ORDER BY i.input_index))[1]
           AS legacy_match_call_type,
         (array_agg(i.occurred_at ORDER BY i.input_index))[1] AS occurred_at,
         max(i.duration_seconds) AS duration_seconds,
         (array_agg(i.cached_name ORDER BY i.input_index DESC)
            FILTER (WHERE i.cached_name IS NOT NULL))[1] AS cached_name
    FROM input i
   GROUP BY i.event_id
),
existing_before AS MATERIALIZED (
  SELECT cl.id, cl.device_call_id_v2 AS event_id
    FROM anvatrix.call_logs cl
    JOIN event_values ev ON ev.event_id = cl.device_call_id_v2
   WHERE cl.tenant_id = $1
     AND cl.agent_user_id = $2
     AND cl.device_install_id = $3
),
legacy_candidates_ranked AS MATERIALIZED (
  SELECT ev.event_id,
         ev.first_input_index,
         cl.id,
         count(*) OVER (PARTITION BY ev.event_id) AS candidate_count,
         row_number() OVER (
           PARTITION BY cl.id
           ORDER BY ev.first_input_index, ev.event_id
         ) AS claim_rank
    FROM event_values ev
    JOIN anvatrix.call_logs cl
      ON cl.tenant_id = $1
     AND cl.agent_user_id = $2
     AND cl.device_install_id = $3
     AND cl.device_call_id = ev.legacy_device_call_id
     AND cl.device_call_id_v2 IS NULL
     AND cl.occurred_at = ev.occurred_at
     -- Intentionally NO cl.call_type match: device_call_id (the V1 hash of
     -- number|date_ms|RAW type) + the (tenant,agent,device,device_call_id) unique
     -- key already pin the exact physical row. Matching the CORRECTED call_type
     -- instead EXCLUDED precisely the OEM-mis-tagged calls the correction exists
     -- for, orphaning the V1 row and inserting a duplicate V2 row on rollout.
     AND COALESCE(cl.phone_e164, '') = COALESCE(ev.legacy_match_phone_e164, '')
    LEFT JOIN existing_before prior ON prior.event_id = ev.event_id
   WHERE prior.id IS NULL
),
legacy_choices AS MATERIALIZED (
  SELECT event_id, id
    FROM legacy_candidates_ranked
   WHERE candidate_count = 1
     AND claim_rank = 1
),
existing_updated AS (
  UPDATE anvatrix.call_logs cl
     SET customer_id = COALESCE(cl.customer_id, ev.matched_customer_id),
         phone_e164 = COALESCE(cl.phone_e164, ev.phone_e164),
         duration_seconds = GREATEST(cl.duration_seconds, ev.duration_seconds),
         call_type = ev.call_type,
         cached_name = COALESCE(ev.cached_name, cl.cached_name),
         legacy_device_call_id = COALESCE(cl.legacy_device_call_id,
                                          ev.legacy_device_call_id),
         updated_at = now()
    FROM existing_before prior
    JOIN event_values ev ON ev.event_id = prior.event_id
   WHERE cl.id = prior.id
     AND cl.tenant_id = $1
  RETURNING cl.id, cl.device_call_id_v2 AS event_id, cl.customer_id
),
legacy_claimed AS (
  UPDATE anvatrix.call_logs cl
     SET device_call_id_v2 = ev.event_id,
         legacy_device_call_id = ev.legacy_device_call_id,
         customer_id = COALESCE(cl.customer_id, ev.matched_customer_id),
         phone_e164 = COALESCE(cl.phone_e164, ev.phone_e164),
         duration_seconds = GREATEST(cl.duration_seconds, ev.duration_seconds),
         call_type = ev.call_type,
         cached_name = COALESCE(ev.cached_name, cl.cached_name),
         updated_at = now()
    FROM legacy_choices choice
    JOIN event_values ev ON ev.event_id = choice.event_id
   WHERE cl.id = choice.id
     AND cl.tenant_id = $1
     AND cl.device_call_id_v2 IS NULL
  RETURNING cl.id, cl.device_call_id_v2 AS event_id, cl.customer_id
),
new_events AS MATERIALIZED (
  SELECT ev.*
    FROM event_values ev
    LEFT JOIN existing_before prior ON prior.event_id = ev.event_id
    LEFT JOIN legacy_claimed claimed ON claimed.event_id = ev.event_id
   WHERE prior.id IS NULL
     AND claimed.id IS NULL
),
inserted AS (
  INSERT INTO anvatrix.call_logs AS cl
    (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
     device_call_id_v2, legacy_device_call_id, raw_number, phone_e164,
     call_type, occurred_at, duration_seconds, cached_name)
  SELECT $1, $2, ev.matched_customer_id, $3, ev.event_id,
         ev.event_id, ev.legacy_device_call_id, ev.raw_number, ev.phone_e164,
         ev.call_type, ev.occurred_at, ev.duration_seconds, ev.cached_name
    FROM new_events ev
  ON CONFLICT (tenant_id, agent_user_id, device_install_id, device_call_id_v2)
    WHERE device_call_id_v2 IS NOT NULL
  DO UPDATE SET
    customer_id = COALESCE(cl.customer_id, EXCLUDED.customer_id),
    phone_e164 = COALESCE(cl.phone_e164, EXCLUDED.phone_e164),
    duration_seconds = GREATEST(cl.duration_seconds, EXCLUDED.duration_seconds),
    call_type = EXCLUDED.call_type,
    cached_name = COALESCE(EXCLUDED.cached_name, cl.cached_name),
    legacy_device_call_id = COALESCE(cl.legacy_device_call_id,
                                     EXCLUDED.legacy_device_call_id),
    updated_at = now()
  RETURNING cl.id,
            cl.device_call_id_v2 AS event_id,
            cl.customer_id,
            (xmax = 0) AS inserted
),
resolved_events AS MATERIALIZED (
  SELECT id, event_id, customer_id, false AS inserted FROM existing_updated
  UNION ALL
  SELECT id, event_id, customer_id, false AS inserted FROM legacy_claimed
  UNION ALL
  SELECT id, event_id, customer_id, inserted FROM inserted
),
customer_touches AS MATERIALIZED (
  SELECT resolved.customer_id,
         min(i.occurred_at) AS first_at,
         max(i.occurred_at) AS last_at
    FROM input i
    JOIN resolved_events resolved ON resolved.event_id = i.event_id
   WHERE i.recordable
     AND resolved.customer_id IS NOT NULL
   GROUP BY resolved.customer_id
),
customers_touched AS (
  UPDATE anvatrix.customers c
     SET first_contacted_at = COALESCE(c.first_contacted_at, touch.first_at),
         last_contacted_at = GREATEST(COALESCE(c.last_contacted_at, touch.last_at),
                                     touch.last_at),
         last_engaged_at = GREATEST(COALESCE(c.last_engaged_at, touch.last_at),
                                   touch.last_at),
         -- A logged call IS work on that lead, so it leaves the Lead bucket the Lead Inbox tabs
         -- group by (27-Aug-2026). Folded into THIS update rather than added as a second
         -- statement or a second data-modifying CTE: this path is contractually one round-trip
         -- per batch whatever its size, and two CTEs updating one customer row is undefined in
         -- Postgres. Only 'lead' is rewritten, so a lead somebody already classified — including
         -- won/lost — is left exactly as it is and can never be dragged backward by a late sync.
         lifecycle_stage = CASE WHEN c.lifecycle_stage = 'lead'
                                THEN 'opportunity' ELSE c.lifecycle_stage END,
         stage_entered_at = CASE WHEN c.lifecycle_stage = 'lead'
                                 THEN now() ELSE c.stage_entered_at END,
         updated_at = now()
    FROM customer_touches touch
   WHERE c.tenant_id = $1
     AND c.id = touch.customer_id
     AND c.deleted_at IS NULL
  RETURNING c.id
)
SELECT i.input_index,
       i.event_id,
       resolved.id AS call_id,
       (resolved.inserted AND i.event_rank = 1) AS inserted
  FROM input i
  JOIN resolved_events resolved ON resolved.event_id = i.event_id
 ORDER BY i.input_index`;

async function upsertCallLogV2Batch(db, {
  tenantId,
  userId,
  deviceInstallId,
  events,
}) {
  if (events.length === 0) return [];
  const payload = events.map(({ inputIndex, call, phone }) => ({
    input_index: inputIndex,
    event_id: call.event_id,
    legacy_device_call_id: call.legacy_device_call_id,
    raw_number: call.number || null,
    phone_e164: phone?.e164 || null,
    call_type: call.type,
    occurred_at: new Date(call.date_ms).toISOString(),
    duration_seconds: call.duration_seconds,
    cached_name: call.cached_name || null,
    recordable: isRecordableCallType(call.type),
  }));
  const { rows } = await db.query(CALL_SYNC_V2_BATCH_SQL, [
    tenantId,
    userId,
    deviceInstallId,
    JSON.stringify(payload),
  ]);
  if (rows.length !== events.length) {
    const error = new Error('call_sync_v2_unresolved_event');
    error.code = 'CALL_SYNC_V2_UNRESOLVED_EVENT';
    throw error;
  }
  return rows;
}

const PG_UNIQUE_VIOLATION = '23505';

// An identity collision invisible to the batch pre-checks (e.g. a legacy device_call_id row
// already holding this value) raises 23505 for the WHOLE statement — and the client retries the
// identical batch forever. Persist through savepoints so only the poisoned event is rejected.
// tenantContext wraps every request in a transaction, so SAVEPOINT is always valid here, and the
// per-device advisory lock serializes same-device batches around the fallback loop.
async function persistCallSyncV2Events(db, {
  tenantId,
  userId,
  deviceInstallId,
  events,
  results,
}) {
  if (events.length === 0) return { persistedRows: [], survivingEvents: events };
  await db.query('SAVEPOINT call_sync_v2_batch');
  try {
    const persistedRows = await upsertCallLogV2Batch(db, {
      tenantId, userId, deviceInstallId, events,
    });
    await db.query('RELEASE SAVEPOINT call_sync_v2_batch');
    return { persistedRows, survivingEvents: events };
  } catch (error) {
    if (error.code !== PG_UNIQUE_VIOLATION) throw error;
    await db.query('ROLLBACK TO SAVEPOINT call_sync_v2_batch');
  }
  const persistedRows = [];
  const survivingEvents = [];
  for (const event of events) {
    await db.query('SAVEPOINT call_sync_v2_ev');
    try {
      const rows = await upsertCallLogV2Batch(db, {
        tenantId, userId, deviceInstallId, events: [event],
      });
      await db.query('RELEASE SAVEPOINT call_sync_v2_ev');
      persistedRows.push(...rows);
      survivingEvents.push(event);
    } catch (error) {
      if (error.code !== PG_UNIQUE_VIOLATION) throw error;
      await db.query('ROLLBACK TO SAVEPOINT call_sync_v2_ev');
      results[event.inputIndex] = {
        event_id: event.call.event_id,
        status: 'terminal_reject',
        reason: 'identity_conflict',
      };
    }
  }
  return { persistedRows, survivingEvents };
}

function mergeCallSyncV2Rows(results, validEvents, persistedRows) {
  const validByInput = new Map(validEvents.map(event => [event.inputIndex, event]));
  const pendingRecordings = [];
  for (const row of persistedRows) {
    const inputIndex = Number(row.input_index);
    const event = validByInput.get(inputIndex);
    if (!event) {
      const error = new Error('call_sync_v2_unknown_result');
      error.code = 'CALL_SYNC_V2_UNKNOWN_RESULT';
      throw error;
    }
    const result = {
      event_id: event.call.event_id,
      status: row.inserted ? 'accepted' : 'duplicate',
      call_id: row.call_id,
      recording_state: 'not_offered',
    };
    results[inputIndex] = result;
    if (event.recordingUploadable && isRecordableCallType(event.call.type)) {
      pendingRecordings.push({
        input_index: inputIndex,
        call_id: row.call_id,
        event_id: event.call.event_id,
        legacy_device_call_id: event.call.legacy_device_call_id,
        result,
      });
    }
  }
  let missingAcknowledgement = false;
  for (let index = 0; index < results.length; index += 1) {
    if (results[index] == null) {
      missingAcknowledgement = true;
      break;
    }
  }
  if (missingAcknowledgement) {
    const error = new Error('call_sync_v2_missing_acknowledgement');
    error.code = 'CALL_SYNC_V2_MISSING_ACKNOWLEDGEMENT';
    throw error;
  }
  pendingRecordings.sort((a, b) => a.input_index - b.input_index);
  return { results, pendingRecordings };
}

const uploadUrlSchema = z
  .object({
    file_name: z.string().trim().min(1).max(220),
    content_type: z.string().trim().min(3).max(120).default('application/octet-stream'),
    size_bytes: z.coerce.number().int().min(1).max(MAX_RECORDING_BYTES),
    duration_ms: z.coerce.number().int().min(0).max(24 * 60 * 60 * 1000).nullable().optional(),
    disclosure_preamble_version: z.string().trim().min(1).max(80).optional(),
    disclosure_language: z.enum(['en', 'hi']).optional().default('en'),
    disclosure_accepted_at: z.string().trim().min(1).max(80).optional(),
  })
  .strict();

async function fetchCallForRecording(db, req, callId) {
  const { rows } = await db.query(
    `SELECT cl.id, cl.tenant_id, cl.agent_user_id, cl.customer_id, cl.call_type,
            cl.raw_number, cl.phone_e164, t.industry, t.settings
       FROM anvatrix.call_logs cl
       JOIN anvatrix.tenants t ON t.id = cl.tenant_id
      WHERE cl.tenant_id = $1
        AND cl.id = $2
      LIMIT 1`,
    [req.auth.tenantId, callId]
  );
  const row = rows[0] || null;
  if (!row) return null;
  if (row.agent_user_id === req.auth.userId) return row;
  // Recording WRITE endpoints are always own-agent only. Admin/manager coaching access belongs
  // exclusively to the separate read-side authorizer below; allowing a privileged foreground
  // session here would let it attach arbitrary audio to another employee's call.
  return null;
}

// Day 94 — READ-side authorizer for the customer-detail Calls surface (list / play /
// download / notes / flag). Distinct from fetchCallForRecording (strictly own-agent —
// the agent-WRITE upload/confirm paths): this mirrors the within-tenant scope model
// (scope.js effectiveScopeKind) so the MANAGER coaching premise actually works —
//   admin/super_admin           → any call in the tenant
//   manager WITH a branch→ calls placed by an agent in their branch
//   everyone else               → only their OWN calls
// A branchless manager falls through
// to 'own' — the SAME most-restrictive default applyScope uses on every other tab of this
// page, NOT a 400 that would uniquely break the Calls tab. Returns the row or null.
async function fetchCallForReview(db, req, callId) {
  const { rows } = await db.query(
    `SELECT cl.id, cl.tenant_id, cl.agent_user_id, cl.customer_id, cl.call_type
       FROM anvatrix.call_logs cl
      WHERE cl.tenant_id = $1 AND cl.id = $2
      LIMIT 1`,
    [req.auth.tenantId, callId]
  );
  const row = rows[0] || null;
  if (!row) return null;
  const kind = effectiveScopeKind(req.auth);
  if (kind === 'all') return row;
  if (kind === 'own') return row.agent_user_id === req.auth.userId ? row : null;
  // 'branch' — the call's agent must sit in the manager's branch.
  const { rows: m } = await db.query(
    `SELECT 1 FROM anvatrix.users WHERE tenant_id = $1 AND id = $2 AND branch_id = $3 LIMIT 1`,
    [req.auth.tenantId, row.agent_user_id, req.auth.branchId]
  );
  return m.length ? row : null;
}

// Three-tier within-tenant filter for the per-customer call LIST (RLS pins only the
// tenant — without this, any agent would see every colleague's calls to a shared
// customer). call_logs has agent_user_id but NO branch_id, so the branch tier resolves
// through the users table (same shape as scope.taskClause). Pushes its own bind values
// onto `params` and returns the SQL fragment, or '' for full-access roles.
function callVisibilityClause(req, params) {
  const kind = effectiveScopeKind(req.auth);
  if (kind === 'all') return '';
  if (kind === 'branch') {
    params.push(req.auth.tenantId);
    const t = params.length;
    params.push(req.auth.branchId);
    const b = params.length;
    return `cl.agent_user_id IN (SELECT id FROM anvatrix.users WHERE tenant_id = $${t} AND branch_id = $${b})`;
  }
  params.push(req.auth.userId);
  return `cl.agent_user_id = $${params.length}`;
}

// ----------------------------------------------------------------------------
// Day 101 — Call report analytics (KPIs + branch/agent/day/number rollups)
// ----------------------------------------------------------------------------
// Reports bucket by IST day (matches the app's calls_tab IST grouping), so the
// from/to window AND the per-day rollup both compare on
// (occurred_at AT TIME ZONE 'Asia/Kolkata')::date. REPORT_TZ is a server constant
// (never user input) so it is safe to interpolate into SQL.
const REPORT_TZ = 'Asia/Kolkata';
const YMD_RE = /^\d{4}-\d{2}-\d{2}$/;

function isRealYmd(value) {
  if (!YMD_RE.test(value || '')) return false;
  const [year, month, day] = value.split('-').map(Number);
  const date = new Date(Date.UTC(year, month - 1, day));
  return date.getUTCFullYear() === year
    && date.getUTCMonth() === month - 1
    && date.getUTCDate() === day;
}

const ymdQueryValue = z.string().refine(isRealYmd, { message: 'invalid_date' });
const cursorTimestampValue = z.string().trim().max(80).datetime({ offset: true });

function requireCompleteCursor(value, ctx) {
  if (!!value.before === !!value.before_id) return;
  ctx.addIssue({
    code: z.ZodIssueCode.custom,
    message: 'cursor_requires_before_and_before_id',
    path: value.before ? ['before_id'] : ['before'],
  });
}

// Cursor and offset paging are deliberately two separate contracts. Existing
// clients keep the stable keyset path when `page` is absent; desktop tables can
// opt into an exact `{ total, page, limit }` response by sending `page`.
function validateListPaging(value, ctx) {
  requireCompleteCursor(value, ctx);
  if (value.page == null || (!value.before && !value.before_id)) return;
  ctx.addIssue({
    code: z.ZodIssueCode.custom,
    message: 'page_and_cursor_are_mutually_exclusive',
    path: ['page'],
  });
}

const customerCallListQuerySchema = z.object({
  customer_id: z.string().uuid(),
  before: cursorTimestampValue.optional(),
  before_id: z.string().uuid().optional(),
}).strict().superRefine(requireCompleteCursor);

const coachingQueueQuerySchema = z.object({
  branch_id: z.string().uuid().optional(),
  agent_id: z.string().uuid().optional(),
  call_type: callTypeSchema.optional(),
  flagged_by_id: z.string().uuid().optional(),
  feedback_state: z.enum(['has_feedback', 'awaiting_feedback']).optional(),
  from: ymdQueryValue.optional(),
  to: ymdQueryValue.optional(),
  q: z.string().trim().max(80).optional(),
  before: cursorTimestampValue.optional(),
  before_id: z.string().uuid().optional(),
  page: z.coerce.number().int().min(1).optional(),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict().superRefine(validateListPaging);

const callReportQuerySchema = z.object({
  agent_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  from: ymdQueryValue.optional(),
  to: ymdQueryValue.optional(),
  call_type: callTypeSchema.optional(),
  duration_bucket: z.enum(['under_1m', 'one_to_five_min', 'five_plus_min']).optional(),
  lead_state: z.enum(['linked', 'not_linked']).optional(),
  recording_state: z.enum(['ready', 'none']).optional(),
  q: z.string().trim().max(80).optional(),
  before: cursorTimestampValue.optional(),
  before_id: z.string().uuid().optional(),
  page: z.coerce.number().int().min(1).optional(),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict().superRefine(validateListPaging);

// Export is deliberately a separate strict contract: it accepts the exact
// visible All calls scope, but never a cursor/page/limit. The backend streams
// the complete matching predicate rather than exporting whichever page the
// Flutter table happens to have loaded.
const callReportExportQuerySchema = z.object({
  agent_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  from: ymdQueryValue.optional(),
  to: ymdQueryValue.optional(),
  call_type: callTypeSchema.optional(),
  duration_bucket: z.enum(['under_1m', 'one_to_five_min', 'five_plus_min']).optional(),
  lead_state: z.enum(['linked', 'not_linked']).optional(),
  recording_state: z.enum(['ready', 'none']).optional(),
  q: z.string().trim().max(80).optional(),
}).strict();

const callReportSummaryQuerySchema = z.object({
  agent_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  from: ymdQueryValue.optional(),
  to: ymdQueryValue.optional(),
}).strict();

// Today (or N IST-days ago) as a YYYY-MM-DD string. Backend Date is unconstrained.
function istYmd(offsetDays = 0) {
  const ms = Date.now() + 5.5 * 3600 * 1000 - offsetDays * 86400000;
  return new Date(ms).toISOString().slice(0, 10);
}

// Resolve the report window from raw query params. Accepts YYYY-MM-DD; defaults to the
// last 30 IST days (inclusive). Swaps a reversed range so the window is always valid.
function resolveReportRange(rawFrom, rawTo) {
  let from = YMD_RE.test(rawFrom || '') ? rawFrom : istYmd(29);
  let to = YMD_RE.test(rawTo || '') ? rawTo : istYmd(0);
  if (from > to) { const tmp = from; from = to; to = tmp; }
  return { from, to };
}

// Append the inclusive IST day-window predicate to `params`, returning the SQL fragment
// (leading ' AND '). from/to are pushed as YYYY-MM-DD and compared as ::date.
function dateRangeClause(params, range) {
  params.push(range.from);
  const f = params.length;
  params.push(range.to);
  const t = params.length;
  return ` AND (cl.occurred_at AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $${f}::date AND $${t}::date`;
}

// Shared WHERE body for the report-summary aggregates: tenant + role visibility
// (callVisibilityClause) + optional agent/branch narrowing + the IST day window. Appends
// its binds to `params` (which MUST start as [tenantId]) and returns the predicate with no
// leading WHERE. Call once PER query — each query owns its own params array so $-indices
// line up. Queries that use the branch narrow must LEFT JOIN anvatrix.users ag.
function summaryWhere(req, params, { agentId, branchId, range }) {
  let sql = 'cl.tenant_id = $1';
  const vis = callVisibilityClause(req, params);
  if (vis) sql += ` AND ${vis}`;
  if (agentId) {
    params.push(agentId);
    sql += ` AND cl.agent_user_id = $${params.length}`;
  }
  if (branchId) {
    params.push(branchId);
    sql += ` AND ag.branch_id = $${params.length}`;
  }
  sql += dateRangeClause(params, range);
  return sql;
}

const COACHING_QUEUE_FROM = `FROM anvatrix.call_logs cl
  LEFT JOIN anvatrix.users ag ON ag.id = cl.agent_user_id
  LEFT JOIN anvatrix.branches ab ON ab.id = ag.branch_id
  LEFT JOIN anvatrix.users fl ON fl.id = cl.flagged_by
  LEFT JOIN anvatrix.customers cu ON cu.id = cl.customer_id`;

const CALL_REPORT_FROM = `FROM anvatrix.call_logs cl
  LEFT JOIN anvatrix.users ag ON ag.id = cl.agent_user_id
  LEFT JOIN anvatrix.branches ab ON ab.id = ag.branch_id
  LEFT JOIN anvatrix.customers cu ON cu.id = cl.customer_id
  LEFT JOIN anvatrix.customers cuphone
    ON cl.customer_id IS NULL
   AND cuphone.tenant_id = cl.tenant_id
   AND cuphone.deleted_at IS NULL
   AND NULLIF(BTRIM(cl.phone_e164), '') IS NOT NULL
   AND cuphone.phone_e164 = cl.phone_e164`;

const CALL_REPORT_CUSTOMER_NAME =
  `COALESCE(NULLIF(BTRIM(cu.name), ''), NULLIF(BTRIM(cuphone.name), ''))`;

function appendResolvedDateRange(where, params, range) {
  if (!range) return;
  where.push(dateRangeClause(params, range).replace(/^ AND /, ''));
}

// One predicate builder feeds BOTH the exact COUNT and the matching row query.
// Keep every role/tenant/filter clause here so the two results cannot drift.
function buildCoachingQueueFilter(req, filters, { includeCursor = false } = {}) {
  const params = [req.auth.tenantId];
  const where = ['cl.tenant_id = $1', 'cl.is_important = TRUE'];
  const visibility = callVisibilityClause(req, params);
  if (visibility) where.push(visibility);
  if (filters.agent_id) {
    params.push(filters.agent_id);
    where.push(`cl.agent_user_id = $${params.length}`);
  }
  if (filters.branch_id) {
    params.push(filters.branch_id);
    where.push(`ag.branch_id = $${params.length}`);
  }
  if (filters.call_type) {
    params.push(filters.call_type);
    where.push(`cl.call_type = $${params.length}`);
  }
  if (filters.flagged_by_id) {
    params.push(filters.flagged_by_id);
    where.push(`cl.flagged_by = $${params.length}`);
  }
  if (filters.feedback_state === 'has_feedback') {
    where.push(`EXISTS (
      SELECT 1 FROM anvatrix.call_notes feedback
       WHERE feedback.tenant_id = cl.tenant_id
         AND feedback.call_log_id = cl.id
         AND feedback.note_type = 'manager_feedback'
    )`);
  } else if (filters.feedback_state === 'awaiting_feedback') {
    where.push(`NOT EXISTS (
      SELECT 1 FROM anvatrix.call_notes feedback
       WHERE feedback.tenant_id = cl.tenant_id
         AND feedback.call_log_id = cl.id
         AND feedback.note_type = 'manager_feedback'
    )`);
  }
  const range = (filters.from || filters.to)
    ? resolveReportRange(filters.from, filters.to)
    : null;
  appendResolvedDateRange(where, params, range);
  if (filters.q) {
    params.push(`%${filters.q}%`);
    const q = params.length;
    where.push(`(
      COALESCE(ag.emp_code, '') ILIKE $${q} OR
      COALESCE(ag.name, '') ILIKE $${q} OR
      COALESCE(ab.name, '') ILIKE $${q} OR
      COALESCE(cu.name, '') ILIKE $${q} OR
      COALESCE(fl.name, '') ILIKE $${q}
    )`);
  }
  if (includeCursor && filters.before && filters.before_id) {
    params.push(filters.before);
    const timestamp = params.length;
    params.push(filters.before_id);
    where.push(`(cl.occurred_at, cl.id) < ($${timestamp}::timestamptz, $${params.length}::uuid)`);
  }
  return { from: COACHING_QUEUE_FROM, where: where.join(' AND '), params };
}

function callReportRecordingStateClause(recordingState, recordingsReady) {
  if (recordingState === 'ready') {
    return recordingsReady
      ? `EXISTS (
          SELECT 1 FROM anvatrix.call_recordings rf
           WHERE rf.tenant_id = cl.tenant_id
             AND rf.call_log_id = cl.id
             AND rf.status = 'active'
        )`
      : 'FALSE';
  }
  if (recordingState === 'none' && recordingsReady) {
    return `NOT EXISTS (
      SELECT 1 FROM anvatrix.call_recordings rf
       WHERE rf.tenant_id = cl.tenant_id
         AND rf.call_log_id = cl.id
         AND rf.status = 'active'
    )`;
  }
  // Before the recording migration every call truthfully belongs to the "none"
  // bucket, so no predicate is required. "ready" is handled as FALSE above.
  return '';
}

function buildCallReportFilter(
  req,
  query,
  { includeCursor = false, recordingsReady = true } = {}
) {
  const params = [req.auth.tenantId];
  const where = ['cl.tenant_id = $1'];
  const visibility = callVisibilityClause(req, params);
  if (visibility) where.push(visibility);
  if (query.agent_id) {
    params.push(query.agent_id);
    where.push(`cl.agent_user_id = $${params.length}`);
  }
  if (query.branch_id) {
    params.push(query.branch_id);
    where.push(`ag.branch_id = $${params.length}`);
  }
  const range = (query.from || query.to)
    ? resolveReportRange(query.from, query.to)
    : null;
  appendResolvedDateRange(where, params, range);
  if (query.call_type) {
    params.push(query.call_type);
    where.push(`cl.call_type = $${params.length}`);
  }
  if (query.duration_bucket === 'under_1m') {
    where.push('cl.duration_seconds < 60');
  } else if (query.duration_bucket === 'one_to_five_min') {
    where.push('cl.duration_seconds >= 60 AND cl.duration_seconds < 300');
  } else if (query.duration_bucket === 'five_plus_min') {
    where.push('cl.duration_seconds >= 300');
  }
  if (query.lead_state === 'linked') {
    where.push('cl.customer_id IS NOT NULL');
  } else if (query.lead_state === 'not_linked') {
    where.push('cl.customer_id IS NULL');
  }
  const recordingStateClause = callReportRecordingStateClause(
    query.recording_state,
    recordingsReady
  );
  if (recordingStateClause) where.push(recordingStateClause);
  if (query.q) {
    params.push(`%${query.q}%`);
    const q = params.length;
    where.push(`(
      COALESCE(cl.phone_e164, '') ILIKE $${q} OR
      COALESCE(cl.raw_number, '') ILIKE $${q} OR
      COALESCE(cl.cached_name, '') ILIKE $${q} OR
      COALESCE(cu.name, '') ILIKE $${q} OR
      COALESCE(cuphone.name, '') ILIKE $${q}
    )`);
  }
  if (includeCursor && query.before && query.before_id) {
    params.push(query.before);
    const timestamp = params.length;
    params.push(query.before_id);
    where.push(`(cl.occurred_at, cl.id) < ($${timestamp}::timestamptz, $${params.length}::uuid)`);
  }
  return { from: CALL_REPORT_FROM, where: where.join(' AND '), params };
}

function callReportCsvCell(value) {
  let cell = value == null ? '' : String(value);
  if (/^[=+\-@\t\r]/.test(cell)) cell = `'${cell}`;
  return `"${cell.replace(/"/g, '""')}"`;
}

function callReportIstParts(value) {
  const instant = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(instant.getTime())) return null;
  // IST is fixed UTC+05:30 and has no DST. Shift once, then read UTC fields so
  // report exports remain identical regardless of the Node host timezone.
  const ist = new Date(instant.getTime() + 330 * 60 * 1000);
  return {
    year: ist.getUTCFullYear(),
    month: ist.getUTCMonth(),
    day: ist.getUTCDate(),
    hour: ist.getUTCHours(),
    minute: ist.getUTCMinutes(),
  };
}

const CALL_REPORT_MONTHS = Object.freeze([
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
]);

function formatCallReportIstDate(value) {
  const parts = callReportIstParts(value);
  if (!parts) return '';
  return `${String(parts.day).padStart(2, '0')}-${CALL_REPORT_MONTHS[parts.month]}-${parts.year}`;
}

function formatCallReportIstTime(value) {
  const parts = callReportIstParts(value);
  if (!parts) return '';
  const period = parts.hour >= 12 ? 'PM' : 'AM';
  const hour12 = parts.hour % 12 || 12;
  return `${String(hour12).padStart(2, '0')}:${String(parts.minute).padStart(2, '0')} ${period}`;
}

function formatCallReportDurationHms(value) {
  const seconds = Math.max(0, Math.trunc(Number(value) || 0));
  const hours = Math.trunc(seconds / 3600);
  const minutes = Math.trunc((seconds % 3600) / 60);
  const remainder = seconds % 60;
  return [hours, minutes, remainder].map((part) => String(part).padStart(2, '0')).join(':');
}

function callReportTypeLabel(value) {
  const labels = {
    incoming: 'Incoming',
    outgoing: 'Outgoing',
    missed: 'Missed',
    rejected: 'Rejected',
    blocked: 'Blocked',
    voicemail: 'Voicemail',
    unknown: 'Unknown',
  };
  return labels[value] || 'Unknown';
}

function callReportContactName(call) {
  const crm = String(call.customer_name || '').trim();
  if (crm) return crm;
  const cached = String(call.cached_name || '').trim();
  if (cached) return cached;
  return '—';
}

function buildCallReportCallsCsv(rows) {
  const row = (cells) => cells.map(callReportCsvCell).join(',');
  const lines = [row([
    'Emp code',
    'Agent',
    'Branch',
    'Contact',
    'Phone',
    'Type',
    'Date',
    'Call start time',
    'Call end time',
    'Duration',
    'Lead',
    'Recording',
  ])];
  for (const call of rows) {
    const durationSeconds = Math.max(0, Math.trunc(Number(call.duration_seconds) || 0));
    const startAt = callReportDisplayStartAt(call);
    const endAt = callReportDisplayEndAt(call);
    const recordable = call.call_type === 'incoming' || call.call_type === 'outgoing';
    lines.push(row([
      call.agent_emp_code || '',
      call.agent_name || 'Unknown agent',
      call.agent_branch_name || '',
      callReportContactName(call),
      call.phone_e164 || call.raw_number || '',
      callReportTypeLabel(call.call_type),
      formatCallReportIstDate(call.occurred_at),
      formatCallReportIstTime(startAt),
      endAt ? formatCallReportIstTime(endAt) : '—',
      formatCallReportDurationHms(durationSeconds),
      call.customer_id ? 'Lead' : 'Not a lead',
      recordable && call.recording_status === 'active' ? 'Ready' : 'None',
    ]));
  }
  return `${lines.join('\r\n')}\r\n`;
}

// DPDP §7 — a customer voice recording is personal data. Log play (view) / download access
// best-effort: SAVEPOINT-isolated so an audit-write failure NEVER breaks playback (mirrors
// messages.logComm). file_access_log.file_id is a loose UUID (no live FK, schema.sql), so a
// recording id inserts cleanly. action enum is view|download|delete|share → play maps to 'view'.
async function logRecordingAccess(db, req, recordingId, action) {
  try {
    await db.query('SAVEPOINT fal_log');
    await db.query(
      `INSERT INTO anvatrix.file_access_log
         (tenant_id, file_id, user_id, action, ip_address, user_agent)
       VALUES ($1, $2, $3, $4, $5, $6)`,
      [
        req.auth.tenantId,
        recordingId,
        req.auth.userId,
        action,
        req.ip || null,
        (req.get('user-agent') || '').slice(0, 500) || null,
      ]
    );
    await db.query('RELEASE SAVEPOINT fal_log');
  } catch (e) {
    try { await db.query('ROLLBACK TO SAVEPOINT fal_log'); } catch (_) { /* txn already gone */ }
    logger.warn({ err: e.message, recordingId, action }, '[calls] file_access_log write failed');
  }
}

// A Content-Disposition filename is attacker-influenced (the device-supplied file_name).
// Strip everything but [A-Za-z0-9._-] so it can't break out of the header / inject CRLF,
// and fall back to a deterministic name when the cleaned value has no usable extension.
function sanitizeDownloadName(fileName, contentType, callId) {
  const cleaned = String(fileName || '')
    .replace(/[^A-Za-z0-9._-]/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 100);
  if (cleaned && /\.[a-z0-9]{2,5}$/i.test(cleaned)) return cleaned;
  return `recording-${callId}.${extensionFor(fileName, contentType)}`;
}

const noteSchema = z.object({ body: z.string().trim().min(1).max(2000) }).strict();
const flagSchema = z.object({ is_important: z.boolean() }).strict();

function extensionFor(fileName, contentType) {
  const name = String(fileName || '').toLowerCase();
  const match = name.match(/\.([a-z0-9]{2,5})$/);
  if (match) return match[1];
  const type = String(contentType || '').toLowerCase();
  if (type.includes('mpeg')) return 'mp3';
  if (type.includes('mp4') || type.includes('aac')) return 'm4a';
  if (type.includes('ogg')) return 'ogg';
  if (type.includes('wav')) return 'wav';
  if (type.includes('amr')) return 'amr';
  return 'bin';
}

function parsedDateOrNull(value) {
  if (!value) return null;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
}

function allowedRecordingContentType(contentType) {
  const clean = String(contentType || '')
    .split(';')[0]
    .trim()
    .toLowerCase();
  return ALLOWED_RECORDING_TYPES.has(clean);
}

function disclosureUploadError(callRow, body, isDeviceSync = false) {
  if (!recordingDisclosureRequired(callRow)) return null;
  // Day 107 hardening (DPDP defense-in-depth) — a BACKGROUND device-sync upload cannot perform a
  // per-call attestation (the agent isn't present to read the disclosure and tap "accept"). So a
  // regulated tenant that requires disclosure but has NOT turned on standing auto-attest must never
  // accept a worker-uploaded recording carrying a self-generated proof. Refuse here; the foreground
  // per-call attestation flow handles those calls instead. The Flutter client already gates this
  // client-side (CallSyncApi.autoAttestProofFor) — this is the matching server enforcement.
  if (isDeviceSync && !recordingDisclosureAutoAttest(callRow)) {
    return {
      status: 403,
      body: { error: 'auto_attest_not_enabled' },
    };
  }
  if (!recordingDisclosurePreamble(callRow)) {
    return {
      status: 409,
      body: { error: 'recording_disclosure_preamble_missing' },
    };
  }
  if (body.duration_ms == null || body.duration_ms < MIN_DISCLOSURE_RECORDING_MS) {
    return {
      status: 422,
      body: {
        error: 'recording_too_short_for_disclosure',
        min_duration_ms: MIN_DISCLOSURE_RECORDING_MS,
      },
    };
  }
  const acceptedAt = parsedDateOrNull(body.disclosure_accepted_at);
  if (!body.disclosure_preamble_version || !acceptedAt) {
    return {
      status: 422,
      body: { error: 'recording_disclosure_required' },
    };
  }
  return null;
}

// Day 101 — POST /v1/calls/device-token — mint the LONG-LIVED, call-sync-only token the native
// background worker uses (so it never refreshes the rotating session token → never trips
// reuse-detection → never logs the agent out). Normal session auth required to issue it. The owner
// (super_admin) is never call-tracked, so they get none. Re-callable: the app fetches a fresh one
// on each login (the old one simply keeps working until it expires — they are stateless JWTs).
router.post('/device-token', authRequired, async (req, res, next) => {
  if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_not_tracked' });
  try {
    if (!(await callTrackingAllowed(adminPool, req))) {
      return res.status(403).json({ error: 'crm_call_tracking_disabled' });
    }
    const token = signDeviceSyncToken({
      id: req.auth.userId,
      tenant_id: req.auth.tenantId,
      branch_id: req.auth.branchId,
      role: req.auth.role,
      token_version: req.auth.tokenVersion,
    });
    return res.json({ device_sync_token: token, expires_in_days: 180 });
  } catch (e) {
    return next(e);
  }
});

router.post('/sync', callSyncAuth, callSyncWriteLimiter, tenantContext, async (req, res, next) => {
  // The super_admin is the OWNER — they are NEVER call-tracked (mirrors the attendance punch
  // block, 2026-06-11). This is the single collection entry point for call_logs, so the hard
  // block here means not one of the owner's calls can ever be stored — even via a direct API
  // hit. The own-device Call-logs UI is already hidden for the role; this is defense-in-depth.
  if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_not_tracked' });
  const parsed = syncSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  if (req.auth.deviceInstallId
      && req.auth.deviceInstallId !== parsed.data.device_install_id) {
    return res.status(403).json({ error: 'device_install_mismatch' });
  }

  try {
    if (!(await callTrackingAllowed(req.db, req))) {
      return res.status(403).json({ error: 'crm_call_tracking_disabled' });
    }
    if (!(await callLogsTableReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }

    const tenantId = req.auth.tenantId;
    const tenant = await fetchTenantCompliance(req.db, tenantId);
    const disclosureRequired = recordingDisclosureRequired(tenant);
    const { device_install_id: deviceInstallId, calls } = parsed.data;
    const stats = {
      received: calls.length,
      inserted: 0,
      deduped: 0,
      matched_customers: 0,
      skipped_invalid_numbers: 0,
      skipped_private_numbers: 0,
      skipped_disclosure_short: 0,
      skipped_disclosure_metadata: 0,
      recordings_already_active: 0,
    };
    // Calls whose matched recording passed every gate (disclosure incl.) and is therefore safe to
    // upload. The client maps device_call_id → the on-device file and runs the upload-url → PUT →
    // confirm pipeline (the actual audio file never travels through /sync — only its metadata).
    const pendingRecordings = [];
    // Calls whose device reported the source file terminally gone (deleted by an OEM
    // auto-clean or the user before upload) — recorded as an explicit miss, never re-offered.
    const lostRecordingCallIds = [];
    const timingItems = [];

    for (const call of calls) {
      if (call.date_ms > Date.now() + MAX_DEVICE_CLOCK_SKEW_MS) {
        stats.skipped_invalid_numbers += 1;
        continue;
      }
      // Same-to-same contract: trust the exact Android CallLog.Calls.TYPE supplied by the device.
      // Duration cannot determine incoming/outgoing direction and therefore never rewrites it.
      let recordingUploadable = !!call.recording && !call.recording_blocked_reason;
      if (call.recording_blocked_reason === 'disclosure_too_short') {
        stats.skipped_disclosure_short += 1;
      } else if (disclosureRequired && call.recording) {
        const duration = call.recording.duration_ms;
        if (duration == null || duration < MIN_DISCLOSURE_RECORDING_MS) {
          stats.skipped_disclosure_short += 1;
          recordingUploadable = false;
        } else if (!call.recording.disclosure_preamble_version || !call.recording.disclosure_accepted_at) {
          stats.skipped_disclosure_metadata += 1;
          recordingUploadable = false;
        }
      }
      const existing = await findExistingCallLog(req.db, req, call.device_call_id);
      const phone = normalizePhone(call.number || '');
      let customerId = null;

      if (existing && existing.customer_id) {
        customerId = existing.customer_id || null;
      } else if (phone) {
        // Link to an EXISTING customer only — a call is NEVER auto-converted into a lead.
        // Call logs are an activity record; an unknown number falls through and the call is
        // stored with customer_id = NULL (still visible in the agent + manager call views).
        // A user promotes an unknown number to a lead manually ("Add as lead").
        const matched = await findCustomerByPhone(req.db, tenantId, phone.e164);
        if (matched) {
          customerId = matched.id;
          stats.matched_customers += 1;
        }
      } else if ((call.number || '').trim() === '') {
        stats.skipped_private_numbers += 1;
      } else {
        stats.skipped_invalid_numbers += 1;
      }

      if (customerId && isRecordableCallType(call.type)) {
        await touchCustomerFromCall(req.db, tenantId, customerId, call);
        // A logged call IS work on that lead, so it must leave the New bucket. Gated on the same
        // `recordable` test as the touch above: a missed/rejected call is an audit event, not work.
        await markLeadWorked(req.db, {
          tenantId, customerId, trigger: 'call', actorId: req.auth.userId,
        });
      }

      const row = await upsertCallLog(req.db, req, deviceInstallId, call, phone, customerId);
      if (row.inserted === true) stats.inserted += 1;
      else stats.deduped += 1;
      const timing = callTimingPayload(row.id, call);
      if (timing) timingItems.push(timing);
      // Only the two connected direction types can carry audio. Rejected, blocked, voicemail,
      // unknown, and missed remain exact audit events and are never offered to the upload worker.
      if (recordingUploadable && isRecordableCallType(call.type)) {
        pendingRecordings.push({ call_id: row.id, device_call_id: call.device_call_id });
      }
      if (call.recording_blocked_reason === 'source_file_missing') {
        lostRecordingCallIds.push(row.id);
      }
    }

    await applyCallLogTiming(req.db, {
      tenantId,
      userId: req.auth.userId,
      items: timingItems,
    });

    // Server-authoritative upload-state: never re-offer a recording whose upload already
    // landed (call_recordings.status = 'active'). The client tracks uploads in a local
    // SharedPreferences snapshot, but a process killed between /confirm and that prefs write
    // loses the snapshot — without this guard the next /sync would re-PUT the same bytes to R2.
    // A single set-membership query against the just-offered call_log ids keeps it O(1) round-trips
    // and is guarded so it stays a no-op before the call_recordings migration is applied.
    let offeredRecordings = pendingRecordings;
    if (pendingRecordings.length && (await callRecordingsTableReady(req.db))) {
      const { rows: activeRows } = await req.db.query(
        `SELECT call_log_id
           FROM anvatrix.call_recordings
          WHERE tenant_id = $1
            AND status IN ('active', 'deleted')
            AND call_log_id = ANY($2::uuid[])`,
        [tenantId, pendingRecordings.map((p) => p.call_id)]
      );
      if (activeRows.length) {
        const active = new Set(activeRows.map((r) => r.call_log_id));
        offeredRecordings = pendingRecordings.filter((p) => !active.has(p.call_id));
        stats.recordings_already_active = pendingRecordings.length - offeredRecordings.length;
      }
    }

    // Reconciliation (audit 21-Aug-2026): persist the recording promise durably in the same
    // txn that stores the call. Without this, a device whose upload job later dies leaves a
    // call row indistinguishable from one that never had audio, so the server could not
    // enumerate, age, alert on, or re-request missing recordings. COALESCE keeps the
    // earliest promise so re-syncs never reset the age a sweeper would alert on.
    const reconciliationReady = await recordingExpectedColumnReady(req.db);
    if (reconciliationReady && offeredRecordings.length) {
      await req.db.query(
        `UPDATE anvatrix.call_logs
            SET recording_expected_at = COALESCE(recording_expected_at, now())
          WHERE tenant_id = $1 AND id = ANY($2::uuid[])`,
        [tenantId, offeredRecordings.map((p) => p.call_id)]
      );
    }
    if (reconciliationReady && lostRecordingCallIds.length) {
      await req.db.query(
        `UPDATE anvatrix.call_logs
            SET recording_missing_reason = 'source_file_missing',
                recording_expected_at = NULL,
                updated_at = now()
          WHERE tenant_id = $1 AND id = ANY($2::uuid[])`,
        [tenantId, lostRecordingCallIds]
      );
    }

    // Day 93 — stamp last_success_at on this device's heartbeat (committed sync only). Guarded
    // so /sync stays a no-op before the heartbeat migration runs. The separate /heartbeat
    // endpoint advances last_seen_at (incl. zero-delta opens); this is the ONLY writer of
    // last_success_at, and it rides the /sync txn so it only lands on a real success.
    if (await heartbeatTableReady(req.db)) {
      await req.db.query(
        `INSERT INTO anvatrix.call_sync_heartbeats
           (tenant_id, agent_user_id, device_install_id, last_seen_at, last_success_at, last_status, updated_at)
         VALUES ($1, $2, $3, now(), now(), 'ok', now())
         ON CONFLICT (tenant_id, agent_user_id, device_install_id)
         DO UPDATE SET last_seen_at = now(), last_success_at = now(), last_status = 'ok', updated_at = now()`,
        [tenantId, req.auth.userId, deviceInstallId]
      );
    }

    if (await mobileTableReady(req.db, 'mobile_pipeline_health')) {
      await upsertPipelineHealth(req.db, {
        tenantId,
        userId: req.auth.userId,
        deviceInstallId,
        pipeline: 'call_metadata',
        statusCode: 'healthy',
        lastAttemptAt: new Date().toISOString(),
        lastSuccessAt: new Date().toISOString(),
      });
    }

    // Real-time: a phone just synced calls → the manager's Call report / coaching views update on
    // their own (coalesced; no-op if no client of this tenant is connected).
    if (stats.inserted > 0 || stats.deduped > 0) realtime.emitAfterCommit(req, 'calls');
    // wanted_recordings: server-known promised-but-unfulfilled recordings for this agent,
    // beyond this batch — the re-offer channel a stalled/reinstalled device recovers from.
    const wanted = await wantedRecordings(req.db, tenantId, req.auth.userId);
    return res.json({
      ok: true, ...stats, pending_recordings: offeredRecordings, wanted_recordings: wanted,
    });
  } catch (e) {
    return next(e);
  }
});

// POST /v2/calls/sync — event-level acknowledgements + collision-safe V2 identity.
// V1 remains untouched for all deployed clients during the staged rollout.
v2Router.post('/sync', callSyncAuth, callSyncWriteLimiter, tenantContext, async (req, res, next) => {
  if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_not_tracked' });
  const envelope = syncV2EnvelopeSchema.safeParse(req.body);
  if (!envelope.success) {
    return res.status(400).json({ error: 'invalid_body', details: envelope.error.flatten() });
  }
  if (req.auth.deviceInstallId
      && req.auth.deviceInstallId !== envelope.data.device_install_id) {
    return res.status(403).json({ error: 'device_install_mismatch' });
  }
  try {
    if (!(await callTrackingAllowed(req.db, req))) {
      return res.status(403).json({ error: 'crm_call_tracking_disabled' });
    }
    if (!(await callLogsTableReady(req.db)) || !(await callV2ColumnsReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const { tenantId, userId } = req.auth;
    const { batch_id: batchId, device_install_id: deviceInstallId } = envelope.data;
    await req.db.query(
      'SELECT pg_advisory_xact_lock(hashtext($1))',
      [`call-sync-v2:${tenantId}:${userId}:${deviceInstallId}`]
    );
    const tenant = await fetchTenantCompliance(req.db, tenantId);
    const disclosureRequired = recordingDisclosureRequired(tenant);
    const results = new Array(envelope.data.calls.length);
    const validEvents = [];
    const pendingRecordings = [];

    for (const [inputIndex, raw] of envelope.data.calls.entries()) {
      const parsed = syncV2EventSchema.safeParse(raw);
      if (!parsed.success) {
        results[inputIndex] = {
          event_id: typeof raw?.event_id === 'string' ? raw.event_id : null,
          status: 'terminal_reject',
          reason: 'invalid_event',
        };
        continue;
      }
      const call = parsed.data;
      if (call.date_ms > Date.now() + MAX_DEVICE_CLOCK_SKEW_MS) {
        results[inputIndex] = {
          event_id: call.event_id,
          status: 'retryable_reject',
          reason: 'device_clock_ahead',
        };
        continue;
      }

      let recordingUploadable = !!call.recording && !call.recording_blocked_reason;
      if (disclosureRequired && call.recording) {
        const duration = call.recording.duration_ms;
        if (duration == null || duration < MIN_DISCLOSURE_RECORDING_MS
            || !call.recording.disclosure_preamble_version
            || !call.recording.disclosure_accepted_at) {
          recordingUploadable = false;
        }
      }
      const phone = normalizePhone(call.number || '');
      validEvents.push({ inputIndex, call, phone, recordingUploadable });
    }

    const { persistedRows, survivingEvents } = await persistCallSyncV2Events(req.db, {
      tenantId,
      userId,
      deviceInstallId,
      events: validEvents,
      results,
    });
    await applyCallLogTiming(req.db, {
      tenantId,
      userId,
      items: callTimingItemsFromV2(survivingEvents, persistedRows),
    });
    const merged = mergeCallSyncV2Rows(results, survivingEvents, persistedRows);
    pendingRecordings.push(...merged.pendingRecordings);

    let offered = pendingRecordings;
    if (pendingRecordings.length && await callRecordingsTableReady(req.db)) {
      const activeRows = (await req.db.query(
        `SELECT call_log_id, status FROM anvatrix.call_recordings
          WHERE tenant_id=$1 AND call_log_id=ANY($2::uuid[])
            AND status IN ('active','deleted')`,
        [tenantId, pendingRecordings.map(item => item.call_id)]
      )).rows;
      const active = new Map(activeRows.map(row => [row.call_log_id, row.status]));
      offered = pendingRecordings.filter(item => !active.has(item.call_id));
      for (const item of pendingRecordings) {
        item.result.recording_state = active.has(item.call_id)
          ? active.get(item.call_id)
          : 'upload_pending';
      }
    } else {
      for (const item of pendingRecordings) item.result.recording_state = 'upload_pending';
    }

    // Reconciliation (audit 21-Aug-2026) — mirror of the V1 path: persist the promise for
    // every offered recording; record device-reported terminal losses as an explicit miss.
    const reconciliationReady = await recordingExpectedColumnReady(req.db);
    if (reconciliationReady && offered.length) {
      await req.db.query(
        `UPDATE anvatrix.call_logs
            SET recording_expected_at = COALESCE(recording_expected_at, now())
          WHERE tenant_id = $1 AND id = ANY($2::uuid[])`,
        [tenantId, offered.map((item) => item.call_id)]
      );
    }
    const lostLegacyIds = validEvents
      .filter((e) => e.call.recording_blocked_reason === 'source_file_missing')
      .map((e) => e.call.legacy_device_call_id);
    if (reconciliationReady && lostLegacyIds.length) {
      await req.db.query(
        `UPDATE anvatrix.call_logs
            SET recording_missing_reason = 'source_file_missing',
                recording_expected_at = NULL,
                updated_at = now()
          WHERE tenant_id = $1 AND agent_user_id = $2 AND device_call_id = ANY($3::text[])`,
        [tenantId, userId, lostLegacyIds]
      );
    }

    if (await heartbeatTableReady(req.db)) {
      await req.db.query(
        `INSERT INTO anvatrix.call_sync_heartbeats
           (tenant_id, agent_user_id, device_install_id, last_seen_at, last_success_at, last_status, updated_at)
         VALUES ($1,$2,$3,now(),now(),'ok',now())
         ON CONFLICT (tenant_id, agent_user_id, device_install_id)
         DO UPDATE SET last_seen_at=now(), last_success_at=now(), last_status='ok', updated_at=now()`,
        [tenantId, userId, deviceInstallId]
      );
    }
    if (await mobileTableReady(req.db, 'mobile_pipeline_health')) {
      await upsertPipelineHealth(req.db, {
        tenantId,
        userId,
        deviceInstallId,
        pipeline: 'call_metadata',
        statusCode: 'healthy',
        lastAttemptAt: new Date().toISOString(),
        lastSuccessAt: new Date().toISOString(),
      });
    }
    if (results.some(result => result.status === 'accepted' || result.status === 'duplicate')) {
      realtime.emitAfterCommit(req, 'calls');
    }
    const wanted = await wantedRecordings(req.db, tenantId, userId);
    return res.json({
      ok: true,
      batch_id: batchId,
      results,
      pending_recordings: offered.map(item => ({
        call_id: item.call_id,
        event_id: item.event_id,
        legacy_device_call_id: item.legacy_device_call_id,
      })),
      wanted_recordings: wanted,
    });
  } catch (error) {
    return next(error);
  }
});

// callSyncAuth (not authRequired) on the recording-WRITE routes (Day 107): the native background
// worker uploads recordings on call-end with its long-lived device-sync token while the app is
// closed. callSyncAuth accepts BOTH a session token (foreground app) AND the device-sync token and
// yields the same req.auth shape, so a worker-driven upload is first-class — and the flow survives
// any future hardening of verifyAccessToken to reject purpose-bearing tokens. (Playback `GET
// .../recording/url` stays authRequired — only the foreground app plays recordings.)
// A single-PUT worker can be killed after /confirm commits but before it deletes its local job.
// Give the restarted worker a database-only, idempotent way to discover that the recording is
// already active. This never exposes a storage key or provider upload identifier.
router.get('/:callId/recording/status', callSyncAuth, uploadLimiter, tenantContext,
  requireRecordingWriteEligibility, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) {
    return res.status(400).json({ error: 'invalid_call_id' });
  }
  try {
    const call = await fetchCallForRecording(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    if (!(await callRecordingsTableReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const recording = (await req.db.query(
      `SELECT id, status
         FROM anvatrix.call_recordings
        WHERE tenant_id = $1 AND call_log_id = $2
        LIMIT 1`,
      [req.auth.tenantId, call.id]
    )).rows[0];
    if (!recording) return res.json({ status: 'not_initialized' });
    return res.json({ recording_id: recording.id, status: recording.status });
  } catch (error) {
    return next(error);
  }
});

router.post('/:callId/recording/upload-url', callSyncAuth, uploadLimiter, tenantContext,
  requireRecordingWriteEligibility, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) {
    return res.status(400).json({ error: 'invalid_call_id' });
  }
  const parsed = uploadUrlSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }

  try {
    const call = await fetchCallForRecording(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    if (!isRecordableCallType(call.call_type)) {
      return res.status(422).json({ error: 'recording_not_allowed_for_call' });
    }
    if (!allowedRecordingContentType(parsed.data.content_type)) {
      return res.status(400).json({ error: 'unsupported_media_type' });
    }

    const disclosureError = disclosureUploadError(call, parsed.data, req.auth.isDeviceSync);
    if (disclosureError) {
      return res.status(disclosureError.status).json(disclosureError.body);
    }
    if (!(await callRecordingsTableReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    if (!r2.isConfigured()) {
      return res.status(503).json({ error: 'storage_not_configured' });
    }

    // Day 96 — never re-init over an ALREADY-active recording. The ON CONFLICT below
    // historically reset status='pending' unconditionally; on a stray retry / double
    // sync that demotes a completed (compliance) recording back to 'pending', whereupon
    // the Day-92 sweeper reaps it and NULLs call_logs.recording_id — silent data loss.
    // Refuse here (and guard the UPSERT itself below as belt-and-suspenders).
    const existing = await req.db.query(
      `SELECT status FROM anvatrix.call_recordings
        WHERE tenant_id = $1 AND call_log_id = $2 LIMIT 1`,
      [req.auth.tenantId, call.id]
    );
    if (existing.rows[0] && existing.rows[0].status === 'active') {
      return res.status(409).json({ error: 'recording_already_active' });
    }
    if (existing.rows[0] && existing.rows[0].status === 'deleted') {
      return res.status(410).json({ error: 'recording_retention_expired' });
    }

    const ext = extensionFor(parsed.data.file_name, parsed.data.content_type);
    const storageKey = `tenants/${req.auth.tenantId}/recordings/${call.id}.${ext}`;
    const uploadUrl = await r2.presignPut({
      key: storageKey,
      contentType: parsed.data.content_type,
    });
    const acceptedAt = parsedDateOrNull(parsed.data.disclosure_accepted_at);
    const rec = await req.db.query(
      `INSERT INTO anvatrix.call_recordings
         (tenant_id, call_log_id, agent_user_id, customer_id, storage_key, file_name, content_type, size_bytes,
          duration_ms, status, disclosure_required, disclosure_language,
          disclosure_preamble_version, disclosure_accepted_at, updated_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, 'pending', $10, $11, $12, $13, now())
       ON CONFLICT (tenant_id, call_log_id) DO UPDATE SET
          storage_key = EXCLUDED.storage_key,
          agent_user_id = EXCLUDED.agent_user_id,
          customer_id = EXCLUDED.customer_id,
          file_name = EXCLUDED.file_name,
          content_type = EXCLUDED.content_type,
          size_bytes = EXCLUDED.size_bytes,
          duration_ms = EXCLUDED.duration_ms,
          status = 'pending',
          disclosure_required = EXCLUDED.disclosure_required,
          disclosure_language = EXCLUDED.disclosure_language,
          disclosure_preamble_version = EXCLUDED.disclosure_preamble_version,
          disclosure_accepted_at = EXCLUDED.disclosure_accepted_at,
          updated_at = now()
        WHERE call_recordings.status NOT IN ('active', 'deleted')
       RETURNING id`,
      [
        req.auth.tenantId,
        call.id,
        call.agent_user_id,
        call.customer_id,
        storageKey,
        parsed.data.file_name,
        parsed.data.content_type,
        parsed.data.size_bytes,
        parsed.data.duration_ms ?? null,
        recordingDisclosureRequired(call),
        parsed.data.disclosure_language || null,
        parsed.data.disclosure_preamble_version || null,
        acceptedAt,
      ]
    );
    // No row → the ON CONFLICT matched but the WHERE skipped the update because the
    // row went 'active' between the pre-SELECT and here (concurrent confirm). Treat
    // it the same as the pre-SELECT guard: the recording already landed.
    if (!rec.rows[0]) {
      return res.status(409).json({ error: 'recording_already_active' });
    }
    await req.db.query(
      `UPDATE anvatrix.call_logs
          SET recording_id = $3, updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, call.id, rec.rows[0].id]
    );
    return res.json({
      recording_id: rec.rows[0].id,
      upload_url: uploadUrl,
      storage_key: storageKey,
      expires_in_seconds: 900,
      disclosure_required: recordingDisclosureRequired(call),
    });
  } catch (e) {
    return next(e);
  }
});

// Best-effort web-playability: once a recording lands, transcode an AMR/3GPP file (browsers can't
// decode it) to MP3 and repoint the row. Wrapped so a missing ffmpeg binary, an oversized file, or
// any transcode error leaves the ORIGINAL active — mobile plays it natively, web offers Download —
// so /confirm never fails or stalls because of this. The shared step also drives the one-time
// backfill (db/backfill-recording-mp3.js).
async function maybeTranscodeToMp3(db, tenantId, recordingId, storageKey, contentType, sizeBytes) {
  try {
    await recordingTranscode.transcodeRecordingRow(db, {
      tenantId,
      recordingId,
      storageKey,
      contentType,
      sizeBytes,
    });
  } catch (e) {
    console.warn('[transcode] recording', recordingId, 'failed:', e.message);
  }
}

function queueTranscodeAfterCommit(
  req,
  { tenantId, recordingId, storageKey, contentType, sizeBytes },
) {
  const run = async () => {
    await maybeTranscodeToMp3(
      adminPool,
      tenantId,
      recordingId,
      storageKey,
      contentType,
      sizeBytes,
    );
    realtime.emit(tenantId, 'calls');
  };
  if (Array.isArray(req.afterCommit)) req.afterCommit.push(run);
  else setImmediate(() => run().catch(() => {}));
}

router.post('/:callId/recording/confirm', callSyncAuth, uploadLimiter, tenantContext,
  requireRecordingWriteEligibility, idempotency, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) {
    return res.status(400).json({ error: 'invalid_call_id' });
  }
  try {
    const call = await fetchCallForRecording(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    if (!isRecordableCallType(call.call_type)) {
      return res.status(422).json({ error: 'recording_not_allowed_for_call' });
    }
    if (!(await callRecordingsTableReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    if (!r2.isConfigured()) {
      return res.status(503).json({ error: 'storage_not_configured' });
    }
    const { rows } = await req.db.query(
      `SELECT id, storage_key, status, size_bytes
         FROM anvatrix.call_recordings
        WHERE tenant_id = $1
          AND call_log_id = $2
        LIMIT 1`,
      [req.auth.tenantId, call.id]
    );
    if (!rows.length) return res.status(404).json({ error: 'recording_not_found' });
    // Idempotent replay: a retried confirm (network timeout then re-send) finds the row
    // already 'active' — return success, not a 404, so the client marks it uploaded and
    // does NOT re-upload the whole recording. Any non-pending/non-active state (failed
    // after a sweeper reap, deleted) → 404 so the client re-runs the full upload flow.
    if (rows[0].status === 'active') {
      realtime.emitAfterCommit(req, 'calls');
      return res.json({ ok: true, recording_id: rows[0].id, status: 'active' });
    }
    if (rows[0].status !== 'pending') {
      return res.status(404).json({ error: 'recording_not_found' });
    }
    // The client may call /confirm before the presigned PUT actually completed (crash,
    // network drop). R2 HeadObject throws NotFound/404 then — return a client-actionable
    // 422 instead of a 500 so the app can retry the upload rather than treat it as a server bug.
    let head;
    try {
      head = await r2.headObject(rows[0].storage_key);
    } catch (err) {
      if (err && (err.name === 'NotFound' || err.$metadata?.httpStatusCode === 404)) {
        return res.status(422).json({ error: 'recording_not_uploaded' });
      }
      throw err;
    }
    if (
      rows[0].size_bytes != null &&
      head.size != null &&
      Number(head.size) !== Number(rows[0].size_bytes)
    ) {
      return res.status(422).json({ error: 'recording_size_mismatch' });
    }
    // Guard the flip on status='pending': the Day-92 cleanup sweeper can reap a
    // stranded-pending row (mark 'failed' + NULL call_logs.recording_id) in the
    // window between the SELECT above and this UPDATE. Without the guard the
    // unconditioned UPDATE would resurrect the reaped row to 'active' while
    // call_logs.recording_id stays NULL — an orphaned active recording behind a
    // misleading 200. If the row was reaped (rowCount 0), return the same 404 so
    // the client re-runs the full upload-url → PUT → confirm flow.
    // Day 97 — bake in expires_at at confirm time (created_at-equivalent now() + per-tenant
    // retention; NULL for exempt/regulated). call.settings + call.industry come from
    // fetchCallForRecording above, so no extra query. Guarded by the column probe.
    const confirmParams = [req.auth.tenantId, rows[0].id, head.size, head.contentType];
    const expiryClause = expiryStampClause(call, await expiresAtColumnReady(req.db), confirmParams);
    const upd = await req.db.query(
      `UPDATE anvatrix.call_recordings
          SET status = 'active',
              size_bytes = COALESCE($3, size_bytes),
              content_type = COALESCE($4, content_type),
              updated_at = now()${expiryClause}
        WHERE tenant_id = $1 AND id = $2 AND status = 'pending'`,
      confirmParams
    );
    if (upd.rowCount === 0) return res.status(404).json({ error: 'recording_not_found' });
    await stampRecordingFulfilled(req, call.id);
    // Real-time: the recording is now playable → the report row's play button appears on its own.
    realtime.emitAfterCommit(req, 'calls');
    queueTranscodeAfterCommit(req, {
      tenantId: req.auth.tenantId,
      recordingId: rows[0].id,
      storageKey: rows[0].storage_key,
      contentType: head.contentType,
      sizeBytes: head.size,
    });
    return res.json({ ok: true, recording_id: rows[0].id, status: 'active' });
  } catch (e) {
    return next(e);
  }
});

// ============================================================================
// Day 96 — Resumable multipart upload for LARGE recordings (> 10 MB)
// ============================================================================
// The single-PUT handshake above (upload-url → PUT → confirm) buffers the whole file
// in client RAM and restarts from byte 0 on any mid-PUT drop — fragile for a 20-min
// recording on flaky Indian mobile data. For files over r2.MULTIPART_THRESHOLD_BYTES
// the client instead splits the file into r2.MULTIPART_PART_SIZE parts and PUTs each
// independently (init → per-part presign → PUT → complete). Design decisions (locked in
// docs/CALL-RECORDING-MULTIPART-DECISION.md):
//   • SERVER decides the path from the declared size_bytes — never a client flag.
//   • Status REUSES 'pending' for an in-flight session (no new enum, no UI churn); the
//     R2 UploadId is the only new persisted state and is NEVER returned to the client.
//   • Resume == crash-safe INIT-OR-RESUME: a matching pending session lists every
//     committed provider part (paginated) and uploads only missing parts. A changed
//     file contract or expired provider session is aborted/replaced explicitly.
//   • Every endpoint re-derives storage_key + UploadId from the tenant-scoped row — the
//     client identifies the session by callId only, so a leaked UploadId is unusable.

const multipartPartUrlSchema = z
  .object({ part_number: z.coerce.number().int().min(1).max(10000) })
  .strict();

const multipartCompleteSchema = z
  .object({
    parts: z
      .array(
        z
          .object({
            part_number: z.coerce.number().int().min(1).max(10000),
            etag: z.string().trim().min(1).max(256),
          })
          .strict()
      )
      .min(1)
      .max(10000),
  })
  .strict();

// POST /:callId/recording/multipart/init — open a multipart session for a large recording.
router.post('/:callId/recording/multipart/init', callSyncAuth, uploadLimiter, tenantContext,
  requireRecordingWriteEligibility, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) {
    return res.status(400).json({ error: 'invalid_call_id' });
  }
  const parsed = uploadUrlSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  try {
    const call = await fetchCallForRecording(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    if (!isRecordableCallType(call.call_type)) {
      return res.status(422).json({ error: 'recording_not_allowed_for_call' });
    }
    if (!allowedRecordingContentType(parsed.data.content_type)) {
      return res.status(400).json({ error: 'unsupported_media_type' });
    }
    // Compliance gate FIRST — before ANY R2 session is opened (parity with single-PUT).
    const disclosureError = disclosureUploadError(call, parsed.data, req.auth.isDeviceSync);
    if (disclosureError) {
      return res.status(disclosureError.status).json(disclosureError.body);
    }
    // The server — not a client flag — decides multipart is warranted: a small file
    // would fail CompleteMultipartUpload (EntityTooSmall) and belongs on the single-PUT path.
    if (parsed.data.size_bytes <= r2.MULTIPART_THRESHOLD_BYTES) {
      return res.status(400).json({
        error: 'recording_too_small_for_multipart',
        threshold_bytes: r2.MULTIPART_THRESHOLD_BYTES,
      });
    }
    if (!(await callRecordingsTableReady(req.db)) || !(await callRecordingMultipartReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    if (!r2.isConfigured()) {
      return res.status(503).json({ error: 'storage_not_configured' });
    }

    // Serialize concurrent inits for THE SAME call (two WorkManager chains / a double
    // sync) so they can't both CreateMultipartUpload and orphan a session. Held until
    // COMMIT (tenantContext, on response 'finish') — mirrors planLimits.assertLeadCapacity.
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))', [req.auth.tenantId, call.id]);

    const existing = await req.db.query(
      `SELECT id, status, storage_key, multipart_upload_id, size_bytes, content_type
         FROM anvatrix.call_recordings
        WHERE tenant_id = $1 AND call_log_id = $2 LIMIT 1`,
      [req.auth.tenantId, call.id]
    );
    if (existing.rows[0] && existing.rows[0].status === 'active') {
      return res.status(409).json({ error: 'recording_already_active' });
    }
    if (existing.rows[0] && existing.rows[0].status === 'deleted') {
      return res.status(410).json({ error: 'recording_retention_expired' });
    }

    const ext = extensionFor(parsed.data.file_name, parsed.data.content_type);
    const storageKey = `tenants/${req.auth.tenantId}/recordings/${call.id}.${ext}`;

    const prior = existing.rows[0] || null;
    if (prior?.status === 'pending'
        && prior.multipart_upload_id
        && prior.storage_key === storageKey
        && Number(prior.size_bytes) === parsed.data.size_bytes
        && prior.content_type === parsed.data.content_type) {
      try {
        const uploadedParts = await r2.listMultipartParts({
          key: prior.storage_key,
          uploadId: prior.multipart_upload_id,
        });
        return res.json({
          recording_id: prior.id,
          part_size_bytes: r2.MULTIPART_PART_SIZE,
          part_count: Math.ceil(parsed.data.size_bytes / r2.MULTIPART_PART_SIZE),
          uploaded_parts: uploadedParts,
          resumed: true,
          expires_in_seconds: 900,
          disclosure_required: recordingDisclosureRequired(call),
        });
      } catch (error) {
        if (error?.name !== 'NoSuchUpload' && error?.Code !== 'NoSuchUpload') throw error;
        // The provider expired the session. Fall through to create a replacement.
      }
    }

    // A prior in-flight session for this call → abort it before opening a new one so we
    // never overwrite a live UploadId and leave billable parts orphaned (crash-safe retry
    // = restart fresh). Abort the PRIOR session's OWN stored key — a retry may report a
    // different MIME type and thus a different extension/key, so the freshly derived
    // storageKey could miss it. Best-effort: a missing/expired session (NoSuchUpload) is fine.
    const priorUploadId = prior?.multipart_upload_id || null;
    const priorKey = prior?.storage_key || storageKey;
    if (priorUploadId) {
      try {
        await r2.abortMultipartUpload({ key: priorKey, uploadId: priorUploadId });
      } catch (e) {
        logger.warn({ err: e.message }, '[recording-multipart] abort of superseded session failed');
      }
    }

    const uploadId = await r2.createMultipartUpload({
      key: storageKey,
      contentType: parsed.data.content_type,
    });
    const partSize = r2.MULTIPART_PART_SIZE;
    const partCount = Math.ceil(parsed.data.size_bytes / partSize);
    const acceptedAt = parsedDateOrNull(parsed.data.disclosure_accepted_at);

    // NOTE: this UPSERT is intentionally a SEPARATE copy of the /upload-url one — do NOT
    // merge them. /upload-url must stay migration-independent (it is gated only by
    // callRecordingsTableReady, NOT callRecordingMultipartReady), so it must never NAME
    // multipart_upload_id or it would 500 before the column migration lands. Only this
    // route (gated on the column probe) writes multipart_upload_id.
    const rec = await req.db.query(
      `INSERT INTO anvatrix.call_recordings
         (tenant_id, call_log_id, agent_user_id, customer_id, storage_key, file_name, content_type, size_bytes,
          duration_ms, status, multipart_upload_id, disclosure_required, disclosure_language,
          disclosure_preamble_version, disclosure_accepted_at, updated_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, 'pending', $10, $11, $12, $13, $14, now())
       ON CONFLICT (tenant_id, call_log_id) DO UPDATE SET
          storage_key = EXCLUDED.storage_key,
          agent_user_id = EXCLUDED.agent_user_id,
          customer_id = EXCLUDED.customer_id,
          file_name = EXCLUDED.file_name,
          content_type = EXCLUDED.content_type,
          size_bytes = EXCLUDED.size_bytes,
          duration_ms = EXCLUDED.duration_ms,
          status = 'pending',
          multipart_upload_id = EXCLUDED.multipart_upload_id,
          disclosure_required = EXCLUDED.disclosure_required,
          disclosure_language = EXCLUDED.disclosure_language,
          disclosure_preamble_version = EXCLUDED.disclosure_preamble_version,
          disclosure_accepted_at = EXCLUDED.disclosure_accepted_at,
          updated_at = now()
        WHERE call_recordings.status NOT IN ('active', 'deleted')
       RETURNING id`,
      [
        req.auth.tenantId,
        call.id,
        call.agent_user_id,
        call.customer_id,
        storageKey,
        parsed.data.file_name,
        parsed.data.content_type,
        parsed.data.size_bytes,
        parsed.data.duration_ms ?? null,
        uploadId,
        recordingDisclosureRequired(call),
        parsed.data.disclosure_language || null,
        parsed.data.disclosure_preamble_version || null,
        acceptedAt,
      ]
    );
    if (!rec.rows[0]) {
      // Impossible while we hold the advisory lock, but keep parity with single-PUT:
      // a row that went 'active' would skip the WHERE-guarded update and return no row.
      try {
        await r2.abortMultipartUpload({ key: storageKey, uploadId });
      } catch { /* best-effort */ }
      return res.status(409).json({ error: 'recording_already_active' });
    }
    await req.db.query(
      `UPDATE anvatrix.call_logs
          SET recording_id = $3, updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, call.id, rec.rows[0].id]
    );
    // UploadId is deliberately NOT echoed — the client drives parts/complete by callId.
    return res.json({
      recording_id: rec.rows[0].id,
      part_size_bytes: partSize,
      part_count: partCount,
      uploaded_parts: [],
      resumed: false,
      expires_in_seconds: 900,
      disclosure_required: recordingDisclosureRequired(call),
    });
  } catch (e) {
    return next(e);
  }
});

// POST /:callId/recording/multipart/part-url — presign ONE part (minted on demand so a
// long upload's later parts don't expire). Looks the session up by tenant+call; never
// trusts a client-supplied upload_id/storage_key.
router.get('/:callId/recording/multipart/status', callSyncAuth, uploadLimiter, tenantContext,
  requireRecordingWriteEligibility, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) {
    return res.status(400).json({ error: 'invalid_call_id' });
  }
  try {
    const call = await fetchCallForRecording(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    if (!(await callRecordingsTableReady(req.db)) || !(await callRecordingMultipartReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_not_configured' });
    const rec = (await req.db.query(
      `SELECT id, storage_key, multipart_upload_id, status, size_bytes
         FROM anvatrix.call_recordings
        WHERE tenant_id=$1 AND call_log_id=$2 LIMIT 1`,
      [req.auth.tenantId, call.id]
    )).rows[0];
    if (!rec) return res.json({ status: 'not_initialized', uploaded_parts: [] });
    // A reaped ('failed') row holds no usable session — multipart/init's UPSERT flips
    // failed→pending, so the truthful contract for the client is 'not_initialized'.
    // Returning the raw 'failed' wedged clients into an infinite status→retry loop:
    // they reconcile only active/deleted/not_initialized/pending and never re-init
    // while local part progress exists.
    if (rec.status === 'failed') {
      return res.json({ status: 'not_initialized', uploaded_parts: [] });
    }
    if (rec.status !== 'pending' || !rec.multipart_upload_id) {
      return res.json({
        recording_id: rec.id,
        status: rec.status,
        uploaded_parts: [],
      });
    }
    try {
      const uploadedParts = await r2.listMultipartParts({
        key: rec.storage_key,
        uploadId: rec.multipart_upload_id,
      });
      return res.json({
        recording_id: rec.id,
        status: 'pending',
        size_bytes: Number(rec.size_bytes),
        part_size_bytes: r2.MULTIPART_PART_SIZE,
        part_count: Math.ceil(Number(rec.size_bytes) / r2.MULTIPART_PART_SIZE),
        uploaded_parts: uploadedParts,
      });
    } catch (error) {
      if (error?.name === 'NoSuchUpload' || error?.Code === 'NoSuchUpload') {
        return res.status(409).json({ error: 'multipart_session_expired' });
      }
      throw error;
    }
  } catch (error) {
    return next(error);
  }
});

router.post('/:callId/recording/multipart/part-url', callSyncAuth, uploadLimiter, tenantContext,
  requireRecordingWriteEligibility, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) {
    return res.status(400).json({ error: 'invalid_call_id' });
  }
  const parsed = multipartPartUrlSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  try {
    const call = await fetchCallForRecording(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    if (!isRecordableCallType(call.call_type)) {
      return res.status(422).json({ error: 'recording_not_allowed_for_call' });
    }
    if (!(await callRecordingsTableReady(req.db)) || !(await callRecordingMultipartReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    if (!r2.isConfigured()) {
      return res.status(503).json({ error: 'storage_not_configured' });
    }
    const { rows } = await req.db.query(
      `SELECT storage_key, multipart_upload_id, status, size_bytes FROM anvatrix.call_recordings
        WHERE tenant_id = $1 AND call_log_id = $2 LIMIT 1`,
      [req.auth.tenantId, call.id]
    );
    const rec = rows[0];
    if (!rec || rec.status !== 'pending' || !rec.multipart_upload_id) {
      return res.status(404).json({ error: 'recording_not_found' });
    }
    const partCount = Math.ceil(Number(rec.size_bytes) / r2.MULTIPART_PART_SIZE);
    if (parsed.data.part_number > partCount) {
      return res.status(400).json({ error: 'invalid_part_number', part_count: partCount });
    }
    const uploadUrl = await r2.presignUploadPart({
      key: rec.storage_key,
      uploadId: rec.multipart_upload_id,
      partNumber: parsed.data.part_number,
    });
    return res.json({
      upload_url: uploadUrl,
      part_number: parsed.data.part_number,
      expires_in_seconds: 900,
    });
  } catch (e) {
    return next(e);
  }
});

// POST /:callId/recording/multipart/complete — assemble the parts, verify the object,
// flip 'pending' → 'active'. Idempotent: an already-active row or a NoSuchUpload (a
// retried/concurrent complete) resolves to a 200 rather than a 500/duplicate re-upload.
router.post('/:callId/recording/multipart/complete', callSyncAuth, uploadLimiter, tenantContext,
  requireRecordingWriteEligibility, idempotency, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) {
    return res.status(400).json({ error: 'invalid_call_id' });
  }
  const parsed = multipartCompleteSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  try {
    const call = await fetchCallForRecording(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    if (!isRecordableCallType(call.call_type)) {
      return res.status(422).json({ error: 'recording_not_allowed_for_call' });
    }
    if (!(await callRecordingsTableReady(req.db)) || !(await callRecordingMultipartReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    if (!r2.isConfigured()) {
      return res.status(503).json({ error: 'storage_not_configured' });
    }
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1), hashtext($2))', [
      req.auth.tenantId,
      call.id,
    ]);
    const { rows } = await req.db.query(
      `SELECT id, storage_key, status, multipart_upload_id, size_bytes
         FROM anvatrix.call_recordings
        WHERE tenant_id = $1 AND call_log_id = $2 LIMIT 1`,
      [req.auth.tenantId, call.id]
    );
    const rec = rows[0];
    if (!rec) return res.status(404).json({ error: 'recording_not_found' });
    // Idempotent replay — a retried complete finds the row already assembled. Re-emit so a screen
    // that missed the original push (the first complete flipped the row active then crashed/timed-out
    // before reaching the emit below) still gets the play button now instead of waiting on the poll.
    // emit() is coalesced + swallow-on-failure, so re-emitting on replay is cheap and cannot storm.
    if (rec.status === 'active') {
      realtime.emitAfterCommit(req, 'calls');
      return res.json({ ok: true, recording_id: rec.id, status: 'active' });
    }
    if (rec.status !== 'pending' || !rec.multipart_upload_id) {
      return res.status(404).json({ error: 'recording_not_found' });
    }

    const expectedPartCount = Math.ceil(Number(rec.size_bytes) / r2.MULTIPART_PART_SIZE);
    const suppliedPartNumbers = parsed.data.parts
      .map((p) => p.part_number)
      .slice()
      .sort((a, b) => a - b);
    if (
      suppliedPartNumbers.length !== expectedPartCount ||
      suppliedPartNumbers.some((part, index) => part !== index + 1)
    ) {
      return res.status(422).json({
        error: 'recording_parts_incomplete',
        expected_part_count: expectedPartCount,
      });
    }

    // R2 requires parts in ascending PartNumber order; the client may report out of order.
    const parts = parsed.data.parts
      .slice()
      .sort((a, b) => a.part_number - b.part_number)
      .map((p) => ({ PartNumber: p.part_number, ETag: p.etag }));

    try {
      await r2.completeMultipartUpload({
        key: rec.storage_key,
        uploadId: rec.multipart_upload_id,
        parts,
      });
    } catch (err) {
      const code = err?.name || err?.Code;
      // NoSuchUpload → the session was already completed (a concurrent/retried complete).
      // Fall through to verify the assembled object via headObject below.
      if (!(code === 'NoSuchUpload' || err?.$metadata?.httpStatusCode === 404)) {
        // EntityTooSmall / InvalidPart / InvalidPartOrder → a bad/short part: client-actionable.
        if (
          code === 'EntityTooSmall' ||
          code === 'InvalidPart' ||
          code === 'InvalidPartOrder' ||
          err?.$metadata?.httpStatusCode === 400
        ) {
          return res.status(422).json({ error: 'recording_not_uploaded' });
        }
        throw err;
      }
    }

    // Verify the object actually exists and is not truncated before certifying it 'active'
    // — a missing/short assembly on a COMPLIANCE recording must never read back as good.
    let head;
    try {
      head = await r2.headObject(rec.storage_key);
    } catch (err) {
      if (err && (err.name === 'NotFound' || err.$metadata?.httpStatusCode === 404)) {
        return res.status(422).json({ error: 'recording_not_uploaded' });
      }
      throw err;
    }
    if (rec.size_bytes != null && head.size != null && Number(head.size) !== Number(rec.size_bytes)) {
      return res.status(422).json({ error: 'recording_size_mismatch' });
    }

    // Guard the flip on status='pending' (same as single-PUT confirm): the sweeper may
    // have reaped the row in the window above. If it did, re-check for a concurrent
    // complete that already flipped it active before declaring it lost.
    // Day 97 — stamp expires_at on the multipart path too (the OTHER status='active' flip).
    // Missing this site = every large recording is born expires_at=NULL → invisible to the
    // sweep forever. call.settings/industry come from fetchCallForRecording above.
    const completeParams = [req.auth.tenantId, rec.id, head.size, head.contentType];
    const expiryClause = expiryStampClause(call, await expiresAtColumnReady(req.db), completeParams);
    const upd = await req.db.query(
      `UPDATE anvatrix.call_recordings
          SET status = 'active',
              size_bytes = COALESCE($3, size_bytes),
              content_type = COALESCE($4, content_type),
              updated_at = now()${expiryClause}
        WHERE tenant_id = $1 AND id = $2 AND status = 'pending'`,
      completeParams
    );
    if (upd.rowCount === 0) {
      const { rows: cur } = await req.db.query(
        `SELECT status FROM anvatrix.call_recordings WHERE tenant_id = $1 AND id = $2`,
        [req.auth.tenantId, rec.id]
      );
      if (cur[0]?.status === 'active') {
        // A concurrent complete won the flip; it may have raced past its own emit — re-assert ours.
        realtime.emitAfterCommit(req, 'calls');
        return res.json({ ok: true, recording_id: rec.id, status: 'active' });
      }
      return res.status(404).json({ error: 'recording_not_found' });
    }
    await stampRecordingFulfilled(req, call.id);
    // Real-time: the (large) recording is now playable → the report row's play button appears on its
    // own. The single-PUT confirm emits the same; the multipart path MUST too, else a >10 MB recording
    // only surfaces on a manual refresh.
    realtime.emitAfterCommit(req, 'calls');
    queueTranscodeAfterCommit(req, {
      tenantId: req.auth.tenantId,
      recordingId: rec.id,
      storageKey: rec.storage_key,
      contentType: head.contentType,
      sizeBytes: head.size,
    });
    return res.json({ ok: true, recording_id: rec.id, status: 'active' });
  } catch (e) {
    return next(e);
  }
});

// ============================================================================
// Day 93 — Sync reliability monitoring
// ============================================================================

// POST /v1/calls/heartbeat — lightweight "this device is alive and reached the backend" ping.
// Fired by CallSyncScheduler on every foreground entry that clears the permission+battery gate,
// BEFORE the "no new calls" early-return, so a steady-state agent still proves liveness. The
// server stamps last_seen_at = now() (never a client clock). status is a coarse PII-free enum.
router.post('/heartbeat', callSyncAuth, heartbeatLimiter, tenantContext, async (req, res, next) => {
  const parsed = heartbeatSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  if (req.auth.deviceInstallId
      && req.auth.deviceInstallId !== parsed.data.device_install_id) {
    return res.status(403).json({ error: 'device_install_mismatch' });
  }
  try {
    if (!(await callTrackingAllowed(req.db, req))) {
      return res.status(403).json({ error: 'crm_call_tracking_disabled' });
    }
    if (!(await heartbeatTableReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const { device_install_id: deviceInstallId, status, app_version: appVersion, platform } = parsed.data;
    await req.db.query(
      `INSERT INTO anvatrix.call_sync_heartbeats
         (tenant_id, agent_user_id, device_install_id, last_seen_at, last_status, app_version, platform, updated_at)
       VALUES ($1, $2, $3, now(), $4, $5, $6, now())
       ON CONFLICT (tenant_id, agent_user_id, device_install_id)
       DO UPDATE SET last_seen_at = now(),
                     last_status  = EXCLUDED.last_status,
                     app_version  = COALESCE(EXCLUDED.app_version, anvatrix.call_sync_heartbeats.app_version),
                     platform     = COALESCE(EXCLUDED.platform, anvatrix.call_sync_heartbeats.platform),
                     updated_at   = now()`,
      [req.auth.tenantId, req.auth.userId, deviceInstallId, status, appVersion ?? null, platform ?? null]
    );
    if (await mobileTableReady(req.db, 'mobile_pipeline_health')) {
      const mappedStatus = {
        ok: 'healthy',
        low_battery_skip: 'low_battery',
        permission_denied: 'permission_denied',
        network: 'network_unavailable',
        token_expired: 'token_expired',
        error: 'error',
        // Both are real outages: collection is paused and NO call is being captured. Neither may
        // map to a HEALTHY_STATUSES value (that is what hid them) nor to a SUPPRESSED_STATUSES
        // one ('paused'/'stopped_by_user' mean a deliberate user choice — an unpicked or removed
        // office SIM is a setup gap the agent must be told about). 'stale_sim' matches what the
        // native reporter already emits for the same condition (CallMobileHealthReporter).
        office_sim_unset: 'office_sim_unset',
        office_sim_absent: 'stale_sim',
      }[status] || 'error';
      await upsertPipelineHealth(req.db, {
        tenantId: req.auth.tenantId,
        userId: req.auth.userId,
        deviceInstallId,
        pipeline: 'call_metadata',
        statusCode: mappedStatus,
        lastAttemptAt: new Date().toISOString(),
        appVersion: appVersion || null,
        platform: platform || 'android',
      });
    }
    // The heartbeat is the one request an otherwise-idle device keeps making, so it is the
    // re-offer channel of last resort: a device whose outbox is fully acked never POSTs
    // /sync again, and without this a server-known missing recording could never reach it.
    const wanted = await wantedRecordings(req.db, req.auth.tenantId, req.auth.userId);
    return res.json({ ok: true, wanted_recordings: wanted });
  } catch (e) {
    return next(e);
  }
});

// GET /v1/calls/sync-status — the signed-in agent's OWN sync diagnostic (T2). Own-data only
// (no requireRole; hard-pinned to req.auth.userId). Returns a server-confirmed synced-call
// count so a reinstalled / new-phone agent (whose local snapshot reset to empty) sees that
// their history is safe, not a scary blank. synced_call_count is every exact call event Anvatrix
// has captured for this agent, including rejected/blocked/voicemail/unknown audit rows.
router.get('/sync-status', authRequired, syncReadLimiter, tenantContext, async (req, res, next) => {
  try {
    const { tenantId, userId } = req.auth;
    let syncedCallCount = 0;
    // Owner report 22-Jul-2026 ("Recordings 0" on the phone while the web report plays them):
    // the phone's Recordings KPI counted only LOCAL scanner matches, which go missing whenever
    // the on-device scan degrades (media permission, folder re-pick, scan budget) even though
    // the upload pipeline delivered the files. The SERVER is the truth for "how many recordings
    // Anvatrix has" — return the agent's device_call_ids that own an ACTIVE recording inside the
    // requested window so the KPI can union them with local matches. Own-data only (pinned to
    // req.auth.userId like the rest of this route); capped so a heavy history stays bounded.
    const sinceMsRaw = Number(req.query.since_ms);
    const sinceMs = Number.isFinite(sinceMsRaw) && sinceMsRaw > 0
      ? sinceMsRaw
      : Date.now() - 30 * 24 * 60 * 60 * 1000;
    let recordedDeviceCallIds = [];
    // first_call_at (MIN occurred_at) is the reinstall detector (23-Jul-2026): if the server
    // holds calls OLDER than a device's install-cutoff day, this agent's history predates the
    // install → it is a reinstall, and the client heals its cutoff back to 0. A genuinely new
    // agent's earliest synced call can never predate their own install day, so their
    // pre-employment personal history stays protected exactly as designed.
    let firstCallAt = null;
    if (await callLogsTableReady(req.db)) {
      const { rows } = await req.db.query(
        `SELECT COUNT(*)::int AS n, MIN(occurred_at) AS first_call_at
           FROM anvatrix.call_logs WHERE tenant_id = $1 AND agent_user_id = $2`,
        [tenantId, userId]
      );
      syncedCallCount = rows[0] ? rows[0].n : 0;
      firstCallAt = rows[0] ? rows[0].first_call_at : null;
      if (await callRecordingsTableReady(req.db)) {
        const { rows: recRows } = await req.db.query(
          `SELECT cl.device_call_id
             FROM anvatrix.call_logs cl
            WHERE cl.tenant_id = $1
              AND cl.agent_user_id = $2
              AND cl.occurred_at >= to_timestamp($3 / 1000.0)
              AND EXISTS (
                    SELECT 1 FROM anvatrix.call_recordings cr
                     WHERE cr.tenant_id = cl.tenant_id
                       AND cr.call_log_id = cl.id
                       AND cr.status = 'active'
                  )
            ORDER BY cl.occurred_at DESC
            LIMIT 3000`,
          [tenantId, userId, sinceMs]
        );
        recordedDeviceCallIds = recRows.map((r) => r.device_call_id).filter(Boolean);
      }
    }
    let heartbeat = null;
    if (await heartbeatTableReady(req.db)) {
      const { rows } = await req.db.query(
        `SELECT last_seen_at, last_success_at, last_status
           FROM anvatrix.call_sync_heartbeats
          WHERE tenant_id = $1 AND agent_user_id = $2
          ORDER BY last_seen_at DESC
          LIMIT 1`,
        [tenantId, userId]
      );
      heartbeat = rows[0] || null;
    }
    return res.json({
      ok: true,
      synced_call_count: syncedCallCount,
      first_call_at: firstCallAt,
      recorded_device_call_ids: recordedDeviceCallIds,
      last_seen_at: heartbeat ? heartbeat.last_seen_at : null,
      last_success_at: heartbeat ? heartbeat.last_success_at : null,
      last_status: heartbeat ? heartbeat.last_status : null,
    });
  } catch (e) {
    return next(e);
  }
});

// GET /v1/calls/sync-health[?branch_id=] — admin "call sync activity" view (T3). Rooted on
// users LEFT JOIN (latest heartbeat per agent) so NEVER-synced agents appear (the ones the
// view exists to catch). Staleness is aggregated at the AGENT level (latest device wins) so a
// reinstall / phone swap does not permanently false-flag. manager is FORCE-scoped to
// their own branch; admin/super_admin see all branches (or a chosen ?branch_id).
router.get('/sync-health', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    const parsed = syncHealthSchema.safeParse(req.query);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
    try {
      if (!(await heartbeatTableReady(req.db))) {
        return res.status(503).json({ error: 'not_migrated' });
      }
      const { tenantId, role, branchId: authBranchId } = req.auth;
      const params = [tenantId];
      let branchFilter = '';
      if (role === 'manager') {
        if (authBranchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
        params.push(authBranchId);
        branchFilter = ` AND u.branch_id = $${params.length}`;
      } else if (parsed.data.branch_id) {
        params.push(parsed.data.branch_id);
        branchFilter = ` AND u.branch_id = $${params.length}`;
      }
      params.push(SYNC_STALE_HOURS);
      const staleParam = params.length;
      const { rows } = await req.db.query(
        `WITH hb AS (
           SELECT DISTINCT ON (agent_user_id)
                  agent_user_id, last_seen_at, last_success_at, last_status, app_version, platform
             FROM anvatrix.call_sync_heartbeats
            WHERE tenant_id = $1
            ORDER BY agent_user_id, last_seen_at DESC
         )
         SELECT u.id AS user_id, u.name, u.emp_code, u.mobile, u.branch_id, b.name AS branch_name,
                hb.last_seen_at, hb.last_success_at, hb.last_status, hb.app_version, hb.platform,
                CASE
                  WHEN hb.last_seen_at IS NULL THEN 'never'
                  WHEN hb.last_seen_at < now() - ($${staleParam} * interval '1 hour') THEN 'stale'
                  ELSE 'ok'
                END AS sync_state
           FROM anvatrix.users u
           LEFT JOIN hb ON hb.agent_user_id = u.id
           LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
          WHERE u.tenant_id = $1 AND u.is_crm_user = TRUE AND u.is_active = TRUE
            -- The owner is never call-tracked, so they must not appear (forever 'never') in their
            -- own sync-health roster (mirrors the attendance roster's u.role <> 'super_admin').
            AND u.role <> 'super_admin'${branchFilter}
          ORDER BY (CASE WHEN hb.last_seen_at IS NULL THEN 0
                         WHEN hb.last_seen_at < now() - ($${staleParam} * interval '1 hour') THEN 1
                         ELSE 2 END), u.name ASC`,
        params
      );
      const summary = { total: rows.length, ok: 0, stale: 0, never: 0 };
      for (const row of rows) {
        if (row.sync_state === 'ok') summary.ok += 1;
        else if (row.sync_state === 'stale') summary.stale += 1;
        else summary.never += 1;
      }
      return res.json({ ok: true, stale_hours: SYNC_STALE_HOURS, summary, agents: rows });
    } catch (e) {
      return next(e);
    }
  });

// ============================================================================
// Day 95 — Reliability dashboards (§7.7). DB-derived aggregates, NOT PostHog (there is no
// analytics SDK in the app or backend — these read the tables we already ship). Both surface
// as tabs inside the tenant-admin "Call sync activity" page. TENANT SELF-VIEW ONLY: every
// query runs on req.db (RLS-pinned) and keys tenant_id as the first bind — never adminPool,
// never a cross-tenant read. Per-OEM breakdowns + PostHog are explicitly deferred — no
// manufacturer is stored server-side (call_sync_heartbeats.platform is the constant 'android').
// These literal GET routes are registered BEFORE GET '/' and the '/:callId/...' routes below,
// so a single-segment literal can never be parsed as a :callId.
// ============================================================================

// GET /v1/calls/recording-stats[?branch_id=] — recording MATCH RATE (T2): of the calls that
// COULD carry a recording, how many actually have a playable one. Eligible denominator =
// answered incoming/outgoing calls with duration >= the 3s disclosure floor (all other exact
// types plus zero-second calls can never record, so counting them would deflate the rate below the
// realistic 35-45% Android ceiling and read as a failure). Numerator = calls with an EXISTS
// active recording — NEVER call_logs.recording_id, which can point at a pending/failed/orphaned
// row. Bounded to a 30-day window so it stays index-friendly as call_logs grows. manager
// is force-scoped to their own branch; admin/super_admin may narrow with ?branch_id.
router.get('/recording-stats', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    const parsed = syncHealthSchema.safeParse(req.query);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
    try {
      if (!(await callLogsTableReady(req.db)) || !(await callRecordingsTableReady(req.db))) {
        return res.status(503).json({ error: 'not_migrated' });
      }
      const { tenantId, role, branchId: authBranchId } = req.auth;
      // manager is hard-pinned to their own branch; admin/super_admin see all (or a chosen one).
      let branchId = null;
      if (role === 'manager') {
        if (authBranchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
        branchId = authBranchId;
      } else if (parsed.data.branch_id) {
        branchId = parsed.data.branch_id;
      }

      const params = [tenantId];
      let branchFilter = '';
      if (branchId) {
        params.push(branchId);
        branchFilter = ` AND u.branch_id = $${params.length}`;
      }
      const ELIGIBLE = `cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds >= 3`;
      const MATCHED = `${ELIGIBLE} AND EXISTS (
              SELECT 1 FROM anvatrix.call_recordings cr
               WHERE cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id AND cr.status = 'active')`;
      const { rows } = await req.db.query(
        `SELECT u.branch_id,
                b.name AS branch_name,
                COUNT(*) FILTER (WHERE ${ELIGIBLE})::int AS eligible,
                COUNT(*) FILTER (WHERE ${MATCHED})::int  AS matched
           FROM anvatrix.call_logs cl
           JOIN anvatrix.users u ON u.id = cl.agent_user_id
           LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
          WHERE cl.tenant_id = $1
            AND cl.occurred_at >= now() - interval '30 days'${branchFilter}
          GROUP BY u.branch_id, b.name
          ORDER BY b.name ASC NULLS LAST`,
        params
      );
      const branches = rows.map((r) => ({
        branch_id: r.branch_id,
        branch_name: r.branch_name,
        eligible: r.eligible,
        matched: r.matched,
      }));
      const eligible = branches.reduce((n, r) => n + r.eligible, 0);
      const matched = branches.reduce((n, r) => n + r.matched, 0);

      // Pipeline health, surfaced SEPARATELY so an upload-failure spike is visible without
      // distorting the match rate. Scoped to the same branch via a subquery so a null-agent
      // recording is counted tenant-wide (no filter) but excluded from a branch view (correct).
      const pparams = [tenantId];
      let pipeBranch = '';
      if (branchId) {
        pparams.push(branchId);
        pipeBranch = ` AND cr.agent_user_id IN (
                SELECT id FROM anvatrix.users WHERE tenant_id = $1 AND branch_id = $${pparams.length})`;
      }
      const { rows: prows } = await req.db.query(
        `SELECT cr.status, COUNT(*)::int AS n
           FROM anvatrix.call_recordings cr
          WHERE cr.tenant_id = $1
            AND cr.created_at >= now() - interval '30 days'${pipeBranch}
          GROUP BY cr.status`,
        pparams
      );
      const pipeline = { active: 0, pending: 0, failed: 0, deleted: 0 };
      for (const r of prows) if (Object.prototype.hasOwnProperty.call(pipeline, r.status)) pipeline[r.status] = r.n;

      return res.json({
        ok: true,
        window_days: 30,
        scope: branchId ? 'branch' : 'tenant',
        summary: { eligible, matched },
        branches,
        pipeline,
      });
    } catch (e) {
      return next(e);
    }
  });

// GET /v1/calls/storage-summary — call-recording storage used by THIS tenant (T3). A tenant
// SELF-view (req.db, RLS-pinned) — never a cross-tenant platform report. SUM casts each row to
// bigint so a tenant past ~2 GB can't overflow the int4 size_bytes column (a hard 500 on
// exactly the heavy tenants this view exists for); COALESCE handles the zero-recordings case.
// size_bytes is nullable (a client that never reported a size), so unsized_count flags an
// approximate total instead of silently under-reporting. No quota is shown — the plan has no
// storage limit, so a quota bar would imply a cap that does not exist.
router.get('/storage-summary', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      if (!(await callRecordingsTableReady(req.db))) {
        return res.status(503).json({ error: 'not_migrated' });
      }
      const { rows } = await req.db.query(
        `SELECT COUNT(*)::int                                  AS recording_count,
                COALESCE(SUM(size_bytes::bigint), 0)           AS total_bytes,
                COUNT(*) FILTER (WHERE size_bytes IS NULL)::int AS unsized_count
           FROM anvatrix.call_recordings
          WHERE tenant_id = $1 AND status = 'active'`,
        [req.auth.tenantId]
      );
      const r = rows[0] || {};
      // Day 97 — surface the effective retention so the app can honestly tell the admin WHY
      // the storage count is bounded (or that recordings are kept indefinitely for exempt/
      // regulated tenants). null = no auto-deletion. tenants is RLS-free so req.db reads it.
      const { rows: tRows } = await req.db.query(
        `SELECT settings, industry FROM anvatrix.tenants WHERE id = $1`,
        [req.auth.tenantId]
      );
      return res.json({
        ok: true,
        r2_configured: r2.isConfigured(),
        recording_count: r.recording_count || 0,
        // int8 comes back from pg as a string; realistic tenant totals (≤ ~100 GB) sit well
        // inside Number's safe-integer range, so this Number() is lossless.
        total_bytes: Number(r.total_bytes || 0),
        unsized_count: r.unsized_count || 0,
        recording_retention_days: recordingRetentionDays(tRows[0] || {}),
      });
    } catch (e) {
      return next(e);
    }
  });

// ============================================================================
// Day 99 — Manager coaching workflow (§7.7)
// ============================================================================

// GET /v1/calls/coaching-queue — the manager "Coaching review" QUEUE: flagged (is_important)
// calls across the reviewer's scope, newest-call-first. Role-gated; callVisibilityClause pins a
// manager to their branch's agents and a branchless manager (→ 'own') to their own
// flagged calls — an empty-but-valid 200, never a 400 (consistent with the rest of the Calls
// surface, NOT sync-health). LEFT JOINs so a deactivated flagger / deleted customer never DROPS a
// flagged row. occurred_at keyset reuses ix_call_logs_tenant_important — NO new index/migration.
// NEVER projects phone_e164/raw_number/device ids. Literal route — sits with the other static GETs.
//
// ADDITIVE (employee-identity backlog): optional server-side filters, zod-validated (mirrors the
// corrections queue's buildCorrectionQueueFilter contract in attendance.js — a bad value is a clean
// 400 invalid_query, an omitted param changes nothing). branch_id / agent_id / from-to are AND'ed
// AFTER callVisibilityClause, so a crafted branch_id can only NARROW a manager's forced scope,
// never widen it. from/to reuse the /report window semantics (inclusive IST days, reversed swapped).
// Unknown or malformed query values are rejected. In particular, keyset cursors are an atomic
// (before,before_id) pair and dates must be real calendar days, so client mistakes never become a
// PostgreSQL cast 500 or silently broaden the manager's result set.
router.get('/coaching-queue/filter-options', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      if (!(await callCoachingReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      const filter = buildCoachingQueueFilter(req, {});
      const [branches, agents, flaggers] = await Promise.all([
        req.db.query(
          `SELECT DISTINCT ab.id, ab.name
             ${filter.from}
            WHERE ${filter.where} AND ab.id IS NOT NULL
            ORDER BY ab.name, ab.id`,
          filter.params
        ),
        req.db.query(
          `SELECT DISTINCT ag.id, ag.name, ag.emp_code,
                  ab.id AS branch_id, ab.name AS branch_name
             ${filter.from}
            WHERE ${filter.where} AND ag.id IS NOT NULL
            ORDER BY ag.name, ag.id, ag.emp_code, ab.id, ab.name`,
          filter.params
        ),
        req.db.query(
          `SELECT DISTINCT fl.id, fl.name, fl.emp_code,
                  fb.id AS branch_id, fb.name AS branch_name
             ${filter.from}
             LEFT JOIN anvatrix.branches fb ON fb.id = fl.branch_id
            WHERE ${filter.where} AND fl.id IS NOT NULL
            ORDER BY fl.name, fl.id, fl.emp_code, fb.id, fb.name`,
          filter.params
        ),
      ]);
      return res.json({
        branches: branches.rows.map((row) => ({ id: row.id, name: row.name })),
        agents: agents.rows.map((row) => ({
          id: row.id,
          name: row.name,
          emp_code: row.emp_code || null,
          branch_id: row.branch_id || null,
          branch_name: row.branch_name || null,
        })),
        flaggers: flaggers.rows.map((row) => ({
          id: row.id,
          name: row.name,
          emp_code: row.emp_code || null,
          branch_id: row.branch_id || null,
          branch_name: row.branch_name || null,
        })),
      });
    } catch (e) {
      return next(e);
    }
  });

router.get('/coaching-queue', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    const parsedFilters = coachingQueueQuerySchema.safeParse(req.query);
    if (!parsedFilters.success) return res.status(400).json({ error: 'invalid_query' });
    const filters = parsedFilters.data;
    try {
      if (!(await callCoachingReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      const recordingsReady = await callRecordingsTableReady(req.db);
      const recStatusCol = recordingsReady
        ? `(SELECT cr.status FROM anvatrix.call_recordings cr
              WHERE cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id LIMIT 1) AS recording_status`
        : `NULL::text AS recording_status`;

      const select = `SELECT cl.id, cl.call_type, cl.occurred_at, cl.duration_seconds, cl.flagged_at, cl.customer_id,
                ag.name AS agent_name,
                ag.emp_code AS agent_emp_code,
                ab.name AS agent_branch_name,
                fl.name AS flagged_by_name,
                cu.name AS customer_name,
                (SELECT COUNT(*)::int FROM anvatrix.call_notes n
                   WHERE n.tenant_id = cl.tenant_id AND n.call_log_id = cl.id) AS note_count,
                (SELECT COUNT(*)::int FROM anvatrix.call_notes n
                   WHERE n.tenant_id = cl.tenant_id AND n.call_log_id = cl.id
                      AND n.note_type = 'manager_feedback') AS feedback_count,
                ${recStatusCol}`;
      const pageMode = filters.page != null;
      const filter = buildCoachingQueueFilter(req, filters, { includeCursor: !pageMode });
      let rows;
      let hasMore;
      let total;
      if (pageMode) {
        const rowParams = filter.params.slice();
        rowParams.push(filters.limit, (filters.page - 1) * filters.limit);
        const [list, count] = await Promise.all([
          req.db.query(
            `${select} ${filter.from} WHERE ${filter.where}
             ORDER BY cl.occurred_at DESC, cl.id DESC
             LIMIT $${rowParams.length - 1} OFFSET $${rowParams.length}`,
            rowParams
          ),
          req.db.query(
            `SELECT count(*)::int AS total ${filter.from} WHERE ${filter.where}`,
            filter.params
          ),
        ]);
        rows = list.rows;
        total = count.rows[0]?.total || 0;
        hasMore = filters.page * filters.limit < total;
      } else {
        // No `page` means the legacy keyset contract. Keep its test/production
        // default intact; an explicitly supplied limit is an additive option.
        const cursorLimit = req.query.limit == null ? CALL_PAGE : filters.limit;
        const rowParams = filter.params.slice();
        rowParams.push(cursorLimit + 1);
        const list = await req.db.query(
          `${select} ${filter.from} WHERE ${filter.where}
           ORDER BY cl.occurred_at DESC, cl.id DESC
           LIMIT $${rowParams.length}`,
          rowParams
        );
        hasMore = list.rows.length > cursorLimit;
        rows = hasMore ? list.rows.slice(0, cursorLimit) : list.rows;
      }

      const calls = rows.map((r) => ({
        id: r.id,
        call_type: r.call_type,
        occurred_at: r.occurred_at,
        duration_seconds: r.duration_seconds,
        flagged_at: r.flagged_at,
        customer_id: r.customer_id,
        agent_name: r.agent_name || 'Unknown agent',
        // Employee identity — additive: the agent's stable code + branch.
        agent_emp_code: r.agent_emp_code || null,
        agent_branch_name: r.agent_branch_name || null,
        flagged_by_name: r.flagged_by_name || null,
        customer_name: r.customer_name || null,
        note_count: r.note_count,
        feedback_count: r.feedback_count,
        recording_status: r.recording_status,
      }));
      if (pageMode) {
        return res.json({
          calls,
          total,
          page: filters.page,
          limit: filters.limit,
          has_more: hasMore,
        });
      }
      const last = calls.length ? calls[calls.length - 1] : null;
      return res.json({
        calls,
        has_more: hasMore,
        next_cursor: hasMore && last ? { before: last.occurred_at, before_id: last.id } : null,
      });
    } catch (e) {
      return next(e);
    }
  });

// GET /v1/calls/report — the manager/owner "all calls" oversight report: EVERY synced call
// across scope (newest first), keyset-paginated. Same RBAC + visibility scope as the coaching
// queue (super_admin/admin see the whole tenant; manager only their branch), but not
// limited to flagged calls. Optional ?agent_id=<uuid> narrows to one agent. No raw number /
// device ids are emitted (consistent with the other admin call views) — the linked customer
// name carries the "who", since each non-missed call auto-creates/links a customer.
// GET /v1/calls/report/export: complete All calls CSV for the exact visible
// search/filter/date/role scope.
// No current-page client export: this route reuses buildCallReportFilter so its
// predicate cannot drift from the registry.
router.get('/report/export', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager', 'user'), async (req, res, next) => {
    const parsedQuery = callReportExportQuerySchema.safeParse(req.query);
    if (!parsedQuery.success) return res.status(400).json({ error: 'invalid_query' });
    const query = parsedQuery.data;
    // Owner rule 22-Jul-2026: agents ('user') get the web Call report SELF-scoped.
    // callVisibilityClause already pins their rows to agent_user_id = self; dropping the
    // agent/branch narrowing here keeps a stray param from ANDing into an empty result.
    if (req.auth.role === 'user') { query.agent_id = undefined; query.branch_id = undefined; }
    try {
      if (!(await callLogsTableReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      const recordingsReady = await callRecordingsTableReady(req.db);
      const recStatusCol = recordingsReady
        ? `(SELECT cr.status FROM anvatrix.call_recordings cr
              WHERE cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id LIMIT 1) AS recording_status`
        : `NULL::text AS recording_status`;
      const timingCols = await callTimingSelectCols(req.db);
      const filter = buildCallReportFilter(req, query, { recordingsReady });
      const { rows } = await req.db.query(
        `SELECT cl.id, cl.call_type, cl.occurred_at, cl.duration_seconds, cl.customer_id,
                cl.phone_e164, cl.raw_number, cl.cached_name,
                ${timingCols},
                ag.name AS agent_name,
                ag.emp_code AS agent_emp_code,
                ab.name AS agent_branch_name,
                ${CALL_REPORT_CUSTOMER_NAME} AS customer_name,
                ${recStatusCol}
           ${filter.from}
          WHERE ${filter.where}
          ORDER BY cl.occurred_at DESC, cl.id DESC`,
        filter.params
      );
      const range = resolveReportRange(query.from, query.to);
      res.set('Content-Type', 'text/csv; charset=utf-8');
      res.set(
        'Content-Disposition',
        `attachment; filename="call-report-all-calls-${range.from}_to_${range.to}.csv"`
      );
      return res.send(`\uFEFF${buildCallReportCallsCsv(rows)}`);
    } catch (e) {
      return next(e);
    }
  });

// GET /v1/calls/report: exact-paged or keyset-paged All calls registry.
router.get('/report', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager', 'user'), async (req, res, next) => {
    const parsedQuery = callReportQuerySchema.safeParse(req.query);
    if (!parsedQuery.success) return res.status(400).json({ error: 'invalid_query' });
    const query = parsedQuery.data;
    // Owner rule 22-Jul-2026: agents ('user') are SELF-scoped (see /report/export note).
    if (req.auth.role === 'user') { query.agent_id = undefined; query.branch_id = undefined; }
    try {
      if (!(await callLogsTableReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      const recordingsReady = await callRecordingsTableReady(req.db);
      const recStatusCol = recordingsReady
        ? `(SELECT cr.status FROM anvatrix.call_recordings cr
              WHERE cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id LIMIT 1) AS recording_status`
        : `NULL::text AS recording_status`;
      const timingCols = await callTimingSelectCols(req.db);

      // device_call_id (opaque client-derived hash) rides along so the mobile Call-logs page can
      // EXACTLY dedupe server history against the phone's own rows (23-Jul-2026 merge feature) —
      // it is the same string the device minted and sent to /sync, never PII. COALESCE keeps the
      // merge key CLIENT-DERIVABLE under both wire protocols: a future v2 row stores its event id
      // in device_call_id and the legacy dc_ hash in legacy_device_call_id (review 23-Jul-2026).
      const select = `SELECT cl.id, cl.call_type, cl.occurred_at, cl.duration_seconds, cl.customer_id,
                cl.phone_e164, cl.raw_number, cl.cached_name,
                ${timingCols},
                COALESCE(cl.legacy_device_call_id, cl.device_call_id) AS device_call_id,
                ag.name AS agent_name,
                ag.emp_code AS agent_emp_code,
                ab.name AS agent_branch_name,
                ${CALL_REPORT_CUSTOMER_NAME} AS customer_name,
                ${recStatusCol}`;
      const pageMode = query.page != null;
      const filter = buildCallReportFilter(req, query, {
        includeCursor: !pageMode,
        recordingsReady,
      });
      let rows;
      let hasMore;
      let total;
      if (pageMode) {
        const rowParams = filter.params.slice();
        rowParams.push(query.limit, (query.page - 1) * query.limit);
        const [list, count] = await Promise.all([
          req.db.query(
            `${select} ${filter.from} WHERE ${filter.where}
             ORDER BY cl.occurred_at DESC, cl.id DESC
             LIMIT $${rowParams.length - 1} OFFSET $${rowParams.length}`,
            rowParams
          ),
          req.db.query(
            `SELECT count(*)::int AS total ${filter.from} WHERE ${filter.where}`,
            filter.params
          ),
        ]);
        rows = list.rows;
        total = count.rows[0]?.total || 0;
        hasMore = query.page * query.limit < total;
      } else {
        const cursorLimit = req.query.limit == null ? CALL_PAGE : query.limit;
        const rowParams = filter.params.slice();
        rowParams.push(cursorLimit + 1);
        const list = await req.db.query(
          `${select} ${filter.from} WHERE ${filter.where}
           ORDER BY cl.occurred_at DESC, cl.id DESC
           LIMIT $${rowParams.length}`,
          rowParams
        );
        hasMore = list.rows.length > cursorLimit;
        rows = hasMore ? list.rows.slice(0, cursorLimit) : list.rows;
      }

      const calls = rows.map((r) => ({
        id: r.id,
        call_type: r.call_type,
        occurred_at: r.occurred_at,
        duration_seconds: r.duration_seconds,
        started_at: r.started_at || null,
        ended_at: r.ended_at || null,
        connected_at: r.connected_at || null,
        timing_source: r.timing_source || null,
        customer_id: r.customer_id,
        phone: r.phone_e164 || r.raw_number || null,
        cached_name: r.cached_name || null,
        agent_name: r.agent_name || 'Unknown agent',
        // Employee identity — additive: the agent's stable code + branch.
        agent_emp_code: r.agent_emp_code || null,
        agent_branch_name: r.agent_branch_name || null,
        customer_name: r.customer_name || null,
        recording_status: r.recording_status,
        device_call_id: r.device_call_id || null,
      }));
      if (pageMode) {
        return res.json({
          calls,
          total,
          page: query.page,
          limit: query.limit,
          has_more: hasMore,
        });
      }
      const last = calls.length ? calls[calls.length - 1] : null;
      return res.json({
        calls,
        has_more: hasMore,
        next_cursor: hasMore && last ? { before: last.occurred_at, before_id: last.id } : null,
      });
    } catch (e) {
      return next(e);
    }
  });

// GET /v1/calls/report/summary — Day 101 pre-rolled analytics for the Call report page so the
// CEO view renders instantly instead of paging every call + counting client-side. Same RBAC +
// visibility scope as /report (super_admin/admin = whole tenant, manager = their branch).
// Buckets by IST day. Query: ?from=YYYY-MM-DD&to=YYYY-MM-DD (default last 30 IST days),
// optional &agent_id= &branch_id=. Returns totals + by_branch + by_agent + by_day + top_customers.
// Recording coverage columns are 0 until the call_recordings table exists. No raw numbers/device
// ids are emitted — the linked customer name carries the "who" (consistent with the other views).
router.get('/report/summary', authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager', 'user'), async (req, res, next) => {
    const parsedQuery = callReportSummaryQuerySchema.safeParse(req.query);
    if (!parsedQuery.success) return res.status(400).json({ error: 'invalid_query' });
    const query = parsedQuery.data;
    // Owner rule 22-Jul-2026: agents ('user') are SELF-scoped — callVisibilityClause pins every
    // aggregate to their own rows; stray agent/branch params are ignored (see /report/export note).
    const isSelfOnly = req.auth.role === 'user';
    const agentId = isSelfOnly ? null : (query.agent_id || null);
    const branchId = isSelfOnly ? null : (query.branch_id || null);
    const range = resolveReportRange(query.from, query.to);
    try {
      if (!(await callLogsTableReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      const recordingsReady = await callRecordingsTableReady(req.db);

      // "Eligible" = a connected in/out call a recording COULD exist for (mirrors recording-stats);
      // "recorded" = eligible AND an active recording landed. FALSE-filtered to 0 before the migration.
      const eligibleExpr = `cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds >= 3`;
      const recordedFilter = recordingsReady
        ? `${eligibleExpr} AND EXISTS (SELECT 1 FROM anvatrix.call_recordings cr
              WHERE cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id AND cr.status = 'active')`
        : 'FALSE';
      // A missed-LIKE call (missed, rejected, voicemail — owner rule 2026-07-22: "rejected ka bhi
      // same miss call jaisa" — all three are an unanswered ring the team still owes a callback)
      // is operationally unresolved only until anyone in the CRM team calls/answers that
      // normalized number later on the same IST day. Keep the raw row for audit, but do not keep
      // inflating the Missed KPI after the team has successfully called back. Blank/private
      // numbers are deliberately never cross-matched: they are not a stable customer identity.
      // Self-parenthesized so it stays a single predicate under any composition (OR / NOT). The
      // extra `< +24 hours` bound is lossless (same IST calendar day with cb > cl implies a gap
      // strictly under 24h) and turns the correlated NOT EXISTS into a bounded index range on
      // ix_call_logs_tenant_phone_time instead of walking the number's entire later history.
      const unresolvedMissedExpr = `(cl.call_type IN ('missed','rejected','voicemail') AND (
        NULLIF(BTRIM(cl.phone_e164), '') IS NULL OR NOT EXISTS (
          SELECT 1 FROM anvatrix.call_logs cb
           WHERE cb.tenant_id = cl.tenant_id
             AND cb.phone_e164 = cl.phone_e164
             AND cb.call_type IN ('incoming','outgoing')
             AND cb.duration_seconds > 0
             AND cb.occurred_at > cl.occurred_at
             AND cb.occurred_at < cl.occurred_at + interval '24 hours'
             AND (cb.occurred_at AT TIME ZONE '${REPORT_TZ}')::date =
                 (cl.occurred_at AT TIME ZONE '${REPORT_TZ}')::date
        )
      ))`;
      // Owner rules (2026-07-22): the report has exactly four buckets and NO "Other".
      //   total = incoming + outgoing + missed(unresolved missed-like) + blocked — by construction.
      // A RESOLVED missed-like call must vanish from the report entirely — its same-day callback
      // (outgoing) or answered re-call (incoming) row is the counted one; keeping the missed row
      // would double-represent one conversation. Blocked is its own always-counted bucket
      // (callback or not). The remaining exotic types (unknown / answered_externally) are
      // report-invisible — after the OEM 100/101 mapping they are ~zero — but every list/audit
      // view still shows the raw rows. The OR short-circuits, so the correlated NOT EXISTS only
      // ever runs for missed-like rows. connected/talk_seconds are restricted to in/out rows:
      // some OEMs store RING time in DURATION for missed/rejected rows, and an excluded row's
      // ring seconds must never register as "connected" or talk time (else connected > total).
      const countedCallExpr = `(cl.call_type IN ('incoming','outgoing','blocked') OR ${unresolvedMissedExpr})`;

      // --- by_agent — totals AND by_branch are reduced from this in JS (each agent carries its branch).
      const aParams = [req.auth.tenantId];
      const aWhere = summaryWhere(req, aParams, { agentId, branchId, range });
      const { rows: agentRows } = await req.db.query(
        `SELECT cl.agent_user_id AS agent_id,
                ag.name AS agent_name,
                ag.emp_code AS agent_emp_code,
                ag.branch_id AS branch_id,
                b.name AS branch_name,
                COUNT(*) FILTER (WHERE ${countedCallExpr})::int AS total,
                COUNT(*) FILTER (WHERE cl.call_type = 'incoming')::int AS incoming,
                COUNT(*) FILTER (WHERE cl.call_type = 'outgoing')::int AS outgoing,
                COUNT(*) FILTER (WHERE ${unresolvedMissedExpr})::int AS missed,
                COUNT(*) FILTER (WHERE cl.call_type = 'blocked')::int AS blocked,
                COUNT(*) FILTER (WHERE cl.call_type IN ('incoming','outgoing')
                                   AND cl.duration_seconds > 0)::int AS connected,
                COALESCE(SUM(cl.duration_seconds)
                           FILTER (WHERE cl.call_type IN ('incoming','outgoing')), 0)::bigint AS talk_seconds,
                COUNT(*) FILTER (WHERE ${eligibleExpr})::int AS eligible,
                COUNT(*) FILTER (WHERE ${recordedFilter})::int AS recorded
           FROM anvatrix.call_logs cl
           LEFT JOIN anvatrix.users ag ON ag.id = cl.agent_user_id
           LEFT JOIN anvatrix.branches b ON b.id = ag.branch_id
          WHERE ${aWhere}
          GROUP BY cl.agent_user_id, ag.name, ag.emp_code, ag.branch_id, b.name
          ORDER BY total DESC, agent_name ASC`,
        aParams
      );

      // --- by_day — IST day trend for the chart.
      const dParams = [req.auth.tenantId];
      const dWhere = summaryWhere(req, dParams, { agentId, branchId, range });
      const { rows: dayRows } = await req.db.query(
        `SELECT to_char((cl.occurred_at AT TIME ZONE '${REPORT_TZ}')::date, 'YYYY-MM-DD') AS day,
                COUNT(*) FILTER (WHERE ${countedCallExpr})::int AS total,
                COUNT(*) FILTER (WHERE cl.call_type = 'incoming')::int AS incoming,
                COUNT(*) FILTER (WHERE cl.call_type = 'outgoing')::int AS outgoing,
                COUNT(*) FILTER (WHERE ${unresolvedMissedExpr})::int AS missed,
                COUNT(*) FILTER (WHERE cl.call_type = 'blocked')::int AS blocked
           FROM anvatrix.call_logs cl
           LEFT JOIN anvatrix.users ag ON ag.id = cl.agent_user_id
          WHERE ${dWhere}
          GROUP BY 1
          ORDER BY 1 ASC`,
        dParams
      );

      // --- top_customers — most-active matched numbers (the "number activity" view). Unmatched
      // numbers (customer_id IS NULL) are excluded — they have no name to show and aren't a contact.
      const cParams = [req.auth.tenantId];
      const cWhere = summaryWhere(req, cParams, { agentId, branchId, range });
      const { rows: custRows } = await req.db.query(
        `SELECT cl.customer_id,
                cu.name AS customer_name,
                cu.phone_e164 AS phone,
                COUNT(*) FILTER (WHERE ${countedCallExpr})::int AS total,
                COUNT(*) FILTER (WHERE cl.call_type = 'incoming')::int AS incoming,
                COUNT(*) FILTER (WHERE cl.call_type = 'outgoing')::int AS outgoing,
                COUNT(*) FILTER (WHERE ${unresolvedMissedExpr})::int AS missed,
                COUNT(*) FILTER (WHERE cl.call_type = 'blocked')::int AS blocked,
                COALESCE(SUM(cl.duration_seconds)
                           FILTER (WHERE cl.call_type IN ('incoming','outgoing')), 0)::bigint AS talk_seconds,
                MAX(cl.occurred_at) AS last_at
           FROM anvatrix.call_logs cl
           LEFT JOIN anvatrix.users ag ON ag.id = cl.agent_user_id
           LEFT JOIN anvatrix.customers cu ON cu.id = cl.customer_id
          WHERE ${cWhere} AND cl.customer_id IS NOT NULL
          GROUP BY cl.customer_id, cu.name, cu.phone_e164
          ORDER BY total DESC, last_at DESC
          LIMIT 10`,
        cParams
      );

      const FIELDS = ['total', 'incoming', 'outgoing', 'missed', 'blocked', 'connected', 'talk_seconds', 'eligible', 'recorded'];
      const byAgent = agentRows.map((r) => ({
        agent_id: r.agent_id,
        agent_name: r.agent_name || 'Unknown agent',
        // Employee identity — additive: the agent's stable code.
        agent_emp_code: r.agent_emp_code || null,
        branch_id: r.branch_id,
        branch_name: r.branch_name || null,
        total: r.total,
        incoming: r.incoming,
        outgoing: r.outgoing,
        missed: r.missed,
        blocked: r.blocked,
        connected: r.connected,
        talk_seconds: Number(r.talk_seconds),
        eligible: r.eligible,
        recorded: r.recorded,
      }));

      const blank = () => Object.fromEntries(FIELDS.map((k) => [k, 0]));
      const totals = blank();
      const branchMap = new Map();
      for (const a of byAgent) {
        for (const k of FIELDS) totals[k] += a[k];
        const key = a.branch_id || '__none__';
        if (!branchMap.has(key)) {
          branchMap.set(key, { branch_id: a.branch_id, branch_name: a.branch_name || 'No branch', ...blank() });
        }
        const bs = branchMap.get(key);
        for (const k of FIELDS) bs[k] += a[k];
      }
      const byBranch = [...branchMap.values()].sort((x, y) => y.total - x.total);

      return res.json({
        ok: true,
        range,
        recordings_ready: recordingsReady,
        totals,
        by_branch: byBranch,
        by_agent: byAgent,
        by_day: dayRows.map((r) => ({
          day: r.day,
          total: r.total,
          incoming: r.incoming,
          outgoing: r.outgoing,
          missed: r.missed,
          blocked: r.blocked,
        })),
        top_customers: custRows.map((r) => ({
          customer_id: r.customer_id,
          customer_name: r.customer_name || 'Unknown',
          phone: r.phone || null,
          total: r.total,
          incoming: r.incoming,
          outgoing: r.outgoing,
          missed: r.missed,
          blocked: r.blocked,
          talk_seconds: Number(r.talk_seconds),
          last_at: r.last_at,
        })),
      });
    } catch (e) {
      return next(e);
    }
  });

// ============================================================================
// Day 94 — Call-recording UI on the customer detail page (§7.7)
// ============================================================================

// GET /v1/calls?customer_id=<uuid> — the per-customer Calls list for the customer-detail
// Calls tab (T1). Keyset-paginated on (occurred_at, id) DESC, mirroring messages.js. The
// PARENT customer is scope-gated (applyScope + customerClause; call_logs has no
// assigned_agent_id/branch_id, so the clause goes on the customers row) AND the call rows
// are filtered by callVisibilityClause so an agent sees only their OWN calls to a shared
// customer — RLS pins the tenant only. The ACTIVE recording is LEFT JOINed on
// (call_log_id, status='active') — NEVER via call_logs.recording_id, which can point at a
// pending/failed row — so the client shows a player ONLY for a playable recording. No PII
// (raw_number / phone_e164 / device ids / storage_key) is ever emitted.
router.get('/', authRequired, syncReadLimiter, tenantContext, applyScope, async (req, res, next) => {
  const parsedQuery = customerCallListQuerySchema.safeParse(req.query);
  if (!parsedQuery.success) return res.status(400).json({ error: 'invalid_query' });
  const customerId = parsedQuery.data.customer_id;
  const before = parsedQuery.data.before || null;
  const beforeId = parsedQuery.data.before_id || null;
  try {
    if (!(await callLogsTableReady(req.db))) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    // Graceful degradation: the call list (T1) works the moment call_logs exists; the
    // recording columns light up once call_recordings (Day 92) is present, and the flag /
    // note_count once the Day-94 coaching migration lands — never a 500 on a missing column.
    const recordingsReady = await callRecordingsTableReady(req.db);
    const coachingReady = await callCoachingReady(req.db);

    const tenantId = req.auth.tenantId;

    // Scope-gate the PARENT customer (mirror customers.js GET /:id) — 404 if not visible so
    // a hidden customer can't even be probed.
    const cparams = [tenantId, customerId];
    const cscope = req.scope.customerClause(cparams);
    const { rows: crow } = await req.db.query(
      `SELECT 1 FROM anvatrix.customers c
        WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}`,
      cparams
    );
    if (!crow.length) return res.status(404).json({ error: 'not_found' });

    const params = [tenantId, customerId];
    const visClause = callVisibilityClause(req, params); // appends its own bind values
    let cursor = '';
    if (before && beforeId) {
      params.push(before);
      const tsIdx = params.length;
      params.push(beforeId);
      cursor = ` AND (cl.occurred_at, cl.id) < ($${tsIdx}::timestamptz, $${params.length}::uuid)`;
    }
    params.push(CALL_PAGE + 1);
    const limitIdx = params.length;

    const recCols = recordingsReady
      ? `cr.id AS recording_id, cr.status AS recording_status, cr.duration_ms AS recording_duration_ms,
         cr.disclosure_required, cr.disclosure_accepted_at`
      : `NULL::uuid AS recording_id, NULL::text AS recording_status, NULL::int AS recording_duration_ms,
         FALSE AS disclosure_required, NULL::timestamptz AS disclosure_accepted_at`;
    // Join on (call_log_id) WITHOUT a status filter so the client can show a DIFFERENTIATED,
    // non-broken state per recording — 'active' → player, 'pending' → "Upload pending",
    // 'failed' → "Recording unavailable", 'deleted' → "Recording expired", no row → "No
    // recording". Playability is gated on recording_status='active' client-side AND re-checked
    // by the play-url endpoint, so surfacing a non-active status here never yields a live player
    // for an unplayable object. UNIQUE(tenant_id, call_log_id) guarantees at most one row (no fanout).
    const recJoin = recordingsReady
      ? `LEFT JOIN anvatrix.call_recordings cr
           ON cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id`
      : '';
    const importantCol = coachingReady ? 'cl.is_important' : 'FALSE AS is_important';
    const noteCountCol = coachingReady
      ? `(SELECT COUNT(*)::int FROM anvatrix.call_notes n
            WHERE n.tenant_id = cl.tenant_id AND n.call_log_id = cl.id) AS note_count`
      : '0 AS note_count';

    const { rows } = await req.db.query(
      `SELECT cl.id, cl.call_type, cl.occurred_at, cl.duration_seconds,
              ag.name AS agent_name,
              ag.emp_code AS agent_emp_code,
              ab.name AS agent_branch_name,
              ${importantCol},
              ${noteCountCol},
              ${recCols}
         FROM anvatrix.call_logs cl
         LEFT JOIN anvatrix.users ag
           ON ag.tenant_id = cl.tenant_id AND ag.id = cl.agent_user_id
         LEFT JOIN anvatrix.branches ab
           ON ab.tenant_id = cl.tenant_id AND ab.id = ag.branch_id
         ${recJoin}
        WHERE cl.tenant_id = $1 AND cl.customer_id = $2${visClause ? ` AND ${visClause}` : ''}${cursor}
        ORDER BY cl.occurred_at DESC, cl.id DESC
        LIMIT $${limitIdx}`,
      params
    );

    const hasMore = rows.length > CALL_PAGE;
    const page = hasMore ? rows.slice(0, CALL_PAGE) : rows;
    const calls = page.map((r) => ({
      id: r.id,
      call_type: r.call_type,
      occurred_at: r.occurred_at,
      duration_seconds: r.duration_seconds,
      agent_name: r.agent_name || 'Unknown agent',
      agent_emp_code: r.agent_emp_code || null,
      agent_branch_name: r.agent_branch_name || null,
      is_important: r.is_important === true,
      note_count: r.note_count,
      // A recording object is present for ANY recording row so the client can render a
      // DIFFERENTIATED state (active → player; pending/failed/deleted → a label); the
      // client gates the player on status==='active'. The recording's own id is NOT
      // exposed — playback/download key off the call id, and the play-url endpoint
      // re-derives + re-checks the recording server-side (so a non-active id is useless).
      recording: r.recording_id
        ? {
            status: r.recording_status,
            duration_ms: r.recording_duration_ms,
            disclosure_required: r.disclosure_required === true,
            disclosure_accepted_at: r.disclosure_accepted_at,
          }
        : null,
    }));
    const last = calls.length ? calls[calls.length - 1] : null;
    return res.json({
      calls,
      has_more: hasMore,
      next_cursor: hasMore && last ? { before: last.occurred_at, before_id: last.id } : null,
    });
  } catch (e) {
    return next(e);
  }
});

// GET /v1/calls/:callId/recording/url[?download=1] — mint a SHORT-LIVED (900s, NOT the
// r2.presignGet 3600s default) presigned URL for playback (T2) or, with ?download=1, a
// forced-attachment download (T3). Re-checks status='active' at request time (never trusts
// the list payload), 404s on pending/failed/deleted. URL is fetched lazily on the play/
// download TAP (client never embeds it in the list), so the 15-min TTL is always fresh.
router.get('/:callId/recording/url', authRequired, syncReadLimiter, tenantContext, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) return res.status(400).json({ error: 'invalid_call_id' });
  const wantDownload = req.query.download === '1' || req.query.download === 'true';
  try {
    if (!(await callRecordingsTableReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_not_configured' });
    const call = await fetchCallForReview(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    const { rows } = await req.db.query(
      `SELECT id, storage_key, content_type, duration_ms, file_name
         FROM anvatrix.call_recordings
        WHERE tenant_id = $1 AND call_log_id = $2 AND status = 'active'
        LIMIT 1`,
      [req.auth.tenantId, call.id]
    );
    if (!rows.length) return res.status(404).json({ error: 'recording_not_found' });
    const rec = rows[0];
    const url = await r2.presignGet({
      key: rec.storage_key,
      expiresIn: 900,
      ...(wantDownload
        ? {
            responseContentDisposition: `attachment; filename="${sanitizeDownloadName(rec.file_name, rec.content_type, call.id)}"`,
            responseContentType: rec.content_type || 'application/octet-stream',
          }
        : {}),
    });
    // Best-effort DPDP access trail; never blocks the response.
    await logRecordingAccess(req.db, req, rec.id, wantDownload ? 'download' : 'view');
    return res.json({
      url,
      expires_in_seconds: 900,
      recording_id: rec.id,
      content_type: rec.content_type,
      duration_ms: rec.duration_ms,
      file_name: rec.file_name,
    });
  } catch (e) {
    return next(e);
  }
});

// GET /v1/calls/:callId/notes — quick agent notes on a call (T5), newest first. Same
// three-tier read auth as the list. 503 until the Day-94 migration lands.
router.get('/:callId/notes', authRequired, syncReadLimiter, tenantContext, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) return res.status(400).json({ error: 'invalid_call_id' });
  try {
    if (!(await callCoachingReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const call = await fetchCallForReview(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    const { rows } = await req.db.query(
      `SELECT n.id, n.body, n.note_type, n.created_at, n.author_user_id, u.name AS author_name
         FROM anvatrix.call_notes n
         LEFT JOIN anvatrix.users u ON u.id = n.author_user_id
        WHERE n.tenant_id = $1 AND n.call_log_id = $2
        ORDER BY n.created_at DESC, n.id DESC`,
      [req.auth.tenantId, call.id]
    );
    return res.json({ notes: rows });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/calls/:callId/notes — append a quick agent note (T5). Idempotency-Key (fresh per
// save tap on the client) collapses a double-submit into one INSERT instead of duplicate rows.
// Body is trimmed → min(1) so a whitespace-only note is rejected (400) before the DB.
// note_type is always 'agent_note' on Day 94 (the only notes UI is the agent's own Calls tab);
// the Day-99 coaching workflow adds reviewer-authored 'manager_feedback' notes — author_user_id
// already disambiguates who wrote each note in the meantime.
router.post('/:callId/notes', authRequired, syncReadLimiter, tenantContext, idempotency, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) return res.status(400).json({ error: 'invalid_call_id' });
  const parsed = noteSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await callCoachingReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const call = await fetchCallForReview(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.call_notes (tenant_id, call_log_id, author_user_id, note_type, body)
       VALUES ($1, $2, $3, 'agent_note', $4)
       RETURNING id, body, note_type, created_at, author_user_id`,
      [req.auth.tenantId, call.id, req.auth.userId, parsed.data.body]
    );
    return res.status(201).json({ note: rows[0] });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/calls/:callId/coaching-feedback — a manager/admin writes review feedback on a flagged
// (or any in-scope) call. Role-gated so an agent literally cannot reach it; note_type is derived
// SERVER-SIDE — 'manager_feedback' UNLESS the reviewer IS the call's own agent (an admin reviewing
// their own call → 'agent_note', no fabricated self-feedback and no self-notification). The client
// note_type (if any) is ignored. Idempotency-Key dedupes a double-submit. On genuine
// manager_feedback the call's agent gets a durable in-app row + best-effort FCM deep-linked to the
// customer's Calls tab (notifyCoaching mirrors notifyLeave verbatim).
router.post('/:callId/coaching-feedback',
  authRequired, syncReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), idempotency,
  async (req, res, next) => {
    if (!UUID_RE.test(req.params.callId || '')) return res.status(400).json({ error: 'invalid_call_id' });
    const parsed = noteSchema.safeParse(req.body);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    try {
      if (!(await callCoachingReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      const call = await fetchCallForReview(req.db, req, req.params.callId);
      if (!call) return res.status(404).json({ error: 'not_found' });
      // A reviewer writing on their OWN call is a plain agent_note (no self-coaching, no self-ping).
      const noteType = call.agent_user_id === req.auth.userId ? 'agent_note' : 'manager_feedback';
      const { rows } = await req.db.query(
        `INSERT INTO anvatrix.call_notes (tenant_id, call_log_id, author_user_id, note_type, body)
         VALUES ($1, $2, $3, $4, $5)
         RETURNING id, body, note_type, created_at, author_user_id`,
        [req.auth.tenantId, call.id, req.auth.userId, noteType, parsed.data.body]
      );
      if (noteType === 'manager_feedback' && call.agent_user_id) {
        // Deep-link to the customer's Calls tab; fall back to the generic page when the call has
        // no matched customer (customer_id is nullable / ON DELETE SET NULL) so we never emit
        // 'anvatrix://customer/null/calls'. Day 107: register this event in the central dispatcher.
        const deepLink = call.customer_id
          ? `anvatrix://customer/${call.customer_id}/calls`
          : 'anvatrix://calls';
        await notifyCoaching(req, {
          recipients: [call.agent_user_id],
          eventType: COACHING_EVENTS.feedback,
          title: 'New coaching tip',
          body: 'Your manager shared feedback to help on a recent call. Tap to view.',
          deepLink,
          payload: { call_id: call.id, customer_id: call.customer_id },
        });
      }
      return res.status(201).json({ note: rows[0] });
    } catch (e) {
      return next(e);
    }
  });

// PATCH /v1/calls/:callId/flag — "mark important" for manager review (T4). Idempotent boolean
// set: flagged_by/flagged_at stamped on the first set (preserved on a re-set so flag ownership
// can't be stolen), NULLed on a permitted clear.
//
// Day-99 clear-protection (the deferred Day-94 guard) is encoded ATOMICALLY in the WHERE — no
// read-then-write TOCTOU: SET is always allowed; a CLEAR is allowed only when the caller is a
// manager/admin, OR the flag is already clear, OR the caller is the original flagger AND no
// manager_feedback note exists yet. So an 'own'-scope agent can neither clear a manager-set flag
// nor bury a call after coaching feedback was written. rowCount 0 on a clear ⟺ protected → 403.
router.patch('/:callId/flag', authRequired, syncReadLimiter, tenantContext, async (req, res, next) => {
  if (!UUID_RE.test(req.params.callId || '')) return res.status(400).json({ error: 'invalid_call_id' });
  const parsed = flagSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    if (!(await callCoachingReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const call = await fetchCallForReview(req.db, req, req.params.callId);
    if (!call) return res.status(404).json({ error: 'not_found' });
    const isImportant = parsed.data.is_important;
    const callerIsManager = effectiveScopeKind(req.auth) !== 'own';
    const { rowCount } = await req.db.query(
      `UPDATE anvatrix.call_logs cl
          SET is_important = $3,
              flagged_by = CASE WHEN $3 AND NOT cl.is_important THEN $4::uuid
                                WHEN $3 THEN cl.flagged_by
                                ELSE NULL END,
              flagged_at = CASE WHEN $3 AND NOT cl.is_important THEN now()
                                WHEN $3 THEN cl.flagged_at
                                ELSE NULL END,
              updated_at = now()
        WHERE cl.tenant_id = $1 AND cl.id = $2
          AND ( $3
                OR $5::boolean
                OR cl.flagged_by IS NULL
                OR ( cl.flagged_by = $4::uuid
                     AND NOT EXISTS (
                       SELECT 1 FROM anvatrix.call_notes n
                        WHERE n.tenant_id = cl.tenant_id AND n.call_log_id = cl.id
                          AND n.note_type = 'manager_feedback' ) ) )`,
      [req.auth.tenantId, call.id, isImportant, req.auth.userId, callerIsManager]
    );
    if (rowCount === 0) {
      // The call exists (fetchCallForReview found it), so the only miss is a protected clear.
      return res.status(403).json({ error: 'flag_protected', reason: 'manager_flagged' });
    }
    return res.json({ ok: true, id: call.id, is_important: isImportant });
  } catch (e) {
    return next(e);
  }
});

Object.defineProperty(router, '__test', {
  value: Object.freeze({
    callReportQuerySchema,
    callReportExportQuerySchema,
    buildCallReportFilter,
    callReportRecordingStateClause,
    callReportCsvCell,
    formatCallReportIstDate,
    formatCallReportIstTime,
    formatCallReportDurationHms,
    callReportContactName,
    buildCallReportCallsCsv,
    syncV2EventSchema,
    syncV2EnvelopeSchema,
    syncSchema,
    CALL_SYNC_V2_BATCH_SQL,
    CALL_SYNC_TIMING_SQL,
    upsertCallLogV2Batch,
    persistCallSyncV2Events,
    mergeCallSyncV2Rows,
    applyCallLogTiming,
    callTimingPayload,
    callReportDisplayStartAt,
    callReportDisplayEndAt,
    callTrackingAllowed,
    recordingWriteEligibility,
    requireRecordingWriteEligibility,
  }),
});

module.exports = router;
module.exports.v2Router = v2Router;
