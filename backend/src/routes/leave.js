// ============================================================================
// Leave management — request → single-tier approval lifecycle  (§7.16.4 · Sprint 13, Day 62)
// ============================================================================
// Built on the Day-61 schema (leave_types/leave_balances/leave_requests, getLeaveFyStart). A
// brand-new route mounted at /v1/leave. Reuses the corrections invariants: userId from
// req.auth (never body), all date math in SQL (no date lib), guarded CAS + per-(tenant,user)
// advisory lock + SAVEPOINT-isolated notify, GENERATED `closing` is SELECT-only.
//
// Key Day-62 rules (see docs/DAY62-PLAN.md):
//   • total_days excludes weekly-offs (per-user shifts.weekly_off_days, 0=Sun; null-shift =
//     no weekly-off) + holidays (company-wide OR the user's branch); half-day = 0.5 (0 if that
//     date is itself a non-working day → 422). Server-computed; the client value is ignored.
//   • Balance is per (tenant,user,type,fy_start_date). The accrual sweeper only credits MONTHLY
//     types, so annual/on_join rows are LAZY-PROVISIONED here with accrued = default_annual_quota.
//   • fy_start_date = getLeaveFyStart(from_date) AFTER a same-FY guard (a request can't span Apr-1).
//   • Approve: CAS pending→approved + advisory lock + FOR UPDATE re-validate + used += total_days.
//   • Self-cancel: pending→withdrawn (no balance change); approved→cancelled (used -= total_days).
const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');
const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const { getLeaveFyStart } = require('../services/dateUtils');
const {
  LEAVE_EVENTS, leaveManagerRecipients, leaveMeta, notifyLeave,
} = require('../services/notify');
const logger = require('../logger');

const router = express.Router();

// OWN limiters — readLimiter/notifySafe are module-local in attendance.js (not exported).
const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 12, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 60, standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

const LEAVE_COLS = `lr.id, lr.user_id, lr.leave_type_id, lr.status, lr.total_days,
  to_char(lr.from_date,'YYYY-MM-DD') AS from_date, to_char(lr.to_date,'YYYY-MM-DD') AS to_date,
  lr.is_half_day, lr.half_day_session, lr.reason, lr.rejected_reason,
  lr.approved_by_user_id, lr.approved_at, lr.created_at,
  lt.key AS leave_type_key, lt.name AS leave_type_name`;

