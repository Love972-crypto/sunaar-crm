// ============================================================================
// Anvatrix AI CRM — User (employee) management  (apptask Day 26 read · Day 27 full)
// ============================================================================
//   GET   /v1/users           list tenant users (+ branch / role / search / active)
//   GET   /v1/users/:id        one user (+ branch_name) — detail / edit prefill
//   PATCH /v1/users/:id        edit role / branch / status / name / mobile / crm-flag
//   POST  /v1/users/:id/resend-invite   re-send the set-password email (unverified)
//
// Creating/inviting a user is the existing `POST /auth/signup` (creates the row
// unverified + emails a 24h set-password link). Day-27 adds the MANAGEMENT surface
// on top: list, detail, edit (with RBAC guards), and re-send. All tenant-scoped
// (tenantContext → RLS); reads are manager-tier, writes are admin-tier.

const express = require('express');
const { z } = require('zod');

const { config } = require('../config');
const logger = require('../logger');
const {
  authRequired,
  invalidatePurposeTokenRevalidation,
  requireRole,
} = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const bcrypt = require('bcryptjs');
const crypto = require('crypto');
const { sha256, randomToken } = require('../services/tokens');
const { sendVerificationEmail } = require('../mail');
const { parseCsv } = require('../services/importParse');
const { assertUserCapacity, PlanLimitError } = require('../services/planLimits');
const { getDeactivationAssetWarning } = require('../services/userAssetWarnings');
const { revokeMobileDeviceCredentials } = require('../services/mobileReliability');

const router = express.Router();

// All roles (used by the list filter). 4 are "active" in V1 — super_admin (tenant
// owner), admin, manager, user.
const USER_ROLES = ['super_admin', 'admin', 'manager', 'user'];
// Roles an admin can ASSIGN via edit/invite. super_admin is the owner (seeded at
// tenant bootstrap, never handed out); admin is super_admin-only (see guards below).
const ASSIGNABLE_ROLES = ['admin', 'manager', 'user'];

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const VERIFY_TTL_HOURS = 24;
const BCRYPT_ROUNDS = 10;
const MAX_IMPORT_ROWS = 1000; // hard cap on a single employee-import CSV
const hoursFromNow = (h) => new Date(Date.now() + h * 3600 * 1000);

// Payroll V2 deploy gate. Once the owner applies the compensation migration,
// salary/rate writes leave the general profile PATCH and become append-only,
// effective-dated versions through /:id/compensations.
async function compensationTableReady(db) {
  const { rows } = await db.query(
    "SELECT to_regclass('anvatrix.employee_compensation_versions') AS t"
  );
  return !!(rows[0] && rows[0].t);
}

function userForRole(user, role) {
  if (!user || role === 'super_admin' || role === 'admin') return user;
  const out = { ...user };
  delete out.salary_type;
  delete out.monthly_salary;
  return out;
}

// Public, non-sensitive columns only — NEVER password_hash / token_version / totp.
// `u.`-prefixed because the queries LEFT JOIN branches for branch_name.
const DETAIL_COLS = `u.id, u.name, u.email, u.mobile, u.role, u.branch_id,
  u.department_id, u.designation_id, u.reporting_to_user_id, u.shift_id,
  u.date_of_joining, u.is_crm_user, u.receives_leads, u.is_active, u.is_email_verified,
  u.last_login_at, u.emp_code, u.partner_type, u.created_at,
  u.pf_account_no, u.uan_no, u.esic_ip_no, u.pan_no, u.pf_applicable,
  u.esi_applicable, u.salary_type, u.monthly_salary, u.bank_account_no,
  u.bank_ifsc, u.bank_name, u.bank_holder_name, u.dob, u.gender, u.address,
  u.emergency_contact_name, u.emergency_contact_phone`;

// Human-readable names for the org-chart FKs (Day-46) — mirrors the head_name pattern
// in departments.js. LEFT JOINs, so an unset FK simply yields a null name.
const HR_NAME_COLS = `b.name AS branch_name, dept.name AS department_name,
  desig.name AS designation_name, desig.level AS designation_level,
  sh.name AS shift_name, mgr.name AS reporting_to_name`;
const HR_JOINS = `LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
       LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id
       LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id
       LEFT JOIN anvatrix.shifts sh ON sh.id = u.shift_id
       LEFT JOIN anvatrix.users mgr ON mgr.id = u.reporting_to_user_id`;

async function fetchUser(db, id) {
  const { rows } = await db.query(
    `SELECT ${DETAIL_COLS}, ${HR_NAME_COLS}
       FROM anvatrix.users u
       ${HR_JOINS}
      WHERE u.id = $1`,
    [id]
  );
  return rows[0] || null;
}

const listSchema = z.object({
  branch_id: z.string().uuid().optional(),
  department_id: z.string().uuid().optional(),
  designation_id: z.string().uuid().optional(),
  shift_id: z.string().uuid().optional(),
  role: z.enum(USER_ROLES).optional(),
  search: z.string().trim().min(1).max(120).optional(),
  // Per-column identity funnels (16-Jul-2026): each is an independent
  // contains-match so the desktop table headers can filter one atomic column
  // (global `search` still ORs across all four).
  emp_code: z.string().trim().min(1).max(60).optional(),
  name: z.string().trim().min(1).max(120).optional(),
  email: z.string().trim().min(1).max(160).optional(),
  mobile: z.string().trim().min(1).max(30).optional(),
  status: z.enum(['active', 'pending', 'inactive']).optional(),
  active: z.enum(['true', 'false']).optional(),
  // The Users PAGE lists employees only — the owner (super_admin) manages their own
  // account from the avatar-menu profile instead (2026-06-12). OPT-IN so the other
  // consumers of this list (manager/assignee pickers) still see every account.
  exclude_owner: z.enum(['true', 'false']).optional(),
  // Assign-to-payroll-group pickers: unassigned=true → employees in NO group (to add);
  // payroll_group_id=<uuid> → that group's current members (to remove).
  unassigned: z.enum(['true', 'false']).optional(),
  payroll_group_id: z.string().uuid().optional(),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(200).default(100),
});

