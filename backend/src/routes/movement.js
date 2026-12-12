// ============================================================================
// GPStacking Phase 1 — Employee out-of-branch Movement: request → approval lifecycle.
// ============================================================================
// A movement is a field trip taken DURING an on-duty attendance day (see GPStacking.md). This router is
// the APPROVAL half: an employee files a request; a manager approves/rejects. The trip EXECUTION (start
// / GPS points / complete) lands in Phase 2 on movement_sessions. Mirrors leave.js's proven
// request→single-tier-approve invariants: userId from req.auth (never body); per-(tenant,user) advisory
// lock + guarded CAS; SAVEPOINT-isolated notify; no-self-approval; role/branch/reporting authz that 404s
// (not 403s) out of scope so an id can't be probed; single-approver FALLBACK routing (reporting_to →
// snapshot-branch manager → admins) via notify.js's movementApproverRecipients. super_admin is the OWNER
// and is never tracked (owner_cannot_request_movement), mirroring owner_cannot_punch.
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');
const { config } = require('../config');
const { authRequired, requireRole, movementSyncAuth, signMovementToken } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const {
  MOVEMENT_EVENTS, movementApproverRecipients, movementMeta, notifyMovement,
} = require('../services/notify');
const { autoCloseAtSql, haversineMeters, impossibleSpeed } = require('../services/attendance');
const { snapRoadSegments } = require('../services/roads');
const { deriveTimeline } = require('../services/movementTimeline');
const {
  analyzeMovementRoute,
  normalizeExpectedInterval,
  routeEligibilityReason,
  routeGapThresholdSeconds,
} = require('../services/movementContinuity');
const { reverseGeocode } = require('../services/reverseGeocode');
const {
  MOBILE_STATUS_CODES,
  mobileTableReady,
  upsertPipelineHealth,
} = require('../services/mobileReliability');
const realtime = require('../services/realtime');
const logger = require('../logger');

const router = express.Router();

const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 12, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 60, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
// Collector uploads are keyed by authenticated tenant/user/session, never by
// shared office/mobile-carrier IP. At the minimum 5s cadence a session emits 12
// batches/minute. A 12-hour offline buffer at the 5s minimum cadence needs 87
// 100-point batches, so 120/minute lets the authenticated session perform one
// bounded final drain while still isolating every other employee/session.
const movementUploadLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 120,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) =>
    `${req.auth?.tenantId ?? 'unknown'}:${req.auth?.userId ?? 'unknown'}:${req.auth?.movementSessionId ?? 'foreground'}`,
  message: { error: 'too_many_requests' },
});
// The live-route cursor is fetched every few seconds while a manager watches one
// employee. Key it by authenticated tenant/user so several managers behind the
// same office NAT do not throttle one another, while one account cannot bypass
// the ceiling by cycling arbitrary request UUIDs. Auth MUST run before this limiter.
const movementLiveReadLimiter = rateLimit({
  windowMs: 60_000,
  max: config.isTest ? 100000 : 120,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) =>
    `${req.auth?.tenantId ?? 'unknown'}:${req.auth?.userId ?? 'unknown'}`,
  message: { error: 'too_many_requests' },
});

const idSchema = z.string().uuid();
const isoDateTime = z.string().datetime({ offset: true });
const MAX_BIGINT_CURSOR = 9223372036854775807n;
// Same total-refinement rule as tenantWebhooks.js deliveryId: a .refine() still runs after a failed
// .regex(), so BigInt() must never be handed a string the pattern rejected - it would throw straight
// out of safeParse instead of producing a validation error.
const MOVEMENT_CURSOR_RE = /^(0|[1-9]\d{0,18})$/;
const movementPointCursorSchema = z.string()
  .regex(MOVEMENT_CURSOR_RE)
  .refine((value) => MOVEMENT_CURSOR_RE.test(value) && BigInt(value) <= MAX_BIGINT_CURSOR);
const movementPointsQuerySchema = z.object({
  after_id: movementPointCursorSchema.optional(),
  limit: z.coerce.number().int().min(1).max(500).default(500),
}).strict();
const MAX_FUTURE_POINT_SKEW_MS = 2 * 60 * 1000;
const LIVE_SNAPSHOT_RAW_LIMIT = 20000;
const LIVE_SNAPSHOT_POINT_LIMIT = 2000;

function nonNegativeDurationSeconds(startedAt, endedAt) {
  const startMs = new Date(startedAt).getTime();
  const endMs = new Date(endedAt).getTime();
  if (!Number.isFinite(startMs) || !Number.isFinite(endMs)) return 0;
  return Math.max(0, Math.round((endMs - startMs) / 1000));
}
const queryBoolean = z.preprocess((value) => {
  if (typeof value !== 'string') return value;
  const normalized = value.trim().toLowerCase();
  if (normalized === 'true' || normalized === '1') return true;
  if (normalized === 'false' || normalized === '0') return false;
  return value;
}, z.boolean());

const requestSchema = z.object({
  purpose: z.string().trim().min(3).max(1000),
  planned_destination: z.string().trim().max(500).optional(),
  planned_start_at: isoDateTime.optional(),
  planned_end_at: isoDateTime.optional(),
}).strict().superRefine((v, ctx) => {
  if (v.planned_end_at && !v.planned_start_at) {
    ctx.addIssue({
      code: 'custom',
      path: ['planned_end_at'],
      message: 'planned_start_at is required when planned_end_at is provided',
    });
    return;
  }
  if (v.planned_start_at && v.planned_end_at
      && new Date(v.planned_end_at).getTime() <= new Date(v.planned_start_at).getTime()) {
    ctx.addIssue({
      code: 'custom',
      path: ['planned_end_at'],
      message: 'planned_end_at must be after planned_start_at',
    });
  }
});

const decisionSchema = z.object({
  decision: z.enum(['approve', 'reject']),
  note: z.string().trim().max(1000).optional(),
}).strict();

const queueSchema = z.object({
  // `terminal` is the approval queue's authoritative Decided bucket. Keeping this
  // server-side means pagination + total describe the rows the user actually
  // sees instead of a mixed page that the client filters after the fact.
  status: z.enum(['pending', 'approved', 'rejected', 'cancelled', 'terminal']).optional(),
  branch_id: z.string().uuid().optional(),
  // Self-service surfaces must never inherit an admin/manager's wider approval
  // scope. `/movement/my` sends this flag so an admin employee still sees only
  // their own requests.
  own_only: queryBoolean.optional(),
  // The approval-queue surface sets exclude_self=true (an approver can't decide their own request) so a
  // page renders only actionable rows; the employee's own-history list leaves it off (default false).
  exclude_self: queryBoolean.optional(),
  search: z.string().trim().max(160).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict();

// SAVEPOINT-isolated notify (name 'movement_notify' — distinct from leave/corrections) so a notify
// error rolls back ONLY the notify, never the decision.
async function notifySafe(req, build) {
  try {
    await req.db.query('SAVEPOINT movement_notify');
    await build();
    await req.db.query('RELEASE SAVEPOINT movement_notify');
  } catch (e) {
    await req.db.query('ROLLBACK TO SAVEPOINT movement_notify').catch(() => {});
    logger.warn({ err: e.message }, '[movement notify] soft-failed — decision preserved');
  }
}

const MR_COLS = `mr.id, mr.requested_by_user_id, mr.branch_id, mr.status, mr.purpose,
  mr.planned_destination, mr.planned_start_at, mr.planned_end_at,
  mr.decided_by_user_id, mr.decided_at, mr.decision_note, mr.created_at,
  u.name AS employee_name, u.emp_code AS employee_code,
  b.name AS branch_name, dept.name AS department_name, desig.name AS designation_name,
  latest_session.id AS session_id, latest_session.status AS session_status,
  latest_session.started_at AS session_started_at, latest_session.ended_at AS session_ended_at,
  latest_session.end_reason AS session_end_reason, latest_session.reviewed_at AS session_reviewed_at,
  latest_session.collector_state, latest_session.collector_failure_code,
  latest_session.collector_started_at, latest_session.collector_last_heartbeat_at`;

// Shared FROM + WHERE + ordered params for the list and its SEPARATE COUNT (so they can't drift).
// Branch scope uses mr.branch_id (the request-time SNAPSHOT) so the queue stays stable if the employee
// later changes branch — and it matches notify.js's movementApproverRecipients (same snapshot).
function buildFilter(auth, q, reliabilityReady = false) {
  const params = [auth.tenantId];
  const where = ['mr.tenant_id = $1'];
  if (q.own_only) {
    params.push(auth.userId);
    where.push(`mr.requested_by_user_id = $${params.length}`);
  } else if (auth.role === 'super_admin' || auth.role === 'admin') {
    if (q.branch_id) { params.push(q.branch_id); where.push(`mr.branch_id = $${params.length}`); }
  } else if (auth.role === 'manager' && auth.branchId != null) {
    params.push(auth.branchId); where.push(`mr.branch_id = $${params.length}`);
  } else if (auth.role === 'manager') {
    // A branchless manager keeps reporting-line/fallback-manager scope.
    params.push(auth.userId);
    where.push(`(mr.requested_by_user_id = $${params.length} OR u.reporting_to_user_id = $${params.length}
                 OR (u.reporting_to_user_id IS NULL AND b.manager_user_id = $${params.length}))`);
  } else {
    // A plain employee is strictly own-only even if data configuration names
    // them as another user's reporting_to/branch manager.
    params.push(auth.userId);
    where.push(`mr.requested_by_user_id = $${params.length}`);
  }
  if (q.exclude_self) { params.push(auth.userId); where.push(`mr.requested_by_user_id <> $${params.length}`); }
  if (q.status === 'terminal') {
    where.push(`mr.status <> 'pending'`);
  } else if (q.status) {
    params.push(q.status);
    where.push(`mr.status = $${params.length}`);
  }
  if (q.search) {
    params.push(`%${q.search}%`);
    const i = params.length;
    where.push(`(u.name ILIKE $${i} OR COALESCE(u.emp_code,'') ILIKE $${i}
                 OR COALESCE(b.name,'') ILIKE $${i} OR COALESCE(mr.purpose,'') ILIKE $${i})`);
  }
  const fromWhere = `FROM anvatrix.movement_requests mr
     JOIN anvatrix.users u ON u.id = mr.requested_by_user_id AND u.tenant_id = mr.tenant_id
     LEFT JOIN anvatrix.branches b ON b.id = mr.branch_id AND b.tenant_id = mr.tenant_id
     LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = mr.tenant_id
     LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = mr.tenant_id
     LEFT JOIN LATERAL (
       SELECT ms.id, ms.status, ms.started_at, ms.ended_at, ms.end_reason, ms.reviewed_at,
              ${collectorSessionColumnsSql(reliabilityReady, 'ms')}
         FROM anvatrix.movement_sessions ms
        WHERE ms.request_id = mr.id AND ms.tenant_id = mr.tenant_id
        ORDER BY ms.started_at DESC LIMIT 1
     ) latest_session ON true
    WHERE ${where.join(' AND ')}`;
  return { fromWhere, params };
}

// Load a request + the requester's routing info for authz on decide/cancel.
async function loadRequest(db, id) {
  return (await db.query(
    `SELECT mr.id, mr.requested_by_user_id, mr.branch_id, mr.status,
            u.reporting_to_user_id, b.manager_user_id
       FROM anvatrix.movement_requests mr
       JOIN anvatrix.users u ON u.id = mr.requested_by_user_id
       LEFT JOIN anvatrix.branches b ON b.id = mr.branch_id
      WHERE mr.id = $1`,
    [id]
  )).rows[0];
}

// ── POST /v1/movement/requests — employee files a field-movement request ──────────
router.post('/requests', writeLimiter, authRequired, tenantContext, idempotency, async (req, res, next) => {
  try {
    // The super_admin is the OWNER, not a tracked employee (mirror owner_cannot_punch).
    if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_request_movement' });
    const parsed = requestSchema.safeParse(req.body);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    const body = parsed.data;
    const { tenantId, userId } = req.auth;

    // Snapshot the requester's branch (the trip's anchor). A branchless employee has no anchor → can't
    // be tracked, so the request is refused rather than filed against a null branch.
    const u = (await req.db.query('SELECT branch_id FROM anvatrix.users WHERE id = $1', [userId])).rows[0];
    if (!u) return res.status(404).json({ error: 'user_not_found' });
    if (!u.branch_id) return res.status(422).json({ error: 'no_branch_assigned' });

    // Serialize per-(tenant,user) so a double-submit can't create two pending requests.
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`movement:${tenantId}:${userId}`]);
    const pending = await req.db.query(
      `SELECT 1 FROM anvatrix.movement_requests
        WHERE tenant_id=$1 AND requested_by_user_id=$2 AND status='pending' LIMIT 1`,
      [tenantId, userId]
    );
    if (pending.rows.length) return res.status(409).json({ error: 'pending_request_exists' });

    const ins = (await req.db.query(
      `INSERT INTO anvatrix.movement_requests
         (tenant_id, requested_by_user_id, branch_id, purpose, planned_destination, planned_start_at, planned_end_at)
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id, status`,
      [tenantId, userId, u.branch_id, body.purpose, body.planned_destination ?? null,
       body.planned_start_at ?? null, body.planned_end_at ?? null]
    )).rows[0];

    await notifySafe(req, async () => {
      const recipients = await movementApproverRecipients(req.db, ins.id);
      const meta = await movementMeta(req.db, ins.id);
      await notifyMovement(req, {
        recipients,
        eventType: MOVEMENT_EVENTS.requested,
        title: 'New movement request',
        body: `${meta.employee_name ?? 'An employee'} requested field movement: ${meta.purpose}`,
        deepLink: `anvatrix://movement/${ins.id}`,
        payload: { movement_request_id: ins.id, final_status: 'pending' },
      });
    });

    return res.status(201).json({ id: ins.id, status: ins.status });
  } catch (e) { return next(e); }
});

