// ============================================================================
// Anvatrix AI CRM — Payroll Group endpoints  (HRMS Phase 3 · Day 2 · §5.3/§5.9)
// ============================================================================
//   GET    /v1/payroll-groups        list (+ is_active filter) → each + employee_count (manager-tier)
//   GET    /v1/payroll-groups/:id    one group (manager-tier)
//   POST   /v1/payroll-groups        create a template (admin-tier)
//   PATCH  /v1/payroll-groups/:id    partial update (admin-tier)
//   DELETE /v1/payroll-groups/:id    DEACTIVATE (is_active=false) — guarded if in use (admin-tier)
//   POST   /v1/payroll-groups/:id/assign-branch     set one branch default (admin-tier)
//   POST   /v1/payroll-groups/:id/assign-employees  set employee overrides, max 500 (admin-tier)
//
// A payroll_group is a per-tenant COMPENSATION TEMPLATE: a reusable bundle of gross-wage heads +
// statutory toggles + payroll rules that branches/employees are assigned to. It is NOT a per-employee
// CTC breakup (that is the legacy salary_structures builder, which coexists). The whole template lives
// in the `config` JSONB column — this route only STORES + validates it. NO COMPUTE here: the engine
// that expands the template is Day 4 (services/payrollRun.js). READS = manager-tier, WRITES = admin.
//
// HARD DEP — Day 1 owns EVERY payroll DDL (migrate-payroll-groups.sql + the branches/users
// payroll_group_id FK columns), applied BY HAND by the owner. Until then every handler 503s
// `not_migrated` (the to_regclass gate) and the integration suite self-skips. Day 2 writes ONLY this
// route + its test + the server.js mount — it authors NO migration (Risk H-OWN-1).
//
// config shape (mirrors the migrate-payroll-groups.sql header — this Zod schema is the authoritative
// validator): gross_wages_heads[] ({key,name,calc_type,calc_value,is_pf_wage,…} like the salary
// componentItemSchema + calc-value coherence), other_deduction_heads[], statutory{} boolean
// toggles, rules{ daily_wage_basis ∈ calendar_days|working_days|fixed_26|fixed_custom|
// flexible_entitlement, … }.

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// Payroll groups are expanded from the employee's effective gross, not a second CTC source. Every
// accepted type must therefore be computable by the payroll engine; percent_of_ctc is deliberately
// rejected. Deductions cannot be balancing rows because a deduction has no meaningful remainder.
const GROSS_CALC_TYPES = ['fixed', 'percent_of_basic', 'percent_of_gross', 'balancing'];
const DEDUCTION_CALC_TYPES = ['fixed', 'percent_of_basic', 'percent_of_gross'];
const DAILY_WAGE_BASES = [
  'calendar_days',
  'working_days',
  'fixed_26',
  'fixed_custom',
  'flexible_entitlement',
];
const PAYOUT_ACTIONS = ['none', 'cash', 'compoff'];
const ADMIN = requireRole('super_admin', 'admin');
const MANAGER = requireRole('super_admin', 'admin', 'manager');

const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 30,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// True once Day-1's migration has been applied by hand. Probing payroll_groups is enough (the
// branches/users FK columns ship in the same hand-run batch). Mirrors userDocuments.js tablesReady
// + calls.js callRecordingsTableReady — a relation-existence check, nothing more.
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.payroll_groups') AS t");
  return rows[0] && rows[0].t != null;
}

// Compensation V2 and payroll runs are separate owner-run migrations. Group
// CRUD must work before either one exists, while treating their live references
// as first-class in-use guards as soon as the relation is available.
async function optionalGroupReferenceTables(db) {
  const { rows } = await db.query(
    `SELECT to_regclass('anvatrix.payroll_runs') AS payroll_runs`
  );
  return {
    payrollRuns: !!(rows[0] && rows[0].payroll_runs),
  };
}

