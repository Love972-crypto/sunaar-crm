// ============================================================================
// Anvatrix AI CRM — Payslips  (HRMS Phase 3 · Day 8 · §2.6 / §5.1 / §5.4)
// ============================================================================
// Mounted at `/v1`, so the paths are:
//   POST   /v1/payroll-runs/:runId/payslips/generate   render every finalized line → PRIVATE R2 +
//                                                       insert payslips rows; idempotent (admin-tier)
//   GET    /v1/payslips?month=YYYY-MM                   SELF-SERVICE: ONLY the caller's own payslips,
//                                                       each with a short-lived presigned GET (D8.3)
//   GET    /v1/users/:id/payslips                       admin/manager (branch-scoped) employee list
//   GET    /v1/payslips/:id/download                    a single presigned download (self OR admin/mgr)
//
// A payslip is salary PII → the PRIVATE R2 bucket ONLY. We use ONLY the private primitives
// (putObjectBytes / presignGet / isConfigured); the public-bucket helpers are NEVER imported.
//
// IMMUTABILITY (D8.2 / L-IMMUT-1): the PDF renders from the PERSISTED line columns + the frozen
// `snapshot` (+ live statutory IDs off users — stable identifiers, not money). NEVER a live
// recompute. A group edited after finalize cannot change a regenerated PDF (the generate test
// mutates the group post-finalize → frozen numbers).
//
// HARD DEP — Day 1 owns the payslips + payroll_runs/_lines DDL (applied BY HAND). Until then every
// handler 503s `not_migrated` (to_regclass gate) and the integration suite self-skips. Wired into
// server.js by this same day (app.use('/v1', payslipRoutes) AFTER payrollRunRoutes — the paths differ
// so there is no collision with /v1/payroll-runs/:id (no /payslips suffix there)).

const express = require('express');
const crypto = require('crypto');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const logger = require('../logger');
const { config } = require('../config');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { renderPayslip } = require('../services/payslipPdf');
const r2 = require('../services/r2');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MONTH_RE = /^\d{4}-(0[1-9]|1[0-2])$/; // YYYY-MM
const ADMIN = requireRole('super_admin', 'admin');
const MANAGER = requireRole('super_admin', 'admin', 'manager');

const writeLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 20,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});
const readLimiter = rateLimit({
  windowMs: 60_000, max: config.isTest ? 100000 : 120,
  standardHeaders: true, legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// True once Day-1's migration has been applied by hand. Probing payslips is enough (payroll_runs/_lines
// ship in the same hand-run batch). Mirrors payrollRuns.js tablesReady — a relation check, nothing more.
async function tablesReady(db) {
  const { rows } = await db.query("SELECT to_regclass('anvatrix.payslips') AS t");
  return rows[0] && rows[0].t != null;
}

// The persisted, frozen line columns + snapshot — the SOLE post-finalize read source (D8.2). No live
// recompute. Mirrors payrollRuns.js LINE_COLS.
// Every column is l.-qualified: the generate query joins users/branches/designations, so a bare
// `id` would be ambiguous — and selecting u.id alongside would shadow l.id in the result row
// (node-pg keeps the LAST duplicate name), silently corrupting run_line_id.
const LINE_COLS = `l.id, l.run_id, l.user_id,
  l.full_days, l.half_days, l.off_days, l.off_days_worked, l.paid_leave_days, l.unpaid_days, l.paid_days,
  l.daily_wage, l.gross_wages, l.earned_wages, l.other_earnings, l.overtime, l.extras, l.gross_earnings,
  l.epf, l.esi, l.pt, l.tds, l.penalties, l.other_deductions, l.net_payable, l.snapshot`;

// Live employee identity for the payslip header (stable IDs — D8.1). NOT money. Deliberately NO
// u.id — the employee id already rides in as l.user_id, and a second `id` column would win the
// duplicate-name collapse and replace the line id.
const EMP_COLS = `u.name, u.emp_code, u.uan_no, u.pf_account_no, u.esic_ip_no, u.pan_no,
  b.name AS branch_name, d.name AS designation`;

function downloadFilename(periodMonth, payslipId) {
  const m = MONTH_RE.test(String(periodMonth || '')) ? periodMonth : 'payslip';
  return `payslip-${m}-${String(payslipId).slice(0, 8)}.pdf`;
}

// ── POST /v1/payroll-runs/:runId/payslips/generate (admin; finalized/paid only) ──────────────
router.post('/payroll-runs/:runId/payslips/generate', writeLimiter, authRequired, tenantContext, ADMIN,
  async (req, res, next) => {
    const { runId } = req.params;
    if (!UUID_RE.test(runId)) return res.status(400).json({ error: 'invalid_id' });
    const tenantId = req.auth.tenantId;
    try {
      if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
      // PRIVATE bucket only — a payslip must NEVER be public.
      if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });

      const run = (await req.db.query(
        `SELECT id, status, to_char(period_start,'YYYY-MM-DD') AS period_start,
                to_char(period_end,'YYYY-MM-DD') AS period_end, finalized_at, paid_at
           FROM anvatrix.payroll_runs WHERE tenant_id = $1 AND id = $2`,
        [tenantId, runId]
      )).rows[0];
      if (!run) return res.status(404).json({ error: 'not_found' });
      // Only a LOCKED (finalized or paid) run may issue payslips — a draft's numbers can still change.
      if (run.status !== 'finalized' && run.status !== 'paid') {
        return res.status(409).json({ error: 'not_finalized' });
      }

      // Lines joined to the live employee identity. user_id may be NULL on an offboarded line (FK
      // SET NULL on payroll_run_lines) — those are SKIPPED (a payslip belongs to an employee).
      const { rows: lines } = await req.db.query(
        `SELECT ${LINE_COLS}, ${EMP_COLS}
           FROM anvatrix.payroll_run_lines l
           JOIN anvatrix.users u ON u.id = l.user_id AND u.tenant_id = $1
           LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = $1
           LEFT JOIN anvatrix.designations d ON d.id = u.designation_id AND d.tenant_id = $1
          WHERE l.run_id = $2 AND l.tenant_id = $1 AND l.user_id IS NOT NULL`,
        [tenantId, runId]
      );

      const template = (
        await req.db.query('SELECT settings FROM anvatrix.tenants WHERE id = $1', [tenantId])
      ).rows[0];
      const payslipTemplate = (template && template.settings && template.settings.payslip_template) || {};
      const periodMonth = run.period_start.slice(0, 7); // 'YYYY-MM'

      let generated = 0;
      for (const row of lines) {
        const employee = {
          name: row.name, emp_code: row.emp_code, uan_no: row.uan_no,
          pf_account_no: row.pf_account_no, esic_ip_no: row.esic_ip_no, pan_no: row.pan_no,
          branch_name: row.branch_name, designation: row.designation,
        };
        // eslint-disable-next-line no-await-in-loop
        const pdf = await renderPayslip({ line: row, run, employee, template: payslipTemplate });
        const key = `tenant/${tenantId}/payslip/${row.user_id}/${crypto.randomUUID()}.pdf`;
        // eslint-disable-next-line no-await-in-loop
        await r2.putObjectBytes(key, pdf, 'application/pdf');

        // Idempotent re-generate: UNIQUE(tenant_id, run_line_id) → upsert REPLACES the pointer. The
        // OLD R2 object (different uuid) is best-effort reaped after a successful upsert so a re-run
        // doesn't orphan PDFs in the bucket (a failed delete is logged, never fatal).
        // eslint-disable-next-line no-await-in-loop
        const prevKey = (await req.db.query(
          'SELECT pdf_r2_key FROM anvatrix.payslips WHERE tenant_id = $1 AND run_line_id = $2',
          [tenantId, row.id]
        )).rows[0];
        // eslint-disable-next-line no-await-in-loop
        await req.db.query(
          `INSERT INTO anvatrix.payslips (tenant_id, user_id, run_line_id, period_month, pdf_r2_key, published_at)
           VALUES ($1, $2, $3, $4, $5, now())
           ON CONFLICT (tenant_id, run_line_id) DO UPDATE SET
             user_id      = EXCLUDED.user_id,
             period_month = EXCLUDED.period_month,
             pdf_r2_key   = EXCLUDED.pdf_r2_key,
             published_at = now()`,
          [tenantId, row.user_id, row.id, periodMonth, key]
        );
        if (prevKey && prevKey.pdf_r2_key && prevKey.pdf_r2_key !== key) {
          try {
            // eslint-disable-next-line no-await-in-loop
            await r2.deleteObject(prevKey.pdf_r2_key);
          } catch (e) {
            logger.warn({ err: e.message, runId, lineId: row.id }, '[payslips] stale R2 object delete failed');
          }
        }
        generated += 1;
      }

      return res.json({ ok: true, generated, run_id: runId, period_month: periodMonth });
    } catch (e) { return next(e); }
  });

// Shape a payslips row for the API (no money — pointer + month + signed url).
function shapePayslip(row, downloadUrl) {
  return {
    id: row.id,
    user_id: row.user_id,
    run_line_id: row.run_line_id,
    period_month: row.period_month,
    published_at: row.published_at,
    created_at: row.created_at,
    download_url: downloadUrl,
  };
}

