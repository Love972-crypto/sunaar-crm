// ============================================================================
// Leave-type policy CRUD — the tenant-configurable leave catalogue (G8 / Epic A8)
// ============================================================================
//   GET    /v1/leave/types       list (manager-tier read) + usage counts, ?active filter
//   POST   /v1/leave/types      create a custom type (admin-tier)
//   PATCH  /v1/leave/types/:id  partial update (admin-tier; key IMMUTABLE; is_active toggle
//                               = deactivate/reactivate for company-authored policies)
//   DELETE /v1/leave/types/:id  soft-deactivate (is_active=false) — same as PATCH {is_active:false}
//
// Mounted at /v1/leave/types (server.js, BEFORE the /v1/leave mount). Mirrors shifts.js
// structurally (WRITE_COLS loop, guarded UPDATE, 23505→409).
//
// Design rules (locked 2026-07-03):
//   • `key` is immutable post-create — it is the stable identity muster/CSV/reports render;
//     `name` is the relabel path. The PATCH schema structurally omits `key` (.strict() 400s it).
//   • The 'SYS_' key prefix is RESERVED for internal types (SYS_ADJ_PL / SYS_ADJ_LWP, written
//     by attendance.js ensureSystemLeaveType). They are invisible to this whole surface:
//     excluded from GET, un-creatable (400 reserved_key), and PATCH/DELETE 404 on them
//     (404 not 403 — the id can't be probed, matching leave.js's scope-probe convention).
//   • Deactivate is a soft flag (a company genuinely stops giving a type mid-year). COMP_OFF
//     may be archived when the company does not use comp-off, but its reserved row can never be
//     hard-deleted. Reads gate everything else: new requests/balance chips/accrual stop; history,
//     pending decisions and payroll keep working off the existing rows.
//   • After migrate-leave-assignments.sql, type policy fields are defaults for new assignments;
//     an employee's effective-dated assignment is the resolved contract and is never rewritten
//     by a type PATCH. The old immediate annual-quota delta remains only in the pre-migration
//     compatibility path.
//   • per_present_days ⇔ accrual_every_n_present_days pairing is enforced on the MERGED
//     (stored + patch) row, not the patch alone; switching a type off the earned pattern
//     auto-nulls N so stale divisors can't linger.
// ============================================================================

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { getLeaveFyStart } = require('../services/dateUtils');
const {
  findClaimedRunsForRange,
  getTenantLocalMonth,
  listOpenCreditMonths,
  lockAccrualMonth,
  postMonthlyCredits,
  reverseOpenMonthlyCredits,
} = require('../services/leaveMonthlyCredits');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// Uppercase, digits, underscore; starts with a letter; ≤20 chars. (Seeded legacy keys like
// 'PtL' predate this and are never re-validated — the rule applies to NEW custom types only.)
const KEY_RE = /^[A-Z][A-Z0-9_]{0,19}$/;

// The reserved-prefix filter every read/write on this surface applies. LIKE's default escape
// is backslash, so 'SYS\_%' matches a literal underscore (not the _ wildcard).
const NOT_SYS = "key NOT LIKE 'SYS\\_%'";

// Patterns an admin can assign. 'on_earn' (comp-off) is deliberately absent — comp-off credits
// come from the payroll off-day-worked flow, not generic policy config.
// DEFERRED (V1 scope cut, 2026-07-03): a 'weekly' credit pattern ("1 leave per week"). Monthly
// covers the common "N per month" ask (quota N×12); per_present_days (N≈6) approximates a weekly
// cadence but counts PRESENT days, not calendar weeks. Add 'weekly' here + a sweeper branch if a
// tenant genuinely needs calendar-week credits.
const PATTERNS = ['monthly', 'annual', 'on_join', 'per_present_days'];