// One head row inside config.gross_wages_heads / other_deduction_heads. Mirrors the salary
// componentItemSchema field set (calc_type + calc_value + the statutory wage-base flags) but keys
// off a free-form `key`/`name` (a group template is not bound to the wage_components master).
const headFields = {
  key: z.string().trim().min(1).max(60),
  name: z.string().trim().min(1).max(120),
  calc_value: z.number().min(0).max(9_999_999.999).nullable().optional(),
  is_pf_wage: z.boolean().optional(),
  is_esi_wage: z.boolean().optional(),
  is_bonus_wage: z.boolean().optional(),
  is_gratuity_wage: z.boolean().optional(),
  is_lta_eligible: z.boolean().optional(),
  is_taxable: z.boolean().optional(),
};

const grossHeadSchema = z
  .object({
    ...headFields,
    calc_type: z.enum(GROSS_CALC_TYPES),
  })
  .strict();

const deductionHeadSchema = z
  .object({
    ...headFields,
    calc_type: z.enum(DEDUCTION_CALC_TYPES),
  })
  .strict();

// fixed and percentage heads need a numeric value; balancing is the only value-less type. A null is
// treated as absent for compatibility with older JSON clients that serialised an optional value as
// null. The issue path points at the exact row for useful API/UI validation feedback.
function headsCoherent(heads, ctx) {
  heads.forEach((h, i) => {
    const hasValue = h.calc_value !== undefined && h.calc_value !== null;
    const needsValue = h.calc_type !== 'balancing';
    if (needsValue !== hasValue) {
      ctx.addIssue({
        code: 'custom', path: [i, 'calc_value'],
        message: 'calc_value is required for fixed/percentage calc_type and must be omitted for balancing',
      });
    }
  });
}

const grossHeadsSchema = z.array(grossHeadSchema).max(40).superRefine(headsCoherent);
const otherDeductionHeadsSchema = z.array(deductionHeadSchema).max(40).superRefine(headsCoherent);

const statutorySchema = z
  .object({
    pf_enabled: z.boolean().optional(),
    esi_enabled: z.boolean().optional(),
    pt_enabled: z.boolean().optional(),
    lwf_enabled: z.boolean().optional(),
    tds_enabled: z.boolean().optional(),
    pf_apply_wage_ceiling: z.boolean().optional(),
  })
  .strict();

// D9.1 — OT money model lives PER-GROUP (R-DECISIONS): three models, tenant supplies the defaults.
//   fixed              → overtime_rate is a flat ₹/hr.
//   multiplier         → overtime_multiplier × the salary-derived hourly base (uniform, no day split).
//   hourly_from_salary → (DEFAULT) overtime_multiplier on weekday minutes, overtime_weekend_multiplier
//                        on weekend+holiday minutes; both default 1.5×/2.0× when unset.
// Replaces the dead free-text `ot_model` string the engine never read.
const OT_MODELS = ['fixed', 'multiplier', 'hourly_from_salary'];

