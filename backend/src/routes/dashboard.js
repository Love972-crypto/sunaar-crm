// ============================================================================
// Basic dashboard (§7.9 · Day 24 T3/T4) — one call returns the home-screen
// numbers: stage distribution, new-lead counts (today/7d/30d), tasks due today,
// recent leads, and 30-day source ROI. All queries are RLS-scoped (req.db) AND
// run through applyScope so within-tenant ROLE visibility holds (an agent sees
// only their own leads/tasks; a manager sees their branch). Read-only.
//
// Queries run SEQUENTIALLY: req.db is a single tenant-bound connection, so a pg
// client can't run them in parallel. The dashboard is not a hot path; fine.
// (T5's materialized snapshots for >100k-row tenants are a later optimization.)

const express = require('express');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { applyScope } = require('../middleware/scope');

const router = express.Router();

// Day boundary in the business timezone (matches routes/tasks.js) so "today" means
// the local calendar day, not UTC midnight.
const DAY_START = "date_trunc('day', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata'";

router.get('/', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const t = req.auth.tenantId;
  try {
    // 1. Active leads by lifecycle stage (the pipeline distribution) — role-scoped.
    const p1 = [t];
    const sc1 = req.scope.customerClause(p1);
    const stage = await req.db.query(
      `SELECT lifecycle_stage, count(*)::int AS n
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL${sc1 ? ` AND ${sc1}` : ''}
        GROUP BY lifecycle_stage`,
      p1
    );
    const stageCounts = {};
    for (const r of stage.rows) stageCounts[r.lifecycle_stage] = r.n;

    // 2. New leads: today (local day) / last 7d / last 30d (rolling) — role-scoped.
    const p2 = [t];
    const sc2 = req.scope.customerClause(p2);
    const fresh = await req.db.query(
      `SELECT
         count(*) FILTER (WHERE created_at >= ${DAY_START})::int            AS today,
         count(*) FILTER (WHERE created_at >= now() - interval '7 days')::int  AS week,
         count(*) FILTER (WHERE created_at >= now() - interval '30 days')::int AS month
       FROM anvatrix.customers
       WHERE tenant_id = $1 AND deleted_at IS NULL${sc2 ? ` AND ${sc2}` : ''}`,
      p2
    );

    // 3. Tasks due TODAY (still open) — count + a short list — role-scoped.
    const p3 = [t];
    const sc3 = req.scope.taskClause(p3, t);
    const dueCount = await req.db.query(
      `SELECT count(*)::int AS n
         FROM anvatrix.tasks
        WHERE tenant_id = $1 AND status IN ('pending', 'in_progress')
          AND due_at >= ${DAY_START}
          AND due_at <  ${DAY_START} + interval '1 day'${sc3 ? ` AND ${sc3}` : ''}`,
      p3
    );
    const p3b = [t];
    const sc3b = req.scope.taskClause(p3b, t);
    const dueTasks = await req.db.query(
      `SELECT tk.id, tk.title, tk.due_at, c.name AS customer_name
         FROM anvatrix.tasks tk
         LEFT JOIN anvatrix.customers c ON c.id = tk.customer_id AND c.deleted_at IS NULL
        WHERE tk.tenant_id = $1 AND tk.status IN ('pending', 'in_progress')
          AND tk.due_at >= ${DAY_START}
          AND tk.due_at <  ${DAY_START} + interval '1 day'${sc3b ? ` AND ${sc3b}` : ''}
        ORDER BY tk.due_at ASC
        LIMIT 10`,
      p3b
    );

    // 4. Recent leads (newest first) — role-scoped.
    const p4 = [t];
    const sc4 = req.scope.customerClause(p4);
    const recent = await req.db.query(
      `SELECT id, name, lifecycle_stage, created_at
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL${sc4 ? ` AND ${sc4}` : ''}
        ORDER BY created_at DESC
        LIMIT 8`,
      p4
    );

    // 5. Source ROI — leads captured by source in the last 30 days. Scope + the
    // soft-delete check ride on the PARENT customer (a source row alone has no
    // assignee/branch and would otherwise leak deleted/foreign-branch leads).
    const p5 = [t];
    const sc5 = req.scope.customerClause(p5, {
      assignedCol: 'c.assigned_agent_id',
      branchCol: 'c.branch_id',
    });
    const sources = await req.db.query(
      `SELECT source, count(*)::int AS n
         FROM anvatrix.customer_sources cs
        WHERE cs.tenant_id = $1
          AND cs.captured_at >= now() - interval '30 days'
          AND EXISTS (
            SELECT 1 FROM anvatrix.customers c
             WHERE c.id = cs.customer_id AND c.deleted_at IS NULL${sc5 ? ` AND ${sc5}` : ''}
          )
        GROUP BY source
        ORDER BY n DESC
        LIMIT 8`,
      p5
    );

    return res.json({
      stage_counts: stageCounts,
      new_leads: {
        today: fresh.rows[0].today,
        week: fresh.rows[0].week,
        month: fresh.rows[0].month,
      },
      tasks_due_today: dueCount.rows[0].n,
      tasks: dueTasks.rows,
      recent_leads: recent.rows,
      source_roi: sources.rows.map((r) => ({ source: r.source, count: r.n })),
    });
  } catch (e) {
    return next(e);
  }
});