// ── pre-migration gate ─────────────────────────────────────────────────────────
// The whole surface needs the migrate-leave-policy.sql columns. Cached once-true
// (mirrors fnf.js encashableColReady, plus the once-true latch the sweepers use).
let policyColsReady = false;
async function leavePolicyReady(db) {
  if (policyColsReady) return true;
  const { rows } = await db.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='leave_types'
        AND column_name='accrual_every_n_present_days'`
  );
  policyColsReady = rows.length > 0;
  return policyColsReady;
}

let assignmentColsReady = false;
async function leaveAssignmentsReady(db) {
  if (assignmentColsReady) return true;
  const { rows } = await db.query(
    `SELECT to_regclass('anvatrix.employee_leave_assignments') IS NOT NULL
              AND to_regclass('anvatrix.leave_assignment_monthly_credits') IS NOT NULL
              AND EXISTS (
                SELECT 1 FROM information_schema.columns
                 WHERE table_schema='anvatrix' AND table_name='leave_types'
                   AND column_name='default_entitlement_amount'
              )
              AND EXISTS (
                SELECT 1 FROM information_schema.columns
                 WHERE table_schema='anvatrix' AND table_name='employee_leave_assignments'
                   AND column_name='cancelled_at'
              ) AS ready`
  );
  assignmentColsReady = rows[0]?.ready === true;
  return assignmentColsReady;
}

// Hard deletion must never infer safety from the broader assignment feature gate. The
// parent-row FOR UPDATE race proof depends on each child having an exact, validated,
// non-deferrable tenant/type FK with ON DELETE RESTRICT. Keep this check uncached and exact:
// a missing/drifted FK must hide deletion and make the destructive endpoint return 503.
async function leaveDeleteSafetyReady(db) {
  const { rows } = await db.query(
    `SELECT (
       SELECT count(*) = 4
         FROM (VALUES
           ('leave_requests', 'leave_requests_tenant_leave_type_fk'),
           ('leave_balances', 'leave_balances_tenant_leave_type_fk'),
           ('employee_leave_assignments', 'ela_tenant_leave_type_fk'),
           ('leave_assignment_monthly_credits', 'lamc_tenant_leave_type_fk')
         ) AS expected(table_name, constraint_name)
        WHERE EXISTS (
          SELECT 1
            FROM pg_constraint AS fk
           WHERE fk.conrelid=to_regclass(format('anvatrix.%I', expected.table_name))
             AND fk.conname=expected.constraint_name
             AND fk.contype='f'
             AND fk.confrelid='anvatrix.leave_types'::regclass
             AND fk.confdeltype='r'
             AND fk.confupdtype='a'
             AND fk.confmatchtype='s'
             AND NOT fk.condeferrable
             AND NOT fk.condeferred
             AND fk.convalidated
             AND fk.conkey=ARRAY[
               (SELECT a.attnum FROM pg_attribute AS a
                 WHERE a.attrelid=fk.conrelid AND a.attname='tenant_id'
                   AND a.attnum>0 AND NOT a.attisdropped),
               (SELECT a.attnum FROM pg_attribute AS a
                 WHERE a.attrelid=fk.conrelid AND a.attname='leave_type_id'
                   AND a.attnum>0 AND NOT a.attisdropped)
             ]::SMALLINT[]
             AND fk.confkey=ARRAY[
               (SELECT a.attnum FROM pg_attribute AS a
                 WHERE a.attrelid=fk.confrelid AND a.attname='tenant_id'
                   AND a.attnum>0 AND NOT a.attisdropped),
               (SELECT a.attnum FROM pg_attribute AS a
                 WHERE a.attrelid=fk.confrelid AND a.attname='id'
                   AND a.attnum>0 AND NOT a.attisdropped)
             ]::SMALLINT[]
        )
     ) AS ready`
  );
  return rows[0]?.ready === true;
}

async function compOffPolicyColumnsReady(db) {
  const { rows } = await db.query(
    `SELECT count(*)::int = 4 AS ready
       FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='leave_types'
        AND column_name IN (
          'default_entitlement_amount', 'is_flexible_off', 'is_compoff', 'is_encashable'
        )`
  );
  return rows[0]?.ready === true;
}

const derivedEntitlementSql = `CASE
  WHEN lt.accrual_pattern = 'monthly' THEN ROUND(lt.default_annual_quota / 12.0, 2)
  WHEN lt.accrual_pattern = 'quarterly' THEN ROUND(lt.default_annual_quota / 4.0, 2)
  WHEN lt.accrual_pattern IN ('per_present_days','on_earn') THEN 1::numeric
  ELSE lt.default_annual_quota END`;

// Permanent deletion is deliberately stricter than the card's informational
// `assigned_count`: that count covers only currently-effective assignments. A
// future, ended, or cancelled assignment, any balance row, request, or monthly
// credit is still audit history and therefore keeps the type. COMP_OFF is the only
// payroll-owned identity that generic leave CRUD cannot safely recreate.
const SYSTEM_LEAVE_KEYS = new Set(['COMP_OFF']);
const canDeleteSql = (deleteSafetyReady) => deleteSafetyReady ? `(
  NOT lt.is_active
  AND lt.key <> 'COMP_OFF'
  AND NOT EXISTS (
    SELECT 1 FROM anvatrix.leave_requests lr
     WHERE lr.tenant_id=lt.tenant_id AND lr.leave_type_id=lt.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM anvatrix.employee_leave_assignments ela
     WHERE ela.tenant_id=lt.tenant_id AND ela.leave_type_id=lt.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM anvatrix.leave_assignment_monthly_credits lamc
     WHERE lamc.tenant_id=lt.tenant_id AND lamc.leave_type_id=lt.id
  )
  AND NOT EXISTS (
    SELECT 1 FROM anvatrix.leave_balances lb
     WHERE lb.tenant_id=lt.tenant_id AND lb.leave_type_id=lt.id
  )
)` : 'FALSE';

const leaveTypeCols = (assignmentsReady, deleteSafetyReady = false) => `lt.id, lt.key, lt.name, lt.is_paid, lt.is_active,
  lt.default_annual_quota,
  ${assignmentsReady ? 'lt.default_entitlement_amount' : derivedEntitlementSql + ' AS default_entitlement_amount'},
  ${assignmentsReady ? 'lt.is_flexible_off' : 'FALSE AS is_flexible_off'},
  lt.accrual_pattern, lt.accrual_every_n_present_days,
  lt.requires_doc_above_days, lt.gender_restriction, lt.min_service_months, lt.created_at,
  ${assignmentsReady ? `(SELECT count(*)::int FROM anvatrix.employee_leave_assignments ela
     WHERE ela.tenant_id = lt.tenant_id AND ela.leave_type_id = lt.id
       AND ela.cancelled_at IS NULL
       AND ela.effective_from <= (now() AT TIME ZONE 'Asia/Kolkata')::date
       AND (ela.effective_to IS NULL OR ela.effective_to >= (now() AT TIME ZONE 'Asia/Kolkata')::date))`
    : '0::int'} AS assigned_count,
  (SELECT count(*)::int FROM anvatrix.leave_requests lr
     WHERE lr.tenant_id = lt.tenant_id AND lr.leave_type_id = lt.id) AS requests_count,
  (SELECT count(*)::int FROM anvatrix.leave_requests lr
     WHERE lr.tenant_id = lt.tenant_id AND lr.leave_type_id = lt.id
       AND lr.status = 'pending') AS pending_count,
  ${canDeleteSql(deleteSafetyReady)} AS can_delete`;

const baseShape = {
  name: z.string().trim().min(1).max(120),
  is_paid: z.boolean(),
  is_active: z.boolean(),
  default_annual_quota: z.number().min(0).max(365),
  default_entitlement_amount: z.number().min(0).max(365),
  is_flexible_off: z.boolean(),
  accrual_pattern: z.enum(PATTERNS),
  accrual_every_n_present_days: z.number().int().min(1).max(365).nullable(),
  requires_doc_above_days: z.number().min(0).max(365).nullable(),
  gender_restriction: z.enum(['male', 'female']).nullable(),
  min_service_months: z.number().int().min(0).max(600),
};

const createSchema = z.object({
  key: z.string().trim().regex(KEY_RE, 'A-Z / 0-9 / _ only, starting with a letter, max 20'),
  ...baseShape,
  is_paid: baseShape.is_paid.optional(),                      // default true
  is_active: baseShape.is_active.optional(),                  // default true
  default_annual_quota: baseShape.default_annual_quota.optional(),
  default_entitlement_amount: baseShape.default_entitlement_amount.optional(),
  is_flexible_off: baseShape.is_flexible_off.optional(),
  accrual_every_n_present_days: baseShape.accrual_every_n_present_days.optional(),
  requires_doc_above_days: baseShape.requires_doc_above_days.optional(),
  gender_restriction: baseShape.gender_restriction.optional(),
  min_service_months: baseShape.min_service_months.optional(), // default 0
}).strict().superRefine((v, ctx) => {
  if (v.default_entitlement_amount === undefined && v.default_annual_quota === undefined) {
    ctx.addIssue({ code: 'custom', message: 'default_entitlement_amount is required' });
  }
});

// `key` structurally absent → immutable (a PATCH sending it 400s via .strict()).
const patchSchema = z.object(baseShape).partial().strict();

const ymd = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, 'expected YYYY-MM-DD');
const assignmentListSchema = z.object({
  search: z.string().trim().max(160).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(50),
}).strict();
const assignmentWriteSchema = z.object({
  user_ids: z.array(z.string().uuid()).min(1).max(200)
    .refine((ids) => new Set(ids).size === ids.length, 'duplicate user_ids'),
  entitlement_amount: z.number().min(0).max(365),
  effective_from: ymd,
  effective_to: ymd.nullable().optional(),
}).strict().superRefine((v, ctx) => {
  if (v.effective_to != null && v.effective_to < v.effective_from) {
    ctx.addIssue({ code: 'custom', message: 'effective_to is before effective_from' });
  }
});
const assignmentEndSchema = z.object({
  user_ids: z.array(z.string().uuid()).min(1).max(200)
    .refine((ids) => new Set(ids).size === ids.length, 'duplicate user_ids'),
  effective_to: ymd,
}).strict();

// per_present_days needs N ≥ 1; every other pattern must not carry one. Validated on the
// MERGED row so a partial PATCH can't break the pairing.
function patternPairingError(merged) {
  const earned = merged.accrual_pattern === 'per_present_days';
  const n = merged.accrual_every_n_present_days;
  if (earned && !(Number(n) >= 1)) {
    return 'accrual_every_n_present_days (>= 1) is required for per_present_days';
  }
  if (earned && Number(merged.default_entitlement_amount) !== 1) {
    return 'per_present_days always grants exactly 1 day per completed attendance unit';
  }
  if (merged.accrual_pattern === 'monthly'
      && Number(merged.default_entitlement_amount) > 31) {
    return 'monthly default_entitlement_amount must be between 0 and 31';
  }
  return null;
}

const WRITE_COLS = ['name', 'is_paid', 'is_active', 'default_annual_quota', 'accrual_pattern',
  'accrual_every_n_present_days', 'requires_doc_above_days', 'gender_restriction',
  'min_service_months'];

function entitlementFromLegacy(pattern, annualQuota) {
  const q = Number(annualQuota) || 0;
  if (pattern === 'monthly') return Math.round((q / 12) * 100) / 100;
  if (pattern === 'quarterly') return Math.round((q / 4) * 100) / 100;
  if (['per_present_days', 'on_earn'].includes(pattern)) return 1;
  return q;
}

function legacyQuotaFromEntitlement(pattern, amount, current = 0) {
  if (pattern === 'monthly') return Math.round(Number(amount) * 1200) / 100;
  if (pattern === 'quarterly') return Math.round(Number(amount) * 400) / 100;
  if (['annual', 'on_join'].includes(pattern)) return Number(amount);
  return Number(current) || 0;
}

function flexiblePolicyError(row) {
  if (row.is_flexible_off === true && (row.is_paid !== true || row.accrual_pattern !== 'monthly')) {
    return 'is_flexible_off requires a paid monthly leave type';
  }
  return null;
}

// COMP_OFF is consumed by payroll by its reserved key. Admins may relabel it, archive it,
// restore it, or adjust eligibility metadata, but generic edits cannot change its accounting
// contract. A restore atomically reconciles every critical column before reactivation.
const SYSTEM_POLICY_FIELDS = Object.freeze({
  COMP_OFF: Object.freeze({
    is_paid: true,
    default_annual_quota: 0,
    default_entitlement_amount: 1,
    is_flexible_off: false,
    accrual_pattern: 'on_earn',
    accrual_every_n_present_days: null,
  }),
});
const COMP_OFF_RECONCILE_FIELDS = Object.freeze({
  ...SYSTEM_POLICY_FIELDS.COMP_OFF,
  is_active: true,
  encashable_on_exit: false,
  is_encashable: false,
  is_compoff: true,
});

function systemPolicyPatchError(key, patch) {
  const expected = SYSTEM_POLICY_FIELDS[key];
  if (!expected) return null;
  const changed = Object.entries(expected).find(([field, value]) =>
    patch[field] !== undefined && (typeof value === 'number'
      ? Number(patch[field]) !== value
      : patch[field] !== value));
  return changed ? `${changed[0]} is fixed for the ${key} payroll policy` : null;
}

// forUpdate: PATCH reads `cur` under a row lock. req.db is a request-scoped transaction
// (tenantContext BEGINs on entry), so two concurrent PATCHes on the same type serialize
// here — the second blocks, then reads the FIRST one's committed quota, so its delta-adjust
// computes against fresh data (delta 0 on an identical change) instead of double-applying
// a stale delta to every employee's balance. FOR UPDATE locks only the leave_types row
// (the scalar count subqueries are not lockable targets).
async function fetchType(db, tenantId, id, {
  forUpdate = false,
  assignmentsReady = false,
  deleteSafetyReady = false,
} = {}) {
  const { rows } = await db.query(
    `SELECT ${leaveTypeCols(assignmentsReady, deleteSafetyReady)} FROM anvatrix.leave_types lt
      WHERE lt.tenant_id = $1 AND lt.id = $2 AND lt.${NOT_SYS}${forUpdate ? ' FOR UPDATE' : ''}`,
    [tenantId, id]
  );
  return rows[0] || null;
}

// ── GET /v1/leave/types ─────────────────────────────────────────────────────────
const listSchema = z.object({ active: z.enum(['true', 'false']).optional() }).strict();

router.get('/', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    try {
      if (!(await leavePolicyReady(req.db))) {
        return res.status(503).json({ error: 'leave_policy_not_migrated' });
      }
      const assignmentsReady = await leaveAssignmentsReady(req.db);
      const deleteSafetyReady = await leaveDeleteSafetyReady(req.db);
      const parsed = listSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });

      const where = ['lt.tenant_id = $1', `lt.${NOT_SYS}`];
      const params = [req.auth.tenantId];
      if (parsed.data.active === 'true') where.push('lt.is_active = TRUE');
      else if (parsed.data.active === 'false') where.push('lt.is_active = FALSE');

      const { rows } = await req.db.query(
        `SELECT ${leaveTypeCols(assignmentsReady, deleteSafetyReady)} FROM anvatrix.leave_types lt
          WHERE ${where.join(' AND ')}
          ORDER BY lt.is_active DESC, lt.key ASC`,
        params
      );
      return res.json({ leave_types: rows });
    } catch (e) { return next(e); }
  });

// ── POST /v1/leave/types ────────────────────────────────────────────────────────
router.post('/', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    try {
      if (!(await leavePolicyReady(req.db))) {
        return res.status(503).json({ error: 'leave_policy_not_migrated' });
      }
      const parsed = createSchema.safeParse(req.body);
      if (!parsed.success) {
        return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      }
      const data = parsed.data;
      if (data.key.startsWith('SYS_') || SYSTEM_LEAVE_KEYS.has(data.key)) {
        return res.status(400).json({ error: 'reserved_key' });
      }
      const assignmentsReady = await leaveAssignmentsReady(req.db);
      if (!assignmentsReady
        && (data.default_entitlement_amount !== undefined || data.is_flexible_off === true)) {
        return res.status(503).json({ error: 'leave_assignments_not_migrated' });
      }
      const entitlementAmount = data.default_entitlement_amount
        ?? entitlementFromLegacy(data.accrual_pattern, data.default_annual_quota);
      const annualQuota = data.default_entitlement_amount !== undefined
        ? legacyQuotaFromEntitlement(
          data.accrual_pattern, entitlementAmount, data.default_annual_quota
        )
        : Number(data.default_annual_quota) || 0;
      const merged = {
        accrual_pattern: data.accrual_pattern,
        accrual_every_n_present_days: data.accrual_every_n_present_days ?? null,
        is_paid: data.is_paid ?? true,
        is_flexible_off: data.is_flexible_off ?? false,
        default_entitlement_amount: entitlementAmount,
      };
      const pairErr = patternPairingError(merged);
      if (pairErr) return res.status(400).json({ error: 'invalid_body', details: pairErr });
      const flexErr = flexiblePolicyError(merged);
      if (flexErr) return res.status(400).json({ error: 'invalid_body', details: flexErr });
      // Off-pattern N never persists (harmless, but a stale divisor would confuse the editor).
      const nVal = data.accrual_pattern === 'per_present_days'
        ? data.accrual_every_n_present_days : null;

      const cols = [
        'tenant_id', 'key', 'name', 'is_paid', 'is_active', 'default_annual_quota',
        'accrual_pattern', 'accrual_every_n_present_days', 'requires_doc_above_days',
        'gender_restriction', 'min_service_months',
      ];
      const values = [req.auth.tenantId, data.key, data.name, data.is_paid ?? true,
        data.is_active ?? true, annualQuota, data.accrual_pattern, nVal,
        data.requires_doc_above_days ?? null, data.gender_restriction ?? null,
        data.min_service_months ?? 0];
      if (assignmentsReady) {
        cols.push('default_entitlement_amount', 'is_flexible_off');
        values.push(entitlementAmount, data.is_flexible_off ?? false);
      }
      const placeholders = values.map((_, i) => `$${i + 1}`).join(',');
      const ins = await req.db.query(
        `INSERT INTO anvatrix.leave_types (${cols.join(',')})
         VALUES (${placeholders}) RETURNING id`, values
      );
      const deleteSafetyReady = await leaveDeleteSafetyReady(req.db);
      const leaveType = await fetchType(req.db, req.auth.tenantId, ins.rows[0].id,
        { assignmentsReady, deleteSafetyReady });
      return res.status(201).json({ leave_type: leaveType });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_key' });
      return next(e);
    }
  });

// ── PATCH /v1/leave/types/:id ───────────────────────────────────────────────────
router.patch('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    try {
      if (!(await leavePolicyReady(req.db))) {
        return res.status(503).json({ error: 'leave_policy_not_migrated' });
      }
      const assignmentsReady = await leaveAssignmentsReady(req.db);
      const { id } = req.params;
      if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
      const parsed = patchSchema.safeParse(req.body);
      if (!parsed.success) {
        return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      }
      const data = { ...parsed.data };
      if (Object.keys(data).length === 0) return res.status(400).json({ error: 'empty_patch' });
      if (!assignmentsReady
        && (data.default_entitlement_amount !== undefined || data.is_flexible_off !== undefined)) {
        return res.status(503).json({ error: 'leave_assignments_not_migrated' });
      }

      const tenantId = req.auth.tenantId;
      // Locked read (see fetchType) — serializes concurrent PATCHes so the quota
      // delta-adjust below can never double-apply from a stale snapshot.
      const cur = await fetchType(req.db, tenantId, id,
        { forUpdate: true, assignmentsReady });
      if (!cur) return res.status(404).json({ error: 'not_found' });
      const systemErr = systemPolicyPatchError(cur.key, data);
      if (systemErr) {
        return res.status(409).json({ error: 'system_leave_type', details: systemErr });
      }
      const reconcileCompOff = cur.key === 'COMP_OFF' && data.is_active === true;
      if (reconcileCompOff) {
        if (!assignmentsReady || !(await compOffPolicyColumnsReady(req.db))) {
          return res.status(503).json({ error: 'comp_off_policy_not_migrated' });
        }
        Object.assign(data, COMP_OFF_RECONCILE_FIELDS);
      }

      // Cross-field pairing on the MERGED row; leaving the earned pattern auto-nulls N.
      const mergedPattern = data.accrual_pattern ?? cur.accrual_pattern;
      const mergedEntitlement = data.default_entitlement_amount
        ?? ((data.default_annual_quota !== undefined || data.accrual_pattern !== undefined)
          ? entitlementFromLegacy(
            mergedPattern, data.default_annual_quota ?? cur.default_annual_quota
          )
          : cur.default_entitlement_amount);
      const merged = {
        accrual_pattern: mergedPattern,
        accrual_every_n_present_days:
          data.accrual_every_n_present_days !== undefined
            ? data.accrual_every_n_present_days
            : cur.accrual_every_n_present_days,
        is_paid: data.is_paid ?? cur.is_paid,
        is_flexible_off: data.is_flexible_off ?? cur.is_flexible_off,
        default_entitlement_amount: mergedEntitlement,
      };
      const pairErr = patternPairingError(merged);
      if (pairErr) return res.status(400).json({ error: 'invalid_body', details: pairErr });
      if (merged.accrual_pattern !== 'per_present_days'
        && (data.accrual_pattern !== undefined || data.accrual_every_n_present_days !== undefined)) {
        data.accrual_every_n_present_days = null;
      }
      const flexErr = flexiblePolicyError(merged);
      if (flexErr) return res.status(400).json({ error: 'invalid_body', details: flexErr });

      // The direct per-cycle amount is authoritative post-migration. Keep the legacy annual
      // total synchronized while old reports/clients are still being rolled forward.
      if (assignmentsReady && (data.accrual_pattern !== undefined
        || data.default_annual_quota !== undefined
        || data.default_entitlement_amount !== undefined)) {
        const amount = data.default_entitlement_amount
          ?? entitlementFromLegacy(
            merged.accrual_pattern,
            data.default_annual_quota ?? cur.default_annual_quota
          );
        data.default_entitlement_amount = amount;
        data.default_annual_quota = legacyQuotaFromEntitlement(
          merged.accrual_pattern, amount, data.default_annual_quota ?? cur.default_annual_quota
        );
      }

      const sets = [];
      const params = [];
      const writeCols = assignmentsReady
        ? [...WRITE_COLS, 'default_entitlement_amount', 'is_flexible_off']
        : WRITE_COLS;
      if (reconcileCompOff) {
        writeCols.push('encashable_on_exit', 'is_encashable', 'is_compoff');
      }
      for (const col of writeCols) {
        if (data[col] !== undefined) { params.push(data[col]); sets.push(`${col} = $${params.length}`); }
      }
      params.push(tenantId, id);
      const upd = await req.db.query(
        `UPDATE anvatrix.leave_types SET ${sets.join(', ')}, updated_at = now()
          WHERE tenant_id = $${params.length - 1} AND id = $${params.length} AND ${NOT_SYS}
          RETURNING id`,
        params
      );
      if (upd.rows.length === 0) return res.status(404).json({ error: 'not_found' });

      // Immediate-and-uniform quota change (see the header): bump this FY's already-
      // materialized rows by the delta so they land on the NEW quota, exactly like the
      // virtual (never-filed) projection does. Only when the pattern itself isn't changing
      // in the same PATCH (a pattern switch changes balance semantics — rows are left as-is).
      let quotaAdjustedRows = 0;
      const quotaChanged = data.default_annual_quota !== undefined
        && Number(data.default_annual_quota) !== Number(cur.default_annual_quota);
      const patternStable = data.accrual_pattern === undefined
        || data.accrual_pattern === cur.accrual_pattern;
      if (!assignmentsReady && quotaChanged && patternStable
        && ['annual', 'on_join'].includes(cur.accrual_pattern)) {
        const settings = (await req.db.query(
          'SELECT settings FROM anvatrix.tenants WHERE id = $1', [tenantId]
        )).rows[0]?.settings || {};
        const today = (await req.db.query(
          "SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata')::date, 'YYYY-MM-DD') AS d"
        )).rows[0].d;
        const fyStart = getLeaveFyStart(today, settings);
        const delta = Number(data.default_annual_quota) - Number(cur.default_annual_quota);
        const adj = await req.db.query(
          `UPDATE anvatrix.leave_balances
              SET accrued = GREATEST(accrued + $1::numeric, 0), updated_at = now()
            WHERE tenant_id = $2 AND leave_type_id = $3 AND fy_start_date = $4::date`,
          [delta, tenantId, id, fyStart]
        );
        quotaAdjustedRows = adj.rowCount;
      }

      const deleteSafetyReady = await leaveDeleteSafetyReady(req.db);
      const leaveType = await fetchType(req.db, tenantId, id,
        { assignmentsReady, deleteSafetyReady });
      return res.json({
        leave_type: leaveType,
        quota_adjusted_rows: quotaAdjustedRows,
        ...(reconcileCompOff ? { system_policy_reconciled: true } : {}),
      });
    } catch (e) {
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate_key' });
      return next(e);
    }
  });

// ── DELETE /v1/leave/types/:id  (soft DEACTIVATE; COMP_OFF may be archived) ──
// Admin assignment matrix for one leave type. Search and pagination stay server-side.
router.get('/:id/assignments', authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      if (!(await leaveAssignmentsReady(req.db))) {
        return res.status(503).json({ error: 'leave_assignments_not_migrated' });
      }
      if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
      const parsed = assignmentListSchema.safeParse(req.query);
      if (!parsed.success) return res.status(400).json({ error: 'invalid_query' });
      const { page, limit, search } = parsed.data;
      const tenantId = req.auth.tenantId;
      const exists = await req.db.query(
        `SELECT 1 FROM anvatrix.leave_types
          WHERE tenant_id=$1 AND id=$2 AND ${NOT_SYS}`,
        [tenantId, req.params.id]
      );
      if (exists.rowCount === 0) return res.status(404).json({ error: 'not_found' });

      const params = [tenantId, req.params.id];
      let searchClause = '';
      if (search) {
        params.push(`%${search}%`);
        searchClause = ` AND (u.name ILIKE $${params.length}
          OR COALESCE(u.emp_code,'') ILIKE $${params.length}
          OR COALESCE(b.name,'') ILIKE $${params.length})`;
      }
      const common = `FROM anvatrix.employee_leave_assignments ela
        JOIN anvatrix.users u ON u.id=ela.user_id AND u.tenant_id=ela.tenant_id
        LEFT JOIN anvatrix.branches b ON b.id=u.branch_id AND b.tenant_id=u.tenant_id
       WHERE ela.tenant_id=$1 AND ela.leave_type_id=$2${searchClause}`;
      const count = await req.db.query(`SELECT count(*)::int AS total ${common}`, params);
      params.push(limit, (page - 1) * limit);
      const rows = await req.db.query(
        `SELECT ela.id, ela.user_id, u.name AS employee_name, u.emp_code AS employee_code,
                b.name AS branch_name, ela.entitlement_amount,
                ela.accrual_pattern, ela.is_flexible_off, ela.cancelled_at,
                to_char(ela.effective_from,'YYYY-MM-DD') AS effective_from,
                CASE WHEN ela.effective_to IS NULL THEN NULL
                     ELSE to_char(ela.effective_to,'YYYY-MM-DD') END AS effective_to
           ${common}
          ORDER BY (ela.cancelled_at IS NULL) DESC,
                   CASE
                     WHEN ela.cancelled_at IS NULL
                      AND ela.effective_from <= (now() AT TIME ZONE 'Asia/Kolkata')::date
                      AND (ela.effective_to IS NULL OR ela.effective_to >= (now() AT TIME ZONE 'Asia/Kolkata')::date)
                     THEN 0
                     WHEN ela.cancelled_at IS NULL
                      AND ela.effective_from > (now() AT TIME ZONE 'Asia/Kolkata')::date
                     THEN 1 ELSE 2
                   END,
                   u.name, ela.effective_from DESC
          LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params
      );
      return res.json({ assignments: rows.rows, page, limit, total: count.rows[0].total });
    } catch (e) { return next(e); }
  });