const rulesSchema = z
  .object({
    daily_wage_basis: z.enum(DAILY_WAGE_BASES).optional(),
    fixed_divisor: z.number().int().min(1).max(31).optional(),
    flex_off_entitlement_days: z.number().min(0).max(31).optional(),
    off_day_action: z.enum(PAYOUT_ACTIONS).optional(),
    off_day_multiplier: z.number().min(0).max(10).optional(),
    unused_flex_off_action: z.enum(PAYOUT_ACTIONS).optional(),
    unused_flex_off_multiplier: z.number().min(0).max(10).optional(),
    // D9 OT payout config (replaces the dead ot_model string).
    overtime_model: z.enum(OT_MODELS).optional(),
    overtime_rate: z.number().min(0).max(100000).optional(),          // ₹/hr — `fixed` model
    overtime_multiplier: z.number().min(0).max(10).optional(),        // weekday / uniform multiplier
    overtime_weekend_multiplier: z.number().min(0).max(10).optional(), // weekend+holiday multiplier
    rounding: z.string().trim().max(30).optional(),
    cycle: z.string().trim().max(30).optional(),
  })
  .strict()
  .superRefine((rules, ctx) => {
    const customDivisor = rules.daily_wage_basis === 'fixed_custom';
    const hasFixedDivisor = rules.fixed_divisor !== undefined;
    if (customDivisor && !hasFixedDivisor) {
      ctx.addIssue({
        code: 'custom', path: ['fixed_divisor'],
        message: 'fixed_divisor is required when daily_wage_basis is fixed_custom',
      });
    } else if (!customDivisor && hasFixedDivisor) {
      ctx.addIssue({
        code: 'custom', path: ['fixed_divisor'],
        message: 'fixed_divisor is only allowed when daily_wage_basis is fixed_custom',
      });
    }

    // Missing action fields are intentional legacy compatibility: the engine may apply its old
    // defaults. Once a caller explicitly chooses none/compoff, retaining a cash multiplier is a
    // contradictory policy and is rejected. `cash` may omit the multiplier (engine default = 1).
    if (rules.off_day_action && rules.off_day_action !== 'cash'
        && rules.off_day_multiplier !== undefined) {
      ctx.addIssue({
        code: 'custom', path: ['off_day_multiplier'],
        message: 'off_day_multiplier is only allowed for cash or legacy action',
      });
    }
    if (rules.unused_flex_off_action && rules.unused_flex_off_action !== 'cash'
        && rules.unused_flex_off_multiplier !== undefined) {
      ctx.addIssue({
        code: 'custom', path: ['unused_flex_off_multiplier'],
        message: 'unused_flex_off_multiplier is only allowed for cash or legacy action',
      });
    }
    if (rules.off_day_action === 'cash' && rules.off_day_multiplier === 0) {
      ctx.addIssue({
        code: 'custom', path: ['off_day_multiplier'],
        message: 'off_day_multiplier must be greater than zero for cash; choose none to disable pay',
      });
    }
    if (rules.unused_flex_off_action === 'cash'
        && rules.unused_flex_off_multiplier === 0) {
      ctx.addIssue({
        code: 'custom', path: ['unused_flex_off_multiplier'],
        message: 'unused_flex_off_multiplier must be greater than zero for cash; choose none to disable pay',
      });
    }
  });

// The full template. `.strict()` at every level so a typo'd key (e.g. "gross_wage_heads") is a clean
// 400, not a silently-ignored field the Day-4 expander never sees. Everything is optional so a group
// can be created skeletally and filled in later (the engine treats missing heads/toggles as empty/off).
const configSchema = z
  .object({
    gross_wages_heads: grossHeadsSchema.optional(),
    other_deduction_heads: otherDeductionHeadsSchema.optional(),
    statutory: statutorySchema.optional(),
    rules: rulesSchema.optional(),
  })
  .strict();

const createSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    config: configSchema.default({}),
    is_active: z.boolean().optional(),
  })
  .strict();

// PATCH: name and/or config (+ reactivate). `.partial()` lets an unrelated patch omit either; an
// empty body is rejected below. A supplied config REPLACES the stored one (it is a single JSONB
// document — there is no per-key merge, matching how the builder posts the whole template).
const patchSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    config: configSchema,
    is_active: z.boolean(),
  })
  .partial()
  .strict();

const listSchema = z.object({
  search: z.string().trim().min(1).max(120).optional(),
  daily_wage_basis: z.enum(DAILY_WAGE_BASES).optional(),
  epf_enabled: z.enum(['true', 'false']).optional(),
  esi_enabled: z.enum(['true', 'false']).optional(),
  is_active: z.enum(['true', 'false']).optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
});

const assignBranchSchema = z
  .object({ branch_id: z.string().uuid() })
  .strict();

const assignEmployeesSchema = z
  .object({
    user_ids: z.array(z.string().uuid()).min(1).max(500),
  })
  .strict();

const GROUP_COLS = `g.id, g.tenant_id, g.name, g.config, g.is_active,
  g.created_by, g.created_at, g.updated_at`;