// ── GET /v1/movement/requests — the queue (role-scoped) / my requests ─────────────
router.get('/requests', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager', 'user'), async (req, res, next) => {
    try {
      const parsed = queueSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const q = parsed.data;
      const reliabilityReady = await ensureMovementReliabilityCols(req.db);
      const { fromWhere, params } = buildFilter(req.auth, q, reliabilityReady);
      const listParams = params.slice();
      listParams.push(q.limit, (q.page - 1) * q.limit);
      const listSql = `SELECT ${MR_COLS} ${fromWhere}
        ORDER BY mr.created_at DESC LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`;
      const [list, count] = await Promise.all([
        req.db.query(listSql, listParams),
        req.db.query(`SELECT count(*)::int AS total ${fromWhere}`, params),
      ]);
      return res.json({ requests: list.rows, total: count.rows[0].total, page: q.page, limit: q.limit });
    } catch (e) { return next(e); }
  });

// ── GET /v1/movement/requests/:id — a single request (deep-link / detail). Role-scoped:
// the requester sees their own; an approver sees what they can act on; else 404 (not 403). ──
router.get('/requests/:id', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const { userId, role, branchId } = req.auth;
    const reliabilityReady = await ensureMovementReliabilityCols(req.db);
    const row = (await req.db.query(
      `SELECT ${MR_COLS}, u.reporting_to_user_id, b.manager_user_id
         FROM anvatrix.movement_requests mr
         JOIN anvatrix.users u ON u.id = mr.requested_by_user_id
          LEFT JOIN anvatrix.branches b ON b.id = mr.branch_id AND b.tenant_id = mr.tenant_id
          LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = mr.tenant_id
          LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = mr.tenant_id
          LEFT JOIN LATERAL (
            SELECT ms.id, ms.status, ms.started_at, ms.ended_at, ms.end_reason, ms.reviewed_at,
                   ${collectorSessionColumnsSql(reliabilityReady, 'ms')}
              FROM anvatrix.movement_sessions ms
             WHERE ms.request_id = mr.id AND ms.tenant_id = mr.tenant_id
             ORDER BY ms.started_at DESC LIMIT 1
          ) latest_session ON true
         WHERE mr.id = $1`,
      [req.params.id]
    )).rows[0];
    if (!row) return res.status(404).json({ error: 'request_not_found' });

    let ok = role === 'super_admin' || role === 'admin';
    if (!ok && role === 'manager') ok = branchId != null && row.branch_id === branchId;
    if (!ok && role === 'manager') {
      ok = row.requested_by_user_id === userId
        || row.reporting_to_user_id === userId
        || (row.reporting_to_user_id == null && row.manager_user_id === userId);
    }
    if (!ok) ok = row.requested_by_user_id === userId;
    if (!ok) return res.status(404).json({ error: 'request_not_found' });

    delete row.reporting_to_user_id;
    delete row.manager_user_id;
    return res.json(row);
  } catch (e) { return next(e); }
});

// ── POST /v1/movement/requests/:id/decide — approver approve/reject ───────────────
router.post('/requests/:id/decide', writeLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
      const parsed = decisionSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
      const { decision, note } = parsed.data;
      if (decision === 'reject' && !(note && note.trim())) return res.status(400).json({ error: 'note_required_on_reject' });
      const { userId, role, branchId } = req.auth;

      const mr = await loadRequest(req.db, req.params.id);
      if (!mr) return res.status(404).json({ error: 'request_not_found' });
      if (mr.requested_by_user_id === userId) return res.status(403).json({ error: 'cannot_approve_own_request' });

      // authz — admins any; manager own-branch (snapshot); else the routed approver. 404 out of scope.
      let ok = role === 'super_admin' || role === 'admin';
      if (!ok && role === 'manager') ok = branchId != null && mr.branch_id === branchId;
      if (!ok) ok = mr.reporting_to_user_id === userId || (mr.reporting_to_user_id == null && mr.manager_user_id === userId);
      if (!ok) return res.status(404).json({ error: 'request_not_found' });

      const nextStatus = decision === 'approve' ? 'approved' : 'rejected';
      const upd = await req.db.query(
        `UPDATE anvatrix.movement_requests
            SET status=$3, decided_by_user_id=$2, decided_at=now(), decision_note=$4, updated_at=now()
          WHERE id=$1 AND status='pending' RETURNING id`,
        [req.params.id, userId, nextStatus, note?.trim() ?? null]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });

      await notifySafe(req, async () => {
        const meta = await movementMeta(req.db, req.params.id);
        await notifyMovement(req, {
          recipients: [mr.requested_by_user_id],
          eventType: MOVEMENT_EVENTS.decided,
          title: decision === 'approve' ? 'Movement approved' : 'Movement rejected',
          body: decision === 'approve'
            ? `Your field movement (${meta.purpose}) was approved.`
            : `Your field movement (${meta.purpose}) was rejected. Reason: ${note.trim()}`,
          deepLink: `anvatrix://movement/${req.params.id}`,
          payload: { movement_request_id: req.params.id, final_status: nextStatus },
        });
      });
      return res.json({ id: req.params.id, status: nextStatus });
    } catch (e) { return next(e); }
  });

// ── POST /v1/movement/requests/:id/cancel — employee cancels their OWN pending request ──
router.post('/requests/:id/cancel', writeLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const { userId } = req.auth;
    const mr = await loadRequest(req.db, req.params.id);
    if (!mr) return res.status(404).json({ error: 'request_not_found' });
    if (mr.requested_by_user_id !== userId) return res.status(404).json({ error: 'request_not_found' }); // only your own
    // pending → cancelled. (Cancelling an APPROVED-and-started trip lands in Phase 2 with session teardown.)
    const upd = await req.db.query(
      `UPDATE anvatrix.movement_requests SET status='cancelled', updated_at=now()
        WHERE id=$1 AND status='pending' RETURNING id`,
      [req.params.id]
    );
    if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
    return res.json({ id: req.params.id, status: 'cancelled' });
  } catch (e) { return next(e); }
});

// ════════════════════════════════════════════════════════════════════════════════════════════════
// GPStacking Phase 2 — trip EXECUTION: start → GPS point ingestion → complete/force-stop → trail.
// A movement is a sub-trip on an OPEN attendance day; its points hang off a movement_sessions row.
// (Stop-detection + the offline/long-halt watcher land in Phase 4; here we ingest + roll up + serve.)
// ════════════════════════════════════════════════════════════════════════════════════════════════

// (isoDateTime is declared with the Phase-1 request schemas above.)
const pointSchema = z.object({
  device_point_id: z.number().int().nonnegative(), // device-monotonic id → idempotent upsert key
  recorded_at: isoDateTime,
  lat: z.number().gte(-90).lte(90),
  lng: z.number().gte(-180).lte(180),
  accuracy_m: z.number().nonnegative().optional(),
  speed_kmh: z.number().nonnegative().optional(),
  is_mock: z.boolean().optional(),
}).strict();
const batchSchema = z.object({ points: z.array(pointSchema).min(1).max(100) }).strict();
const noteBodySchema = z.object({ note: z.string().trim().max(1000).optional() }).strict();
const movementStartSchema = z.object({
  device_install_id: z.string().trim().min(8).max(160).optional(),
}).strict();
const movementReconcileSchema = z.object({
  device_install_id: z.string().trim().min(8).max(160).optional(),
  pending_session_id: z.string().uuid().optional(),
}).strict().superRefine((value, ctx) => {
  if (value.pending_session_id && !value.device_install_id) {
    ctx.addIssue({
      code: 'custom',
      path: ['device_install_id'],
      message: 'required for pending_session_id',
    });
  }
});
const movementControlSchema = z.object({
  device_install_id: z.string().trim().min(8).max(160).optional(),
  status_code: z.enum(MOBILE_STATUS_CODES).default('healthy'),
  backlog_count: z.coerce.number().int().min(0).max(100000).default(0),
  oldest_pending_at: z.string().datetime({ offset: true }).nullable().optional(),
  permission_state: z.string().trim().regex(/^[a-z][a-z0-9_]{0,63}$/).nullable().optional(),
  battery_restricted: z.boolean().default(false),
  provider_state: z.string().trim().regex(/^[a-z][a-z0-9_]{0,63}$/).nullable().optional(),
  worker_stop_reason: z.coerce.number().int().min(0).max(100000).nullable().optional(),
  app_version: z.string().trim().max(40).optional(),
  api_version: z.string().trim().min(1).max(40).optional(),
  boot_generation: z.coerce.number().int().min(0).max(2147483647).optional(),
}).strict();
const movementStartFailedSchema = z.object({
  code: z.string().trim().regex(/^[a-z][a-z0-9_]{0,63}$/),
}).strict();

// Split client timestamps from points that are safe to attach to this session.
// Counts are exclusive: a post-completion future point is reported as future,
// while a point after ended_at but not after server-now is reported as after-end.
function boundPointTimes({
  points,
  startedAt,
  endedAt,
  finalDrain,
  nowMs,
  futureSkewMs = MAX_FUTURE_POINT_SKEW_MS,
}) {
  const startedAtMs = new Date(startedAt).getTime();
  const endedAtMs = endedAt == null ? null : new Date(endedAt).getTime();
  if (!Number.isFinite(startedAtMs) || (finalDrain && !Number.isFinite(endedAtMs))) {
    throw new Error('invalid_movement_session_time_bounds');
  }

  const eligible = [];
  let rejectedBeforeStart = 0;
  let rejectedInFuture = 0;
  let rejectedAfterEnd = 0;
  for (const point of points) {
    const recordedAtMs = new Date(point.recorded_at).getTime();
    if (recordedAtMs < startedAtMs) {
      rejectedBeforeStart += 1;
    } else if (recordedAtMs > nowMs + futureSkewMs) {
      rejectedInFuture += 1;
    } else if (finalDrain && recordedAtMs > endedAtMs) {
      rejectedAfterEnd += 1;
    } else {
      // Small phone-clock drift is normal. Accept it, but make the effective
      // timestamp server-now so it cannot become a future route tip and poison
      // the following leg until wall time catches up.
      eligible.push(recordedAtMs > nowMs
        ? { ...point, recorded_at: new Date(nowMs).toISOString() }
        : point);
    }
  }
  eligible.sort(
    (a, b) => new Date(a.recorded_at).getTime() - new Date(b.recorded_at).getTime()
  );
  return {
    eligible,
    rejectedBeforeStart,
    rejectedInFuture,
    rejectedAfterEnd,
  };
}

// Linear-time, order-preserving LTTB-style simplification for the initial live
// route. It retains the first/last fixes and the highest-area point from each
// sequence bucket, preserving turns materially better than taking every Nth row.
// Incremental pages are never simplified.
function simplifyMovementPoints(points, maxPoints = LIVE_SNAPSHOT_POINT_LIMIT) {
  if (!Array.isArray(points) || points.length <= maxPoints) return points;
  if (maxPoints <= 0) return [];
  if (maxPoints === 1) return [points[0]];
  if (maxPoints === 2) return [points[0], points[points.length - 1]];

  const sampled = [points[0]];
  const every = (points.length - 2) / (maxPoints - 2);
  let anchorIndex = 0;

  for (let bucket = 0; bucket < maxPoints - 2; bucket += 1) {
    let avgStart = Math.floor((bucket + 1) * every) + 1;
    let avgEnd = Math.floor((bucket + 2) * every) + 1;
    avgStart = Math.min(avgStart, points.length - 1);
    avgEnd = Math.min(Math.max(avgEnd, avgStart + 1), points.length);

    let avgLat = 0;
    let avgLng = 0;
    const avgCount = avgEnd - avgStart;
    for (let i = avgStart; i < avgEnd; i += 1) {
      avgLat += Number(points[i].lat);
      avgLng += Number(points[i].lng);
    }
    avgLat /= avgCount;
    avgLng /= avgCount;

    const rangeStart = Math.floor(bucket * every) + 1;
    const rangeEnd = Math.min(
      Math.max(Math.floor((bucket + 1) * every) + 1, rangeStart + 1),
      points.length - 1
    );
    const anchor = points[anchorIndex];
    const anchorLat = Number(anchor.lat);
    const anchorLng = Number(anchor.lng);
    let bestArea = -1;
    let bestIndex = rangeStart;

    for (let i = rangeStart; i < rangeEnd; i += 1) {
      const candidateLat = Number(points[i].lat);
      const candidateLng = Number(points[i].lng);
      const area = Math.abs(
        (anchorLat - avgLat) * (candidateLng - anchorLng)
        - (anchorLat - candidateLat) * (avgLng - anchorLng)
      );
      if (area > bestArea) {
        bestArea = area;
        bestIndex = i;
      }
    }
    sampled.push(points[bestIndex]);
    anchorIndex = bestIndex;
  }

  sampled.push(points[points.length - 1]);
  return sampled;
}

// Simplify only WITHIN proven-continuous runs.  Global LTTB can remove both
// sides of a coverage break and leave one convincing but false chord behind.
function simplifyAnalyzedMovementPoints(analysis, maxPoints = LIVE_SNAPSHOT_POINT_LIMIT) {
  if (!analysis || analysis.points.length <= maxPoints) return analysis?.points ?? [];
  const units = [
    ...analysis.segments.map((points) => ({ points, minimum: points.length > 1 ? 2 : 1 })),
    ...analysis.points
      .filter((point) => point.route_eligible !== true)
      .map((point) => ({ points: [point], minimum: 1 })),
  ];
  const minimumTotal = units.reduce((sum, unit) => sum + unit.minimum, 0);
  if (minimumTotal > maxPoints) {
    // An extremely fragmented route cannot be represented faithfully inside
    // the display budget.  Keep an even audit sample but explicitly break
    // before every retained point so no line is fabricated.
    return simplifyMovementPoints(analysis.points, maxPoints).map((point, index) => ({
      ...point,
      route_break_before: index > 0,
      route_break_reason: index > 0 ? 'snapshot_compacted' : point.route_break_reason,
      segment_distance_m: null,
    }));
  }

  let remaining = maxPoints - minimumTotal;
  const flexibleTotal = units.reduce(
    (sum, unit) => sum + Math.max(0, unit.points.length - unit.minimum),
    0
  );
  const selected = [];
  for (let index = 0; index < units.length; index += 1) {
    const unit = units[index];
    const flexible = Math.max(0, unit.points.length - unit.minimum);
    let extra = index === units.length - 1
      ? remaining
      : Math.min(remaining, Math.floor((flexible / Math.max(1, flexibleTotal)) * (maxPoints - minimumTotal)));
    extra = Math.min(extra, flexible);
    remaining -= extra;
    selected.push(...simplifyMovementPoints(unit.points, unit.minimum + extra));
  }
  return selected.sort((a, b) => {
    const byTime = new Date(a.recorded_at).getTime() - new Date(b.recorded_at).getTime();
    if (byTime !== 0) return byTime;
    try { return Number(BigInt(a.id ?? 0) - BigInt(b.id ?? 0)); } catch { return 0; }
  });
}