// ── GET /v1/users ──────────────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const parsed = listSchema.safeParse(req.query);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
    }
    const { branch_id, department_id, designation_id, shift_id, role, search, status, active, page, limit,
      exclude_owner, emp_code, name, email, mobile, unassigned, payroll_group_id } = parsed.data;

    // u.-prefixed so the branches join can't make tenant_id/name/is_active ambiguous.
    const where = ['u.tenant_id = $1'];
    const params = [req.auth.tenantId];
    // manager sees ONLY their own branch's roster (server-FORCED — a crafted
    // ?branch_id can't widen it; this explicit predicate is the boundary, not RLS). A
    // null-branch manager sees nobody (safe). super_admin/admin see the whole tenant.
    if (req.auth.role === 'manager') {
      params.push(req.auth.branchId);
      where.push(`u.branch_id = $${params.length}`);
    }
    if (branch_id) { params.push(branch_id); where.push(`u.branch_id = $${params.length}`); }
    if (department_id) { params.push(department_id); where.push(`u.department_id = $${params.length}`); }
    if (designation_id) { params.push(designation_id); where.push(`u.designation_id = $${params.length}`); }
    if (shift_id) { params.push(shift_id); where.push(`u.shift_id = $${params.length}`); }
    if (role) { params.push(role); where.push(`u.role = $${params.length}`); }
    if (exclude_owner === 'true') where.push(`u.role <> 'super_admin'`);
    // Payroll-group assignment pickers: show only employees in NO group (to add),
    // OR only a specific group's current members (to remove).
    if (unassigned === 'true') where.push('u.payroll_group_id IS NULL');
    if (payroll_group_id) { params.push(payroll_group_id); where.push(`u.payroll_group_id = $${params.length}`); }
    if (search) {
      params.push(`%${search}%`);
      where.push(`(u.name ILIKE $${params.length} OR u.email ILIKE $${params.length} OR u.mobile ILIKE $${params.length} OR COALESCE(u.emp_code, '') ILIKE $${params.length})`);
    }
    if (emp_code) {
      params.push(`%${emp_code}%`);
      where.push(`COALESCE(u.emp_code, '') ILIKE $${params.length}`);
    }
    if (name) {
      params.push(`%${name}%`);
      where.push(`u.name ILIKE $${params.length}`);
    }
    if (email) {
      params.push(`%${email}%`);
      where.push(`u.email ILIKE $${params.length}`);
    }
    if (mobile) {
      params.push(`%${mobile}%`);
      where.push(`u.mobile ILIKE $${params.length}`);
    }
    // The register exposes three honest states. Preserve `active` for legacy
    // pickers, but let the more precise status scope win when it is supplied.
    if (status === 'active') {
      where.push('u.is_active = TRUE');
      where.push('u.is_email_verified = TRUE');
    } else if (status === 'pending') {
      where.push('u.is_active = TRUE');
      where.push('COALESCE(u.is_email_verified, FALSE) = FALSE');
    } else if (status === 'inactive') {
      where.push('u.is_active = FALSE');
    } else if (active === 'true') where.push('u.is_active = TRUE');
    else if (active === 'false') where.push('u.is_active = FALSE');

    params.push(limit, (page - 1) * limit);
    try {
      const { rows } = await req.db.query(
        `SELECT ${DETAIL_COLS}, ${HR_NAME_COLS}, COUNT(*) OVER() AS total_count
           FROM anvatrix.users u
           ${HR_JOINS}
          WHERE ${where.join(' AND ')}
          ORDER BY u.is_active DESC, u.name ASC, u.id ASC
          LIMIT $${params.length - 1} OFFSET $${params.length}`,
        params
      );
      let total = rows.length > 0 ? Number(rows[0].total_count) : 0;
      // D206 - the window count lies on an empty page (total 0 past the last page);
      // fall back to a plain COUNT over the same filter only in that rare case.
      if (rows.length === 0 && page > 1) {
        const { rows: cnt } = await req.db.query(
          `SELECT count(*)::int AS total FROM anvatrix.users u ${HR_JOINS} WHERE ${where.join(' AND ')}`,
          params.slice(0, -2)
        );
        total = cnt[0].total;
      }
      const data = rows.map(({ total_count, ...u }) => userForRole(u, req.auth.role)); // eslint-disable-line no-unused-vars
      return res.json({ data, page, limit, total });
    } catch (e) {
      return next(e);
    }
  });