const ymd = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'expected YYYY-MM-DD');
const queryBoolean = z.enum(['true', 'false']).transform((value) => value === 'true');
const leaveQueueSchema = z.object({
  status: z.enum(['pending', 'approved', 'rejected', 'cancelled', 'withdrawn']).optional(),
  // Read-only history surfaces need the union of every terminal state with an
  // honest COUNT. Keeping this server-side prevents a mixed-status page from
  // being filtered client-side and then displaying a false pagination total.
  status_group: z.enum(['terminal']).optional(),
  branch_id: z.string().uuid().optional(),
  department_id: z.string().uuid().optional(),
  designation_id: z.string().uuid().optional(),
  // Day-3 (moved from Day 7): scope the queue to ONE employee. Admin/manager only — the route
  // rejects it for a plain user and branch-guards the target via loadEmployeeForCaller. Threaded
  // into buildLeaveRequestsFilter as an extra lr.user_id = $n filter.
  user_id: z.string().uuid().optional(),
  // Phase-4 Day-3 (Epic B3 / R9): move the "exclude the viewer's OWN requests" rule SERVER-side.
  // The approval-queue surface sets exclude_self=true so a page of 50 renders 50 actionable rows
  // (an approver can't decide their own request — cannot_approve_own_request). It is OPT-IN so the
  // SAME endpoint still serves an employee's OWN history (default false ⇒ unchanged behaviour).
  exclude_self: z.coerce.boolean().optional(),
  from: ymd.optional(),
  to: ymd.optional(),
  leave_type_id: z.string().uuid().optional(),
  is_half_day: queryBoolean.optional(),
  search: z.string().trim().max(160).optional(),
  // 16-Jul-2026 owner order: per-column identity funnels — each an
  // independent case-insensitive contains-match on ONE atomic column (the global `search`
  // still ORs across name/code/reason). Shared by the list, COUNT and CSV export.
  emp_code: z.string().trim().min(1).max(60).optional(),
  name: z.string().trim().min(1).max(120).optional(),
  // Day-3: server pagination (50/page) for the JSON list path. The CSV export ignores these and
  // streams the full filtered range.
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict();
const leaveFilterOptionsSchema = z.object({
  status: z.enum(['pending', 'approved', 'rejected', 'cancelled', 'withdrawn']).optional(),
  status_group: z.enum(['terminal']).optional(),
  exclude_self: queryBoolean.optional(),
  from: ymd.optional(),
  to: ymd.optional(),
}).strict();
const balanceSummarySchema = z.object({
  branch_id: z.string().uuid().optional(),
  fy_start: ymd.optional(),
}).strict();
const requestSchema = z.object({
  leave_type_id: z.string().uuid(),
  from_date: ymd,
  to_date: ymd,
  is_half_day: z.boolean().default(false),
  half_day_session: z.enum(['AM', 'PM']).optional(),
  reason: z.string().trim().max(500).optional(),
}).strict().superRefine((v, ctx) => {
  if (v.to_date < v.from_date) ctx.addIssue({ code: 'custom', message: 'to_date is before from_date' });
  const days = (Date.parse(v.to_date) - Date.parse(v.from_date)) / 86_400_000 + 1;
  if (days > 365) ctx.addIssue({ code: 'custom', message: 'leave span cannot exceed 365 days' });
  if (v.is_half_day) {
    if (v.from_date !== v.to_date) ctx.addIssue({ code: 'custom', message: 'a half-day must be a single date' });
    if (!v.half_day_session) ctx.addIssue({ code: 'custom', message: 'half_day_session (AM/PM) is required for a half-day' });
  } else if (v.half_day_session) {
    ctx.addIssue({ code: 'custom', message: 'half_day_session is only for a half-day' });
  }
});
const decisionSchema = z.object({
  decision: z.enum(['approve', 'reject']),
  note: z.string().trim().max(1000).optional(),
}).strict();
const idSchema = z.string().uuid();

// SAVEPOINT-isolated notify (name 'leave_notify' — distinct from corrections' 'corr_notify') so a
// notify error rolls back ONLY the notify, never the pay-affecting decision.
async function notifySafe(req, build) {
  try {
    await req.db.query('SAVEPOINT leave_notify');
    await build();
    await req.db.query('RELEASE SAVEPOINT leave_notify');
  } catch (e) {
    await req.db.query('ROLLBACK TO SAVEPOINT leave_notify').catch(() => {});
    logger.warn({ err: e.message }, '[leave notify] soft-failed — decision preserved');
  }
}

const tenantSettings = async (db, tenantId) =>
  (await db.query('SELECT settings FROM anvatrix.tenants WHERE id = $1', [tenantId])).rows[0]?.settings || {};

const rangeLabel = (m) =>
  m.to_date && m.to_date !== m.from_date ? `${m.from_date} to ${m.to_date}` : m.from_date;

// ── leave-policy visibility (migrate-leave-policy.sql · 2026-07-03) ──────────────
// Employee-facing reads hide (a) the reserved 'SYS_' bulk-adjust marker types (key-prefix
// filter — works pre- AND post-migration; LIKE's default escape makes \_ a literal underscore)
// and (b) deactivated types, once the is_active column exists (cached once-true probe, so the
// app deploys safely BEFORE the owner runs the migration). History/decide/cancel deliberately
// do NOT filter — a request filed while a type was active stays visible/decidable/payable.
const SYS_FILTER = "lt.key NOT LIKE 'SYS\\_%'";
let policyColsReady = false;
async function leavePolicyReady(db) {
  if (policyColsReady) return true;
  const { rows } = await db.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='leave_types' AND column_name='is_active'`
  );
  policyColsReady = rows.length > 0;
  return policyColsReady;
}
const typeVisibilityFilter = (ready) => ` AND ${SYS_FILTER}${ready ? ' AND lt.is_active' : ''}`;

let assignmentTableReady = false;
async function leaveAssignmentsReady(db) {
  if (assignmentTableReady) return true;
  const { rows } = await db.query(
    `SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL
              AND EXISTS (
                SELECT 1 FROM information_schema.columns
                 WHERE table_schema='anvatrix' AND table_name='employee_leave_assignments'
                   AND column_name='cancelled_at'
              ) AS ready`
  );
  assignmentTableReady = rows[0]?.ready === true;
  return assignmentTableReady;
}

// The COALESCE/CASE balance math (was duplicated verbatim 3×): a missing annual/on_join row
// virtually shows its full quota (never written on a GET); a missing monthly/earned row shows 0.
const balanceMathCols = (assigned) => {
  const pattern = assigned ? 'ela.accrual_pattern' : 'lt.accrual_pattern';
  const amount = assigned ? 'ela.entitlement_amount' : 'lt.default_annual_quota';
  return `COALESCE(lb.accrued, CASE WHEN ${pattern} IN ('annual','on_join') THEN ${amount} ELSE 0 END) AS accrued,
              COALESCE(lb.used, 0) AS used,
              COALESCE(lb.closing, CASE WHEN ${pattern} IN ('annual','on_join') THEN ${amount} ELSE 0 END) AS available`;
};

// The full per-type projection GET /balance and GET /balance/user/:id share. is_paid feeds the
// client's "no limit" label for unpaid types; the earned divisor is NULL until the migration runs.
const balanceProjectionCols = (ready, assigned) => {
  const pattern = assigned ? 'ela.accrual_pattern' : 'lt.accrual_pattern';
  const entitlement = assigned
    ? 'ela.entitlement_amount'
    : `CASE WHEN lt.accrual_pattern='monthly' THEN ROUND(lt.default_annual_quota/12.0,2)
            WHEN lt.accrual_pattern='quarterly' THEN ROUND(lt.default_annual_quota/4.0,2)
            WHEN lt.accrual_pattern IN ('per_present_days','on_earn') THEN 1::numeric
            ELSE lt.default_annual_quota END`;
  const earnedN = assigned
    ? 'ela.accrual_every_n_present_days'
    : ready ? 'lt.accrual_every_n_present_days' : 'NULL::int';
  return `lt.id AS leave_type_id, lt.key, lt.name, ${pattern} AS accrual_pattern,
              lt.gender_restriction, lt.default_annual_quota,
              ${entitlement} AS entitlement_amount, lt.is_paid,
              ${assigned ? 'ela.is_flexible_off' : 'FALSE'} AS is_flexible_off,
              ${earnedN} AS accrual_every_n_present_days,
              ${balanceMathCols(assigned)}`;
};

const LEAVE_REQUEST_COLS = `${LEAVE_COLS}, u.name AS employee_name, u.emp_code AS employee_code,
  b.name AS branch_name, dept.name AS department_name, desig.name AS designation_name`;

// Build the FROM + WHERE + ordered params shared by the list, the SEPARATE COUNT, and the CSV
// export — so the Day-3 `SELECT COUNT(*)` (NOT COUNT(*) OVER()) can never drift from the list's
// filters. Returns { fromWhere, params }.
function buildLeaveRequestsFilter(auth, q) {
  const params = [auth.tenantId];
  const where = ['lr.tenant_id = $1'];
  if (auth.role === 'super_admin' || auth.role === 'admin') {
    if (q.branch_id) {
      params.push(q.branch_id);
      where.push(`u.branch_id = $${params.length}`);
    }
  } else if (auth.role === 'manager' && auth.branchId != null) {
    params.push(auth.branchId);
    where.push(`u.branch_id = $${params.length}`);
  } else {
    // own/reporting scope: a regular user OR a branchless manager. C3: fail SOFT for a
    // branchless manager — show their reportees instead of a
    // 400, matching the /requests/:id + /decide reporting predicate (so list and decide agree).
    // (New branchless managers are blocked at creation per the Wave-1 policy; this covers any
    // legacy rows + keeps the queue and the approve path consistent.)
    params.push(auth.userId);
    where.push(`(lr.user_id = $${params.length} OR u.reporting_to_user_id = $${params.length}
                 OR (u.reporting_to_user_id IS NULL AND b.manager_user_id = $${params.length}))`);
  }
  // Day-3: per-employee scope (?user_id=). Layered ON TOP of the role scope above (an additional
  // AND), so even though the route already branch-guards the target, the SQL can never widen past
  // the caller's role. The route restricts this param to admin/manager + a loadEmployeeForCaller check.
  if (q.user_id) {
    params.push(q.user_id);
    where.push(`lr.user_id = $${params.length}`);
  }
  if (q.department_id) {
    params.push(q.department_id);
    where.push(`u.department_id = $${params.length}`);
  }
  if (q.designation_id) {
    params.push(q.designation_id);
    where.push(`u.designation_id = $${params.length}`);
  }
  // Phase-4 Day-3 (R9): exclude the viewer's OWN requests SERVER-side for the approval queue, so a
  // page of 50 is 50 actionable rows (was a client `r.userId != _myId` filter that made a server
  // page render N-1). Opt-in — the employee's own-history list leaves it off. Never combined with
  // ?user_id= in practice, but harmless if it is (an extra AND).
  if (q.exclude_self) {
    params.push(auth.userId);
    where.push(`lr.user_id <> $${params.length}`);
  }
  if (q.status) {
    params.push(q.status);
    where.push(`lr.status = $${params.length}`);
  } else if (q.status_group === 'terminal') {
    where.push(`lr.status IN ('approved', 'rejected', 'cancelled', 'withdrawn')`);
  }
  if (q.leave_type_id) {
    params.push(q.leave_type_id);
    where.push(`lr.leave_type_id = $${params.length}`);
  }
  if (q.is_half_day !== undefined) {
    params.push(q.is_half_day);
    where.push(`lr.is_half_day = $${params.length}`);
  }
  if (q.from) {
    params.push(q.from);
    where.push(`lr.to_date >= $${params.length}::date`);
  }
  if (q.to) {
    params.push(q.to);
    where.push(`lr.from_date <= $${params.length}::date`);
  }
  if (q.search) {
    params.push(`%${q.search}%`);
    const idx = params.length;
    where.push(`(
      u.name ILIKE $${idx} OR COALESCE(u.emp_code, '') ILIKE $${idx} OR
      COALESCE(lr.reason, '') ILIKE $${idx}
    )`);
  }
  // Per-column identity funnels (16-Jul-2026): independent contains predicates that AND
  // with each other and with `search`, so one atomic header can never widen the scope.
  if (q.emp_code) {
    params.push(`%${q.emp_code}%`);
    where.push(`COALESCE(u.emp_code, '') ILIKE $${params.length}`);
  }
  if (q.name) {
    params.push(`%${q.name}%`);
    where.push(`u.name ILIKE $${params.length}`);
  }
  const fromWhere = `FROM anvatrix.leave_requests lr
     JOIN anvatrix.users u ON u.id = lr.user_id AND u.tenant_id = lr.tenant_id
     LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = lr.tenant_id
     LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = lr.tenant_id
     LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = lr.tenant_id
     LEFT JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id AND lt.tenant_id = lr.tenant_id
    WHERE ${where.join(' AND ')}`;
  return { fromWhere, params };
}

// The PAGINATED list query (Day 3). page/limit appended LAST so placeholder indices stay stable.
function buildLeaveListSql(auth, q) {
  const { fromWhere, params: base } = buildLeaveRequestsFilter(auth, q);
  const params = base.slice();
  params.push(q.limit, (q.page - 1) * q.limit);
  const sql = `SELECT ${LEAVE_REQUEST_COLS}
     ${fromWhere}
    ORDER BY lr.from_date DESC, lr.created_at DESC, lr.id DESC
    LIMIT $${params.length - 1} OFFSET $${params.length}`;
  return { sql, params };
}

// The SEPARATE total — a plain COUNT(*) over the SAME filter (NOT COUNT(*) OVER()).
function buildLeaveCountSql(auth, q) {
  const { fromWhere, params } = buildLeaveRequestsFilter(auth, q);
  return { sql: `SELECT count(*)::int AS total ${fromWhere}`, params };
}

// The CSV export — the SAME filter, every matching row, no pagination.
function buildLeaveExportSql(auth, q) {
  const { fromWhere, params } = buildLeaveRequestsFilter(auth, q);
  const sql = `SELECT ${LEAVE_REQUEST_COLS}
     ${fromWhere}
    ORDER BY lr.from_date DESC, lr.created_at DESC, lr.id DESC`;
  return { sql, params };
}

// Registry filter catalogues use the same role/tab/date/self-exclusion predicate as the queue,
// but deliberately omit the currently selected registry filters and search text. Consequently a
// 50-row page can never hide a valid option and selecting one field does not collapse the others.
function buildLeaveFilterOptionsQueries(auth, q) {
  const { fromWhere, params } = buildLeaveRequestsFilter(auth, q);
  const query = (select, present, fallback) => ({
    sql: `SELECT DISTINCT ${select}.id AS id,
            COALESCE(NULLIF(trim(${select}.name), ''), '${fallback}') AS name
       ${fromWhere}
        AND ${present} IS NOT NULL
      ORDER BY name ASC, id ASC`,
    params: params.slice(),
  });
  return {
    branches: query('b', 'b.id', 'Branch'),
    departments: query('dept', 'dept.id', 'Department'),
    designations: query('desig', 'desig.id', 'Designation'),
    leaveTypes: {
      sql: `SELECT DISTINCT lr.leave_type_id AS id,
              COALESCE(NULLIF(trim(lt.name), ''), NULLIF(trim(lt.key), ''), 'Leave') AS name
         ${fromWhere}
          AND lr.leave_type_id IS NOT NULL
        ORDER BY name ASC, id ASC`,
      params: params.slice(),
    },
  };
}

// Day-3 (moved from Day 7): the "admin/manager" tier permitted to read ANOTHER employee's leave
// (?user_id= on the queue, and GET /balance/user/:id). Mirrors GET /balance/summary's RBAC + the
// MANAGER set in userDocuments.js. A plain user is NOT in here.
const LEAVE_READ_OTHER_ROLES = ['super_admin', 'admin', 'manager'];

// Resolve a target employee under the caller's scope — the branch guard for the per-employee
// reads. Kept byte-identical to userDocuments.js loadEmployeeForCaller (own copy: leave.js does not
// import that module). Admin/super_admin act tenant-wide (RLS already pins the tenant); a
// manager may only touch a user in their OWN branch. Returns null → the route 404s (not 403)
// so an out-of-branch id can't be probed. The null/null guard is REQUIRED: JS `null !== null` is
// false, so without it a branchless manager could read a branchless (unassigned) user.
async function loadEmployeeForCaller(db, auth, userId) {
  const { rows } = await db.query(
    'SELECT id, branch_id FROM anvatrix.users WHERE id = $1',
    [userId]
  );
  const row = rows[0];
  if (!row) return null;
  if (
    auth.role === 'manager' &&
    (auth.branchId == null || row.branch_id !== auth.branchId)
  ) {
    return null;
  }
  return row;
}

const LEAVE_STATUS_LABEL = {
  pending: 'Pending',
  approved: 'Approved',
  rejected: 'Rejected',
  cancelled: 'Cancelled',
  withdrawn: 'Withdrawn',
};

function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return `"${s.replace(/"/g, '""')}"`;
}