function buildMovementLeg(prev, point, { expectedIntervalS = 30 } = {}) {
  if (prev == null) {
    return {
      advancesRouteTip: true,
      segmentMeters: null,
      speedKmh: null,
    };
  }
  const priorAtMs = new Date(prev.recorded_at).getTime();
  const atMs = new Date(point.recorded_at).getTime();
  if (atMs <= priorAtMs) {
    return {
      advancesRouteTip: false,
      segmentMeters: null,
      speedKmh: null,
    };
  }
  const segmentMeters = haversineMeters(point.lat, point.lng, prev.lat, prev.lng);
  const speed = impossibleSpeed({
    priorLat: prev.lat,
    priorLng: prev.lng,
    priorAtMs,
    lat: point.lat,
    lng: point.lng,
    atMs,
  });
  const elapsedMs = atMs - priorAtMs;
  const gapMs = routeGapThresholdSeconds(expectedIntervalS) * 1000;
  const trustworthy = routeEligibilityReason(prev) == null
    && routeEligibilityReason({ ...point, speed_kmh: speed.speedKmh }) == null
    && elapsedMs <= gapMs
    && speed.flagged !== true;
  return {
    advancesRouteTip: true,
    // Advance the known tip after a gap, but do not charge the unobserved chord
    // as travelled distance.  The next timely fix starts a new segment.
    segmentMeters: trustworthy && Number.isFinite(segmentMeters) ? segmentMeters : null,
    speedKmh: speed.speedKmh,
  };
}

// The caller's live OPEN attendance row (punched in, not out) — the SAME liveness rule as the punch
// flow's latestOpenRow: before the shared auto-close instant, so yesterday's forgotten row can never
// read as "on duty" even if the stale sweeper hasn't ticked yet. A very-late punch-in that
// classifyLate marked 'absent' (>= absent_after_late_min) is a PAYROLL outcome, not a duty state —
// the employee is punched in, the day is open, and an approved field trip must still be startable.
// Only 'missing_punch_out' (the sweeper's honest stale close, punch_out stays NULL) is excluded.
async function openAttendanceRow(db, tenantId, userId) {
  return (await db.query(
    `SELECT ar.id FROM anvatrix.attendance_records ar
       JOIN anvatrix.branches b ON b.id = ar.branch_id
       LEFT JOIN anvatrix.shifts s ON s.id = ar.shift_id
      WHERE ar.tenant_id=$1 AND ar.user_id=$2
        AND ar.punch_in_at IS NOT NULL AND ar.punch_out_at IS NULL
        AND ar.status <> 'missing_punch_out'
        AND now() < ${autoCloseAtSql('ar.attendance_date', 's.end_time', 's.start_time', 'b.timezone')}
      ORDER BY ar.attendance_date DESC LIMIT 1`,
    [tenantId, userId]
  )).rows[0];
}

// The caller's single ACTIVE movement session (ux_movement_sessions_one_active guarantees ≤1). NULL = none.
let movementSessionEffectiveColsReady = false;
async function ensureMovementSessionEffectiveCols(db) {
  if (movementSessionEffectiveColsReady) return true;
  const { rows } = await db.query(
    `SELECT count(*)::int AS n
       FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='movement_sessions'
        AND column_name IN ('effective_tracking_interval_s','effective_batch_max_points')`
  );
  movementSessionEffectiveColsReady = rows[0]?.n === 2;
  return movementSessionEffectiveColsReady;
}

let movementReliabilityColsReady = false;
async function ensureMovementReliabilityCols(db) {
  if (movementReliabilityColsReady) return true;
  const { rows } = await db.query(
    `SELECT count(*)::int AS n
       FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='movement_sessions'
        AND column_name IN ('collector_state','collector_started_at',
                            'collector_last_heartbeat_at','collector_failure_code',
                            'collector_device_install_id')`
  );
  movementReliabilityColsReady = rows[0]?.n === 5;
  return movementReliabilityColsReady;
}

async function movementDeviceEnrolled(db, { tenantId, userId, tokenVersion }, deviceInstallId) {
  const ready = await mobileTableReady(db, 'mobile_device_credentials');
  if (!ready) return null;
  const enrolled = await db.query(
    `SELECT 1 FROM anvatrix.mobile_device_credentials
      WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
        AND status='active' AND token_version=$4 AND expires_at>now()
        AND capabilities @> ARRAY['movement_collection','movement_upload']::text[]
      LIMIT 1`,
    [tenantId, userId, deviceInstallId, tokenVersion]
  );
  return enrolled.rowCount > 0;
}

// Keep every existing movement read rolling-deploy safe. Before the additive migration lands,
// clients still receive the same truthful pending lifecycle shape instead of a 500 from naming
// missing columns; after migration, all four collector diagnostics come from the exact session.
function collectorSessionColumnsSql(ready, alias = 's') {
  const p = alias ? `${alias}.` : '';
  if (ready) {
    return `COALESCE(${p}collector_state,'collector_pending') AS collector_state,
            ${p}collector_failure_code AS collector_failure_code,
            ${p}collector_started_at AS collector_started_at,
            ${p}collector_last_heartbeat_at AS collector_last_heartbeat_at`;
  }
  return `'collector_pending'::text AS collector_state,
          NULL::text AS collector_failure_code,
          NULL::timestamptz AS collector_started_at,
          NULL::timestamptz AS collector_last_heartbeat_at`;
}

// A migration can commit after the catalog probe but before the first session
// SELECT acquires its table lock. Re-probe after that read and reload once when
// needed, so a rolling code-before-migration deploy neither names missing
// columns nor silently ignores columns that became available in that race.
async function loadWithEffectiveSessionColumns(db, load) {
  let effectiveColsReady = await ensureMovementSessionEffectiveCols(db);
  let value = await load(effectiveColsReady);
  if (!effectiveColsReady && await ensureMovementSessionEffectiveCols(db)) {
    effectiveColsReady = true;
    value = await load(true);
  }
  return { effectiveColsReady, value };
}

function effectiveSessionColumnsSql(effectiveColsReady, includeBatch = true) {
  if (effectiveColsReady) {
    return includeBatch
      ? 'effective_tracking_interval_s, effective_batch_max_points'
      : 'effective_tracking_interval_s';
  }
  return includeBatch
    ? 'NULL::integer AS effective_tracking_interval_s, NULL::integer AS effective_batch_max_points'
    : 'NULL::integer AS effective_tracking_interval_s';
}

async function activeSession(db, tenantId, userId, effectiveColsReady = false) {
  return (await db.query(
    `SELECT id, request_id, started_at,
            branch_lat::double precision AS branch_lat, branch_lng::double precision AS branch_lng,
            ${effectiveSessionColumnsSql(effectiveColsReady)}
       FROM anvatrix.movement_sessions
      WHERE tenant_id=$1 AND user_id=$2 AND status='active' LIMIT 1`,
    [tenantId, userId]
  )).rows[0];
}

async function createMovementSession(db, {
  tenantId,
  requestId,
  userId,
  branchId,
  attendanceRecordId,
  branchLat,
  branchLng,
  effectiveColsReady,
  configuredInterval,
  configuredBatchMax,
}) {
  if (effectiveColsReady) {
    return (await db.query(
      `INSERT INTO anvatrix.movement_sessions
         (tenant_id, request_id, user_id, branch_id, attendance_record_id, branch_lat, branch_lng,
          effective_tracking_interval_s, effective_batch_max_points)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
       RETURNING id, request_id, started_at,
                 effective_tracking_interval_s, effective_batch_max_points`,
      [tenantId, requestId, userId, branchId, attendanceRecordId, branchLat, branchLng,
       configuredInterval, configuredBatchMax]
    )).rows[0];
  }
  return (await db.query(
    `INSERT INTO anvatrix.movement_sessions
       (tenant_id, request_id, user_id, branch_id, attendance_record_id, branch_lat, branch_lng)
     VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id, request_id, started_at`,
    [tenantId, requestId, userId, branchId, attendanceRecordId, branchLat, branchLng]
  )).rows[0];
}

// Append-only lifecycle audit. detail is JSONB (::jsonb cast on a stringified object).
async function logActivity(db, { tenantId, requestId, movementId, actorUserId, action, detail }) {
  await db.query(
    `INSERT INTO anvatrix.movement_activity_log
       (tenant_id, request_id, movement_id, actor_user_id, action, detail)
     VALUES ($1,$2,$3,$4,$5,$6::jsonb)`,
    [tenantId, requestId ?? null, movementId ?? null, actorUserId ?? null, action,
     detail ? JSON.stringify(detail) : null]
  );
}

// ── POST /v1/movement/requests/:id/start — begin the trip (only after approval + on-duty) ──────────
router.post('/requests/:id/start', writeLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = movementStartSchema.safeParse(req.body ?? {});
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    const { tenantId, userId, role, branchId, tokenVersion } = req.auth;
    if (role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_track' });
    const reliabilityReady = await ensureMovementReliabilityCols(req.db);
    if (reliabilityReady && parsed.data.device_install_id) {
      const enrolled = await movementDeviceEnrolled(
        req.db,
        { tenantId, userId, tokenVersion },
        parsed.data.device_install_id
      );
      if (enrolled == null) return res.status(503).json({ error: 'not_migrated' });
      if (!enrolled) return res.status(409).json({ error: 'movement_device_not_enrolled' });
    }

    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`movement:${tenantId}:${userId}`]);

    const mr = (await req.db.query(
      `SELECT id, requested_by_user_id, status, branch_id FROM anvatrix.movement_requests WHERE id=$1`,
      [req.params.id]
    )).rows[0];
    if (!mr) return res.status(404).json({ error: 'request_not_found' });
    if (mr.requested_by_user_id !== userId) return res.status(404).json({ error: 'request_not_found' }); // only your own
    if (mr.status !== 'approved') return res.status(409).json({ error: 'not_approved' });

    // On-duty gate: the employee punched in at the branch, then goes out. No open row → can't track.
    const att = await openAttendanceRow(req.db, tenantId, userId);
    if (!att) return res.status(409).json({ error: 'not_on_duty' });

    // DPDP consent gate (Phase 5): fail closed until the consent migration is available.
    if (!(await ensureConsentCol(req.db))) {
      return res.status(503).json({ error: 'consent_not_available' });
    }
    const c = (await req.db.query(
      'SELECT movement_tracking_consent_at FROM anvatrix.users WHERE id=$1',
      [userId]
    )).rows[0];
    if (!c || c.movement_tracking_consent_at == null) {
      return res.status(403).json({ error: 'consent_required' });
    }

    // Snapshot the effective collector contract BEFORE creating the session.
    // A resumed start returns this stored contract even if an admin changed the
    // tenant settings while the trip was active.
    const cfg = (await req.db.query(
      `SELECT COALESCE(tracking_interval_s, 5)::int AS interval_s,
              LEAST(COALESCE(batch_max_points, 100), 100)::int AS batch_max
         FROM anvatrix.movement_settings WHERE tenant_id=$1`,
      [tenantId]
    )).rows[0] || {};
    const configuredInterval = Math.max(5, Math.min(600, Number(cfg.interval_s ?? 5)));
    const configuredBatchMax = Math.max(1, Math.min(100, Number(cfg.batch_max ?? 100)));

    // Starting the same active request is idempotent so the Android collector can reconnect after an app
    // restart or a transient native failure. A different active request stays blocked.
    const loadedActive = await loadWithEffectiveSessionColumns(
      req.db,
      ready => activeSession(req.db, tenantId, userId, ready)
    );
    const { effectiveColsReady } = loadedActive;
    const existing = loadedActive.value;
    if (existing && existing.request_id !== mr.id) {
      return res.status(409).json({ error: 'already_tracking' });
    }

    // Anchor snapshot: the request's SNAPSHOT branch coords (stable distance-from-branch).
    const br = (await req.db.query(
      `SELECT latitude::double precision AS lat, longitude::double precision AS lng
         FROM anvatrix.branches WHERE id=$1`,
      [mr.branch_id]
    )).rows[0];

    let session = existing;
    let created = false;
    if (!session) {
      session = await createMovementSession(req.db, {
        tenantId,
        requestId: mr.id,
        userId,
        branchId: mr.branch_id,
        attendanceRecordId: att.id,
        branchLat: br?.lat ?? null,
        branchLng: br?.lng ?? null,
        effectiveColsReady,
        configuredInterval,
        configuredBatchMax,
      });
      session.effective_tracking_interval_s ??= configuredInterval;
      session.effective_batch_max_points ??= configuredBatchMax;
      await logActivity(req.db, { tenantId, requestId: mr.id, movementId: session.id, actorUserId: userId, action: 'started' });
      created = true;
    }
    if (created) realtime.emitAfterCommit(req, 'movement_live');

    let collector = {
      collector_state: 'collector_pending',
      collector_failure_code: null,
      collector_started_at: null,
      collector_last_heartbeat_at: null,
    };
    let persistedDeviceInstallId = null;
    if (reliabilityReady) {
      if (parsed.data.device_install_id) {
        const claimed = await req.db.query(
          `UPDATE anvatrix.movement_sessions
              SET collector_device_install_id=COALESCE(collector_device_install_id,$2),
                  updated_at=now()
            WHERE id=$1 AND status='active'
              AND (collector_device_install_id IS NULL OR collector_device_install_id=$2)
          RETURNING collector_device_install_id`,
          [session.id, parsed.data.device_install_id]
        );
        if (claimed.rowCount === 0) {
          return res.status(409).json({ error: 'collector_device_mismatch' });
        }
        persistedDeviceInstallId = claimed.rows[0].collector_device_install_id;
      }
      const reliability = (await req.db.query(
        `SELECT ${collectorSessionColumnsSql(true, 's')}, s.collector_device_install_id
           FROM anvatrix.movement_sessions s WHERE id=$1`,
        [session.id]
      )).rows[0];
      if (reliability) {
        persistedDeviceInstallId ||= reliability.collector_device_install_id || null;
        collector = {
          collector_state: reliability.collector_state,
          collector_failure_code: reliability.collector_failure_code,
          collector_started_at: reliability.collector_started_at,
          collector_last_heartbeat_at: reliability.collector_last_heartbeat_at,
        };
      }
    }
    // Bind only after the installation id is durably claimed. Before the
    // additive reliability migration, legacy clients retain the unbound token.
    const movementToken = signMovementToken(
      { id: userId, tenant_id: tenantId, branch_id: branchId, role, token_version: tokenVersion },
      session.id,
      { deviceInstallId: persistedDeviceInstallId }
    );
    return res.status(existing ? 200 : 201).json({
      session_id: session.id,
      started_at: session.started_at,
      movement_token: movementToken,
      tracking_interval_s: Number(session.effective_tracking_interval_s ?? configuredInterval),
      batch_max_points: Number(session.effective_batch_max_points ?? configuredBatchMax),
      ...collector,
      resumed: existing != null,
    });
  } catch (e) {
    if (e && e.code === '23505') return res.status(409).json({ error: 'already_tracking' }); // ux one-active race
    return next(e);
  }
});