// ── GET /v1/payslips?month=  (SELF-SERVICE — req.auth.userId ONLY; D8.3) ─────────────────────
// Returns ONLY the caller's own payslips. A cross-user read is impossible by construction: the WHERE
// pins user_id = req.auth.userId (no :id param). Each row carries a short-lived presigned GET.
router.get('/payslips', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  const month = req.query.month;
  if (month !== undefined && !MONTH_RE.test(String(month))) {
    return res.status(400).json({ error: 'invalid_month' });
  }
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const params = [tenantId, req.auth.userId];
    let monthClause = '';
    if (month) { params.push(month); monthClause = `AND period_month = $${params.length}`; }
    const { rows } = await req.db.query(
      `SELECT id, user_id, run_line_id, period_month, pdf_r2_key, published_at, created_at
         FROM anvatrix.payslips
        WHERE tenant_id = $1 AND user_id = $2 ${monthClause}
        ORDER BY period_month DESC NULLS LAST, created_at DESC`,
      params
    );
    const storageOn = r2.isConfigured();
    const payslips = [];
    for (const row of rows) {
      let url = null;
      if (storageOn && row.pdf_r2_key) {
        // eslint-disable-next-line no-await-in-loop
        url = await r2.presignGet({
          key: row.pdf_r2_key, expiresIn: 300,
          responseContentDisposition: `attachment; filename="${downloadFilename(row.period_month, row.id)}"`,
          responseContentType: 'application/pdf',
        });
      }
      payslips.push(shapePayslip(row, url));
    }
    return res.json({ payslips });
  } catch (e) { return next(e); }
});

// ── GET /v1/users/:id/payslips  (admin/manager; branch-scoped for managers) ──────────────────
router.get('/users/:id/payslips', readLimiter, authRequired, tenantContext, MANAGER, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    // Branch scope: a manager may only view an employee in their OWN branch (404 otherwise so
    // it doesn't leak existence). The null/null guard mirrors userDocuments.loadEmployeeForCaller.
    const emp = (await req.db.query(
      'SELECT id, branch_id FROM anvatrix.users WHERE id = $1 AND tenant_id = $2',
      [id, tenantId]
    )).rows[0];
    if (!emp) return res.status(404).json({ error: 'not_found' });
    if (req.auth.role === 'manager'
        && (req.auth.branchId == null || emp.branch_id !== req.auth.branchId)) {
      return res.status(404).json({ error: 'not_found' });
    }

    const { rows } = await req.db.query(
      `SELECT id, user_id, run_line_id, period_month, pdf_r2_key, published_at, created_at
         FROM anvatrix.payslips
        WHERE tenant_id = $1 AND user_id = $2
        ORDER BY period_month DESC NULLS LAST, created_at DESC`,
      [tenantId, id]
    );
    const storageOn = r2.isConfigured();
    const payslips = [];
    for (const row of rows) {
      let url = null;
      if (storageOn && row.pdf_r2_key) {
        // eslint-disable-next-line no-await-in-loop
        url = await r2.presignGet({
          key: row.pdf_r2_key, expiresIn: 300,
          responseContentDisposition: `attachment; filename="${downloadFilename(row.period_month, row.id)}"`,
          responseContentType: 'application/pdf',
        });
      }
      payslips.push(shapePayslip(row, url));
    }
    return res.json({ payslips });
  } catch (e) { return next(e); }
});

// ── GET /v1/payslips/:id/download  (single presigned download) ───────────────────────────────
// Self-service (the owner) OR admin/manager (branch-scoped). Returns a short-lived presigned GET.
router.get('/payslips/:id/download', readLimiter, authRequired, tenantContext, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  const { role, userId, branchId } = req.auth;
  try {
    if (!(await tablesReady(req.db))) return res.status(503).json({ error: 'not_migrated' });
    const row = (await req.db.query(
      `SELECT p.id, p.user_id, p.period_month, p.pdf_r2_key, u.branch_id
         FROM anvatrix.payslips p
         LEFT JOIN anvatrix.users u ON u.id = p.user_id
        WHERE p.id = $1 AND p.tenant_id = $2`,
      [id, tenantId]
    )).rows[0];
    if (!row) return res.status(404).json({ error: 'not_found' });

    // Authorisation: the owner always; admin/super_admin tenant-wide; manager only own-branch.
    const isOwner = row.user_id === userId;
    const isAdmin = role === 'super_admin' || role === 'admin';
    const isOwnBranchMgr = role === 'manager' && branchId != null && row.branch_id === branchId;
    if (!isOwner && !isAdmin && !isOwnBranchMgr) return res.status(404).json({ error: 'not_found' });

    if (!r2.isConfigured()) return res.status(503).json({ error: 'storage_unconfigured' });
    if (!row.pdf_r2_key) return res.status(404).json({ error: 'no_file' });
    const url = await r2.presignGet({
      key: row.pdf_r2_key, expiresIn: 300,
      responseContentDisposition: `attachment; filename="${downloadFilename(row.period_month, row.id)}"`,
      responseContentType: 'application/pdf',
    });
    return res.json({ download_url: url });
  } catch (e) { return next(e); }
});

module.exports = router;