// One atomic endpoint handles one or many employees. Resolved values are copied into the
// assignment, so editing leave-type defaults never rewrites an employee's history.
router.post('/:id/assignments', authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      if (!(await leaveAssignmentsReady(req.db))) {
        return res.status(503).json({ error: 'leave_assignments_not_migrated' });
      }
      if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
      const parsed = assignmentWriteSchema.safeParse(req.body);
      if (!parsed.success) {
        return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      }
      const { user_ids: userIds, entitlement_amount: amount,
        effective_from: from, effective_to: to = null } = parsed.data;
      const tenantId = req.auth.tenantId;
      const type = (await req.db.query(
        `SELECT id, is_active, is_paid, accrual_pattern,
                accrual_every_n_present_days, is_flexible_off
           FROM anvatrix.leave_types
          WHERE tenant_id=$1 AND id=$2 AND ${NOT_SYS} FOR UPDATE`,
        [tenantId, req.params.id]
      )).rows[0];
      if (!type) return res.status(404).json({ error: 'not_found' });
      if (!type.is_active) return res.status(409).json({ error: 'leave_type_inactive' });
      const flexErr = flexiblePolicyError(type);
      if (flexErr) return res.status(409).json({ error: 'invalid_leave_policy', details: flexErr });
      if (type.accrual_pattern === 'monthly' && amount > 31) {
        return res.status(400).json({ error: 'invalid_entitlement_amount', max: 31 });
      }
      if (type.accrual_pattern === 'per_present_days' && amount !== 1) {
        return res.status(400).json({
          error: 'invalid_entitlement_amount',
          exact: 1,
          details: 'per_present_days always grants 1 day per completed attendance unit',
        });
      }

      // Backdated assignments catch up every already-claimed overlapping month
      // through the tenant-local current month. Locks are acquired in month
      // order; current month is included even before its run row is visible, so
      // assignment creation and the sweeper cannot miss each other.
      let claimedMonthlyRuns = [];
      if (type.accrual_pattern === 'monthly') {
        const context = await getTenantLocalMonth(req.db, tenantId);
        if (!context) throw new Error('tenant_accrual_context_missing');
        const overlapsCurrentMonth = from <= context.month_end
          && (to == null || to >= context.month_start);
        const visibleRuns = await findClaimedRunsForRange(req.db, tenantId, {
          effectiveFrom: from,
          effectiveTo: to,
          throughMonth: context.month_start,
        });
        const monthsToLock = new Set(visibleRuns.map((r) => r.accrual_month));
        if (overlapsCurrentMonth) monthsToLock.add(context.month_start);
        for (const month of [...monthsToLock].sort()) {
          // eslint-disable-next-line no-await-in-loop
          await lockAccrualMonth(req.db, tenantId, month);
        }
        claimedMonthlyRuns = await findClaimedRunsForRange(req.db, tenantId, {
          effectiveFrom: from,
          effectiveTo: to,
          throughMonth: context.month_start,
        });
      }

      // Sorted advisory locks avoid lock-order deadlocks between concurrent bulk requests.
      const sortedIds = [...userIds].sort();
      for (const userId of sortedIds) {
        // eslint-disable-next-line no-await-in-loop
        await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
          [`leave-assignment:${tenantId}:${userId}:${type.id}`]);
      }
      if (type.is_flexible_off) {
        for (const userId of sortedIds) {
          // Cross-type invariant: all flexible policy routes share this tenant/user lock.
          // eslint-disable-next-line no-await-in-loop
          await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
            [`leave-flex-assignment:${tenantId}:${userId}`]);
        }
      }
      const employees = await req.db.query(
        `SELECT id FROM anvatrix.users
          WHERE tenant_id=$1 AND id=ANY($2::uuid[]) AND is_active=TRUE
            AND role <> 'super_admin'`,
        [tenantId, sortedIds]
      );
      if (employees.rowCount !== sortedIds.length) {
        return res.status(404).json({ error: 'employees_not_found' });
      }
      const overlaps = await req.db.query(
        `SELECT DISTINCT user_id
           FROM anvatrix.employee_leave_assignments
          WHERE tenant_id=$1 AND leave_type_id=$2 AND user_id=ANY($3::uuid[])
            AND cancelled_at IS NULL
            AND daterange(effective_from, effective_to, '[]')
                && daterange($4::date, $5::date, '[]')`,
        [tenantId, type.id, sortedIds, from, to]
      );
      if (overlaps.rowCount > 0) {
        return res.status(409).json({
          error: 'assignment_overlap',
          user_ids: overlaps.rows.map((r) => r.user_id),
        });
      }
      if (type.is_flexible_off) {
        const flexibleOverlaps = await req.db.query(
          `SELECT DISTINCT user_id
             FROM anvatrix.employee_leave_assignments
            WHERE tenant_id=$1 AND user_id=ANY($2::uuid[])
              AND cancelled_at IS NULL
              AND is_flexible_off=TRUE AND leave_type_id<>$3
              AND daterange(effective_from, effective_to, '[]')
                  && daterange($4::date, $5::date, '[]')`,
          [tenantId, sortedIds, type.id, from, to]
        );
        if (flexibleOverlaps.rowCount > 0) {
          return res.status(409).json({
            error: 'flexible_off_assignment_overlap',
            user_ids: flexibleOverlaps.rows.map((r) => r.user_id),
          });
        }
      }

      const inserted = await req.db.query(
        `INSERT INTO anvatrix.employee_leave_assignments
           (tenant_id, user_id, leave_type_id, effective_from, effective_to,
            entitlement_amount, accrual_pattern, accrual_every_n_present_days,
            is_flexible_off, assignment_source, assigned_by_user_id)
         SELECT $1, x.user_id, $2, $3::date, $4::date, $5, $6, $7, $8,
                CASE WHEN cardinality($9::uuid[]) > 1 THEN 'bulk' ELSE 'manual' END,
                $10
           FROM unnest($9::uuid[]) AS x(user_id)
         RETURNING id`,
        [tenantId, type.id, from, to, amount, type.accrual_pattern,
          type.accrual_pattern === 'per_present_days'
            ? type.accrual_every_n_present_days : null,
          type.is_flexible_off, sortedIds, req.auth.userId]
      );
      const ids = inserted.rows.map((r) => r.id);
      for (const claimedRun of claimedMonthlyRuns) {
        // eslint-disable-next-line no-await-in-loop
        await postMonthlyCredits({
          db: req.db,
          tenantId,
          runId: claimedRun.id,
          fyStart: claimedRun.fy_start_date,
          accrualMonth: claimedRun.accrual_month,
          source: 'assignment_catchup',
          postedByUserId: req.auth.userId,
          assignmentIds: ids,
        });
      }
      const full = await req.db.query(
        `SELECT ela.id, ela.user_id, u.name AS employee_name, u.emp_code AS employee_code,
                b.name AS branch_name, ela.entitlement_amount,
                ela.accrual_pattern, ela.is_flexible_off, ela.cancelled_at,
                to_char(ela.effective_from,'YYYY-MM-DD') AS effective_from,
                CASE WHEN ela.effective_to IS NULL THEN NULL
                     ELSE to_char(ela.effective_to,'YYYY-MM-DD') END AS effective_to
           FROM anvatrix.employee_leave_assignments ela
           JOIN anvatrix.users u ON u.id=ela.user_id AND u.tenant_id=ela.tenant_id
           LEFT JOIN anvatrix.branches b ON b.id=u.branch_id AND b.tenant_id=u.tenant_id
          WHERE ela.tenant_id=$1 AND ela.id=ANY($2::uuid[])
          ORDER BY u.name`,
        [tenantId, ids]
      );
      return res.status(201).json({ assigned: inserted.rowCount, assignments: full.rows });
    } catch (e) {
      if (e.code === '23P01'
          && e.constraint === 'ex_employee_flexible_off_assignment_dates') {
        return res.status(409).json({ error: 'flexible_off_assignment_overlap' });
      }
      if (e.code === '23P01' || e.code === '23505') {
        return res.status(409).json({ error: 'assignment_overlap' });
      }
      return next(e);
    }
  });