// ── POST /v1/movement/points/batch — the collector uploads a batch (≤100, idempotent) ──────────────
// Reconcile never creates a trip. It only tells the signed-in employee whether
// the server still has an exact active session and reissues that session token.
router.post('/sessions/reconcile', writeLimiter, authRequired, tenantContext, async (req, res, next) => {
  const parsed = movementReconcileSchema.safeParse(req.body ?? {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  try {
    const { tenantId, userId, branchId, role, tokenVersion } = req.auth;
    if (role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_track' });
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`movement:${tenantId}:${userId}`]);
    const effectiveReady = await ensureMovementSessionEffectiveCols(req.db);
    const reliabilityReady = await ensureMovementReliabilityCols(req.db);
    if (parsed.data.pending_session_id) {
      if (!reliabilityReady) return res.status(503).json({ error: 'not_migrated' });
      const drain = (await req.db.query(
        `SELECT s.id, s.request_id, s.ended_at, s.end_reason,
                s.collector_device_install_id,
                s.ended_at + interval '24 hours' AS final_drain_expires_at
           FROM anvatrix.movement_sessions s
          WHERE s.id=$1 AND s.tenant_id=$2 AND s.user_id=$3
            AND s.status='completed'
            AND s.end_reason IN ('employee_completed','employee_completed_review_required')
            AND s.ended_at >= now() - interval '24 hours'`,
        [parsed.data.pending_session_id, tenantId, userId]
      )).rows[0];
      // Force-stop, consent revoke, another user/tenant, and expired windows all
      // deliberately collapse to the same non-enumerating terminal response.
      if (drain) {
        const enrolled = await movementDeviceEnrolled(
          req.db,
          { tenantId, userId, tokenVersion },
          parsed.data.device_install_id
        );
        if (enrolled == null) return res.status(503).json({ error: 'not_migrated' });
        if (!enrolled) return res.status(409).json({ error: 'movement_device_not_enrolled' });
        const claimed = await req.db.query(
          `UPDATE anvatrix.movement_sessions
              SET collector_device_install_id=COALESCE(collector_device_install_id,$2)
            WHERE id=$1
              AND (collector_device_install_id IS NULL OR collector_device_install_id=$2)
          RETURNING collector_device_install_id`,
          [drain.id, parsed.data.device_install_id]
        );
        if (claimed.rowCount === 0) {
          return res.status(409).json({ error: 'collector_device_mismatch' });
        }
        const movementToken = signMovementToken(
          { id: userId, tenant_id: tenantId, branch_id: branchId, role, token_version: tokenVersion },
          drain.id,
          { deviceInstallId: parsed.data.device_install_id }
        );
        return res.json({
          active: false,
          final_drain: true,
          drain_expired: false,
          request_id: drain.request_id,
          session_id: drain.id,
          movement_token: movementToken,
          end_reason: drain.end_reason,
          ended_at: drain.ended_at,
          final_drain_expires_at: drain.final_drain_expires_at,
          collector_state: 'stopped',
        });
      }
      return res.json({
        active: false,
        final_drain: false,
        drain_expired: true,
        session_id: parsed.data.pending_session_id,
      });
    }
    const reliabilitySql = reliabilityReady
      ? `${collectorSessionColumnsSql(true, 's')}, s.collector_device_install_id`
      : `${collectorSessionColumnsSql(false, 's')}, NULL::text AS collector_device_install_id`;
    const session = (await req.db.query(
      `SELECT s.id, s.request_id, s.started_at,
              ${effectiveSessionColumnsSql(effectiveReady)},
              ${reliabilitySql}, mr.purpose
         FROM anvatrix.movement_sessions s
         JOIN anvatrix.movement_requests mr ON mr.id=s.request_id AND mr.tenant_id=s.tenant_id
        WHERE s.tenant_id=$1 AND s.user_id=$2 AND s.status='active'
        LIMIT 1`,
      [tenantId, userId]
    )).rows[0];
    if (!session) return res.json({ active: false });
    if (reliabilityReady && parsed.data.device_install_id) {
      const enrolled = await movementDeviceEnrolled(
        req.db,
        { tenantId, userId, tokenVersion },
        parsed.data.device_install_id
      );
      if (enrolled == null) return res.status(503).json({ error: 'not_migrated' });
      if (!enrolled) return res.status(409).json({ error: 'movement_device_not_enrolled' });
      const claimed = await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET collector_device_install_id=COALESCE(collector_device_install_id,$2), updated_at=now()
          WHERE id=$1 AND status='active'
            AND (collector_device_install_id IS NULL OR collector_device_install_id=$2)
        RETURNING collector_device_install_id`,
        [session.id, parsed.data.device_install_id]
      );
      if (claimed.rowCount === 0) {
        return res.status(409).json({ error: 'collector_device_mismatch' });
      }
      session.collector_device_install_id = claimed.rows[0].collector_device_install_id;
    }
    const movementToken = signMovementToken(
      { id: userId, tenant_id: tenantId, branch_id: branchId, role, token_version: tokenVersion },
      session.id,
      { deviceInstallId: parsed.data.device_install_id || session.collector_device_install_id || null }
    );
    return res.json({
      active: true,
      request_id: session.request_id,
      session_id: session.id,
      movement_token: movementToken,
      tracking_interval_s: Number(session.effective_tracking_interval_s ?? 5),
      batch_max_points: Number(session.effective_batch_max_points ?? 100),
      purpose: session.purpose,
      collector_state: session.collector_state || 'collector_pending',
      collector_failure_code: session.collector_failure_code,
      collector_started_at: session.collector_started_at,
      collector_last_heartbeat_at: session.collector_last_heartbeat_at,
    });
  } catch (error) {
    return next(error);
  }
});

// Purpose-token heartbeat/control channel. Every directive is bound to the
// exact session id carried by the token, so stale collectors fail closed.
router.post('/sessions/:id/control', movementSyncAuth, movementUploadLimiter, tenantContext,
  async (req, res, next) => {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = movementControlSchema.safeParse(req.body ?? {});
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    try {
      const { tenantId, userId, movementSessionId, branchId, role, tokenVersion } = req.auth;
      if (!req.auth.isMovementSync || movementSessionId !== req.params.id) {
        return res.status(401).json({ error: 'session_not_active' });
      }
      if (!(await ensureMovementReliabilityCols(req.db))) {
        return res.status(503).json({ error: 'not_migrated' });
      }
      await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`movement:${tenantId}:${userId}`]);
      const session = (await req.db.query(
        `SELECT id, request_id, status, ended_at, end_reason,
                COALESCE(collector_state,'collector_pending') AS collector_state,
                collector_device_install_id
           FROM anvatrix.movement_sessions
          WHERE id=$1 AND tenant_id=$2 AND user_id=$3`,
        [req.params.id, tenantId, userId]
      )).rows[0];
      if (!session) return res.status(401).json({ error: 'session_not_active' });

      if (req.auth.deviceInstallId && parsed.data.device_install_id
          && req.auth.deviceInstallId !== parsed.data.device_install_id) {
        return res.status(403).json({ error: 'device_install_mismatch' });
      }
      const deviceInstallId = req.auth.deviceInstallId
        || parsed.data.device_install_id
        || session.collector_device_install_id;
      if (session.collector_device_install_id && deviceInstallId
          && session.collector_device_install_id !== deviceInstallId) {
        return res.status(409).json({ error: 'collector_device_mismatch' });
      }
      if (session.status === 'active') {
        const runningStatuses = new Set(['healthy', 'idle', 'running']);
        const collectorState = runningStatuses.has(parsed.data.status_code) ? 'running' : 'degraded';
        const collector = (await req.db.query(
          `UPDATE anvatrix.movement_sessions
              SET collector_state=$2,
                  collector_started_at=COALESCE(collector_started_at,now()),
                  collector_last_heartbeat_at=now(),
                  collector_failure_code=CASE WHEN $2='degraded' THEN $3 ELSE NULL END,
                  collector_device_install_id=COALESCE($4,collector_device_install_id),
                  updated_at=now()
            WHERE id=$1 AND status='active'
          RETURNING collector_state, collector_failure_code,
                    collector_started_at, collector_last_heartbeat_at`,
          [session.id, collectorState,
            collectorState === 'degraded' ? parsed.data.status_code : null,
            deviceInstallId || null]
        )).rows[0];
        if (deviceInstallId && await mobileTableReady(req.db, 'mobile_pipeline_health')) {
          const successAt = collectorState === 'running' ? new Date().toISOString() : null;
          await upsertPipelineHealth(req.db, {
            tenantId, userId, deviceInstallId,
            pipeline: 'movement_collection',
            statusCode: parsed.data.status_code,
            lastAttemptAt: new Date().toISOString(),
            lastSuccessAt: successAt,
            permissionState: parsed.data.permission_state || null,
            batteryRestricted: parsed.data.battery_restricted,
            providerState: parsed.data.provider_state || null,
            workerStopReason: parsed.data.worker_stop_reason ?? null,
            appVersion: parsed.data.app_version || null,
            apiVersion: parsed.data.api_version || null,
            bootGeneration: parsed.data.boot_generation ?? null,
          });
          // Control is the collector heartbeat. It owns collection health only.
          // Upload health is written by /points/batch (or the dedicated mobile
          // health endpoint), so a healthy GPS provider cannot erase a stalled
          // network queue's degraded status/attempt/success/backlog evidence.
        }
        const movementToken = signMovementToken(
          { id: userId, tenant_id: tenantId, branch_id: branchId, role, token_version: tokenVersion },
          session.id,
          { deviceInstallId: deviceInstallId || null }
        );
        return res.json({
          control: 'continue',
          session_id: session.id,
          collector_state: collector.collector_state,
          collector_failure_code: collector.collector_failure_code,
          collector_started_at: collector.collector_started_at,
          collector_last_heartbeat_at: collector.collector_last_heartbeat_at,
          movement_token: movementToken,
        });
      }

      const collector = (await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET collector_state='stopped', collector_last_heartbeat_at=now(), updated_at=now()
          WHERE id=$1
        RETURNING collector_failure_code, collector_started_at, collector_last_heartbeat_at`,
        [session.id]
      )).rows[0];
      const employeeDrain = session.status === 'completed'
        && ['employee_completed', 'employee_completed_review_required'].includes(session.end_reason)
        && session.ended_at
        && new Date(session.ended_at).getTime() >= Date.now() - 24 * 60 * 60 * 1000;
      return res.json({
        control: employeeDrain ? 'stop_after_drain' : 'stop_now',
        session_id: session.id,
        collector_state: 'stopped',
        collector_failure_code: collector?.collector_failure_code ?? null,
        collector_started_at: collector?.collector_started_at ?? null,
        collector_last_heartbeat_at: collector?.collector_last_heartbeat_at ?? null,
      });
    } catch (error) {
      return next(error);
    }
  });