function csvDateTime(v) {
  if (!v) return '';
  const d = new Date(v);
  return Number.isNaN(d.getTime()) ? String(v) : d.toISOString();
}

function buildLeaveRequestsCsv(rows) {
  const out = [
    [
      'From date', 'To date', 'Employee code', 'Employee name', 'Branch', 'Department',
      'Designation', 'Leave type', 'Status', 'Total days', 'Half day', 'Session',
      'Reason', 'Decision note', 'Requested at', 'Decided at',
    ].map(csvCell).join(','),
  ];
  for (const r of rows) {
    out.push([
      r.from_date,
      r.to_date,
      r.employee_code,
      r.employee_name,
      r.branch_name,
      r.department_name,
      r.designation_name,
      r.leave_type_name,
      LEAVE_STATUS_LABEL[r.status] || r.status,
      r.total_days,
      r.is_half_day ? 'Yes' : 'No',
      r.half_day_session,
      r.reason,
      r.rejected_reason,
      csvDateTime(r.created_at),
      csvDateTime(r.approved_at),
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

// ── POST /v1/leave/requests — employee files a leave request ─────────────────────
router.post('/requests', writeLimiter, authRequired, tenantContext, idempotency, async (req, res, next) => {
  try {
    // The super_admin is the OWNER, not an employee — no leave ledger for them (2026-06-11).
    // Blocking here also stops the lazy-provision from creating owner balance rows that the
    // (owner-filtered) /balance/summary report would then never show — ledger ↔ report stay consistent.
    if (req.auth.role === 'super_admin') return res.status(403).json({ error: 'owner_cannot_request_leave' });
    const parsed = requestSchema.safeParse(req.body);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    const body = parsed.data;
    const { tenantId, userId } = req.auth;

    // Visibility-gated: a deactivated or SYS_ type is not requestable (404 — from the
    // requester's point of view it does not exist).
    const policyReady = await leavePolicyReady(req.db);
    const assignmentsReady = await leaveAssignmentsReady(req.db);
    const lt = assignmentsReady
      ? (await req.db.query(
        `SELECT lt.id, ela.accrual_pattern, ela.entitlement_amount,
                lt.gender_restriction, lt.min_service_months, lt.is_paid
           FROM anvatrix.leave_types lt
           JOIN anvatrix.employee_leave_assignments ela
             ON ela.tenant_id=lt.tenant_id AND ela.leave_type_id=lt.id
             AND ela.user_id=$3
             AND ela.cancelled_at IS NULL
             AND ela.effective_from <= $4::date
            AND (ela.effective_to IS NULL OR ela.effective_to >= $5::date)
          WHERE lt.id=$1 AND lt.tenant_id=$2${typeVisibilityFilter(policyReady)}`,
        [body.leave_type_id, tenantId, userId, body.from_date, body.to_date]
      )).rows[0]
      : (await req.db.query(
        `SELECT lt.id, lt.accrual_pattern, lt.default_annual_quota AS entitlement_amount,
                lt.gender_restriction, lt.min_service_months, lt.is_paid
           FROM anvatrix.leave_types lt
          WHERE lt.id=$1 AND lt.tenant_id=$2${typeVisibilityFilter(policyReady)}`,
        [body.leave_type_id, tenantId]
      )).rows[0];
    if (!lt && assignmentsReady) {
      const visible = await req.db.query(
        `SELECT 1 FROM anvatrix.leave_types lt
          WHERE lt.id=$1 AND lt.tenant_id=$2${typeVisibilityFilter(policyReady)}`,
        [body.leave_type_id, tenantId]
      );
      if (visible.rowCount > 0) return res.status(422).json({ error: 'leave_not_assigned' });
    }
    if (!lt) return res.status(404).json({ error: 'leave_type_not_found' });

    // LEFT JOIN shifts — a null-shift user has SQL-NULL weekly_off → COALESCE to empty (count all days).
    const ctx = (await req.db.query(
      `SELECT u.branch_id, u.date_of_joining, u.gender,
              COALESCE(s.weekly_off_days, ARRAY[]::int[]) AS weekly_off
         FROM anvatrix.users u
         LEFT JOIN anvatrix.shifts s ON s.id = u.shift_id
        WHERE u.id = $1`,
      [userId]
    )).rows[0];
    if (!ctx) return res.status(404).json({ error: 'user_not_found' });

    // gender gate — 3-branch (a SQL `!=` would mishandle NULL).
    if (lt.gender_restriction) {
      if (ctx.gender == null) return res.status(422).json({ error: 'gender_unknown' });
      if (ctx.gender !== lt.gender_restriction) return res.status(422).json({ error: 'gender_mismatch' });
    }

    // FY anchor from the LEAVE dates (not today); a request must not span the FY boundary.
    const settings = await tenantSettings(req.db, tenantId);
    const fromFy = getLeaveFyStart(body.from_date, settings);
    if (fromFy !== getLeaveFyStart(body.to_date, settings)) {
      return res.status(422).json({ error: 'leave_spans_fy_boundary', fy_boundary: getLeaveFyStart(body.to_date, settings) });
    }
    const fyStart = fromFy;

    // min-service — anchored on from_date (leave START); NULL join date → satisfied (mirrors accrual).
    if (lt.min_service_months > 0 && ctx.date_of_joining != null) {
      const ok = (await req.db.query(
        `SELECT AGE($1::date, $2::date) >= make_interval(months => $3) AS ok`,
        [body.from_date, ctx.date_of_joining, lt.min_service_months]
      )).rows[0].ok;
      if (!ok) return res.status(422).json({ error: 'min_service_not_met', required_months: lt.min_service_months });
    }

    // total_days — server-computed, weekly-off + holiday aware. `<> ALL('{}')` is TRUE → empty
    // weekly-off counts every day. Half-day = 0.5 only if that single date is a working day.
    const working = (await req.db.query(
      `SELECT count(*)::int AS n
         FROM generate_series($1::date, $2::date, interval '1 day') AS d(day)
        WHERE EXTRACT(DOW FROM d.day)::int <> ALL($3::int[])
          AND NOT EXISTS (
            SELECT 1 FROM anvatrix.holidays h
             WHERE h.tenant_id = $4 AND h.date = d.day::date
               AND (h.branch_id IS NULL OR ($5::uuid IS NOT NULL AND h.branch_id = $5))
          )`,
      [body.from_date, body.to_date, ctx.weekly_off, tenantId, ctx.branch_id]
    )).rows[0].n;
    const totalDays = body.is_half_day ? (working > 0 ? 0.5 : 0) : working;
    if (totalDays <= 0) return res.status(422).json({ error: 'no_working_days' });

    // Serialize per-(tenant,user) → overlap guard + balance can't be raced.
    await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))', [`leave:${tenantId}:${userId}`]);

    const overlap = await req.db.query(
      `SELECT 1 FROM anvatrix.leave_requests
        WHERE tenant_id = $1 AND user_id = $2 AND status IN ('pending','approved')
          AND from_date <= $4::date AND to_date >= $3::date
          AND (NOT $5::boolean OR NOT is_half_day OR half_day_session = $6)
        LIMIT 1`,
      [tenantId, userId, body.from_date, body.to_date, body.is_half_day, body.half_day_session ?? null]
    );
    if (overlap.rows.length) return res.status(409).json({ error: 'leave_overlap' });

    // Lazy-provision the balance row (the sweeper only credits MONTHLY types). annual/on_join
    // get their full quota credited to `accrued`; monthly with no row → 0 (not yet accrued).
    await req.db.query(
      `INSERT INTO anvatrix.leave_balances
         (tenant_id, user_id, leave_type_id, fy_start_date, accrued)
       VALUES ($1, $2, $3, $4::date,
               CASE WHEN $5 IN ('annual','on_join') THEN $6::numeric ELSE 0 END)
       ON CONFLICT (tenant_id, user_id, leave_type_id, fy_start_date) DO NOTHING`,
      [tenantId, userId, body.leave_type_id, fyStart,
        lt.accrual_pattern, lt.entitlement_amount]
    );
    // Unpaid types (UL / any is_paid=false) have NO cap by design: LWP docks pay via the
    // muster PL/LWP split + payroll unpaid_days — it never debits a quota, so the balance
    // gate is skipped. `used` still accumulates on approve, purely for reporting.
    if (lt.is_paid !== false) {
      const available = Number((await req.db.query(
        `SELECT COALESCE(closing, 0) AS available FROM anvatrix.leave_balances
          WHERE tenant_id = $1 AND user_id = $2 AND leave_type_id = $3 AND fy_start_date = $4::date`,
        [tenantId, userId, body.leave_type_id, fyStart]
      )).rows[0]?.available ?? 0);
      if (available < totalDays) {
        return res.status(422).json({ error: 'insufficient_balance', available, requested: totalDays });
      }
    }

    const ins = (await req.db.query(
      `INSERT INTO anvatrix.leave_requests
         (tenant_id, user_id, leave_type_id, from_date, to_date, is_half_day, half_day_session, total_days, reason)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
       RETURNING id, status, total_days`,
      [tenantId, userId, body.leave_type_id, body.from_date, body.to_date,
       body.is_half_day, body.half_day_session ?? null, totalDays, body.reason ?? null]
    )).rows[0];

    await notifySafe(req, async () => {
      const recipients = await leaveManagerRecipients(req.db, ins.id);
      const meta = await leaveMeta(req.db, ins.id);
      await notifyLeave(req, {
        recipients,
        eventType: LEAVE_EVENTS.requested,
        title: 'New leave request',
        body: `${meta.employee_name ?? 'An employee'} requested leave (${rangeLabel(meta)}, ${totalDays} day${totalDays === 1 ? '' : 's'}).`,
        deepLink: `anvatrix://leave/${ins.id}`,
        payload: { leave_request_id: ins.id, final_status: 'pending' },
      });
    });

    return res.status(201).json({ id: ins.id, status: ins.status, total_days: Number(ins.total_days) });
  } catch (e) { return next(e); }
});

// ── GET /v1/leave/requests — the queue (role-scoped) / my requests ────────────────
router.get('/requests', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager', 'user'),
  async (req, res, next) => {
    try {
      const parsed = leaveQueueSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      if (parsed.data.from && parsed.data.to && parsed.data.from > parsed.data.to) {
        return res.status(400).json({ error: 'invalid_date_range' });
      }
      // Day-3: ?user_id= is the admin/manager per-employee scope. Reject for a plain user, then
      // branch-guard the target (bm out-of-branch incl null/null → 404, not 403, so the id can't be probed).
      if (parsed.data.user_id) {
        if (!LEAVE_READ_OTHER_ROLES.includes(req.auth.role)) return res.status(403).json({ error: 'forbidden' });
        const employee = await loadEmployeeForCaller(req.db, req.auth, parsed.data.user_id);
        if (!employee) return res.status(404).json({ error: 'not_found' });
      }
      // Day-3: server pagination — the list page + a SEPARATE COUNT(*) (NOT COUNT(*) OVER()).
      const listBuilt = buildLeaveListSql(req.auth, parsed.data);
      const countBuilt = buildLeaveCountSql(req.auth, parsed.data);
      const [list, count] = await Promise.all([
        req.db.query(listBuilt.sql, listBuilt.params),
        req.db.query(countBuilt.sql, countBuilt.params),
      ]);
      return res.json({
        requests: list.rows,
        total: count.rows[0].total,
        page: parsed.data.page,
        limit: parsed.data.limit,
      });
    } catch (e) { return next(e); }
  });

router.get('/requests/export', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    try {
      const parsed = leaveQueueSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      if (parsed.data.from && parsed.data.to && parsed.data.from > parsed.data.to) {
        return res.status(400).json({ error: 'invalid_date_range' });
      }
      // Day-3: same per-employee scope guard as GET /requests (admin/manager only + branch guard).
      if (parsed.data.user_id) {
        if (!LEAVE_READ_OTHER_ROLES.includes(req.auth.role)) return res.status(403).json({ error: 'forbidden' });
        const employee = await loadEmployeeForCaller(req.db, req.auth, parsed.data.user_id);
        if (!employee) return res.status(404).json({ error: 'not_found' });
      }
      const built = buildLeaveExportSql(req.auth, parsed.data);
      const { rows } = await req.db.query(built.sql, built.params);
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', 'attachment; filename="leave-requests.csv"');
      return res.send(buildLeaveRequestsCsv(rows));
    } catch (e) { return next(e); }
  });

// Complete registry catalogues for the caller's visible request scope. This is deliberately
// independent of the current 50-row page, so desktop header filters and the compact Filter FAB
// expose the same honest option set. My Leave continues to consume only `leave_types`.
router.get('/requests/filter-options', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager', 'user'),
  async (req, res, next) => {
    try {
      const parsed = leaveFilterOptionsSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      if (parsed.data.from && parsed.data.to && parsed.data.from > parsed.data.to) {
        return res.status(400).json({ error: 'invalid_date_range' });
      }
      const built = buildLeaveFilterOptionsQueries(req.auth, parsed.data);
      const [branches, departments, designations, leaveTypes] = await Promise.all([
        req.db.query(built.branches.sql, built.branches.params),
        req.db.query(built.departments.sql, built.departments.params),
        req.db.query(built.designations.sql, built.designations.params),
        req.db.query(built.leaveTypes.sql, built.leaveTypes.params),
      ]);
      return res.json({
        branches: branches.rows.map((row) => ({ id: row.id, name: row.name })),
        departments: departments.rows.map((row) => ({ id: row.id, name: row.name })),
        designations: designations.rows.map((row) => ({ id: row.id, name: row.name })),
        leave_types: leaveTypes.rows.map((row) => ({ id: row.id, name: row.name })),
      });
    } catch (e) { return next(e); }
  });

// ── GET /v1/leave/balance — the caller's per-type balances for the current FY (read-only) ──
router.get('/balance', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    const { tenantId, userId } = req.auth;
    const settings = await tenantSettings(req.db, tenantId);
    const today = (await req.db.query(
      "SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata')::date, 'YYYY-MM-DD') AS d"
    )).rows[0].d;
    const fyStart = getLeaveFyStart(today, settings);
    // Read-only PROJECTION (never write on a GET): a missing annual/on_join row shows its full
    // quota; a missing monthly row shows 0. Once requested, the real row's closing is used.
    const policyReady = await leavePolicyReady(req.db);
    const assignmentsReady = await leaveAssignmentsReady(req.db);
    const { rows } = assignmentsReady
      ? await req.db.query(
        `SELECT ${balanceProjectionCols(policyReady, true)}
           FROM anvatrix.employee_leave_assignments ela
           JOIN anvatrix.leave_types lt
             ON lt.tenant_id=ela.tenant_id AND lt.id=ela.leave_type_id
           LEFT JOIN anvatrix.leave_balances lb
             ON lb.tenant_id=ela.tenant_id AND lb.leave_type_id=ela.leave_type_id
            AND lb.user_id=ela.user_id AND lb.fy_start_date=$2::date
          WHERE ela.tenant_id=$3 AND ela.user_id=$1
            AND ela.cancelled_at IS NULL
            AND ela.effective_from <= $4::date
            AND (ela.effective_to IS NULL OR ela.effective_to >= $4::date)
            ${typeVisibilityFilter(policyReady)}
          ORDER BY lt.key`,
        [userId, fyStart, tenantId, today]
      )
      : await req.db.query(
        `SELECT ${balanceProjectionCols(policyReady, false)}
           FROM anvatrix.leave_types lt
           LEFT JOIN anvatrix.leave_balances lb
             ON lb.tenant_id=lt.tenant_id AND lb.leave_type_id=lt.id
            AND lb.user_id=$1 AND lb.fy_start_date=$2::date
          WHERE lt.tenant_id=$3${typeVisibilityFilter(policyReady)}
          ORDER BY lt.key`,
        [userId, fyStart, tenantId]
      );
    return res.json({ fy_start_date: fyStart, balances: rows });
  } catch (e) { return next(e); }
});