// A future assignment has never governed eligibility or accrual. It can therefore be
// soft-cancelled by id while retaining the audit row; started assignments must use the
// effective-end endpoint below.
router.delete('/:id/assignments/:assignmentId', authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      if (!(await leaveAssignmentsReady(req.db))) {
        return res.status(503).json({ error: 'leave_assignments_not_migrated' });
      }
      const { id: typeId, assignmentId } = req.params;
      if (!UUID_RE.test(typeId) || !UUID_RE.test(assignmentId)) {
        return res.status(400).json({ error: 'invalid_id' });
      }
      const tenantId = req.auth.tenantId;
      const load = () => req.db.query(
        `SELECT ela.id, ela.user_id, ela.is_flexible_off,
                to_char(ela.effective_from,'YYYY-MM-DD') AS effective_from,
                CASE WHEN ela.effective_to IS NULL THEN NULL
                     ELSE to_char(ela.effective_to,'YYYY-MM-DD') END AS effective_to,
                ela.cancelled_at
           FROM anvatrix.employee_leave_assignments ela
           JOIN anvatrix.leave_types lt
             ON lt.tenant_id=ela.tenant_id AND lt.id=ela.leave_type_id
          WHERE ela.tenant_id=$1 AND ela.leave_type_id=$2 AND ela.id=$3
            AND lt.${NOT_SYS}`,
        [tenantId, typeId, assignmentId]
      );
      let assignment = (await load()).rows[0];
      if (!assignment) return res.status(404).json({ error: 'not_found' });
      if (assignment.cancelled_at != null) return res.json({ cancelled: 0 });

      const localMonth = await getTenantLocalMonth(req.db, tenantId);
      if (!localMonth) throw new Error('tenant_accrual_context_missing');
      if (assignment.effective_from <= localMonth.today) {
        return res.status(409).json({ error: 'assignment_already_effective' });
      }

      await lockAccrualMonth(req.db, tenantId, localMonth.month_start);
      const creditMonths = await listOpenCreditMonths(
        req.db, tenantId, assignmentId, localMonth.month_start
      );
      for (const month of creditMonths) {
        // Global order: accrual-month locks precede assignment/flexible locks.
        if (month === localMonth.month_start) continue;
        // eslint-disable-next-line no-await-in-loop
        await lockAccrualMonth(req.db, tenantId, month);
      }

      await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
        [`leave-assignment:${tenantId}:${assignment.user_id}:${typeId}`]);
      if (assignment.is_flexible_off) {
        await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
          [`leave-flex-assignment:${tenantId}:${assignment.user_id}`]);
      }
      assignment = (await req.db.query(
        `SELECT ela.id, ela.user_id, ela.is_flexible_off,
                to_char(ela.effective_from,'YYYY-MM-DD') AS effective_from,
                CASE WHEN ela.effective_to IS NULL THEN NULL
                     ELSE to_char(ela.effective_to,'YYYY-MM-DD') END AS effective_to,
                ela.cancelled_at
           FROM anvatrix.employee_leave_assignments ela
           JOIN anvatrix.leave_types lt
             ON lt.tenant_id=ela.tenant_id AND lt.id=ela.leave_type_id
          WHERE ela.tenant_id=$1 AND ela.leave_type_id=$2 AND ela.id=$3
            AND lt.${NOT_SYS}
          FOR UPDATE OF ela`,
        [tenantId, typeId, assignmentId]
      )).rows[0];
      if (!assignment) return res.status(404).json({ error: 'not_found' });
      if (assignment.cancelled_at != null) return res.json({ cancelled: 0 });
      if (assignment.effective_from <= localMonth.today) {
        return res.status(409).json({ error: 'assignment_already_effective' });
      }

      const linkedRequests = await req.db.query(
        `SELECT 1 FROM anvatrix.leave_requests
          WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3
            AND status IN ('pending','approved')
            AND to_date >= $4::date
            AND ($5::date IS NULL OR from_date <= $5::date)
          LIMIT 1`,
        [tenantId, assignment.user_id, typeId,
          assignment.effective_from, assignment.effective_to]
      );
      if (linkedRequests.rowCount > 0) {
        return res.status(409).json({ error: 'assignment_has_leave_requests' });
      }
      const reversal = await reverseOpenMonthlyCredits({
        db: req.db,
        tenantId,
        assignmentId,
        fromMonth: localMonth.month_start,
        reversedByUserId: req.auth.userId,
      });
      const cancelled = await req.db.query(
        `UPDATE anvatrix.employee_leave_assignments
            SET cancelled_at=now(), cancelled_by_user_id=$4,
                end_reason='future_assignment_cancelled', updated_at=now()
          WHERE tenant_id=$1 AND leave_type_id=$2 AND id=$3
            AND cancelled_at IS NULL
        RETURNING id`,
        [tenantId, typeId, assignmentId, req.auth.userId]
      );
      return res.json({
        cancelled: cancelled.rowCount,
        reversed_amount: reversal.reversedTotal,
        retained_consumed_amount: reversal.retainedTotal,
      });
    } catch (e) { return next(e); }
  });