// A native start failure may terminate only a pristine pending collector: no
// control heartbeat and no GPS point has ever been accepted.
router.post('/sessions/:id/start-failed', writeLimiter, authRequired, tenantContext,
  async (req, res, next) => {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = movementStartFailedSchema.safeParse(req.body ?? {});
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    try {
      const { tenantId, userId } = req.auth;
      if (!(await ensureMovementReliabilityCols(req.db))) {
        return res.status(503).json({ error: 'not_migrated' });
      }
      await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`movement:${tenantId}:${userId}`]);
      const upd = await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET status='force_stopped', ended_at=now(), end_reason='collector_start_failed',
                collector_state='failed', collector_failure_code=$4, updated_at=now()
          WHERE id=$1 AND tenant_id=$2 AND user_id=$3 AND status='active'
            AND point_count=0 AND last_point_at IS NULL
            AND collector_started_at IS NULL AND collector_last_heartbeat_at IS NULL
        RETURNING id, request_id`,
        [req.params.id, tenantId, userId, parsed.data.code]
      );
      if (upd.rowCount === 0) {
        const exists = (await req.db.query(
          `SELECT id, request_id, status, end_reason, collector_state,
                  collector_failure_code, collector_started_at,
                  collector_last_heartbeat_at
             FROM anvatrix.movement_sessions
            WHERE id=$1 AND tenant_id=$2 AND user_id=$3`,
          [req.params.id, tenantId, userId]
        )).rows[0];
        if (!exists) return res.status(404).json({ error: 'session_not_found' });
        // The first guarded update may have committed while its response was
        // lost. Replaying the same endpoint is a success for the exact persisted
        // collector-start failure, never a misleading "already started" error.
        if (exists.status === 'force_stopped'
            && exists.end_reason === 'collector_start_failed'
            && exists.collector_state === 'failed') {
          return res.json({
            session_id: exists.id,
            status: exists.status,
            collector_state: exists.collector_state,
            collector_failure_code: exists.collector_failure_code,
            collector_started_at: exists.collector_started_at,
            collector_last_heartbeat_at: exists.collector_last_heartbeat_at,
            code: exists.collector_failure_code,
            replayed: true,
          });
        }
        return res.status(409).json({ error: 'collector_already_started' });
      }
      await logActivity(req.db, {
        tenantId,
        requestId: upd.rows[0].request_id,
        movementId: upd.rows[0].id,
        actorUserId: userId,
        action: 'collector_start_failed',
        detail: { code: parsed.data.code },
      });
      realtime.emitAfterCommit(req, 'movement_live');
      return res.json({
        session_id: upd.rows[0].id,
        status: 'force_stopped',
        collector_state: 'failed',
        collector_failure_code: parsed.data.code,
        collector_started_at: null,
        collector_last_heartbeat_at: null,
        code: parsed.data.code,
      });
    } catch (error) {
      return next(error);
    }
  });

router.post('/points/batch', movementSyncAuth, movementUploadLimiter, tenantContext, idempotency, async (req, res, next) => {
  try {
    const parsed = batchSchema.safeParse(req.body);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    const { tenantId, userId } = req.auth;
    const isMv = req.auth.isMovementSync === true;

    // Serialize start/stop/consent and point ingestion for this employee. This
    // prevents two simultaneous batches from reading the same previous point
    // and both rolling up a segment from it.
    await req.db.query(
      'SELECT pg_advisory_xact_lock(hashtext($1))',
      [`movement:${tenantId}:${userId}`]
    );

    const loadedActive = await loadWithEffectiveSessionColumns(
      req.db,
      ready => activeSession(req.db, tenantId, userId, ready)
    );
    const { effectiveColsReady } = loadedActive;
    let session = loadedActive.value;
    let finalDrain = false;
    // Completing from the employee phone stops the collector immediately after
    // the server mutation. Permit that SAME session-scoped token to drain only
    // fixes recorded before completion, for a bounded 24-hour WorkManager retry
    // window. Force-stop, consent revoke, and every other end reason remain
    // hard-revoked.
    if (!session && isMv && req.auth.movementSessionId) {
      session = (await req.db.query(
        `SELECT id, request_id, started_at, ended_at,
                 branch_lat::double precision AS branch_lat,
                 branch_lng::double precision AS branch_lng,
                 ${effectiveSessionColumnsSql(effectiveColsReady)}
           FROM anvatrix.movement_sessions
          WHERE id=$1 AND tenant_id=$2 AND user_id=$3 AND status='completed'
            AND end_reason IN ('employee_completed','employee_completed_review_required')
            AND ended_at >= now() - interval '24 hours'`,
        [req.auth.movementSessionId, tenantId, userId]
      )).rows[0] || null;
      finalDrain = session != null;
    }
    // No active session normally revokes a movement token (401). The only
    // exception is the matching employee-completion final-drain window above.
    // A foreground access-token upload remains simply off-duty (409).
    if (!session) return res.status(isMv ? 401 : 409).json({ error: isMv ? 'session_not_active' : 'no_active_session' });
    // A movement token must match the session it was minted for (post-complete/force-stop revocation).
    if (isMv && req.auth.movementSessionId && req.auth.movementSessionId !== session.id) {
      return res.status(401).json({ error: 'session_not_active' });
    }
    if (isMv && req.auth.deviceInstallId) {
      if (!(await ensureMovementReliabilityCols(req.db))) {
        return res.status(503).json({ error: 'not_migrated' });
      }
      // Bind a rolling-upgrade NULL session to the first enrolled installation
      // that reaches it, then reject every other phone. Without this guard a
      // second credential owned by the same user could upload points into the
      // first phone's exact session even though control/reconcile reject it.
      const deviceClaim = await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET collector_device_install_id=COALESCE(collector_device_install_id,$4)
          WHERE id=$1 AND tenant_id=$2 AND user_id=$3
            AND (collector_device_install_id IS NULL OR collector_device_install_id=$4)
        RETURNING collector_device_install_id`,
        [session.id, tenantId, userId, req.auth.deviceInstallId]
      );
      if (deviceClaim.rowCount === 0) {
        return res.status(403).json({ error: 'device_install_mismatch' });
      }
    }
    const effectiveBatchMax = Math.max(
      1,
      Math.min(100, Number(session.effective_batch_max_points ?? 100))
    );
    let intervalValue = session.effective_tracking_interval_s;
    if (intervalValue == null) {
      const fallbackPolicy = (await req.db.query(
        `SELECT tracking_interval_s FROM anvatrix.movement_settings WHERE tenant_id=$1`,
        [tenantId]
      )).rows[0];
      intervalValue = fallbackPolicy?.tracking_interval_s;
    }
    const expectedIntervalS = normalizeExpectedInterval(intervalValue ?? 5);
    if (parsed.data.points.length > effectiveBatchMax) {
      return res.status(400).json({ error: 'batch_too_large', limit: effectiveBatchMax });
    }

    const ingestNowMs = Date.now();
    const bounded = boundPointTimes({
      points: parsed.data.points,
      startedAt: session.started_at,
      endedAt: session.ended_at,
      finalDrain,
      nowMs: ingestNowMs,
    });
    const points = bounded.eligible;
    const rejectedCount = bounded.rejectedBeforeStart
      + bounded.rejectedInFuture
      + bounded.rejectedAfterEnd;
    if (points.length === 0) {
      return res.json({
        accepted: 0,
        duplicates: 0,
        rejected: rejectedCount,
        rejected_before_start: bounded.rejectedBeforeStart,
        rejected_in_future: bounded.rejectedInFuture,
        rejected_after_end: bounded.rejectedAfterEnd,
        session_id: session.id,
        final_drain: finalDrain,
      });
    }
    // A successful, non-empty exact-session batch is also a native collector acknowledgement.
    // Keep collector_pending on malformed/oversized/all-rejected attempts so the UI cannot claim Live.
    if (!finalDrain && await ensureMovementReliabilityCols(req.db)) {
      await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET collector_state='running',
                collector_started_at=COALESCE(collector_started_at,now()),
                collector_last_heartbeat_at=now(), collector_failure_code=NULL,
                collector_device_install_id=COALESCE($2,collector_device_install_id),
                updated_at=now()
          WHERE id=$1 AND status='active'`,
        [session.id, req.auth.deviceInstallId || null]
      );
    }
    if (req.auth.deviceInstallId && await mobileTableReady(req.db, 'mobile_pipeline_health')) {
      await upsertPipelineHealth(req.db, {
        tenantId,
        userId,
        deviceInstallId: req.auth.deviceInstallId,
        pipeline: 'movement_upload',
        statusCode: 'healthy',
        lastAttemptAt: new Date().toISOString(),
        lastSuccessAt: new Date().toISOString(),
      });
    }
    let prev = (await req.db.query(
      `SELECT lat::double precision AS lat, lng::double precision AS lng, recorded_at,
              gps_accuracy_m, speed_kmh::double precision AS speed_kmh, is_mock
         FROM anvatrix.movement_points WHERE movement_id=$1 ORDER BY recorded_at DESC LIMIT 1`,
      [session.id]
    )).rows[0] || null;

    const { branch_lat: bLat, branch_lng: bLng } = session;
    let inserted = 0;
    let cumDist = 0;
    let maxFromBranch = null;
    let latestInsertedAt = null;

    for (const p of points) {
      const recordedAtMs = new Date(p.recorded_at).getTime();
      const leg = buildMovementLeg(prev, p, { expectedIntervalS });
      const distFromBranch = (bLat != null && bLng != null) ? haversineMeters(p.lat, p.lng, bLat, bLng) : NaN;

      // eslint-disable-next-line no-await-in-loop
      const ins = await req.db.query(
        `INSERT INTO anvatrix.movement_points
           (tenant_id, movement_id, user_id, device_point_id, recorded_at, lat, lng,
            gps_accuracy_m, speed_kmh, is_mock, distance_from_branch_m, segment_distance_m)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12)
         ON CONFLICT (movement_id, device_point_id) DO NOTHING
         RETURNING id`,
        [tenantId, session.id, userId, p.device_point_id, p.recorded_at, p.lat, p.lng,
         p.accuracy_m != null ? Math.min(Math.round(p.accuracy_m), 32767) : null,
         leg.speedKmh, p.is_mock === true,
         Number.isFinite(distFromBranch) ? Math.round(distFromBranch) : null,
         leg.segmentMeters == null ? null : Math.round(leg.segmentMeters)]
      );
      if (ins.rowCount > 0) {
        inserted += 1;
        if (leg.segmentMeters != null) cumDist += Math.round(leg.segmentMeters);
        if (Number.isFinite(distFromBranch)) {
          const d = Math.round(distFromBranch);
          if (maxFromBranch == null || d > maxFromBranch) maxFromBranch = d;
        }
        if (latestInsertedAt == null
            || recordedAtMs > new Date(latestInsertedAt).getTime()) {
          latestInsertedAt = p.recorded_at;
        }
        // A delayed/offline point remains in the audit trail, but it must not
        // become the previous point for newer samples or add a synthetic leg.
        if (leg.advancesRouteTip) {
          prev = {
            lat: p.lat,
            lng: p.lng,
            recorded_at: p.recorded_at,
            gps_accuracy_m: p.accuracy_m,
            speed_kmh: leg.speedKmh,
            is_mock: p.is_mock === true,
          };
        }
      }
    }

    // Roll up ONLY the newly-inserted points (a full replay is a no-op → inserted=0 → no drift).
    if (inserted > 0) {
      const latestFreshnessAt = new Date(Math.min(
        new Date(latestInsertedAt).getTime(),
        ingestNowMs
      )).toISOString();
      await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET point_count = point_count + $2,
                distance_m = distance_m + $3,
                max_distance_from_branch_m = GREATEST(COALESCE(max_distance_from_branch_m, 0), COALESCE($4, 0)),
                last_point_at = GREATEST(COALESCE(last_point_at, 'epoch'::timestamptz), $5::timestamptz),
                updated_at = now()
          WHERE id = $1 AND status = 'active'`,
        // AND status='active': the watcher force-completes WITHOUT taking the
        // ingest advisory lock, so a batch that loaded an active session can race
        // the flip. Guard the rollup so a completed session's counters never drift
        // post-end (the trail re-derives factual distance from points regardless).
        [session.id, inserted, cumDist, maxFromBranch, latestFreshnessAt]
      );
      if (finalDrain) {
        const cacheCols = await ensureRouteCols(req.db);
        const resets = [];
        if (cacheCols.routePoints) resets.push('route_points=NULL');
        if (cacheCols.routeSegments) resets.push('route_segments=NULL');
        if (cacheCols.routeComputedAt) resets.push('route_computed_at=NULL');
        if (cacheCols.routeSourceMaxPointId) resets.push('route_source_max_point_id=NULL');
        if (resets.length > 0) {
          await req.db.query(
            `UPDATE anvatrix.movement_sessions SET ${resets.join(', ')} WHERE id=$1`,
            [session.id]
          );
        }
      }
      realtime.emitAfterCommit(req, 'movement_points');
    }
    return res.json({
      accepted: inserted,
      duplicates: points.length - inserted,
      rejected: rejectedCount,
      rejected_before_start: bounded.rejectedBeforeStart,
      rejected_in_future: bounded.rejectedInFuture,
      rejected_after_end: bounded.rejectedAfterEnd,
      session_id: session.id,
      final_drain: finalDrain,
    });
  } catch (e) { return next(e); }
});

// ── POST /v1/movement/requests/:id/completion — employee ends their OWN active trip ────────────────
router.post('/requests/:id/completion', writeLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const parsed = noteBodySchema.safeParse(req.body ?? {});
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
    const { tenantId, userId } = req.auth;
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`movement:${tenantId}:${userId}`]);
    const completionPolicy = (await req.db.query(
      `SELECT COALESCE(require_completion_approval, false) AS review_required
         FROM anvatrix.movement_settings WHERE tenant_id=$1`,
      [tenantId]
    )).rows[0];
    const reviewRequired = completionPolicy?.review_required === true;
    const endReason = reviewRequired
      ? 'employee_completed_review_required'
      : 'employee_completed';
    const upd = await req.db.query(
      `UPDATE anvatrix.movement_sessions
          SET status='completed', ended_at=now(), end_reason=$4,
              completion_note=$3, updated_at=now()
        WHERE request_id=$1 AND user_id=$2 AND status='active' RETURNING id`,
      [req.params.id, userId, parsed.data.note ?? null, endReason]
    );
    if (upd.rowCount === 0) {
      // A stop queued while offline may be retried after another request path
      // (or an earlier attempt whose response was lost) already ended the trip.
      // Return the same user's persisted terminal result without duplicating the
      // activity log. Requests that never had this user's session remain a 409.
      const terminal = (await req.db.query(
        `SELECT id, status, end_reason
           FROM anvatrix.movement_sessions
          WHERE tenant_id=$1 AND request_id=$2 AND user_id=$3
            AND status IN ('completed','force_stopped','auto_completed')
          ORDER BY started_at DESC, id DESC
          LIMIT 1`,
        [tenantId, req.params.id, userId]
      )).rows[0];
      if (!terminal) return res.status(409).json({ error: 'no_active_session' });
      return res.json({
        id: terminal.id,
        status: terminal.status,
        review_required: terminal.end_reason === 'employee_completed_review_required',
        already_ended: true,
      });
    }
    if (await ensureMovementReliabilityCols(req.db)) {
      await req.db.query(
        `UPDATE anvatrix.movement_sessions SET collector_state='stopped', updated_at=now()
          WHERE id=$1`,
        [upd.rows[0].id]
      );
    }
    await logActivity(req.db, {
      tenantId,
      requestId: req.params.id,
      movementId: upd.rows[0].id,
      actorUserId: userId,
      action: 'completed',
      detail: { review_required: reviewRequired },
    });
    realtime.emitAfterCommit(req, 'movement_live');
    return res.json({ id: upd.rows[0].id, status: 'completed', review_required: reviewRequired });
  } catch (e) { return next(e); }
});