// ── GET /v1/leave/balance/user/:id — Day-3 (moved from Day 7): one employee's per-type balances for
// the current FY. Admin/manager ONLY; branch-guarded to the target (bm out-of-branch incl null/null
// → 404 so the id can't be probed). Mirrors GET /balance EXACTLY (same read-only projection — never
// writes on a GET) but bound to :id instead of req.auth.userId. This is what lets Day 7's Leave tab
// show a colleague's balances. Distinct path from /balance and /balance/summary (no route collision).
router.get('/balance/user/:id', readLimiter, authRequired, tenantContext,
  requireRole(...LEAVE_READ_OTHER_ROLES), async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
      const { tenantId } = req.auth;
      const targetUserId = req.params.id;
      const employee = await loadEmployeeForCaller(req.db, req.auth, targetUserId);
      if (!employee) return res.status(404).json({ error: 'not_found' });

      const settings = await tenantSettings(req.db, tenantId);
      const today = (await req.db.query(
        "SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata')::date, 'YYYY-MM-DD') AS d"
      )).rows[0].d;
      const fyStart = getLeaveFyStart(today, settings);
      const policyReady = await leavePolicyReady(req.db);
      const assignmentsReady = await leaveAssignmentsReady(req.db);
      const { rows } = assignmentsReady
        ? await req.db.query(
          `SELECT ${balanceProjectionCols(policyReady, true)}
             FROM anvatrix.employee_leave_assignments ela
             JOIN anvatrix.leave_types lt
               ON lt.tenant_id=ela.tenant_id AND lt.id=ela.leave_type_id
             LEFT JOIN anvatrix.leave_balances lb
               ON lb.tenant_id=ela.tenant_id AND lb.leave_type_id=ela.leave_type_id
              AND lb.user_id=ela.user_id AND lb.fy_start_date=$2::date
            WHERE ela.tenant_id=$3 AND ela.user_id=$1
              AND ela.cancelled_at IS NULL
              AND ela.effective_from <= $4::date
              AND (ela.effective_to IS NULL OR ela.effective_to >= $4::date)
              ${typeVisibilityFilter(policyReady)}
            ORDER BY lt.key`,
          [targetUserId, fyStart, tenantId, today]
        )
        : await req.db.query(
          `SELECT ${balanceProjectionCols(policyReady, false)}
             FROM anvatrix.leave_types lt
             LEFT JOIN anvatrix.leave_balances lb
               ON lb.tenant_id=lt.tenant_id AND lb.leave_type_id=lt.id
              AND lb.user_id=$1 AND lb.fy_start_date=$2::date
            WHERE lt.tenant_id=$3${typeVisibilityFilter(policyReady)}
            ORDER BY lt.key`,
          [targetUserId, fyStart, tenantId]
        );
      return res.json({ fy_start_date: fyStart, balances: rows });
    } catch (e) { return next(e); }
  });