// Effective-end only: no hard delete, so historical balances and decisions remain auditable.
router.delete('/:id/assignments', authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      if (!(await leaveAssignmentsReady(req.db))) {
        return res.status(503).json({ error: 'leave_assignments_not_migrated' });
      }
      if (!UUID_RE.test(req.params.id)) return res.status(400).json({ error: 'invalid_id' });
      const parsed = assignmentEndSchema.safeParse(req.body);
      if (!parsed.success) {
        return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
      }
      const tenantId = req.auth.tenantId;
      const sortedIds = [...parsed.data.user_ids].sort();
      const type = await req.db.query(
        `SELECT is_flexible_off FROM anvatrix.leave_types
          WHERE tenant_id=$1 AND id=$2 AND ${NOT_SYS}`,
        [tenantId, req.params.id]
      );
      if (type.rowCount === 0) return res.status(404).json({ error: 'not_found' });
      for (const userId of sortedIds) {
        // eslint-disable-next-line no-await-in-loop
        await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
          [`leave-assignment:${tenantId}:${userId}:${req.params.id}`]);
      }
      if (type.rows[0].is_flexible_off) {
        for (const userId of sortedIds) {
          // eslint-disable-next-line no-await-in-loop
          await req.db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
            [`leave-flex-assignment:${tenantId}:${userId}`]);
        }
      }
      const ended = await req.db.query(
        `UPDATE anvatrix.employee_leave_assignments
            SET effective_to=$4::date, ended_by_user_id=$5,
                end_reason='admin_unassigned', updated_at=now()
          WHERE tenant_id=$1 AND leave_type_id=$2 AND user_id=ANY($3::uuid[])
            AND cancelled_at IS NULL
            AND effective_from <= $4::date
            AND (effective_to IS NULL OR effective_to > $4::date)
        RETURNING id`,
        [tenantId, req.params.id, sortedIds, parsed.data.effective_to, req.auth.userId]
      );
      return res.json({ ended: ended.rowCount });
    } catch (e) { return next(e); }
  });