// ── POST /v1/movement/requests/:id/force-stop — admin/SA/own-branch manager emergency stop ─────────
router.post('/requests/:id/force-stop', writeLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
      const { tenantId, userId, role, branchId } = req.auth;
      const s = (await req.db.query(
        `SELECT id, branch_id FROM anvatrix.movement_sessions WHERE request_id=$1 AND status='active'`,
        [req.params.id]
      )).rows[0];
      if (!s) return res.status(409).json({ error: 'no_active_session' });
      let ok = role === 'super_admin' || role === 'admin';
      if (!ok && role === 'manager') ok = branchId != null && s.branch_id === branchId;
      if (!ok) return res.status(404).json({ error: 'request_not_found' });
      const upd = await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET status='force_stopped', ended_at=now(), end_reason='manager_force_stop', updated_at=now()
          WHERE id=$1 AND status='active' RETURNING id`,
        [s.id]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'no_active_session' });
      if (await ensureMovementReliabilityCols(req.db)) {
        await req.db.query(
          `UPDATE anvatrix.movement_sessions SET collector_state='stopped', updated_at=now()
            WHERE id=$1`,
          [s.id]
        );
      }
      await logActivity(req.db, { tenantId, requestId: req.params.id, movementId: s.id, actorUserId: userId, action: 'force_stopped' });
      realtime.emitAfterCommit(req, 'movement_live');
      return res.json({ id: s.id, status: 'force_stopped' });
    } catch (e) { return next(e); }
  });

// ── POST /v1/movement/requests/:id/complete-review — manager reviews a trip (flag/note, NOT a gate) ─
router.post('/requests/:id/complete-review', writeLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
      const parsed = noteBodySchema.safeParse(req.body ?? {});
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
      const { tenantId, userId, role, branchId } = req.auth;
      const s = (await req.db.query(
        `SELECT id, user_id, branch_id, status, ended_at, reviewed_at FROM anvatrix.movement_sessions
          WHERE request_id=$1 ORDER BY started_at DESC LIMIT 1`,
        [req.params.id]
      )).rows[0];
      if (!s) return res.status(404).json({ error: 'session_not_found' });
      if (s.user_id === userId) return res.status(403).json({ error: 'cannot_review_own' });
      if (s.status === 'active' || s.ended_at == null) {
        return res.status(409).json({ error: 'trip_not_ended' });
      }
      if (s.reviewed_at != null) return res.status(409).json({ error: 'already_reviewed' });
      let ok = role === 'super_admin' || role === 'admin';
      if (!ok && role === 'manager') ok = branchId != null && s.branch_id === branchId;
      if (!ok) return res.status(404).json({ error: 'session_not_found' });
      const upd = await req.db.query(
        `UPDATE anvatrix.movement_sessions
            SET reviewed_by_user_id=$2, reviewed_at=now(), review_note=$3, updated_at=now()
          WHERE id=$1 AND status <> 'active' AND ended_at IS NOT NULL AND reviewed_at IS NULL
          RETURNING id`,
        [s.id, userId, parsed.data.note ?? null]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
      await logActivity(req.db, { tenantId, requestId: req.params.id, movementId: s.id, actorUserId: userId, action: 'reviewed' });
      return res.json({ id: upd.rows[0].id, reviewed: true });
    } catch (e) { return next(e); }
  });

// Cached probe: do the road-snap cache columns exist yet? The Roads-snap feature adds
// movement_sessions.route_points/route_computed_at via migrate-movement-route.sql (owner-run). The code
// deploys BEFORE that migration, so /trail must keep working without the columns (raw trail) — mirrors
// the consent-column probe. Re-checks while absent; latches true once present.
let routeColsReady = null;
async function ensureRouteCols(db) {
  if (routeColsReady?.complete === true) return routeColsReady;
  try {
    const r = await db.query(
      `SELECT column_name FROM information_schema.columns
        WHERE table_schema='anvatrix' AND table_name='movement_sessions'
          AND column_name IN ('route_points','route_segments','route_computed_at','route_source_max_point_id')`
    );
    const names = new Set(r.rows.map((row) => row.column_name));
    routeColsReady = {
      routePoints: names.has('route_points'),
      routeSegments: names.has('route_segments'),
      routeComputedAt: names.has('route_computed_at'),
      routeSourceMaxPointId: names.has('route_source_max_point_id'),
    };
    routeColsReady.complete = routeColsReady.routePoints
      && routeColsReady.routeSegments
      && routeColsReady.routeComputedAt
      && routeColsReady.routeSourceMaxPointId;
  } catch {
    routeColsReady = {
      routePoints: false,
      routeSegments: false,
      routeComputedAt: false,
      routeSourceMaxPointId: false,
      complete: false,
    };
  }
  return routeColsReady;
}

function canViewMovementRequest(auth, movementRequest) {
  const { userId, role, branchId } = auth;
  let allowed = role === 'super_admin' || role === 'admin';
  if (!allowed && role === 'manager') {
    allowed = branchId != null && movementRequest.branch_id === branchId;
  }
  if (!allowed && role === 'manager') {
    allowed = movementRequest.requested_by_user_id === userId
      || movementRequest.reporting_to_user_id === userId
      || (movementRequest.reporting_to_user_id == null
        && movementRequest.manager_user_id === userId);
  }
  if (!allowed) allowed = movementRequest.requested_by_user_id === userId;
  return allowed;
}

// One visibility source for the full trail and the live cursor route. RLS is the
// tenant boundary; the explicit tenant predicates keep joins/indexes honest and
// the role check deliberately returns 404 to prevent request-id probing.
async function loadVisibleMovementRequest(req, requestId) {
  const row = (await req.db.query(
    `SELECT mr.id, mr.requested_by_user_id, mr.branch_id,
            u.reporting_to_user_id, b.manager_user_id,
            COALESCE(cfg.tracking_interval_s, 5)::int AS expected_interval_s,
            COALESCE(cfg.stop_threshold_m, 5)::int AS stop_threshold_m,
            COALESCE(cfg.long_halt_minutes, 15)::int AS long_halt_minutes
       FROM anvatrix.movement_requests mr
       JOIN anvatrix.users u
         ON u.id = mr.requested_by_user_id AND u.tenant_id = mr.tenant_id
       LEFT JOIN anvatrix.branches b
         ON b.id = mr.branch_id AND b.tenant_id = mr.tenant_id
       LEFT JOIN anvatrix.movement_settings cfg ON cfg.tenant_id = mr.tenant_id
      WHERE mr.id=$1 AND mr.tenant_id=$2`,
    [requestId, req.auth.tenantId]
  )).rows[0];
  if (!row || !canViewMovementRequest(req.auth, row)) return null;
  return row;
}

async function logInitialLiveRouteAccess(req, movementRequest, sessionId) {
  if (!sessionId || movementRequest.requested_by_user_id === req.auth.userId) return;
  try {
    await req.db.query('SAVEPOINT mv_live_route');
    await req.db.query(
      `INSERT INTO anvatrix.movement_access_log
         (tenant_id, accessed_by_user_id, action, movement_id, target_user_id, ip_address, user_agent)
       VALUES ($1,$2,'view_live_route',$3,$4,$5,$6)`,
      [req.auth.tenantId, req.auth.userId, sessionId,
       movementRequest.requested_by_user_id, req.ip ?? null, req.get('user-agent') ?? null]
    );
    await req.db.query('RELEASE SAVEPOINT mv_live_route');
  } catch (e) {
    await req.db.query('ROLLBACK TO SAVEPOINT mv_live_route').catch(() => {});
    logger.warn({ err: e.message }, '[movement live-route access-log] soft-failed — read preserved');
  }
}

// ── GET /v1/movement/requests/:id/points — durable live-polyline cursor ───────
router.get('/requests/:id/points', authRequired, movementLiveReadLimiter, tenantContext,
  async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) {
        return res.status(400).json({ error: 'invalid_id' });
      }
      const parsed = movementPointsQuerySchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });

      const movementRequest = await loadVisibleMovementRequest(req, req.params.id);
      if (!movementRequest) return res.status(404).json({ error: 'request_not_found' });
      const reliabilityReady = await ensureMovementReliabilityCols(req.db);

      const loadLatestSession = async effectiveColsReady => (await req.db.query(
        `SELECT id, status, started_at, ended_at, point_count::int AS total_raw_count,
                 ${effectiveSessionColumnsSql(effectiveColsReady, false)},
                 ${collectorSessionColumnsSql(reliabilityReady, 's')}
           FROM anvatrix.movement_sessions s
          WHERE s.tenant_id=$1 AND s.request_id=$2
          ORDER BY s.started_at DESC LIMIT 1`,
        [req.auth.tenantId, req.params.id]
      )).rows[0] || null;
      const session = (await loadWithEffectiveSessionColumns(req.db, loadLatestSession)).value;
      const serverTime = new Date();
      const expectedIntervalS = normalizeExpectedInterval(
        session?.effective_tracking_interval_s ?? movementRequest.expected_interval_s
      );
      const base = {
        request_id: req.params.id,
        session_id: session?.id ?? null,
        status: session?.status ?? null,
        started_at: session?.started_at ?? null,
        ended_at: session?.ended_at ?? null,
        collector_state: session?.collector_state ?? null,
        collector_failure_code: session?.collector_failure_code ?? null,
        collector_started_at: session?.collector_started_at ?? null,
        collector_last_heartbeat_at: session?.collector_last_heartbeat_at ?? null,
        server_time: serverTime.toISOString(),
        duration_s: session == null
          ? 0
          : nonNegativeDurationSeconds(session.started_at, session.ended_at ?? serverTime),
        expected_interval_s: expectedIntervalS,
        continuity_threshold_s: routeGapThresholdSeconds(expectedIntervalS),
      };
      if (!session) {
        return res.json({
          ...base,
          points: [],
          next_after_id: '0',
          has_more: false,
          history_truncated: false,
          raw_point_count: 0,
          route_distance_m: 0,
          coverage: {
            gap_count: 0,
            gaps: [],
            route_break_count: 0,
            gps_covered_duration_s: 0,
            coverage_percent: null,
            integrity: {
              mock_point_count: 0,
              low_accuracy_point_count: 0,
              impossible_jump_count: 0,
              mock_signal_is_device_reported: true,
              reason_counts: {},
            },
          },
        });
      }

      const afterId = parsed.data.after_id;
      if (afterId == null) {
        // Only the initial route-open is an audit event. Five-second cursor
        // continuations repeat full authorization but do not explode the ledger.
        await logInitialLiveRouteAccess(req, movementRequest, session.id);

        // Read the upper fence first, then constrain the snapshot to it. A point
        // committed after this fence is guaranteed to have a larger id and is
        // caught by the first incremental request; no insert can fall through a gap.
        const meta = (await req.db.query(
          `SELECT s.point_count::int AS total_raw_count,
                  COALESCE((
                    SELECT max(p.id)::text
                      FROM anvatrix.movement_points p
                     WHERE p.movement_id=s.id
                  ), '0') AS max_id
             FROM anvatrix.movement_sessions s
            WHERE s.id=$1`,
          [session.id]
        )).rows[0];
        const maxId = String(meta.max_id ?? '0');
        let rawPoints = [];
        if (maxId !== '0') {
          rawPoints = (await req.db.query(
            `SELECT raw_id::text AS id, device_point_id::text AS device_point_id,
                    lat::double precision AS lat, lng::double precision AS lng,
                    recorded_at, received_at, gps_accuracy_m,
                    speed_kmh::double precision AS speed_kmh, distance_from_branch_m,
                    segment_distance_m, is_mock
               FROM (
                  SELECT id AS raw_id, device_point_id, lat, lng, recorded_at,
                         created_at AS received_at, gps_accuracy_m, speed_kmh,
                         distance_from_branch_m, segment_distance_m, is_mock
                   FROM anvatrix.movement_points
                  WHERE movement_id=$1 AND id <= $2::bigint
                  ORDER BY id DESC
                  LIMIT ${LIVE_SNAPSHOT_RAW_LIMIT}
               ) recent
              ORDER BY recorded_at ASC, raw_id ASC`,
            [session.id, maxId]
          )).rows;
        }
        const analyzed = analyzeMovementRoute(rawPoints, {
          expectedIntervalS,
          startedAt: session.started_at,
          endedAt: session.ended_at,
          now: serverTime,
        });
        const points = simplifyAnalyzedMovementPoints(analyzed, LIVE_SNAPSHOT_POINT_LIMIT);
        return res.json({
          ...base,
          points,
          next_after_id: maxId,
          has_more: false,
          history_truncated: Number(meta.total_raw_count || 0) > points.length,
          raw_point_count: Number(meta.total_raw_count || 0),
          route_distance_m: analyzed.routeDistanceM,
          coverage: {
            gap_count: analyzed.gaps.length,
            gaps: analyzed.gaps,
            route_break_count: analyzed.routeBreaks.length,
            gps_covered_duration_s: analyzed.gpsCoveredDurationS,
            coverage_percent: analyzed.coveragePercent,
            integrity: analyzed.integrity,
          },
        });
      }

      const rows = (await req.db.query(
        `SELECT p.id::text AS id, p.device_point_id::text AS device_point_id,
                p.lat::double precision AS lat, p.lng::double precision AS lng,
                p.recorded_at, p.created_at AS received_at, p.gps_accuracy_m,
                p.speed_kmh::double precision AS speed_kmh, p.distance_from_branch_m,
                p.segment_distance_m, p.is_mock,
                CASE WHEN previous.id IS NULL THEN NULL ELSE jsonb_build_object(
                  'id', previous.id::text,
                  'lat', previous.lat::double precision,
                  'lng', previous.lng::double precision,
                  'recorded_at', previous.recorded_at,
                  'gps_accuracy_m', previous.gps_accuracy_m,
                  'speed_kmh', previous.speed_kmh::double precision,
                  'is_mock', previous.is_mock
                ) END AS previous_point
           FROM anvatrix.movement_points p
           LEFT JOIN LATERAL (
             SELECT q.id, q.lat, q.lng, q.recorded_at, q.gps_accuracy_m, q.speed_kmh, q.is_mock
               FROM anvatrix.movement_points q
              WHERE q.movement_id=p.movement_id
                AND (q.recorded_at, q.id) < (p.recorded_at, p.id)
              ORDER BY q.recorded_at DESC, q.id DESC LIMIT 1
           ) previous ON true
          WHERE p.movement_id=$1 AND p.id > $2::bigint
          ORDER BY p.id ASC
          LIMIT $3`,
        [session.id, afterId, parsed.data.limit + 1]
      )).rows;
      const hasMore = rows.length > parsed.data.limit;
      const pageRows = hasMore ? rows.slice(0, parsed.data.limit) : rows;
      const points = pageRows.map((row) => {
        const current = { ...row };
        const previous = current.previous_point;
        delete current.previous_point;
        if (previous == null) {
          return analyzeMovementRoute([current], { expectedIntervalS }).points[0];
        }
        const annotated = analyzeMovementRoute([previous, current], { expectedIntervalS }).points;
        return annotated.find((point) => String(point.id) === String(current.id)) || current;
      });
      return res.json({
        ...base,
        points,
        next_after_id: points.length > 0 ? String(points[points.length - 1].id) : afterId,
        has_more: hasMore,
        history_truncated: false,
        raw_point_count: Number(session.total_raw_count || 0),
      });
    } catch (e) { return next(e); }
  });

// ── GET /v1/movement/requests/:id/trail — the session + breadcrumb points (branch-scoped, audited) ─
router.get('/requests/:id/trail', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const { tenantId, userId } = req.auth;
    const mr = await loadVisibleMovementRequest(req, req.params.id);
    if (!mr) return res.status(404).json({ error: 'request_not_found' });

    // Include the cached road-snapped path only once its column exists (pre-migration → raw trail).
    const routeCols = await ensureRouteCols(req.db);
    const reliabilityReady = await ensureMovementReliabilityCols(req.db);
    const routeProjection = [
      routeCols.routePoints ? 'route_points' : null,
      routeCols.routeSegments ? 'route_segments' : null,
      routeCols.routeComputedAt ? 'route_computed_at' : null,
      routeCols.routeSourceMaxPointId
        ? 'route_source_max_point_id::text AS route_source_max_point_id' : null,
    ].filter(Boolean).join(', ');
    const loadSession = async effectiveColsReady => (await req.db.query(
      `SELECT id, status, branch_lat::double precision AS branch_lat, branch_lng::double precision AS branch_lng,
              started_at, ended_at, end_reason, completion_note, review_note, reviewed_at,
              point_count, distance_m, max_distance_from_branch_m, last_point_at,
              ${effectiveSessionColumnsSql(effectiveColsReady, false)},
              ${collectorSessionColumnsSql(reliabilityReady, 's')}
              ${routeProjection ? `, ${routeProjection}` : ''}
         FROM anvatrix.movement_sessions s WHERE request_id=$1 ORDER BY started_at DESC LIMIT 1`,
      [req.params.id]
    )).rows[0] || null;
    const session = (await loadWithEffectiveSessionColumns(req.db, loadSession)).value;

    const serverTime = new Date();
    const expectedIntervalS = normalizeExpectedInterval(
      session?.effective_tracking_interval_s ?? mr.expected_interval_s
    );
    let points = [];
    let routeSegments = [];
    let routePoints = null;
    let activity = [];
    let coverage = {
      gap_count: 0,
      gaps: [],
      route_break_count: 0,
      route_breaks: [],
      gps_covered_duration_s: 0,
      coverage_percent: null,
      integrity: {
        mock_point_count: 0,
        low_accuracy_point_count: 0,
        impossible_jump_count: 0,
        mock_signal_is_device_reported: true,
        reason_counts: {},
      },
    };
    let historyTruncated = false;
    if (session) {
      const rawPoints = (await req.db.query(
        `SELECT * FROM (
           SELECT id::text AS id, device_point_id::text AS device_point_id,
                  lat::double precision AS lat, lng::double precision AS lng, recorded_at,
                  created_at AS received_at, distance_from_branch_m,
                  speed_kmh::double precision AS speed_kmh, gps_accuracy_m,
                  segment_distance_m, is_mock
              FROM anvatrix.movement_points WHERE movement_id=$1
             ORDER BY id DESC LIMIT ${LIVE_SNAPSHOT_RAW_LIMIT}
         ) recent_points ORDER BY recorded_at ASC, id::bigint ASC`,
        [session.id]
      )).rows;
      const routeMeta = (await req.db.query(
        `SELECT count(*)::int AS raw_count, COALESCE(max(id)::text, '0') AS max_id
           FROM anvatrix.movement_points WHERE movement_id=$1`,
        [session.id]
      )).rows[0];
      historyTruncated = Number(routeMeta.raw_count || 0) > rawPoints.length;
      const analysis = analyzeMovementRoute(rawPoints, {
        expectedIntervalS,
        startedAt: session.started_at,
        endedAt: session.ended_at,
        now: serverTime,
      });
      points = analysis.points;
      coverage = {
        gap_count: analysis.gaps.length,
        gaps: analysis.gaps,
        route_break_count: analysis.routeBreaks.length,
        route_breaks: analysis.routeBreaks,
        gps_covered_duration_s: analysis.gpsCoveredDurationS,
        coverage_percent: analysis.coveragePercent,
        integrity: analysis.integrity,
      };
      // Keep the old rollup for audit, but serve the recomputed continuous
      // distance so historical gap chords stop appearing as travelled distance.
      session.raw_chord_distance_m = Number(session.distance_m || 0);
      session.distance_m = analysis.routeDistanceM;
      session.route_distance_m = analysis.routeDistanceM;
      session.duration_s = nonNegativeDurationSeconds(
        session.started_at,
        session.ended_at ?? serverTime
      );
      // DPDP: only a manager/admin viewing SOMEONE ELSE's location is a third-party access → log it
      // (the employee viewing their OWN trail is not). SAVEPOINT-isolated (mirror logRecordingAccess).
      if (mr.requested_by_user_id !== userId) {
        try {
          await req.db.query('SAVEPOINT mv_access');
          await req.db.query(
            `INSERT INTO anvatrix.movement_access_log
               (tenant_id, accessed_by_user_id, action, movement_id, target_user_id, ip_address, user_agent)
             VALUES ($1,$2,'view_trail',$3,$4,$5,$6)`,
            [tenantId, userId, session.id, mr.requested_by_user_id, req.ip ?? null, req.get('user-agent') ?? null]
          );
          await req.db.query('RELEASE SAVEPOINT mv_access');
        } catch (e) {
          await req.db.query('ROLLBACK TO SAVEPOINT mv_access').catch(() => {});
          logger.warn({ err: e.message }, '[movement access-log] soft-failed — read preserved');
        }
      }

      // Road-snap a COMPLETED trip's trail ONCE (Google Roads API), then cache it — Snap-to-Roads is
      // billed per call, so we never snap an active trip nor re-snap a cached one. Soft: any failure
      // leaves routePoints null and the app draws the raw straight-line trail. Needs the cache columns
      // (hasRouteCols) + a configured key. (~1s one-time cost on the first view of a completed trip.)
      const rawRouteSegments = analysis.segments
        .filter((segment) => segment.length >= 2)
        .map((segment) => segment.map((point) => [Number(point.lat), Number(point.lng)]));
      const maxPointId = String(routeMeta.max_id ?? '0');
      const cachedVersionMatches = routeCols.routeSegments
        && routeCols.routeSourceMaxPointId
        && String(session.route_source_max_point_id ?? '') === maxPointId;
      if (cachedVersionMatches && Array.isArray(session.route_segments)) {
        routeSegments = session.route_segments;
      } else if (session.status !== 'active' && rawRouteSegments.length > 0
          && config.google.roadsApiKey && routeCols.routeSegments
          && routeCols.routeSourceMaxPointId && routeCols.routeComputedAt
          && routeCols.routePoints) {
        try {
          const snapped = await snapRoadSegments(analysis.segments);
          if (snapped && snapped.length > 0) {
            await req.db.query(
              `UPDATE anvatrix.movement_sessions
                  SET route_segments=$2::jsonb, route_source_max_point_id=$3::bigint,
                      route_points=$4::jsonb, route_computed_at=now()
                WHERE id=$1`,
              [session.id, JSON.stringify(snapped), maxPointId,
               snapped.length === 1 ? JSON.stringify(snapped[0]) : null]
            );
            routeSegments = snapped;
          }
        } catch (e) {
          logger.warn({ err: e.message }, '[movement trail] road-snap skipped (soft)');
        }
      }
      if (routeSegments.length === 0) routeSegments = rawRouteSegments;
      // Never flatten multiple runs: a single Polyline would visibly invent the
      // missing journey between their endpoints.
      routePoints = routeSegments.length === 1 ? routeSegments[0] : null;

      // Derive the human-readable movement timeline from the raw fixes + the lifecycle audit log.
      const alog = (await req.db.query(
        `SELECT action, created_at, detail FROM anvatrix.movement_activity_log
          WHERE movement_id=$1 ORDER BY created_at ASC`,
        [session.id]
      )).rows;
      activity = deriveTimeline(session, rawPoints, alog, {
        stopThresholdM: Number(mr.stop_threshold_m ?? 5),
        longHaltMinutes: Number(mr.long_halt_minutes ?? 15),
        expectedIntervalS,
        now: serverTime,
      });

      // Enrich each STOP with a human-readable address (Google reverse-geocode, cached). Best-effort +
      // parallel over the handful of stops; a missing key / failure just leaves the address null.
      if (config.google.geocodeApiKey) {
        await Promise.all(
          activity
            .filter((e) => e.type === 'stop' && typeof e.lat === 'number' && typeof e.lng === 'number')
            .map(async (e) => { e.address = await reverseGeocode(e.lat, e.lng); })
        );
      }
    }
    if (session) {
      delete session.route_points;
      delete session.route_segments;
      delete session.route_computed_at;
      delete session.route_source_max_point_id;
      delete session.effective_tracking_interval_s;
    }
    const durationS = session == null
      ? 0
      : nonNegativeDurationSeconds(session.started_at, session.ended_at ?? serverTime);
    return res.json({
      session,
      points,
      route_points: routePoints,
      route_segments: routeSegments,
      activity,
      server_time: serverTime.toISOString(),
      duration_s: durationS,
      expected_interval_s: expectedIntervalS,
      continuity_threshold_s: routeGapThresholdSeconds(expectedIntervalS),
      route_distance_m: session?.route_distance_m ?? 0,
      coverage,
      history_truncated: historyTruncated,
    });
  } catch (e) { return next(e); }
});

// ════════════════════════════════════════════════════════════════════════════════════════════════
// GPStacking Phase 3 — live tracking board + history/reports (manager/admin, branch-scoped).
// SSE (/v1/events) only SIGNALS a movement change (no coords), so the live map POLLS this bounded,
// RBAC'd endpoint. History is a paginated report over requests × their latest trip session.
// ════════════════════════════════════════════════════════════════════════════════════════════════

const liveQuerySchema = z.object({ branch_id: z.string().uuid().optional() }).strict();
const requestReportStatuses = Object.freeze(['pending', 'approved', 'rejected', 'cancelled']);
const sessionReportStatuses = Object.freeze(['active', 'completed', 'force_stopped', 'auto_completed']);
const tripReportStatuses = Object.freeze([...sessionReportStatuses, 'review_required']);
const reportsQuerySchema = z.object({
  // `status` remains as a legacy, single-namespace alias for older clients. New
  // clients use the two atomic predicates below so request and latest-session
  // state can be combined without one selection overwriting the other.
  status: z.enum([
    ...requestReportStatuses,
    ...tripReportStatuses,
  ]).optional(),
  request_status: z.enum(requestReportStatuses).optional(),
  trip_status: z.enum(tripReportStatuses).optional(),
  branch_id: z.string().uuid().optional(),
  from: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
  to: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
  search: z.string().trim().max(160).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict().superRefine((query, ctx) => {
  if (query.status && (query.request_status || query.trip_status)) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ['status'],
      message: 'legacy status cannot be combined with request_status or trip_status',
    });
  }
});

// Manager-tier branch scope (pushes onto `params`, returns WHERE fragments): admin/SA → all (optional
// ?branch_id); a branch manager → their branch; a branchless manager → their OWN rows only.
function scopeWhere(auth, q, params, branchCol, userCol) {
  const where = [];
  if (auth.role === 'super_admin' || auth.role === 'admin') {
    if (q.branch_id) { params.push(q.branch_id); where.push(`${branchCol} = $${params.length}`); }
  } else if (auth.role === 'manager' && auth.branchId != null) {
    params.push(auth.branchId); where.push(`${branchCol} = $${params.length}`);
  } else {
    params.push(auth.userId); where.push(`${userCol} = $${params.length}`);
  }
  return where;
}

function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`; // formula-injection guard (mirror leave/audit CSV)
  return `"${s.replace(/"/g, '""')}"`;
}
const csvDateTime = (v) => {
  if (!v) return '';
  const d = new Date(v);
  return Number.isNaN(d.getTime()) ? String(v) : d.toISOString();
};
const fmtDist = (m) => (m == null ? '' : (m >= 1000 ? `${(m / 1000).toFixed(1)} km` : `${m} m`));