// ── GET /v1/leave/balance/summary — the ADMIN report: every active employee × type for the
// current FY. READ-ONLY (byte-identical projection to GET /balance). req.db ONLY (RLS — adminPool
// would leak balances across tenants). RBAC: admin/super_admin tenant-wide (optional ?branch_id);
// manager FORCE-scoped to their own branch (a crafted ?branch_id is ignored; null → 400).
// +pending_days = committed-but-not-deducted exposure (pending requests filing into this FY). ──
router.get('/balance/summary', readLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const { tenantId, role, branchId: authBranchId } = req.auth;
      const parsed = balanceSummarySchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      let branchId = null;
      if (role === 'manager') {
        if (authBranchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
        branchId = authBranchId; // server-forced; a crafted ?branch_id can't widen scope
      } else {
        branchId = parsed.data.branch_id ?? null; // null → tenant-wide
      }
      const settings = await tenantSettings(req.db, tenantId);
      const today = (await req.db.query(
        "SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata')::date, 'YYYY-MM-DD') AS d"
      )).rows[0].d;
      const fyStart = parsed.data.fy_start ?? getLeaveFyStart(today, settings);

      const params = [tenantId, fyStart];
      let branchClause = '';
      if (branchId != null) {
        params.push(branchId);
        branchClause = ` AND u.branch_id = $${params.length}`;
      }
      const policyReady = await leavePolicyReady(req.db);
      const assignmentsReady = await leaveAssignmentsReady(req.db);
      let rows;
      if (assignmentsReady) {
        params.push(today);
        const asOfParam = `$${params.length}`;
        ({ rows } = await req.db.query(
          `SELECT u.id AS user_id, u.name AS employee_name, u.emp_code AS employee_code,
                  b.name AS branch_name,
                  lt.key AS leave_type_key, lt.name AS leave_type_name,
                  ela.accrual_pattern, ela.entitlement_amount, ela.is_flexible_off,
                  lt.gender_restriction, lt.is_paid,
                  ${balanceMathCols(true)},
                  COALESCE((SELECT SUM(lr.total_days) FROM anvatrix.leave_requests lr
                             WHERE lr.tenant_id=u.tenant_id AND lr.user_id=u.id
                               AND lr.leave_type_id=lt.id AND lr.status='pending'
                               AND lr.from_date >= $2::date
                               AND lr.from_date < ($2::date + INTERVAL '1 year')), 0) AS pending_days
             FROM anvatrix.users u
             JOIN anvatrix.employee_leave_assignments ela
               ON ela.tenant_id=u.tenant_id AND ela.user_id=u.id
               AND ela.cancelled_at IS NULL
               AND ela.effective_from <= ${asOfParam}::date
              AND (ela.effective_to IS NULL OR ela.effective_to >= ${asOfParam}::date)
             JOIN anvatrix.leave_types lt
               ON lt.tenant_id=ela.tenant_id AND lt.id=ela.leave_type_id
             LEFT JOIN anvatrix.branches b ON b.id=u.branch_id AND b.tenant_id=u.tenant_id
             LEFT JOIN anvatrix.leave_balances lb
               ON lb.tenant_id=ela.tenant_id AND lb.leave_type_id=ela.leave_type_id
              AND lb.user_id=u.id AND lb.fy_start_date=$2::date
            WHERE u.tenant_id=$1 AND u.is_active AND u.role <> 'super_admin'
              ${typeVisibilityFilter(policyReady)}${branchClause}
            ORDER BY u.name, lt.key`, params));
      } else {
        ({ rows } = await req.db.query(
          `SELECT u.id AS user_id, u.name AS employee_name, u.emp_code AS employee_code,
                  b.name AS branch_name,
                  lt.key AS leave_type_key, lt.name AS leave_type_name,
                  lt.accrual_pattern, lt.default_annual_quota AS entitlement_amount,
                  FALSE AS is_flexible_off, lt.gender_restriction, lt.is_paid,
                  ${balanceMathCols(false)},
                  COALESCE((SELECT SUM(lr.total_days) FROM anvatrix.leave_requests lr
                             WHERE lr.tenant_id=u.tenant_id AND lr.user_id=u.id
                               AND lr.leave_type_id=lt.id AND lr.status='pending'
                               AND lr.from_date >= $2::date
                               AND lr.from_date < ($2::date + INTERVAL '1 year')), 0) AS pending_days
             FROM anvatrix.users u
             CROSS JOIN anvatrix.leave_types lt
             LEFT JOIN anvatrix.branches b ON b.id=u.branch_id AND b.tenant_id=u.tenant_id
             LEFT JOIN anvatrix.leave_balances lb
               ON lb.tenant_id=lt.tenant_id AND lb.leave_type_id=lt.id
              AND lb.user_id=u.id AND lb.fy_start_date=$2::date
            WHERE u.tenant_id=$1 AND u.is_active AND u.role <> 'super_admin'
              AND lt.tenant_id=$1${typeVisibilityFilter(policyReady)}${branchClause}
            ORDER BY u.name, lt.key`, params));
      }
      return res.json({ fy_start_date: fyStart, rows });
    } catch (e) { return next(e); }
  });