// employee_count (LOCKED, Day-2): users DIRECTLY assigned (users.payroll_group_id = g.id) PLUS users
// whose BRANCH maps to the group (branches.payroll_group_id = g.id) AND whose own override is NULL.
// The two sets are disjoint (set A needs a non-null override = g.id; set B needs a NULL override), so
// there is no double-count. Count only ACTIVE non-super_admin users (mirrors branches.js
// employee_count) so a deactivated employee or the owner doesn't inflate the figure. `::int` so
// node-pg returns a number, not a BIGINT string (crash-free Flutter parse).
const EMPLOYEE_COUNT_SUBQ = `(
  SELECT count(*)::int FROM anvatrix.users u
    LEFT JOIN anvatrix.branches b2
      ON b2.tenant_id = u.tenant_id AND b2.id = u.branch_id
   WHERE u.tenant_id = g.tenant_id AND u.is_active AND u.role <> 'super_admin'
     AND ( u.payroll_group_id = g.id
           OR (u.payroll_group_id IS NULL AND b2.payroll_group_id = g.id) )
) AS employee_count`;

async function fetchGroup(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT ${GROUP_COLS}, ${EMPLOYEE_COUNT_SUBQ}
       FROM anvatrix.payroll_groups g WHERE g.tenant_id = $1 AND g.id = $2`,
    [tenantId, id]
  );
  return rows[0] || null;
}

// Keep the active-state check stable until the assignment transaction commits. Cross-tenant and
// inactive ids intentionally look identical to callers, so no tenant data or inactive resource is
// leaked through an assignment sub-action.
async function lockActiveGroup(db, tenantId, id) {
  const { rows } = await db.query(
    `SELECT id FROM anvatrix.payroll_groups
      WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE
      FOR UPDATE`,
    [tenantId, id]
  );
  return rows[0] || null;
}

// ── GET /v1/payroll-groups ──────────────────────────────────────────────────────
function buildListFilter(tenantId, query) {
  const where = ['g.tenant_id = $1'];
  const params = [tenantId];

  if (query.search) {
    params.push(`%${query.search}%`);
    where.push(`g.name ILIKE $${params.length}`);
  }
  if (query.daily_wage_basis) {
    params.push(query.daily_wage_basis);
    where.push(`COALESCE(g.config #>> '{rules,daily_wage_basis}', 'calendar_days') = $${params.length}`);
  }
  if (query.epf_enabled !== undefined) {
    params.push(query.epf_enabled === 'true');
    where.push(`COALESCE((g.config #>> '{statutory,pf_enabled}')::boolean, FALSE) = $${params.length}`);
  }
  if (query.esi_enabled !== undefined) {
    params.push(query.esi_enabled === 'true');
    where.push(`COALESCE((g.config #>> '{statutory,esi_enabled}')::boolean, FALSE) = $${params.length}`);
  }
  if (query.is_active === 'true') where.push('g.is_active = TRUE');
  else if (query.is_active === 'false') where.push('g.is_active = FALSE');

  return { where, params };
}

async function listPayrollGroups(req, res, next) {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  const { page, limit } = parsed.data;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });

    const { where, params: filterParams } = buildListFilter(
      req.auth.tenantId,
      parsed.data
    );
    const rowParams = [
      ...filterParams,
      limit,
      (page - 1) * limit,
    ];

    // COUNT is intentionally independent from the page query. A window count
    // disappears on an empty later page and makes the table footer lie.
    const { rows: countRows } = await req.db.query(
      `SELECT count(*)::int AS total
         FROM anvatrix.payroll_groups g
        WHERE ${where.join(' AND ')}`,
      filterParams
    );
    const { rows } = await req.db.query(
      `SELECT ${GROUP_COLS}, ${EMPLOYEE_COUNT_SUBQ}
         FROM anvatrix.payroll_groups g
        WHERE ${where.join(' AND ')}
        ORDER BY g.is_active DESC, g.name ASC, g.id ASC
        LIMIT $${rowParams.length - 1} OFFSET $${rowParams.length}`,
      rowParams
    );
    return res.json({
      data: rows,
      page,
      limit,
      total: Number(countRows[0]?.total || 0),
    });
  } catch (e) {
    return next(e);
  }
}

router.get('/', readLimiter, authRequired, tenantContext, MANAGER, listPayrollGroups);