// ============================================================================
// HR overview (§5.1 "Dashboard inside Organisation" · Day 4) — a SIBLING route,
// additive and independent of the CRM `GET /` above (which is byte-unchanged).
// One call returns the org's headcount + today's present/on-leave/not-yet
// counts AND a per-branch breakdown so the owner sees WHICH branch is short, not
// just a company total (Risk #16). Read-only. Manager-tier:
//   super_admin / admin → ALL branches in the tenant
//   manager      → their OWN branch only (server-forced; a crafted query
//                         cannot widen it; a null-branch manager → 400)
//   any other role      → 403 (requireRole)
//
// The per-employee "today state" classification is cloned from
// routes/attendance.js GET /v1/attendance/branch-today (the status CASE +
// counts loop) so this surface stays consistent with the branch roster — but
// here it is AGGREGATED across the in-scope branches in a single SQL pass
// (GROUP BY branch) instead of returning the full per-employee roster.
//
// Same-day "absent" is not decided on this live overview. A no-punch employee
// stays `not_yet` until the day/period is closed by muster/payroll flows. The
// JSON keeps `today.absent` / `by_branch[].absent` as zero-valued compatibility
// fields for older clients, but the UI no longer shows an Absent KPI here.
router.get('/hr', authRequired, tenantContext,
  requireRole('super_admin', 'admin', 'manager'), async (req, res, next) => {
    try {
      const { tenantId, role, branchId: authBranchId } = req.auth;

      // Scope: manager is FORCE-scoped to their own branch (null → 400,
      // mirroring branch-today L552-558); admin/super_admin see every branch.
      let branchFilter = '';
      const params = [tenantId];
      if (role === 'manager') {
        if (authBranchId == null) return res.status(400).json({ error: 'no_branch_assigned' });
        params.push(authBranchId);
        branchFilter = ` AND u.branch_id = $${params.length}`;
      }

      // One pass over active, non-super_admin employees, joined to their branch +
      // shift + today's attendance row, classified exactly as branch-today does and
      // rolled up per branch. The LEFT JOIN dates onto `ar` in the ON clause (in a
      // WHERE it would collapse to INNER and drop non-punchers).
      //   present  = punched_in OR punched_out (physically marked today)
      //   on_leave = approved leave covering today
      //   not_yet  = no punch, not on leave/holiday/weekly_off; do not call a
      //              same-day no-punch employee absent on this live surface.
      //   absent   = compatibility field only; remains zero here.
      // Branch tz drives every "today"/"now" comparison (per-branch local day).
      const rows = (await req.db.query(
        `WITH emp AS (
           SELECT u.id AS user_id, u.branch_id,
                  b.name AS branch_name,
                  COALESCE(b.timezone, 'Asia/Kolkata') AS tz,
                  ar.id AS ar_id,
                  ar.status AS ar_status,
                  COALESCE(ar.late_minutes, 0)::int AS late_minutes,
                  s.start_time AS shift_start,
                  s.weekly_off_days
             FROM anvatrix.users u
             JOIN anvatrix.branches b ON b.id = u.branch_id
             LEFT JOIN anvatrix.shifts s ON s.id = u.shift_id AND s.tenant_id = u.tenant_id
             LEFT JOIN anvatrix.attendance_records ar
               ON ar.tenant_id = u.tenant_id AND ar.user_id = u.id
              AND ar.attendance_date = (now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date
            WHERE u.tenant_id = $1 AND u.is_active
              AND u.role <> 'super_admin'${branchFilter}
         ),
         classified AS (
           SELECT user_id, branch_id, branch_name, ar_status, late_minutes,
             CASE
               -- branch-today splits punched_in / punched_out; the HR overview only
               -- needs "physically marked today" → both fold into present.
               WHEN ar_id IS NOT NULL THEN 'present'
               WHEN EXISTS (SELECT 1 FROM anvatrix.leave_requests lr
                             WHERE lr.tenant_id = $1 AND lr.user_id = emp.user_id
                               AND lr.status = 'approved'
                               AND (now() AT TIME ZONE emp.tz)::date BETWEEN lr.from_date AND lr.to_date)
                 THEN 'on_leave'
               WHEN EXISTS (SELECT 1 FROM anvatrix.holidays h
                             WHERE h.tenant_id = $1 AND h.date = (now() AT TIME ZONE emp.tz)::date
                               AND (h.branch_id IS NULL OR h.branch_id = emp.branch_id))
                 THEN 'on_holiday'
               WHEN EXTRACT(DOW FROM (now() AT TIME ZONE emp.tz)::date)::int
                      = ANY(COALESCE(emp.weekly_off_days, ARRAY[]::int[]))
                 THEN 'weekly_off'
               ELSE 'not_yet'
             END AS status
             FROM emp
         )
         SELECT branch_id, branch_name,
                count(*)::int                                              AS headcount,
                count(*) FILTER (WHERE status = 'present')::int            AS present,
                count(*) FILTER (WHERE status = 'absent')::int             AS absent,
                count(*) FILTER (WHERE status = 'on_leave')::int           AS on_leave,
                count(*) FILTER (WHERE status = 'not_yet')::int            AS not_yet,
                count(*) FILTER (WHERE status = 'on_holiday')::int         AS on_holiday,
                count(*) FILTER (WHERE status = 'weekly_off')::int         AS weekly_off,
                count(*) FILTER (
                  WHERE status = 'present'
                    AND (late_minutes > 0 OR ar_status::text IN ('late', 'late_fined'))
                )::int                                                     AS late
           FROM classified
          GROUP BY branch_id, branch_name
          ORDER BY branch_name ASC`,
        params
      )).rows;

      const shiftRows = (await req.db.query(
        `WITH emp AS (
           SELECT u.id AS user_id, u.branch_id,
                  COALESCE(s.id::text, '') AS shift_id,
                  COALESCE(NULLIF(s.name, ''), 'No shift') AS shift_name,
                  COALESCE(b.timezone, 'Asia/Kolkata') AS tz,
                  ar.id AS ar_id,
                  ar.status AS ar_status,
                  COALESCE(ar.late_minutes, 0)::int AS late_minutes,
                  s.weekly_off_days
             FROM anvatrix.users u
             JOIN anvatrix.branches b ON b.id = u.branch_id
             LEFT JOIN anvatrix.shifts s ON s.id = u.shift_id AND s.tenant_id = u.tenant_id
             LEFT JOIN anvatrix.attendance_records ar
               ON ar.tenant_id = u.tenant_id AND ar.user_id = u.id
              AND ar.attendance_date = (now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date
            WHERE u.tenant_id = $1 AND u.is_active
              AND u.role <> 'super_admin'${branchFilter}
         ),
         classified AS (
           SELECT user_id, branch_id, shift_id, shift_name, ar_status, late_minutes,
             CASE
               WHEN ar_id IS NOT NULL THEN 'present'
               WHEN EXISTS (SELECT 1 FROM anvatrix.leave_requests lr
                             WHERE lr.tenant_id = $1 AND lr.user_id = emp.user_id
                               AND lr.status = 'approved'
                               AND (now() AT TIME ZONE emp.tz)::date BETWEEN lr.from_date AND lr.to_date)
                 THEN 'on_leave'
               WHEN EXISTS (SELECT 1 FROM anvatrix.holidays h
                             WHERE h.tenant_id = $1 AND h.date = (now() AT TIME ZONE emp.tz)::date
                               AND (h.branch_id IS NULL OR h.branch_id = emp.branch_id))
                 THEN 'on_holiday'
               WHEN EXTRACT(DOW FROM (now() AT TIME ZONE emp.tz)::date)::int
                      = ANY(COALESCE(emp.weekly_off_days, ARRAY[]::int[]))
                 THEN 'weekly_off'
               ELSE 'not_yet'
             END AS status
             FROM emp
         )
         SELECT shift_id, shift_name,
                count(*)::int                                              AS headcount,
                count(*) FILTER (WHERE status = 'present')::int            AS present,
                count(*) FILTER (WHERE status = 'absent')::int             AS absent,
                count(*) FILTER (WHERE status = 'on_leave')::int           AS on_leave,
                count(*) FILTER (WHERE status = 'not_yet')::int            AS not_yet,
                count(*) FILTER (WHERE status = 'on_holiday')::int         AS on_holiday,
                count(*) FILTER (WHERE status = 'weekly_off')::int         AS weekly_off,
                count(*) FILTER (
                  WHERE status = 'present'
                    AND (late_minutes > 0 OR ar_status::text IN ('late', 'late_fined'))
                )::int                                                     AS late
           FROM classified
          GROUP BY shift_id, shift_name
          ORDER BY shift_name ASC`,
        params
      )).rows;

      const todayLogins = (await req.db.query(
        `SELECT u.id AS user_id,
                COALESCE(u.emp_code, '') AS employee_code,
                u.name AS employee_name,
                COALESCE(desig.name, '') AS designation_name,
                COALESCE(s.name, '') AS shift_name,
                b.name AS branch_name,
                CASE WHEN ar.punch_out_at IS NULL THEN 'punched_in' ELSE 'punched_out' END AS status,
                ar.status AS attendance_status,
                COALESCE(ar.late_minutes, 0)::int AS late_minutes,
                TO_CHAR(COALESCE(ar.late_fine_amount, 0), 'FM999999990.00') AS late_fine_amount,
                ar.punch_in_at,
                ar.punch_out_at
           FROM anvatrix.users u
           JOIN anvatrix.branches b ON b.id = u.branch_id
           LEFT JOIN anvatrix.shifts s ON s.id = u.shift_id AND s.tenant_id = u.tenant_id
           LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = u.tenant_id
          JOIN anvatrix.attendance_records ar
             ON ar.tenant_id = u.tenant_id AND ar.user_id = u.id
            AND ar.attendance_date = (now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date
            AND ar.punch_in_at IS NOT NULL
          WHERE u.tenant_id = $1 AND u.is_active
            AND u.role <> 'super_admin'${branchFilter}
          ORDER BY (CASE WHEN ar.punch_out_at IS NULL THEN 0 ELSE 1 END),
                   b.name ASC, u.name ASC`,
        params
      )).rows;

      // Company totals = the sum across the in-scope branches.
      const today = { present: 0, absent: 0, on_leave: 0, not_yet: 0 };
      let headcount = 0;
      const byBranch = rows.map((r) => {
        headcount += r.headcount;
        today.present += r.present;
        today.absent += r.absent;
        today.on_leave += r.on_leave;
        today.not_yet += r.not_yet;
        return {
          branch_id: r.branch_id,
          name: r.branch_name,
          headcount: r.headcount,
          present: r.present,
          absent: r.absent,
          on_leave: r.on_leave,
          not_yet: r.not_yet,
          on_holiday: r.on_holiday,
          weekly_off: r.weekly_off,
          late: r.late,
        };
      });
      const byShift = shiftRows.map((r) => ({
        shift_id: r.shift_id,
        name: r.shift_name,
        headcount: r.headcount,
        present: r.present,
        absent: r.absent,
        on_leave: r.on_leave,
        not_yet: r.not_yet,
        on_holiday: r.on_holiday,
        weekly_off: r.weekly_off,
        late: r.late,
      }));

      return res.json({
        headcount,
        today,
        by_branch: byBranch,
        by_shift: byShift,
        today_logins: todayLogins,
        // TODO §5.7 attendance-permissions — there is no biometric-enrolment /
        // pending-device table yet, so this is a documented stub (NOT a fabricated
        // query). Day 5 renders it as a dimmed "Coming soon" tile, not a fake 0.
        pending_biometrics: null,
      });
    } catch (e) {
      return next(e);
    }
  });

module.exports = router;