// ── GET /v1/leave/requests/:id — a single request (the deep-link / detail target). Role-scoped:
// the requester sees their own; an approver (admin / manager own-branch / routed manager)
// sees what they can act on; everyone else 404 (not 403) so an id can't be probed. ──
router.get('/requests/:id', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const { userId, role, branchId } = req.auth;
    const row = (await req.db.query(
      `SELECT ${LEAVE_COLS}, u.name AS employee_name, u.emp_code AS employee_code,
              b.name AS branch_name, dept.name AS department_name, desig.name AS designation_name,
              u.reporting_to_user_id, u.branch_id AS requester_branch_id, b.manager_user_id
         FROM anvatrix.leave_requests lr
         JOIN anvatrix.users u ON u.id = lr.user_id
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = lr.tenant_id
         LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = lr.tenant_id
         LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = lr.tenant_id
         LEFT JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id AND lt.tenant_id = lr.tenant_id
        WHERE lr.id = $1`,
      [req.params.id]
    )).rows[0];
    if (!row) return res.status(404).json({ error: 'request_not_found' });

    let ok = role === 'super_admin' || role === 'admin';
    if (!ok && role === 'manager') ok = branchId != null && row.requester_branch_id === branchId;
    if (!ok) {
      ok = row.user_id === userId
        || row.reporting_to_user_id === userId
        || (row.reporting_to_user_id == null && row.manager_user_id === userId);
    }
    if (!ok) return res.status(404).json({ error: 'request_not_found' });

    delete row.reporting_to_user_id;
    delete row.requester_branch_id;
    delete row.manager_user_id;
    return res.json(row);
  } catch (e) { return next(e); }
});