// ── GET /v1/payroll-groups/:id ────────────────────────────────────────────────────
router.get('/:id', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const group = await fetchGroup(req.db, req.auth.tenantId, id);
    if (!group) return res.status(404).json({ error: 'not_found' });
    return res.json({ group });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/payroll-groups  (create a template) ────────────────────────────────────
router.post('/', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const ins = await req.db.query(
      `INSERT INTO anvatrix.payroll_groups (tenant_id, name, config, is_active, created_by)
       VALUES ($1, $2, $3::jsonb, $4, $5)
       RETURNING id`,
      [tenantId, d.name, JSON.stringify(d.config), d.is_active ?? true, req.auth.userId]
    );
    const group = await fetchGroup(req.db, tenantId, ins.rows[0].id);
    return res.status(201).json({ group });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
    return next(e);
  }
});

// ── POST /v1/payroll-groups/:id/assign-branch + assign-employees ───────────────────
// Assign one active branch's inherited payroll-group default. Group and target checks are both
// tenant-scoped and locked inside tenantContext's single transaction, so a failed validation cannot
// leave a partial write and an active group cannot change state between validation and assignment.
router.post('/:id/assign-branch', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = assignBranchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const tenantId = req.auth.tenantId;
  const branchId = parsed.data.branch_id;

  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    if (!(await lockActiveGroup(req.db, tenantId, id))) {
      return res.status(404).json({ error: 'group_not_found' });
    }

    const target = await req.db.query(
      `SELECT id FROM anvatrix.branches
        WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE
        FOR UPDATE`,
      [tenantId, branchId]
    );
    if (target.rows.length === 0) return res.status(404).json({ error: 'branch_not_found' });

    const assigned = await req.db.query(
      `UPDATE anvatrix.branches SET payroll_group_id = $2
        WHERE tenant_id = $1 AND id = $3
        RETURNING id`,
      [tenantId, id, branchId]
    );
    return res.json({ assigned: assigned.rows.length });
  } catch (e) {
    return next(e);
  }
});

// Bulk employee overrides are deliberately all-or-nothing. Validate and lock every distinct active,
// non-owner employee before the single UPDATE; one inactive, missing, super-admin or cross-tenant id
// rejects the whole request. Duplicate ids are harmless and count once in the response.
router.post('/:id/assign-employees', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = assignEmployeesSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const tenantId = req.auth.tenantId;
  const userIds = [...new Set(parsed.data.user_ids)];

  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    if (!(await lockActiveGroup(req.db, tenantId, id))) {
      return res.status(404).json({ error: 'group_not_found' });
    }

    const targets = await req.db.query(
      `SELECT id FROM anvatrix.users
        WHERE tenant_id = $1 AND id = ANY($2::uuid[])
          AND is_active = TRUE AND role <> 'super_admin'
        FOR UPDATE`,
      [tenantId, userIds]
    );
    if (targets.rows.length !== userIds.length) {
      return res.status(404).json({ error: 'employees_not_found' });
    }

    const assigned = await req.db.query(
      `UPDATE anvatrix.users SET payroll_group_id = $2
        WHERE tenant_id = $1 AND id = ANY($3::uuid[])
        RETURNING id`,
      [tenantId, id, userIds]
    );
    return res.json({ assigned: assigned.rows.length });
  } catch (e) {
    return next(e);
  }
});

// Bulk-remove employees' per-employee override from THIS group (payroll_group_id → NULL). Scoped to
// this group's members so a stale/duplicate id can never clear another group's assignment; an id that
// isn't a direct member of this group is simply unaffected (count reflects real removals).
router.post('/:id/unassign-employees', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = assignEmployeesSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const tenantId = req.auth.tenantId;
  const userIds = [...new Set(parsed.data.user_ids)];

  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    if (!(await lockActiveGroup(req.db, tenantId, id))) {
      return res.status(404).json({ error: 'group_not_found' });
    }
    const removed = await req.db.query(
      `UPDATE anvatrix.users SET payroll_group_id = NULL
        WHERE tenant_id = $1 AND payroll_group_id = $2 AND id = ANY($3::uuid[])
        RETURNING id`,
      [tenantId, id, userIds]
    );
    return res.json({ removed: removed.rows.length });
  } catch (e) {
    return next(e);
  }
});