// The Users register needs a complete option catalogue that has exactly the
// same role boundary as its rows. Generic organisation endpoints are useful to
// admins across the app, but asking the client to combine them can expose
// another branch's departments/designations to a manager. Keep that scoping on
// the server and return every active option in one bounded response.
function buildUserFilterOptionsQuery(auth) {
  const params = [auth.tenantId];
  const managerScoped = auth.role === 'manager';
  if (managerScoped) params.push(auth.branchId);

  const branchScope = managerScoped ? 'AND b.id = $2' : '';
  const departmentScope = managerScoped ? 'AND d.branch_id = $2' : '';
  const designationScope = managerScoped ? 'AND parent.branch_id = $2' : '';

  return {
    params,
    sql: `SELECT
      COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object('id', b.id, 'name', b.name)
          ORDER BY lower(b.name), b.id
        )
          FROM anvatrix.branches b
         WHERE b.tenant_id = $1
           AND b.is_active = TRUE
           ${branchScope}
      ), '[]'::jsonb) AS branches,
      COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', d.id,
            'name', d.name,
            'branch_id', d.branch_id
          )
          ORDER BY lower(d.name), d.id
        )
          FROM anvatrix.departments d
         WHERE d.tenant_id = $1
           AND d.is_active = TRUE
           ${departmentScope}
      ), '[]'::jsonb) AS departments,
      COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', g.id,
            'name', g.name,
            'department_id', g.department_id
          )
          ORDER BY lower(g.name), g.id
        )
          FROM anvatrix.designations g
          JOIN anvatrix.departments parent
            ON parent.id = g.department_id
           AND parent.tenant_id = g.tenant_id
         WHERE g.tenant_id = $1
           AND g.is_active = TRUE
           ${designationScope}
      ), '[]'::jsonb) AS designations,
      COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', s.id,
            'name', s.name,
            'start_time', to_char(s.start_time, 'HH24:MI'),
            'end_time', to_char(s.end_time, 'HH24:MI')
          )
          ORDER BY lower(s.name), s.id
        )
          FROM anvatrix.shifts s
         WHERE s.tenant_id = $1
           AND s.is_active = TRUE
      ), '[]'::jsonb) AS shifts`,
  };
}

async function listUserFilterOptions(req, res, next) {
  // A manager without a branch has an empty server-forced roster. Returning an
  // empty catalogue keeps every filter honest, including tenant-level shifts.
  if (req.auth.role === 'manager' && !req.auth.branchId) {
    return res.json({
      branches: [],
      departments: [],
      designations: [],
      shifts: [],
    });
  }

  const { sql, params } = buildUserFilterOptionsQuery(req.auth);
  try {
    const { rows } = await req.db.query(sql, params);
    const options = rows[0] || {};
    return res.json({
      branches: Array.isArray(options.branches) ? options.branches : [],
      departments: Array.isArray(options.departments) ? options.departments : [],
      designations: Array.isArray(options.designations) ? options.designations : [],
      shifts: Array.isArray(options.shifts) ? options.shifts : [],
    });
  } catch (e) {
    return next(e);
  }
}

// Literal route MUST precede /:id.
router.get('/filter-options', authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), listUserFilterOptions);