function buildReportsFilter(auth, q) {
  const params = [auth.tenantId];
  const where = ['mr.tenant_id = $1', ...scopeWhere(auth, q, params, 'mr.branch_id', 'mr.requested_by_user_id')];
  const requestStatus = q.request_status
    ?? (requestReportStatuses.includes(q.status) ? q.status : undefined);
  const tripStatus = q.trip_status
    ?? (tripReportStatuses.includes(q.status) ? q.status : undefined);
  if (requestStatus) {
    params.push(requestStatus); where.push(`mr.status = $${params.length}`);
  }
  if (tripStatus === 'review_required') {
    where.push(`s.end_reason = 'employee_completed_review_required' AND s.reviewed_at IS NULL`);
  } else if (tripStatus) {
    params.push(tripStatus); where.push(`s.status = $${params.length}`);
  }
  // Bucket by IST day (mr.created_at is timestamptz; the pools set no session TZ,
  // so a bare ::date compares at UTC midnight = 05:30 IST and mis-buckets the
  // 00:00–05:30 IST trips). Anchor the boundaries to Asia/Kolkata like the rest of the app.
  if (q.from) { params.push(q.from); where.push(`mr.created_at >= ($${params.length}::date AT TIME ZONE 'Asia/Kolkata')`); }
  if (q.to) { params.push(q.to); where.push(`mr.created_at < (($${params.length}::date + 1) AT TIME ZONE 'Asia/Kolkata')`); }
  if (q.search) {
    params.push(`%${q.search}%`);
    const i = params.length;
    where.push(`(u.name ILIKE $${i} OR COALESCE(u.emp_code,'') ILIKE $${i}
                 OR COALESCE(b.name,'') ILIKE $${i} OR COALESCE(mr.purpose,'') ILIKE $${i})`);
  }
  const fromWhere = `FROM anvatrix.movement_requests mr
     JOIN anvatrix.users u ON u.id = mr.requested_by_user_id AND u.tenant_id = mr.tenant_id
     LEFT JOIN anvatrix.branches b ON b.id = mr.branch_id AND b.tenant_id = mr.tenant_id
     LEFT JOIN LATERAL (
       SELECT status, started_at, ended_at, end_reason, reviewed_at,
              point_count, distance_m, max_distance_from_branch_m
         FROM anvatrix.movement_sessions ms WHERE ms.request_id = mr.id
         ORDER BY ms.started_at DESC, ms.id DESC LIMIT 1
     ) s ON true
    WHERE ${where.join(' AND ')}`;
  return { fromWhere, params };
}