// ── PATCH /v1/payroll-groups/:id ────────────────────────────────────────────────────
router.patch('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  if (Object.keys(d).length === 0) return res.status(400).json({ error: 'empty_patch' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });

    const sets = [];
    const params = [];
    if (d.name !== undefined) { params.push(d.name); sets.push(`name = $${params.length}`); }
    if (d.config !== undefined) { params.push(JSON.stringify(d.config)); sets.push(`config = $${params.length}::jsonb`); }
    if (d.is_active !== undefined) { params.push(d.is_active); sets.push(`is_active = $${params.length}`); }

    params.push(tenantId, id);
    const upd = await req.db.query(
      `UPDATE anvatrix.payroll_groups SET ${sets.join(', ')}, updated_at = now()
        WHERE tenant_id = $${params.length - 1} AND id = $${params.length}
        RETURNING id`,
      params
    );
    if (upd.rows.length === 0) return res.status(404).json({ error: 'not_found' });
    const group = await fetchGroup(req.db, tenantId, id);
    return res.json({ group });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'duplicate_name' });
    return next(e);
  }
});

// ── DELETE /v1/payroll-groups/:id  (soft DEACTIVATE — reversible, in-use guarded) ────
// Soft, not hard: a hard DELETE is unnecessary (the assignment FKs are ON DELETE SET NULL) and the
// owner expects a reversible deactivate (mirrors wage-components / branches). Guard: refuse while ANY
// branch, employee, or open payroll run still references the group. Compensation-version group ids
// are historical snapshots only and intentionally do not compete with the live assignment chain.
// The NOT EXISTS is folded into the UPDATE's WHERE so the check-and-act is ATOMIC (closes the
// count-then-update race a separate count would open). Already-inactive → idempotent {ok:true,id}.
router.delete('/:id', writeLimiter, authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const optionalRefs = await optionalGroupReferenceTables(req.db);
    // Paid runs are frozen; draft/finalized filtered runs are still operational
    // and retain their explicitly selected group.
    const openRunGuard = optionalRefs.payrollRuns
      ? `AND NOT EXISTS (
           SELECT 1 FROM anvatrix.payroll_runs r
            WHERE r.tenant_id = $1 AND r.group_id = $2
              AND r.status IN ('draft','finalized')
         )`
      : '';

    const upd = await req.db.query(
      `UPDATE anvatrix.payroll_groups SET is_active = FALSE, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE
          AND NOT EXISTS (SELECT 1 FROM anvatrix.branches b
                           WHERE b.tenant_id = $1 AND b.payroll_group_id = $2)
          AND NOT EXISTS (SELECT 1 FROM anvatrix.users u
                           WHERE u.tenant_id = $1 AND u.payroll_group_id = $2)
          ${openRunGuard}
        RETURNING id`,
      [tenantId, id]
    );
    if (upd.rows.length > 0) return res.json({ ok: true, id });

    // 0 rows updated → disambiguate: in-use (409) vs already-inactive (idempotent) vs missing (404).
    const cur = await req.db.query(
      `SELECT is_active,
              EXISTS (SELECT 1 FROM anvatrix.branches b
                       WHERE b.tenant_id = $1 AND b.payroll_group_id = $2) AS branch_ref,
               EXISTS (SELECT 1 FROM anvatrix.users u
                        WHERE u.tenant_id = $1 AND u.payroll_group_id = $2) AS user_ref
               ${optionalRefs.payrollRuns
    ? `, EXISTS (SELECT 1 FROM anvatrix.payroll_runs r
                  WHERE r.tenant_id = $1 AND r.group_id = $2
                    AND r.status IN ('draft','finalized')) AS open_run_ref`
    : ', FALSE AS open_run_ref'}
         FROM anvatrix.payroll_groups
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, id]
    );
    if (cur.rows.length === 0) return res.status(404).json({ error: 'not_found' });
    const row = cur.rows[0];
    if (row.is_active && (row.branch_ref || row.user_ref || row.open_run_ref)) {
      return res.status(409).json({ error: 'group_in_use' });
    }
    // Already inactive (and not in use, or in use but already off): idempotent success.
    return res.json({ ok: true, id });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
module.exports.__test = { listSchema, buildListFilter, listPayrollGroups };