// Load a request + the requester's routing info for authz on decide/cancel. lt.is_paid rides
// along so approve can skip the balance re-validation for unpaid (no-cap) types. Deliberately
// NO is_active/SYS filter here — a request filed while its type was active stays decidable.
async function loadRequest(db, id) {
  return (await db.query(
    `SELECT lr.id, lr.user_id, lr.leave_type_id, lr.status, lr.total_days,
            to_char(lr.from_date,'YYYY-MM-DD') AS from_date,
            u.reporting_to_user_id, u.branch_id, b.manager_user_id, lt.is_paid
       FROM anvatrix.leave_requests lr
       JOIN anvatrix.users u ON u.id = lr.user_id
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
       LEFT JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id
      WHERE lr.id = $1`,
    [id]
  )).rows[0];
}

// ── POST /v1/leave/requests/:id/decide — manager approve/reject ───────────────────
router.post('/requests/:id/decide', writeLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    try {
      if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
      const parsed = decisionSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
      const { decision, note } = parsed.data;
      if (decision === 'reject' && !(note && note.trim())) {
        return res.status(400).json({ error: 'note_required_on_reject' });
      }
      const { tenantId, userId, role, branchId } = req.auth;

      const lr = await loadRequest(req.db, req.params.id);
      if (!lr) return res.status(404).json({ error: 'request_not_found' });
      if (lr.user_id === userId) return res.status(403).json({ error: 'cannot_approve_own_request' });

      // authz — admins any; manager own-branch; else must be the routed approver. 404 (not
      // 403) when out of scope so an id can't be probed.
      let ok = role === 'super_admin' || role === 'admin';
      if (!ok && role === 'manager') ok = branchId != null && lr.branch_id === branchId;
      if (!ok) ok = lr.reporting_to_user_id === userId || (lr.reporting_to_user_id == null && lr.manager_user_id === userId);
      if (!ok) return res.status(404).json({ error: 'request_not_found' });

      if (decision === 'reject') {
        const upd = await req.db.query(
          `UPDATE anvatrix.leave_requests
              SET status='rejected', approved_by_user_id=$2, approved_at=now(),
                  rejected_reason=$3, updated_at=now()
            WHERE id=$1 AND status='pending' RETURNING id`,
          [req.params.id, userId, note.trim()]
        );
        if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
        await notifySafe(req, async () => {
          const meta = await leaveMeta(req.db, req.params.id);
          await notifyLeave(req, {
            recipients: [lr.user_id],
            eventType: LEAVE_EVENTS.decided,
            title: 'Leave rejected',
            body: `Your leave (${rangeLabel(meta)}) was rejected. Reason: ${note.trim()}`,
            deepLink: `anvatrix://leave/${req.params.id}`,
            payload: { leave_request_id: req.params.id, final_status: 'rejected' },
          });
        });
        return res.json({ id: req.params.id, status: 'rejected' });
      }

      // approve — re-validate the balance AT approve time (it may have dropped), under the
      // per-(tenant,user,type,fy) lock so two different requests can't collectively overdraw.
      // Unpaid (is_paid=false) types skip the gate — no cap (see POST /requests) — but keep
      // the lock so the used += below never races a concurrent cancel's re-credit.
      const fyStart = getLeaveFyStart(lr.from_date, await tenantSettings(req.db, tenantId));
      await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
        [`leave-bal:${tenantId}:${lr.user_id}:${lr.leave_type_id}:${fyStart}`]);
      if (lr.is_paid !== false) {
        const available = Number((await req.db.query(
          `SELECT COALESCE(closing,0) AS available FROM anvatrix.leave_balances
            WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date=$4::date FOR UPDATE`,
          [tenantId, lr.user_id, lr.leave_type_id, fyStart]
        )).rows[0]?.available ?? 0);
        if (available < Number(lr.total_days)) {
          return res.status(422).json({ error: 'insufficient_balance', available, requested: Number(lr.total_days) });
        }
      }
      const upd = await req.db.query(
        `UPDATE anvatrix.leave_requests
            SET status='approved', approved_by_user_id=$2, approved_at=now(), updated_at=now()
          WHERE id=$1 AND status='pending' RETURNING id`,
        [req.params.id, userId]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
      await req.db.query(
        `UPDATE anvatrix.leave_balances SET used = used + $5, updated_at=now()
          WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date=$4::date`,
        [tenantId, lr.user_id, lr.leave_type_id, fyStart, Number(lr.total_days)]
      );
      await notifySafe(req, async () => {
        const meta = await leaveMeta(req.db, req.params.id);
        await notifyLeave(req, {
          recipients: [lr.user_id],
          eventType: LEAVE_EVENTS.decided,
          title: 'Leave approved',
          body: `Your leave (${rangeLabel(meta)}, ${Number(lr.total_days)} day${Number(lr.total_days) === 1 ? '' : 's'}) was approved.`,
          deepLink: `anvatrix://leave/${req.params.id}`,
          payload: { leave_request_id: req.params.id, final_status: 'approved' },
        });
      });
      return res.json({ id: req.params.id, status: 'approved' });
    } catch (e) { return next(e); }
  });

// ── POST /v1/leave/bulk/decide — bulk approve/reject (single-tier, terminal · Day 4 / B1·B2) ──
// Mirrors the single /decide guards per id (SoD cannot_approve_own_request, role/branch/reporting
// authz, CAS pending→approved/rejected, balance re-validate + used += days on approve). Single-tier
// so the bulk button is a plain "Approve N" / "Reject N" (no tier ambiguity, unlike corrections).
// 207 mixed / 200 all-ok / never 5xx for a per-id business failure (each id in its own SAVEPOINT).
// Bulk REJECT requires a note up front, recorded as rejected_reason on EVERY rejected row.
const bulkLeaveDecisionSchema = z.object({
  ids: z.array(idSchema).min(1).max(200),
  decision: z.enum(['approve', 'reject']),
  note: z.string().trim().max(1000).optional(),
}).strict();