// ── GET /v1/users/me — the caller's OWN profile + org hierarchy (any role; you can
// always see yourself). MUST be registered BEFORE /:id so "me" isn't parsed as a uuid.
router.get('/me', authRequired, tenantContext, async (req, res, next) => {
  try {
    const user = await fetchUser(req.db, req.auth.userId);
    if (!user) return res.status(404).json({ error: 'not_found' });
    return res.json({ user: userForRole(user, req.auth.role) });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/users/:id ────────────────────────────────────────────────────────────
// Effective-dated compensation (Payroll V2 single source).
const COMP_DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-([0-2]\d|3[01])$/;
const compensationDate = z.string().regex(COMP_DATE_RE).refine((v) => {
  const d = new Date(`${v}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
}, 'invalid_date');
const compensationCreateSchema = z.object({
  effective_from: compensationDate,
  pay_basis: z.enum(['monthly', 'daily']),
  rate_amount: z.number().positive().max(1e11),
  payroll_group_id: z.string().uuid().nullable().optional(),
  reason: z.string().trim().min(1).max(1000),
}).strict();

const COMPENSATION_COLS = `id, tenant_id, user_id, version,
  to_char(effective_from,'YYYY-MM-DD') AS effective_from,
  to_char(effective_to,'YYYY-MM-DD') AS effective_to,
  pay_basis, rate_amount, payroll_group_id, reason, source,
  created_by, created_at`;

async function compensationVersions(db, tenantId, userId) {
  const { rows } = await db.query(
    `SELECT ${COMPENSATION_COLS},
            (effective_from <= CURRENT_DATE
             AND (effective_to IS NULL OR effective_to >= CURRENT_DATE)) AS is_current
       FROM anvatrix.employee_compensation_versions
      WHERE tenant_id = $1 AND user_id = $2
      ORDER BY effective_from DESC, version DESC`,
    [tenantId, userId]
  );
  return rows;
}

router.get('/:id/compensations', authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      if (!(await compensationTableReady(req.db))) {
        return res.status(503).json({ error: 'compensation_not_migrated' });
      }
      const emp = (await req.db.query(
        `SELECT u.id,
                COALESCE(u.payroll_group_id,b.payroll_group_id) AS resolved_group_id,
                CASE WHEN u.payroll_group_id IS NOT NULL THEN 'employee_assignment'
                     WHEN b.payroll_group_id IS NOT NULL THEN 'branch_assignment'
                     ELSE 'unresolved' END AS payroll_group_resolution_source,
                pg.name AS resolved_group_name,
                pg.is_active AS resolved_group_is_active
           FROM anvatrix.users u
           LEFT JOIN anvatrix.branches b
             ON b.id=u.branch_id AND b.tenant_id=u.tenant_id
           LEFT JOIN anvatrix.payroll_groups pg
             ON pg.id=COALESCE(u.payroll_group_id,b.payroll_group_id)
            AND pg.tenant_id=u.tenant_id
          WHERE u.tenant_id = $1 AND u.id = $2 AND u.role <> 'super_admin'`,
        [tenantId, id]
      )).rows[0];
      if (!emp) return res.status(404).json({ error: 'not_found' });
      const versions = await compensationVersions(req.db, tenantId, id);
      const resolvedPayrollGroup = emp.resolved_group_id ? {
        id: emp.resolved_group_id,
        name: emp.resolved_group_name,
        is_active: emp.resolved_group_is_active === true,
      } : null;
      return res.json({
        current: versions.find((v) => v.is_current) || null,
        versions,
        resolved_payroll_group: resolvedPayrollGroup,
        payroll_group_resolution_source: emp.payroll_group_resolution_source,
      });
    } catch (e) { return next(e); }
  });

router.post('/:id/compensations', authRequired, tenantContext,
  requireRole('super_admin', 'admin'), async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const parsed = compensationCreateSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const d = parsed.data;
    const tenantId = req.auth.tenantId;
    try {
      if (!(await compensationTableReady(req.db))) {
        return res.status(503).json({ error: 'compensation_not_migrated' });
      }
      const emp = (await req.db.query(
        `SELECT id FROM anvatrix.users
          WHERE tenant_id = $1 AND id = $2 AND is_active AND role <> 'super_admin'`,
        [tenantId, id]
      )).rows[0];
      if (!emp) return res.status(404).json({ error: 'not_found' });

      if (d.payroll_group_id) {
        const gr = (await req.db.query(
          `SELECT id FROM anvatrix.payroll_groups
            WHERE tenant_id = $1 AND id = $2 AND is_active`,
          [tenantId, d.payroll_group_id]
        )).rows[0];
        if (!gr) return res.status(400).json({ error: 'invalid_payroll_group' });
      }

      await req.db.query(
        `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))`,
        [`compensation:${tenantId}:${id}`]
      );
      const existing = (await req.db.query(
        `SELECT id, version, to_char(effective_from,'YYYY-MM-DD') AS effective_from,
                to_char(effective_to,'YYYY-MM-DD') AS effective_to
           FROM anvatrix.employee_compensation_versions
          WHERE tenant_id = $1 AND user_id = $2
          ORDER BY effective_from DESC, version DESC FOR UPDATE`,
        [tenantId, id]
      )).rows;

      if (existing.some((v) => v.effective_from >= d.effective_from)) {
        return res.status(409).json({ error: 'effective_date_conflict' });
      }
      const open = existing.find((v) => v.effective_to == null);
      if (open) {
        await req.db.query(
          `UPDATE anvatrix.employee_compensation_versions
              SET effective_to = ($3::date - 1)
            WHERE tenant_id = $1 AND id = $2 AND effective_to IS NULL`,
          [tenantId, open.id, d.effective_from]
        );
      }
      const nextVersion = existing.reduce((m, v) => Math.max(m, Number(v.version) || 0), 0) + 1;
      const ins = await req.db.query(
        `INSERT INTO anvatrix.employee_compensation_versions
           (tenant_id, user_id, version, effective_from, pay_basis, rate_amount,
            payroll_group_id, reason, source, created_by)
         VALUES ($1,$2,$3,$4::date,$5,$6,$7,$8,'manual',$9)
         RETURNING id`,
        [tenantId, id, nextVersion, d.effective_from, d.pay_basis, d.rate_amount,
          d.payroll_group_id ?? null, d.reason, req.auth.userId]
      );
      const versions = await compensationVersions(req.db, tenantId, id);
      const compensation = versions.find((v) => v.id === ins.rows[0].id);
      return res.status(201).json({ compensation });
    } catch (e) {
      if (e.code === '23P01') return res.status(409).json({ error: 'compensation_overlap' });
      if (e.code === '23505') return res.status(409).json({ error: 'effective_date_conflict' });
      return next(e);
    }
  });

router.get('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin', 'manager'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    try {
      const user = await fetchUser(req.db, id);
      if (!user) return res.status(404).json({ error: 'not_found' });
      // manager may only read a user in their OWN branch (mirror the list scope;
      // 404 not 403 so it doesn't leak the existence of out-of-branch users). The null-branch
      // guard is REQUIRED: JS `null !== null` is false, so without it a null-branch manager
      // could read a null-branch (unassigned) user's detail — the list path is already safe
      // because SQL `u.branch_id = NULL` matches nobody. (Day-50: closes the Day-49 null/null gap.)
      if (
        req.auth.role === 'manager' &&
        (req.auth.branchId == null || user.branch_id !== req.auth.branchId)
      ) {
        return res.status(404).json({ error: 'not_found' });
      }
      return res.json({ user: userForRole(user, req.auth.role) });
    } catch (e) {
      return next(e);
    }
  });

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/; // DATE column → date-only, no time component
const patchSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    mobile: z.string().trim().min(6).max(20),
    role: z.enum(ASSIGNABLE_ROLES),
    branch_id: z.string().uuid().nullable(),
    department_id: z.string().uuid().nullable(),
    designation_id: z.string().uuid().nullable(),
    reporting_to_user_id: z.string().uuid().nullable(),
    shift_id: z.string().uuid().nullable(),
    date_of_joining: z.string().regex(ISO_DATE).nullable(),
    is_crm_user: z.boolean(),
    // OFF = holds a CRM login but is never handed a new lead (manager / accounts / owner).
    receives_leads: z.boolean(),
    is_active: z.boolean(),
    // HR/statutory/bank/personal profile (Phase 1 Day 2). TEXT → trim/max(200)/nullable;
    // booleans plain; monthly_salary NUMERIC ≥ 0; salary_type/gender constrained enums;
    // dob a date-only string. NO payroll_group_id (Phase 3).
    pf_account_no: z.string().trim().max(200).nullable(),
    uan_no: z.string().trim().max(200).nullable(),
    esic_ip_no: z.string().trim().max(200).nullable(),
    pan_no: z.string().trim().max(200).nullable(),
    pf_applicable: z.boolean(),
    esi_applicable: z.boolean(),
    salary_type: z.enum(['monthly', 'hourly']).nullable(),
    monthly_salary: z.number().nonnegative().nullable(),
    bank_account_no: z.string().trim().max(200).nullable(),
    bank_ifsc: z.string().trim().max(200).nullable(),
    bank_name: z.string().trim().max(200).nullable(),
    bank_holder_name: z.string().trim().max(200).nullable(),
    dob: z.string().regex(ISO_DATE).nullable(),
    gender: z.enum(['male', 'female', 'other']).nullable(),
    address: z.string().trim().max(200).nullable(),
    emergency_contact_name: z.string().trim().max(200).nullable(),
    emergency_contact_phone: z.string().trim().max(200).nullable(),
  })
  .partial()
  .strict();

// ── PATCH /v1/users/:id ──────────────────────────────────────────────────────────
router.patch('/:id', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    const parsed = patchSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    if (Object.keys(data).length === 0) return res.status(400).json({ error: 'empty_update' });

    // Deploy-window compatibility: before the owner applies Payroll V2, the
    // legacy profile fields keep working. Once the canonical table exists they
    // are no longer an authoritative salary write path.
    const callerId = req.auth.userId;
    const callerRole = req.auth.role;
    try {
      if ((data.salary_type !== undefined || data.monthly_salary !== undefined)
        && await compensationTableReady(req.db)) {
        return res.status(409).json({ error: 'compensation_endpoint_required' });
      }
      // RLS scopes this to the caller's tenant → a foreign id simply isn't found.
      const { rows } = await req.db.query(
        `SELECT id, role, is_active, is_crm_user, branch_id, department_id, designation_id
           FROM anvatrix.users WHERE id = $1
           FOR UPDATE`,
        [id]
      );
      const target = rows[0];
      if (!target) return res.status(404).json({ error: 'not_found' });
      const isDeactivation = target.is_active === true && data.is_active === false;

      // Only a super_admin may modify a super_admin (an admin can't touch the owner).
      if (target.role === 'super_admin' && callerRole !== 'super_admin') {
        return res.status(403).json({ error: 'forbidden_target' });
      }
      // Only a super_admin may GRANT the admin role (mirrors /auth/signup).
      if (data.role === 'admin' && callerRole !== 'super_admin') {
        return res.status(403).json({ error: 'forbidden_role' });
      }
      // Self-guards: you can't change your OWN role or deactivate yourself (lockout).
      if (id === callerId) {
        if (data.role !== undefined && data.role !== target.role) {
          return res.status(403).json({ error: 'cannot_change_own_role' });
        }
        if (data.is_active === false) {
          return res.status(403).json({ error: 'cannot_deactivate_self' });
        }
      }
      // A branch reassignment must target a live branch in THIS tenant (clean 400 vs
      // an FK 500 or a cross-tenant leak).
      if (data.branch_id) {
        const { rows: b } = await req.db.query(
          `SELECT 1 FROM anvatrix.branches WHERE id = $1 AND is_active`,
          [data.branch_id]
        );
        if (b.length === 0) return res.status(400).json({ error: 'invalid_branch' });
      }

      // ── HR placement (Day-46) — validate each FK on req.db (RLS → THIS tenant only),
      // then enforce STRICT coherence on the EFFECTIVE placement. A clear 4xx beats an
      // FK 500 or a cross-tenant leak.
      const has = (k) => Object.prototype.hasOwnProperty.call(data, k);
      const lc = (v) => (v == null ? null : String(v).toLowerCase()); // UUIDs case-insensitive
      const effBranch = lc(has('branch_id') ? data.branch_id : target.branch_id);
      const effDept = lc(has('department_id') ? data.department_id : target.department_id);
      const effDesig = lc(has('designation_id') ? data.designation_id : target.designation_id);

      if (has('department_id') && data.department_id !== null) {
        const { rows: d } = await req.db.query(
          `SELECT 1 FROM anvatrix.departments WHERE id = $1 AND is_active`, [data.department_id]);
        if (!d.length) return res.status(400).json({ error: 'invalid_department' });
      }
      if (has('designation_id') && data.designation_id !== null) {
        const { rows: g } = await req.db.query(
          `SELECT 1 FROM anvatrix.designations WHERE id = $1 AND is_active`, [data.designation_id]);
        if (!g.length) return res.status(400).json({ error: 'invalid_designation' });
      }
      if (has('shift_id') && data.shift_id !== null) {
        const { rows: s } = await req.db.query(
          `SELECT 1 FROM anvatrix.shifts WHERE id = $1 AND is_active`, [data.shift_id]);
        if (!s.length) return res.status(400).json({ error: 'invalid_shift' });
      }
      if (has('reporting_to_user_id') && data.reporting_to_user_id !== null) {
        // Self-reference guard (D46 §3.2). The multi-hop cycle-CTE is deferred to Phase-3.
        if (data.reporting_to_user_id === id) {
          return res.status(422).json({ error: 'cannot_report_to_self' });
        }
        const { rows: m } = await req.db.query(
          `SELECT 1 FROM anvatrix.users WHERE id = $1 AND is_active`, [data.reporting_to_user_id]);
        if (!m.length) return res.status(400).json({ error: 'invalid_manager' });
      }
      // STRICT coherence (D46 §3.1) — ONLY when the placement actually changed (a
      // name-only edit must never be blocked by pre-existing data). A branch change
      // re-validates the unchanged dept; a dept change re-validates the unchanged designation.
      const placementTouched =
        has('branch_id') || has('department_id') || has('designation_id');
      if (placementTouched && effDept !== null) {
        const { rows: d } = await req.db.query(
          `SELECT branch_id FROM anvatrix.departments WHERE id = $1`, [effDept]);
        if (d.length && lc(d[0].branch_id) !== effBranch) {
          return res.status(409).json({ error: 'department_branch_mismatch' });
        }
      }
      if (placementTouched && effDesig !== null) {
        const { rows: g } = await req.db.query(
          `SELECT department_id FROM anvatrix.designations WHERE id = $1`, [effDesig]);
        if (g.length && lc(g[0].department_id) !== effDept) {
          return res.status(409).json({ error: 'designation_department_mismatch' });
        }
      }
      // NOTE: the tenant always keeps ≥1 active super_admin without a dedicated "last
      // owner" guard — the self-guards above block an owner from demoting/deactivating
      // THEMSELVES, and forbidden_target blocks an admin from touching an owner, so the
      // only actor who can demote a super_admin is ANOTHER super_admin (who remains).

      // A manager must always have a branch (the no-branch scope trap) — reject any PATCH
      // that would leave a manager branchless, whether by promoting to manager without a
      // branch or by clearing an existing manager's branch. (Policy: Vipin, 2026-06-19.)
      const effRole = has('role') ? data.role : target.role;
      if (effRole === 'manager' && effBranch === null) {
        return res.status(422).json({ error: 'manager_without_branch' });
      }
      // B2: reactivating a user (is_active false→true) consumes a seat — enforce the plan's
      // max_users cap, the same 402 gate /auth/signup uses (PATCH previously bypassed it).
      if (target.is_active === false && data.is_active === true) {
        await assertUserCapacity(req.db, req.auth.tenantId);
      }

      const sets = [];
      const params = [];
      const add = (col, val) => { params.push(val); sets.push(`${col} = $${params.length}`); };
      for (const col of [
        'name', 'mobile', 'role', 'branch_id', 'department_id', 'designation_id',
        'reporting_to_user_id', 'shift_id', 'date_of_joining', 'is_crm_user', 'receives_leads', 'is_active',
        'pf_account_no', 'uan_no', 'esic_ip_no', 'pan_no', 'pf_applicable',
        'esi_applicable', 'salary_type', 'monthly_salary', 'bank_account_no',
        'bank_ifsc', 'bank_name', 'bank_holder_name', 'dob', 'gender', 'address',
        'emergency_contact_name', 'emergency_contact_phone',
      ]) {
        if (data[col] !== undefined) add(col, data[col]);
      }
      // Deactivating OR changing a role must END the user's sessions — otherwise a stale
      // JWT keeps their OLD role / access until it expires (~15 min) and a still-live
      // refresh token would resurrect the session on reactivation. Mirror the
      // /auth/reset-confirm pattern: bump token_version + revoke live refresh tokens.
      // D3: a branch_id change ALSO must end sessions — scope.js keys row visibility on the
      // 'bid' JWT claim baked at login, so without this the user keeps the OLD branch's scope for
      // up to ~15 min (a cross-branch over-read).
      const branchChanged =
        Object.prototype.hasOwnProperty.call(data, 'branch_id') &&
        lc(data.branch_id) !== lc(target.branch_id);
      const roleChanged = data.role !== undefined && data.role !== target.role;
      // Removing CRM/call access is an authorization boundary just like a role
      // or branch change.  Without a token-version bump, an already-issued
      // purpose token could keep syncing call metadata/recordings for its full
      // lifetime, and a normal access token could keep writing until expiry.
      const crmAccessRemoved = target.is_crm_user === true && data.is_crm_user === false;
      const endSessions = data.is_active === false || roleChanged || branchChanged || crmAccessRemoved;
      if (endSessions) sets.push('token_version = token_version + 1');

      params.push(id);
      await req.db.query(
        `UPDATE anvatrix.users SET ${sets.join(', ')} WHERE id = $${params.length}`,
        params
      );
      if (endSessions) {
        const sessionEndReason = data.is_active === false
          ? 'user_deactivated'
          : roleChanged
            ? 'role_changed'
            : branchChanged
              ? 'branch_changed'
              : 'crm_access_removed';
        await req.db.query(
          `UPDATE anvatrix.refresh_tokens
              SET revoked_at = now(), revoked_reason = $2
            WHERE user_id = $1 AND revoked_at IS NULL`,
          [id, sessionEndReason]
        );
        await revokeMobileDeviceCredentials(req.db, {
          tenantId: req.auth.tenantId,
          userId: id,
          reason: sessionEndReason,
          // Deactivation and CRM-policy removal are deliberate stops, not
          // outages.  `paused` is suppressed by callHealthAlertSweeper; role
          // and branch rotations remain token-expired recovery conditions.
          healthStatus: data.is_active === false || crmAccessRemoved
            ? 'paused'
            : 'token_expired',
        });
        req.afterCommit.push(() => invalidatePurposeTokenRevalidation(id));
      }
      const user = await fetchUser(req.db, id);
      const response = { user };
      if (isDeactivation) {
        response.warnings = {
          outstanding_assets: await getDeactivationAssetWarning(
            req.db, req.auth.tenantId, id
          ),
        };
      }
      return res.json(response);
    } catch (e) {
      if (e.code === '23505') {
        const field = /email/.test(e.constraint || '')
          ? 'email'
          : /mobile/.test(e.constraint || '')
            ? 'mobile'
            : 'field';
        return res.status(409).json({ error: 'duplicate', field });
      }
      if (e instanceof PlanLimitError) {
        return res.status(402).json({
          error: 'plan_limit_reached', resource: e.resource, limit: e.limit, current: e.current,
        });
      }
      return next(e);
    }
  });

// ── POST /v1/users/:id/resend-invite ─────────────────────────────────────────────
// Re-issue a fresh 24h set-password link for an UNVERIFIED user and email it (when
// SMTP is off, hand the link back so onboarding isn't blocked — mirrors /auth/signup).
router.post('/:id/resend-invite', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const { id } = req.params;
    if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
    try {
      const { rows } = await req.db.query(
        `SELECT id, name, email, role, is_email_verified FROM anvatrix.users WHERE id = $1`,
        [id]
      );
      const u = rows[0];
      if (!u) return res.status(404).json({ error: 'not_found' });
      if (u.is_email_verified) return res.status(409).json({ error: 'already_verified' });
      if (u.role === 'super_admin' && req.auth.role !== 'super_admin') {
        return res.status(403).json({ error: 'forbidden_target' });
      }

      // Retire any still-live set-password links for this user so only the NEWEST one
      // works (a resend usually means the earlier link went astray — don't leave it live).
      await req.db.query(
        `UPDATE anvatrix.email_verification_tokens SET used_at = now()
          WHERE user_id = $1 AND used_at IS NULL`,
        [u.id]
      );
      const rawToken = randomToken();
      await req.db.query(
        `INSERT INTO anvatrix.email_verification_tokens (tenant_id, user_id, token_hash, expires_at)
         VALUES ($1, $2, $3, $4)`,
        [req.auth.tenantId, u.id, sha256(rawToken), hoursFromNow(VERIFY_TTL_HOURS)]
      );
      const link = `${config.apiBaseUrl}/auth/verify?token=${rawToken}`;
      let emailed = false;
      try {
        const result = await sendVerificationEmail(u.email, u.name, link);
        emailed = !(result && result.skipped);
      } catch (mailErr) {
        logger.warn({ err: mailErr.message }, '[users] resend-invite email failed to send');
      }
      const body = { ok: true, emailed };
      if (!emailed) body.verification_link = link;
      return res.json(body);
    } catch (e) {
      return next(e);
    }
  });

// ── POST /v1/users/import — bulk employee onboarding from a CSV (Day-49 T3). ─────────
// Direct CSV (NOT the R2 lead pipeline): the client posts the raw CSV text; the server
// parses → resolves branch/dept/designation/shift BY NAME → dedups (email+mobile+emp_code,
// SELECT-before-INSERT, no ON CONFLICT) → seat-cap-gates the whole batch → inserts each
// user UNVERIFIED with ONE shared placeholder hash + a 24h set-password token, returning a
// links list (NO auto-email — the admin distributes them). Bounded by MAX_IMPORT_ROWS + the
// plan seat cap; runs in the request's single tenantContext transaction (atomic).
const importSchema = z.object({ csv: z.string().min(1).max(900_000) });
const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

router.post('/import', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = importSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const tenantId = req.auth.tenantId;
    const callerRole = req.auth.role;
    let headers, rows;
    try {
      ({ headers, rows } = parseCsv(parsed.data.csv));
    } catch (_) {
      return res.status(400).json({ error: 'unparseable_csv' });
    }
    if (!rows.length) return res.status(400).json({ error: 'empty_csv' });
    if (rows.length > MAX_IMPORT_ROWS) {
      return res.status(400).json({ error: 'too_many_rows', max: MAX_IMPORT_ROWS, count: rows.length });
    }

    const lc = (s) => String(s || '').toLowerCase();
    // Header → column index (case-insensitive; first occurrence wins).
    const idx = {};
    headers.forEach((h, i) => { const k = lc(h).trim(); if (!(k in idx)) idx[k] = i; });
    const cell = (row, ...names) => {
      for (const n of names) {
        const i = idx[n];
        if (i != null && row[i] != null) { const v = String(row[i]).trim(); if (v) return v; }
      }
      return '';
    };

    try {
      // Pre-fetch the tenant's lookup maps (one query each → resolve names in-memory, not
      // per-row). All on req.db (RLS-scoped to THIS tenant). Keys are lower-cased.
      const branchBy = new Map();
      for (const b of (await req.db.query(
        `SELECT id, name FROM anvatrix.branches WHERE tenant_id = $1 AND is_active`, [tenantId])).rows) {
        branchBy.set(lc(b.name), b.id);
      }
      const deptBy = new Map(); // `${branch_id}|name`
      for (const d of (await req.db.query(
        `SELECT id, name, branch_id FROM anvatrix.departments WHERE tenant_id = $1 AND is_active`, [tenantId])).rows) {
        deptBy.set(`${d.branch_id}|${lc(d.name)}`, d.id);
      }
      const desigBy = new Map(); // `${department_id}|name`
      for (const g of (await req.db.query(
        `SELECT id, name, department_id FROM anvatrix.designations WHERE tenant_id = $1 AND is_active`, [tenantId])).rows) {
        desigBy.set(`${g.department_id}|${lc(g.name)}`, g.id);
      }
      const shiftBy = new Map();
      for (const s of (await req.db.query(
        `SELECT id, name FROM anvatrix.shifts WHERE tenant_id = $1 AND is_active`, [tenantId])).rows) {
        shiftBy.set(lc(s.name), s.id);
      }
      // Existing users → dedup sets (email lower, mobile trimmed, emp_code lower).
      const existing = (await req.db.query(
        `SELECT email, mobile, emp_code FROM anvatrix.users WHERE tenant_id = $1`, [tenantId])).rows;
      const seenEmail = new Set(existing.map((u) => lc(u.email)));
      const seenMobile = new Set(existing.map((u) => String(u.mobile || '').trim()));
      const seenEmp = new Set(existing.filter((u) => u.emp_code).map((u) => lc(u.emp_code)));

      const valid = [];
      const errors = [];
      let r = 0;
      for (const row of rows) {
        r += 1;
        const name = cell(row, 'name', 'full name', 'employee name');
        const email = cell(row, 'email', 'email id', 'email address');
        const mobile = cell(row, 'mobile', 'mobile number', 'phone', 'phone number', 'contact');
        const empCode = cell(row, 'emp code', 'emp_code', 'employee code', 'code');
        const branchName = cell(row, 'branch');
        const deptName = cell(row, 'department', 'dept');
        const desigName = cell(row, 'designation', 'title');
        const shiftName = cell(row, 'shift');
        let role = lc(cell(row, 'role') || 'user');
        if (!ASSIGNABLE_ROLES.includes(role)) role = 'user';
        if (role === 'admin' && callerRole !== 'super_admin') role = 'user'; // only super_admin grants admin

        if (!name) { errors.push({ row: r, reason: 'Name is required' }); continue; }
        if (!EMAIL_RE.test(email)) { errors.push({ row: r, reason: 'A valid email is required' }); continue; }
        if (mobile.length < 6) { errors.push({ row: r, reason: 'A valid mobile is required' }); continue; }

        const el = lc(email);
        if (seenEmail.has(el)) { errors.push({ row: r, reason: `Duplicate email ${email}` }); continue; }
        if (seenMobile.has(mobile)) { errors.push({ row: r, reason: `Duplicate mobile ${mobile}` }); continue; }
        if (empCode && seenEmp.has(lc(empCode))) { errors.push({ row: r, reason: `Duplicate employee code ${empCode}` }); continue; }

        // Org placement by NAME — each is optional, but a given name MUST resolve (in this
        // tenant) AND be coherent (dept in branch, designation in dept).
        let branchId = null, deptId = null, desigId = null, shiftId = null;
        if (branchName) {
          branchId = branchBy.get(lc(branchName)) || null;
          if (!branchId) { errors.push({ row: r, reason: `Unknown branch "${branchName}"` }); continue; }
        }
        if (deptName) {
          if (!branchId) { errors.push({ row: r, reason: 'Department needs a branch' }); continue; }
          deptId = deptBy.get(`${branchId}|${lc(deptName)}`) || null;
          if (!deptId) { errors.push({ row: r, reason: `Unknown department "${deptName}" in that branch` }); continue; }
        }
        if (desigName) {
          if (!deptId) { errors.push({ row: r, reason: 'Designation needs a department' }); continue; }
          desigId = desigBy.get(`${deptId}|${lc(desigName)}`) || null;
          if (!desigId) { errors.push({ row: r, reason: `Unknown designation "${desigName}" in that department` }); continue; }
        }
        if (shiftName) {
          shiftId = shiftBy.get(lc(shiftName)) || null;
          if (!shiftId) { errors.push({ row: r, reason: `Unknown shift "${shiftName}"` }); continue; }
        }

        valid.push({ name, email, mobile, empCode: empCode || null, role, branchId, deptId, desigId, shiftId });
        seenEmail.add(el);
        seenMobile.add(mobile);
        if (empCode) seenEmp.add(lc(empCode));
      }

      if (!valid.length) {
        return res.status(422).json({ error: 'no_valid_rows', imported: 0, skipped: errors.length, errors });
      }
      // Seat cap for the WHOLE batch (402 if it would exceed the plan's max_users).
      await assertUserCapacity(req.db, tenantId, valid.length);

      // ONE shared placeholder hash — login is gated on email-verification, so every imported
      // user MUST set their own password via the link; per-row bcrypt would be wasted CPU.
      const placeholderHash = await bcrypt.hash(randomToken(), BCRYPT_ROUNDS);
      const runId = crypto.randomUUID();
      const links = [];
      for (const u of valid) {
        const ins = await req.db.query(
          `INSERT INTO anvatrix.users
             (tenant_id, branch_id, department_id, designation_id, shift_id, role, name, mobile,
              email, password_hash, emp_code, is_email_verified, import_run_id)
           VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,FALSE,$12) RETURNING id`,
          [tenantId, u.branchId, u.deptId, u.desigId, u.shiftId, u.role, u.name, u.mobile,
            u.email, placeholderHash, u.empCode, runId]
        );
        const rawToken = randomToken();
        await req.db.query(
          `INSERT INTO anvatrix.email_verification_tokens (tenant_id, user_id, token_hash, expires_at)
           VALUES ($1,$2,$3,$4)`,
          [tenantId, ins.rows[0].id, sha256(rawToken), hoursFromNow(VERIFY_TTL_HOURS)]
        );
        links.push({ name: u.name, email: u.email, link: `${config.apiBaseUrl}/auth/verify?token=${rawToken}` });
      }
      // Force the DEFERRED emp_code unique check to fire NOW — a concurrent-import race on a
      // NEW emp_code would otherwise fail only at COMMIT (after a 201). This surfaces it as a
      // clean 409 via the catch (email/mobile are non-deferrable → already fail-fast).
      await req.db.query('SET CONSTRAINTS ALL IMMEDIATE');

      logger.info({ tenantId, runId, imported: valid.length, skipped: errors.length }, '[users] employee import');
      // NO auto-email — return the set-password links for the admin to distribute.
      return res.status(201).json({
        run_id: runId,
        imported: valid.length,
        skipped: errors.length,
        errors,
        links,
      });
    } catch (e) {
      if (e instanceof PlanLimitError) {
        return res.status(402).json({ error: 'plan_limit_reached', resource: e.resource, limit: e.limit, current: e.current });
      }
      if (e.code === '23505') return res.status(409).json({ error: 'duplicate', detail: e.constraint });
      return next(e);
    }
  });

module.exports = router;
module.exports.__test = { buildUserFilterOptionsQuery, listUserFilterOptions };