const REPORT_COLS = `mr.id AS request_id, mr.status AS request_status, mr.purpose, mr.created_at,
  u.name AS employee_name, u.emp_code AS employee_code, mr.branch_id, b.name AS branch_name,
  s.status AS session_status, s.started_at, s.ended_at, s.end_reason, s.reviewed_at,
  s.point_count, s.distance_m, s.max_distance_from_branch_m`;

function movementReportCsv(rows) {
  const out = [[
    'Requested at', 'Employee code', 'Employee', 'Branch', 'Purpose', 'Request status', 'Trip status',
    'Started', 'Ended', 'Review', 'Distance', 'Points', 'Farthest from branch',
  ].map(csvCell).join(',')];
  for (const r of rows) {
    out.push([
      csvDateTime(r.created_at), r.employee_code, r.employee_name, r.branch_name, r.purpose,
      r.request_status, r.session_status ?? '', csvDateTime(r.started_at), csvDateTime(r.ended_at),
      r.end_reason === 'employee_completed_review_required' && !r.reviewed_at ? 'Required' : (r.reviewed_at ? 'Reviewed' : ''),
      fmtDist(r.distance_m), r.point_count ?? '', fmtDist(r.max_distance_from_branch_m),
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

// ── GET /v1/movement/live — the ACTIVE trips board (poll target for the live map) ──────────────────
router.get('/live', authRequired, movementLiveReadLimiter, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = liveQuerySchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const { tenantId, userId } = req.auth;
      const params = [tenantId];
      const where = ['s.tenant_id = $1', "s.status = 'active'",
        ...scopeWhere(req.auth, parsed.data, params, 's.branch_id', 's.user_id')];
      const reliabilityReady = await ensureMovementReliabilityCols(req.db);
      const { rows } = await req.db.query(
        `SELECT s.request_id, s.id AS session_id, s.user_id, s.started_at, s.last_point_at,
                GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - s.started_at))))::int AS duration_s,
                s.point_count, s.distance_m, s.max_distance_from_branch_m,
                ${collectorSessionColumnsSql(reliabilityReady, 's')},
                s.branch_lat::double precision AS branch_lat, s.branch_lng::double precision AS branch_lng,
                mr.purpose, u.name AS employee_name, u.emp_code AS employee_code,
                s.branch_id, b.name AS branch_name,
                lp.lat::double precision AS last_lat, lp.lng::double precision AS last_lng,
                lp.recorded_at AS last_recorded_at, lp.is_mock AS last_is_mock,
                lp.gps_accuracy_m AS last_accuracy_m,
                CASE WHEN lp.id IS NULL THEN 'no_fix'
                     WHEN lp.is_mock THEN 'device_reported_mock'
                     WHEN COALESCE(lp.gps_accuracy_m, 0) > 150 THEN 'low_accuracy'
                     WHEN COALESCE(lp.speed_kmh, 0) > 120 THEN 'impossible_jump'
                     ELSE 'trusted' END AS last_integrity_status
           FROM anvatrix.movement_sessions s
           JOIN anvatrix.movement_requests mr ON mr.id = s.request_id
           JOIN anvatrix.users u ON u.id = s.user_id
           LEFT JOIN anvatrix.branches b ON b.id = s.branch_id
           LEFT JOIN LATERAL (
             SELECT id, lat, lng, recorded_at, is_mock, gps_accuracy_m, speed_kmh
               FROM anvatrix.movement_points p
              WHERE p.movement_id = s.id ORDER BY p.recorded_at DESC LIMIT 1
           ) lp ON true
          WHERE ${where.join(' AND ')}
          ORDER BY s.started_at DESC LIMIT 200`,
        params
      );
      // DPDP: the live board is a third-party location view. Polling is noisy,
      // so log at most once per tenant/user/5-minute window (SAVEPOINT-isolated).
      if (rows.length > 0) {
        try {
          await req.db.query('SAVEPOINT mv_live');
          await req.db.query(
            'SELECT pg_advisory_xact_lock(hashtext($1))',
            [`movement-live-audit:${tenantId}:${userId}`]
          );
          await req.db.query(
            `INSERT INTO anvatrix.movement_access_log (tenant_id, accessed_by_user_id, action, ip_address, user_agent)
             SELECT $1,$2,'view_live',$3,$4
              WHERE NOT EXISTS (
                SELECT 1 FROM anvatrix.movement_access_log
                 WHERE tenant_id=$1 AND accessed_by_user_id=$2 AND action='view_live'
                   AND created_at >= now() - interval '5 minutes'
              )`,
            [tenantId, userId, req.ip ?? null, req.get('user-agent') ?? null]
          );
          await req.db.query('RELEASE SAVEPOINT mv_live');
        } catch (e) {
          await req.db.query('ROLLBACK TO SAVEPOINT mv_live').catch(() => {});
          logger.warn({ err: e.message }, '[movement live-log] soft-failed — read preserved');
        }
      }
      return res.json({ active: rows, server_time: new Date().toISOString() });
    } catch (e) { return next(e); }
  });

// ── GET /v1/movement/reports — paginated history (request × its latest trip session) ───────────────
router.get('/reports', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = reportsQuerySchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const q = parsed.data;
      if (q.from && q.to && q.from > q.to) return res.status(400).json({ error: 'invalid_date_range' });
      const { fromWhere, params } = buildReportsFilter(req.auth, q);
      const listParams = params.slice();
      listParams.push(q.limit, (q.page - 1) * q.limit);
      const [list, count] = await Promise.all([
        req.db.query(
          `SELECT ${REPORT_COLS} ${fromWhere}
            ORDER BY mr.created_at DESC, mr.id DESC
            LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
          listParams
        ),
        req.db.query(`SELECT count(*)::int AS total ${fromWhere}`, params),
      ]);
      return res.json({ rows: list.rows, total: count.rows[0].total, page: q.page, limit: q.limit });
    } catch (e) { return next(e); }
  });

// ── GET /v1/movement/reports/export — the SAME filter, every matching row, as CSV ──────────────────
router.get('/reports/export', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const parsed = reportsQuerySchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const q = parsed.data;
      if (q.from && q.to && q.from > q.to) return res.status(400).json({ error: 'invalid_date_range' });
      const { fromWhere, params } = buildReportsFilter(req.auth, q);
      const { rows } = await req.db.query(
        `SELECT ${REPORT_COLS} ${fromWhere} ORDER BY mr.created_at DESC, mr.id DESC`,
        params
      );
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', 'attachment; filename="movement-report.csv"');
      return res.send(movementReportCsv(rows));
    } catch (e) { return next(e); }
  });

// ── GPStacking Phase 4 — per-tenant movement settings (admin-only) ─────────────────────────────────
const settingsSchema = z.object({
  tracking_interval_s: z.number().int().min(5).max(600).optional(),
  stop_threshold_m: z.number().int().min(1).max(1000).optional(),
  long_halt_minutes: z.number().int().min(1).max(240).optional(),
  offline_alert_minutes: z.number().int().min(1).max(240).optional(),
  point_retention_days: z.number().int().min(7).max(3650).optional(),
  batch_max_points: z.number().int().min(1).max(100).optional(),
  require_completion_approval: z.boolean().optional(),
}).strict();

// One settings row per tenant; lazily seeded with the column defaults on first read/write.
async function ensureSettings(db, tenantId) {
  await db.query(
    `INSERT INTO anvatrix.movement_settings (tenant_id, tracking_interval_s)
     VALUES ($1, 5) ON CONFLICT (tenant_id) DO NOTHING`,
    [tenantId]
  );
  // Older builds allowed 1,000 while ingestion/native collectors cap at 100.
  // Normalize legacy rows once so GET/PATCH/start all expose the same policy.
  await db.query(
    `UPDATE anvatrix.movement_settings SET batch_max_points=100
      WHERE tenant_id=$1 AND batch_max_points > 100`,
    [tenantId]
  );
}

router.get('/settings', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      const { tenantId } = req.auth;
      await ensureSettings(req.db, tenantId);
      const row = (await req.db.query(
        `SELECT tenant_id, tracking_interval_s, stop_threshold_m, long_halt_minutes, offline_alert_minutes,
                point_retention_days, batch_max_points, require_completion_approval, updated_at
           FROM anvatrix.movement_settings WHERE tenant_id=$1`,
        [tenantId]
      )).rows[0];
      return res.json(row);
    } catch (e) { return next(e); }
  });

router.patch('/settings', writeLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      const parsed = settingsSchema.safeParse(req.body ?? {});
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const { tenantId } = req.auth;
      await ensureSettings(req.db, tenantId);
      // Dynamic SET — every key is a Zod-whitelisted (strict) column name, so it can't inject.
      const params = [tenantId];
      const sets = [];
      for (const [k, v] of Object.entries(parsed.data)) {
        params.push(v);
        sets.push(`${k} = $${params.length}`);
      }
      const cols = `tenant_id, tracking_interval_s, stop_threshold_m, long_halt_minutes, offline_alert_minutes,
                    point_retention_days, batch_max_points, require_completion_approval, updated_at`;
      if (sets.length === 0) {
        const row = (await req.db.query(`SELECT ${cols} FROM anvatrix.movement_settings WHERE tenant_id=$1`, [tenantId])).rows[0];
        return res.json(row);
      }
      const row = (await req.db.query(
        `UPDATE anvatrix.movement_settings SET ${sets.join(', ')}, updated_at=now() WHERE tenant_id=$1 RETURNING ${cols}`,
        params
      )).rows[0];
      return res.json(row);
    } catch (e) { return next(e); }
  });

// ── GPStacking Phase 5 — DPDP movement-tracking consent (per employee) ─────────────────────────────
// Continuous employee location is sensitive personal data (DPDP). A trip cannot START without explicit
// consent (the /start gate above), and revoking stops collection + auto-completes any live trip. The
// column is additive (migrate-movement-consent.sql, afterRls); a cached probe lets the code deploy first.
let _consentColReady = false;
async function ensureConsentCol(db) {
  if (_consentColReady) return true;
  const { rows } = await db.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='users' AND column_name='movement_tracking_consent_at'`
  );
  _consentColReady = rows.length > 0;
  return _consentColReady;
}

const consentSchema = z.object({ consent: z.boolean() }).strict();

router.get('/consent', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    const { userId } = req.auth;
    if (!(await ensureConsentCol(req.db))) return res.json({ consented: false, consented_at: null, available: false });
    const c = (await req.db.query('SELECT movement_tracking_consent_at FROM anvatrix.users WHERE id=$1', [userId])).rows[0];
    return res.json({
      consented: c?.movement_tracking_consent_at != null,
      consented_at: c?.movement_tracking_consent_at ?? null,
      available: true,
    });
  } catch (e) { return next(e); }
});

router.post('/consent', writeLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_not_tracked' });
    const parsed = consentSchema.safeParse(req.body);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
    if (!(await ensureConsentCol(req.db))) return res.status(409).json({ error: 'consent_not_available' });
    const { tenantId, userId } = req.auth;
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`movement:${tenantId}:${userId}`]);
    let stoppedSessionId = null;
    if (parsed.data.consent) {
      await req.db.query('UPDATE anvatrix.users SET movement_tracking_consent_at=now() WHERE id=$1', [userId]);
    } else {
      // Revoke → clear consent + STOP collection by auto-completing any live trip (the session leaving
      // 'active' revokes its upload token, and the ingest route then rejects).
      await req.db.query('UPDATE anvatrix.users SET movement_tracking_consent_at=NULL WHERE id=$1', [userId]);
      const s = (await req.db.query(
        `SELECT id, request_id FROM anvatrix.movement_sessions WHERE tenant_id=$1 AND user_id=$2 AND status='active'`,
        [tenantId, userId]
      )).rows[0];
      if (s) {
        stoppedSessionId = s.id;
        await req.db.query(
          `UPDATE anvatrix.movement_sessions SET status='auto_completed', ended_at=now(),
                  end_reason='consent_revoked', updated_at=now() WHERE id=$1 AND status='active'`,
          [s.id]
        );
        if (await ensureMovementReliabilityCols(req.db)) {
          await req.db.query(
            `UPDATE anvatrix.movement_sessions SET collector_state='stopped', updated_at=now()
              WHERE id=$1`,
            [s.id]
          );
        }
        await logActivity(req.db, { tenantId, requestId: s.request_id, movementId: s.id, actorUserId: userId, action: 'consent_revoked' });
        realtime.emitAfterCommit(req, 'movement_live');
      }
    }
    return res.json({
      consented: parsed.data.consent,
      stopped_session_id: stoppedSessionId,
    });
  } catch (e) { return next(e); }
});

// Pure validation/time-bound helpers are exposed as a non-enumerable test seam;
// the production export remains the Express router.
Object.defineProperty(router, '__test', {
  value: Object.freeze({
    requestSchema,
    queueSchema,
    reportsQuerySchema,
    buildReportsFilter,
    boundPointTimes,
    buildMovementLeg,
    movementPointsQuerySchema,
    simplifyMovementPoints,
    simplifyAnalyzedMovementPoints,
    nonNegativeDurationSeconds,
    canViewMovementRequest,
    ensureMovementSessionEffectiveCols,
    loadWithEffectiveSessionColumns,
    effectiveSessionColumnsSql,
    activeSession,
    createMovementSession,
    movementStartSchema,
    movementReconcileSchema,
    movementControlSchema,
    movementStartFailedSchema,
    ensureMovementReliabilityCols,
    movementDeviceEnrolled,
    resetMovementSessionEffectiveColsProbe: () => { movementSessionEffectiveColsReady = false; },
    resetMovementReliabilityColsProbe: () => { movementReliabilityColsReady = false; },
    resetRouteColsProbe: () => { routeColsReady = null; },
    MAX_FUTURE_POINT_SKEW_MS,
    LIVE_SNAPSHOT_RAW_LIMIT,
    LIVE_SNAPSHOT_POINT_LIMIT,
  }),
});

module.exports = router;