router.post('/bulk/decide', writeLimiter, authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    try {
      const parsed = bulkLeaveDecisionSchema.safeParse(req.body);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      const { ids, decision, note } = parsed.data;
      if (decision === 'reject' && !(note && note.trim()))
        return res.status(400).json({ error: 'note_required_on_reject' });
      const { tenantId, userId, role, branchId } = req.auth;
      const settings = await tenantSettings(req.db, tenantId);

      const results = [];
      let okCount = 0;
      for (let i = 0; i < ids.length; i += 1) {
        const id = ids[i];
        const sp = `bulk_leave_${i}`;
        await req.db.query(`SAVEPOINT ${sp}`);
        try {
          const lr = await loadRequest(req.db, id);
          if (!lr) { results.push({ id, ok: false, error: 'request_not_found' }); await req.db.query(`ROLLBACK TO SAVEPOINT ${sp}`); continue; }
          // Per-id SoD — never decide your OWN request.
          if (lr.user_id === userId) { results.push({ id, ok: false, error: 'cannot_approve_own_request' }); await req.db.query(`ROLLBACK TO SAVEPOINT ${sp}`); continue; }
          // Per-id authz — admins any; manager own-branch; else routed approver.
          let ok = role === 'super_admin' || role === 'admin';
          if (!ok && role === 'manager') ok = branchId != null && lr.branch_id === branchId;
          if (!ok) ok = lr.reporting_to_user_id === userId || (lr.reporting_to_user_id == null && lr.manager_user_id === userId);
          if (!ok) { results.push({ id, ok: false, error: 'request_not_found' }); await req.db.query(`ROLLBACK TO SAVEPOINT ${sp}`); continue; }

          if (decision === 'reject') {
            const upd = await req.db.query(
              `UPDATE anvatrix.leave_requests
                  SET status='rejected', approved_by_user_id=$2, approved_at=now(),
                      rejected_reason=$3, updated_at=now()
                WHERE id=$1 AND status='pending' RETURNING id`,
              [id, userId, note.trim()]
            );
            if (upd.rowCount === 0) { results.push({ id, ok: false, error: 'invalid_state' }); await req.db.query(`ROLLBACK TO SAVEPOINT ${sp}`); continue; }
            results.push({ id, ok: true, status: 'rejected' }); okCount += 1;
            await req.db.query(`RELEASE SAVEPOINT ${sp}`);
            continue;
          }

          // approve — re-validate the balance under the per-(tenant,user,type,fy) lock.
          // Unpaid types skip the gate (no cap), mirroring the single /decide exactly.
          const fyStart = getLeaveFyStart(lr.from_date, settings);
          await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
            [`leave-bal:${tenantId}:${lr.user_id}:${lr.leave_type_id}:${fyStart}`]);
          if (lr.is_paid !== false) {
            const available = Number((await req.db.query(
              `SELECT COALESCE(closing,0) AS available FROM anvatrix.leave_balances
                WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date=$4::date FOR UPDATE`,
              [tenantId, lr.user_id, lr.leave_type_id, fyStart]
            )).rows[0]?.available ?? 0);
            if (available < Number(lr.total_days)) { results.push({ id, ok: false, error: 'insufficient_balance' }); await req.db.query(`ROLLBACK TO SAVEPOINT ${sp}`); continue; }
          }
          const upd = await req.db.query(
            `UPDATE anvatrix.leave_requests
                SET status='approved', approved_by_user_id=$2, approved_at=now(), updated_at=now()
              WHERE id=$1 AND status='pending' RETURNING id`,
            [id, userId]
          );
          if (upd.rowCount === 0) { results.push({ id, ok: false, error: 'invalid_state' }); await req.db.query(`ROLLBACK TO SAVEPOINT ${sp}`); continue; }
          await req.db.query(
            `UPDATE anvatrix.leave_balances SET used = used + $5, updated_at=now()
              WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date=$4::date`,
            [tenantId, lr.user_id, lr.leave_type_id, fyStart, Number(lr.total_days)]
          );
          results.push({ id, ok: true, status: 'approved' }); okCount += 1;
          await req.db.query(`RELEASE SAVEPOINT ${sp}`);
        } catch (e) {
          await req.db.query(`ROLLBACK TO SAVEPOINT ${sp}`).catch(() => {});
          results.push({ id, ok: false, error: e.code || 'decide_failed' });
        }
      }

      const failed = ids.length - okCount;
      return res.status(failed > 0 ? 207 : 200).json({ ok: okCount, failed, results });
    } catch (e) { return next(e); }
  });

// ── POST /v1/leave/requests/:id/cancel — employee cancels their OWN request ───────
router.post('/requests/:id/cancel', writeLimiter, authRequired, tenantContext, async (req, res, next) => {
  try {
    if (!idSchema.safeParse(req.params.id).success) return res.status(400).json({ error: 'invalid_id' });
    const { tenantId, userId } = req.auth;

    const lr = await loadRequest(req.db, req.params.id);
    if (!lr) return res.status(404).json({ error: 'request_not_found' });
    if (lr.user_id !== userId) return res.status(404).json({ error: 'request_not_found' }); // only your own

    if (lr.status === 'pending') {
      const upd = await req.db.query(
        `UPDATE anvatrix.leave_requests SET status='withdrawn', updated_at=now()
          WHERE id=$1 AND status='pending' RETURNING id`,
        [req.params.id]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
      await notifySafe(req, async () => {
        const meta = await leaveMeta(req.db, req.params.id);
        await notifyLeave(req, {
          recipients: await leaveManagerRecipients(req.db, req.params.id),
          eventType: LEAVE_EVENTS.decided,
          title: 'Leave request withdrawn',
          body: `${meta.employee_name ?? 'An employee'} withdrew their leave request (${rangeLabel(meta)}).`,
          deepLink: `anvatrix://leave/${req.params.id}`,
          payload: { leave_request_id: req.params.id, final_status: 'withdrawn' },
        });
      });
      return res.json({ id: req.params.id, status: 'withdrawn' });
    }

    if (lr.status === 'approved') {
      const fyStart = getLeaveFyStart(lr.from_date, await tenantSettings(req.db, tenantId));
      await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
        [`leave-bal:${tenantId}:${lr.user_id}:${lr.leave_type_id}:${fyStart}`]);
      const upd = await req.db.query(
        `UPDATE anvatrix.leave_requests SET status='cancelled', updated_at=now()
          WHERE id=$1 AND status='approved' RETURNING id`,
        [req.params.id]
      );
      if (upd.rowCount === 0) return res.status(409).json({ error: 'invalid_state' });
      // Re-credit the deducted days (GREATEST guards a double-cancel race).
      await req.db.query(
        `UPDATE anvatrix.leave_balances SET used = GREATEST(used - $5, 0), updated_at=now()
          WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3 AND fy_start_date=$4::date`,
        [tenantId, lr.user_id, lr.leave_type_id, fyStart, Number(lr.total_days)]
      );
      await notifySafe(req, async () => {
        const meta = await leaveMeta(req.db, req.params.id);
        await notifyLeave(req, {
          recipients: await leaveManagerRecipients(req.db, req.params.id),
          eventType: LEAVE_EVENTS.decided,
          title: 'Approved leave cancelled',
          body: `${meta.employee_name ?? 'An employee'} cancelled their approved leave (${rangeLabel(meta)}).`,
          deepLink: `anvatrix://leave/${req.params.id}`,
          payload: { leave_request_id: req.params.id, final_status: 'cancelled' },
        });
      });
      return res.json({ id: req.params.id, status: 'cancelled' });
    }

    return res.status(409).json({ error: 'invalid_state' }); // already terminal
  } catch (e) { return next(e); }
});

router.__test = {
  leaveQueueSchema,
  leaveFilterOptionsSchema,
  buildLeaveRequestsFilter,
  buildLeaveListSql,
  buildLeaveCountSql,
  buildLeaveExportSql,
  buildLeaveFilterOptionsQueries,
};

module.exports = router;