// Archive-first, then permanently delete only a genuinely unused type. The row
// lock serializes this decision with request/assignment creation (their FK
// checks take a key-share lock), so a concurrent write cannot slip between the
// history probe and the DELETE.
router.delete('/:id/permanent', authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    try {
      if (!(await leavePolicyReady(req.db))) {
        return res.status(503).json({ error: 'leave_policy_not_migrated' });
      }
      const { id } = req.params;
      if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
      if (!(await leaveDeleteSafetyReady(req.db))) {
        return res.status(503).json({ error: 'leave_delete_safety_not_ready' });
      }

      const type = (await req.db.query(
        `SELECT id, key, is_active FROM anvatrix.leave_types
          WHERE tenant_id=$1 AND id=$2 AND ${NOT_SYS}
          FOR UPDATE`,
        [req.auth.tenantId, id]
      )).rows[0];
      if (!type) return res.status(404).json({ error: 'not_found' });
      if (SYSTEM_LEAVE_KEYS.has(type.key)) {
        return res.status(409).json({ error: 'system_leave_type' });
      }
      if (type.is_active) {
        return res.status(409).json({ error: 'leave_type_must_be_archived' });
      }

      const history = (await req.db.query(
        `SELECT
           (SELECT count(*)::int FROM anvatrix.leave_requests
             WHERE tenant_id=$1 AND leave_type_id=$2) AS requests,
           (SELECT count(*)::int
              FROM anvatrix.employee_leave_assignments
             WHERE tenant_id=$1 AND leave_type_id=$2) AS assignments,
           (SELECT count(*)::int
              FROM anvatrix.leave_assignment_monthly_credits
             WHERE tenant_id=$1 AND leave_type_id=$2) AS monthly_credits,
           (SELECT count(*)::int FROM anvatrix.leave_balances
             WHERE tenant_id=$1 AND leave_type_id=$2) AS balances`,
        [req.auth.tenantId, id]
      )).rows[0];
      if (Object.values(history).some((value) => Number(value) > 0)) {
        return res.status(409).json({
          error: 'leave_type_has_history',
          details: history,
        });
      }

      await req.db.query('SAVEPOINT permanent_leave_type_delete');
      try {
        const deleted = await req.db.query(
          `DELETE FROM anvatrix.leave_types
            WHERE tenant_id=$1 AND id=$2 AND ${NOT_SYS}
            RETURNING id`,
          [req.auth.tenantId, id]
        );
        await req.db.query('RELEASE SAVEPOINT permanent_leave_type_delete');
        if (deleted.rowCount === 0) return res.status(404).json({ error: 'not_found' });
        return res.json({
          ok: true,
          id,
          deleted: true,
        });
      } catch (e) {
        await req.db.query('ROLLBACK TO SAVEPOINT permanent_leave_type_delete');
        await req.db.query('RELEASE SAVEPOINT permanent_leave_type_delete');
        if (e.code === '23503') {
          return res.status(409).json({ error: 'leave_type_has_history' });
        }
        throw e;
      }
    } catch (e) { return next(e); }
  });

router.delete('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    try {
      if (!(await leavePolicyReady(req.db))) {
        return res.status(503).json({ error: 'leave_policy_not_migrated' });
      }
      const { id } = req.params;
      if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
      const type = (await req.db.query(
        `SELECT id FROM anvatrix.leave_types
          WHERE tenant_id=$1 AND id=$2 AND ${NOT_SYS}
          FOR UPDATE`,
        [req.auth.tenantId, id]
      )).rows[0];
      if (!type) return res.status(404).json({ error: 'not_found' });
      const upd = await req.db.query(
        `UPDATE anvatrix.leave_types SET is_active = FALSE, updated_at = now()
          WHERE tenant_id = $1 AND id = $2 AND ${NOT_SYS}
          RETURNING id`,
        [req.auth.tenantId, id]
      );
      if (upd.rows.length === 0) return res.status(404).json({ error: 'not_found' });
      return res.json({ ok: true, id });
    } catch (e) { return next(e); }
  });

module.exports = router;
