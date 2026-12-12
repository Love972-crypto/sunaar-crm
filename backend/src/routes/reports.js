'use strict';
// ============================================================================
// Reports (Day 119) — read-only analytics over the existing Day-6 lead tables. NO migration.
//
// GET /v1/reports/source-performance — for each lead SOURCE, over a tenant-chosen IST date window,
// how many leads were CAPTURED (the cohort, by customers.created_at) and how many of THOSE are now
// WON, with conversion % and (where recorded) won deal value. So a tenant sees which lead source
// actually produces business.
//
//   • ATTRIBUTION = FIRST-TOUCH. A customer accrues a customer_sources row on every touch (multi-
//     touch). We take EXACTLY ONE row per customer via a LATERAL probe (is_first_touch DESC NULLS
//     LAST, captured_at ASC, LIMIT 1) — the originating source. A bare `WHERE is_first_touch = TRUE`
//     would silently DROP legacy/all-false customers and any naive JOIN would DOUBLE-COUNT a lead
//     across every source it ever touched. (This is NOT the dashboard's leads-by-source widget,
//     which counts source ROWS, not customers.)
//   • COHORT anchored on customers.created_at (server-stamped + immutable; captured_at is client-
//     suppliable). A lead with NO source row (CSV import / pre-tracking legacy) LEFT-JOINs to a
//     "unknown" → "Direct / Unknown" bucket so the lead total reconciles with the Leads inbox.
//   • WON = the CURRENT customers.lifecycle_stage = 'won'. NOT won_at (code-stamped only; absent on
//     legacy/bulk wins) and NOT customer_stage_transitions.to_lifecycle (NULL on legacy rows).
//   • All reads run on req.db (RLS, anvatrix_app) + applyScope — NEVER adminPool. {super_admin,
//     admin} only (a strategic, whole-tenant report; a branch-scoped denominator would change what
//     "conversion %" means).
//
// NOTE the conversion % is point-in-time: re-running a past window later can show MORE wins as those
// leads mature. That's the defensible cohort model — the UI states it.
// ============================================================================
const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { applyScope } = require('../middleware/scope');
const { config } = require('../config'); // Day 172/174 — SLA stage budgets live in config (not pipeline_stages)

const router = express.Router();

const REPORT_TZ = 'Asia/Kolkata'; // server constant (never user input) — safe to interpolate
const YMD_RE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_SPAN_DAYS = 366; // a year+1 — bounds the scan; rejects from=2000&to=2030 abuse

// Today (or N IST-days ago) as YYYY-MM-DD. (Node Date is unconstrained; +5.5h shifts to IST.)
function istYmd(offsetDays = 0) {
  const ms = Date.now() + 5.5 * 3600 * 1000 - offsetDays * 86400000;
  return new Date(ms).toISOString().slice(0, 10);
}

// Default to the last 90 IST days: wins are low-frequency, so a quarter is the smallest window that
// reliably shows a non-zero conversion story (current-month, the call-report default, often reads 0).
const querySchema = z
  .object({ from: z.string().regex(YMD_RE).optional(), to: z.string().regex(YMD_RE).optional() })
  .strict();

// A real CALENDAR date — rejects 2026-13-40 / 2026-00-00 / 2026-02-30 that the loose YMD_RE admits;
// without this they reach Postgres as ::date and 500 (and a NaN span silently bypasses the cap).
function isRealYmd(s) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (!m) return false;
  const y = +m[1];
  const mo = +m[2];
  const d = +m[3];
  const dt = new Date(Date.UTC(y, mo - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === mo - 1 && dt.getUTCDate() === d;
}

// Resolve + bound the window. Swaps a reversed range; rejects a non-calendar date or an over-wide
// span. Returns {error} or {from,to}.
function resolveRange(from, to) {
  const a = from || istYmd(89);
  const b = to || istYmd(0);
  if (!isRealYmd(a) || !isRealYmd(b)) return { error: 'invalid_params' };
  const lo = a <= b ? a : b;
  const hi = a <= b ? b : a;
  const spanDays = Math.round((Date.parse(hi) - Date.parse(lo)) / 86400000) + 1;
  if (spanDays > MAX_SPAN_DAYS) return { error: 'range_too_large' };
  return { from: lo, to: hi };
}

// Pure shaper: raw SQL rows ({source, leads, won, won_value}) → the report payload. node-pg returns
// the NUMERIC sum as a STRING, and COUNT as a string too, so coerce defensively. conversion is null
// (renders '—') when leads = 0; has_deal_values gates the whole ₹ column/KPI in the UI.
function shapeReport(rawRows) {
  const rows = (rawRows || []).map((r) => {
    const leads = Number(r.leads) || 0;
    const won = Number(r.won) || 0;
    const wonValue = Number(r.won_value) || 0;
    return {
      source: r.source,
      leads,
      won,
      conversion: leads > 0 ? Math.round((1000 * won) / leads) / 10 : null,
      won_value: wonValue,
    };
  });
  const totals = rows.reduce(
    (a, r) => ({ leads: a.leads + r.leads, won: a.won + r.won, won_value: a.won_value + r.won_value }),
    { leads: 0, won: 0, won_value: 0 }
  );
  totals.conversion = totals.leads > 0 ? Math.round((1000 * totals.won) / totals.leads) / 10 : null;
  return { rows, totals, has_deal_values: rows.some((r) => r.won_value > 0) };
}

// Shared fetch for the JSON route AND the CSV export (SAME validation, filters, scope, SQL — the
// export can never drift from the on-screen report). Returns { status, error } on a bad window,
// else { range, report } where report = shapeReport(rows).
async function fetchSourcePerformance(req) {
  const parsed = querySchema.safeParse(req.query);
  if (!parsed.success) return { status: 400, error: 'invalid_params' };
  const range = resolveRange(parsed.data.from, parsed.data.to);
  if (range.error) return { status: 400, error: range.error };

  const t = req.auth.tenantId;
  const params = [t]; // $1
  params.push(range.from); // $2
  params.push(range.to); // $3
  // Scope + soft-delete ride on the PARENT customer (a source row alone has no assignee/branch).
  // For {super_admin,admin} applyScope yields '' (whole tenant) — called for defense-in-depth.
  const sc = req.scope.customerClause(params, { assignedCol: 'c.assigned_agent_id', branchCol: 'c.branch_id' });

  const { rows } = await req.db.query(
    `WITH cohort AS (
       SELECT c.id, c.lifecycle_stage, c.deal_value
         FROM anvatrix.customers c
        WHERE c.tenant_id = $1 AND c.deleted_at IS NULL
          AND (c.created_at AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $2::date AND $3::date${sc ? ` AND ${sc}` : ''}
     )
     SELECT COALESCE(fs.source, 'unknown')                                    AS source,
            count(*)::int                                                     AS leads,
            count(*) FILTER (WHERE co.lifecycle_stage = 'won')::int           AS won,
            COALESCE(sum(co.deal_value) FILTER (WHERE co.lifecycle_stage = 'won'), 0) AS won_value
       FROM cohort co
       LEFT JOIN LATERAL (
         -- the ORIGINATING (first-touch) source for THIS cohort customer — exactly one row,
         -- probed by (tenant_id, customer_id) so we never scan the tenant's whole
         -- customer_sources table. NULLS LAST + captured_at fallback keeps a legacy customer
         -- whose rows are all is_first_touch=false (it still yields its earliest-touch source).
         SELECT cs.source
           FROM anvatrix.customer_sources cs
          WHERE cs.tenant_id = $1 AND cs.customer_id = co.id
          ORDER BY cs.is_first_touch DESC NULLS LAST, cs.captured_at ASC, cs.id ASC
          LIMIT 1
       ) fs ON true
      GROUP BY COALESCE(fs.source, 'unknown')
      ORDER BY won DESC, leads DESC`,
    params
  );
  return { range, report: shapeReport(rows) };
}

router.get(
  '/source-performance',
  authRequired,
  tenantContext,
  requireRole('super_admin', 'admin'),
  applyScope,
  async (req, res, next) => {
    try {
      const out = await fetchSourcePerformance(req);
      if (out.error) return res.status(out.status).json({ error: out.error });
      return res.json({ ...out.report, from: out.range.from, to: out.range.to });
    } catch (e) {
      return next(e);
    }
  }
);

// Human-readable source labels for the CSV — mirrors the app's canonical leadSourceLabel
// (app/lib/core/lead_source.dart) so the export reads like the on-screen report. An UNMAPPED key
// falls back to the raw value (never collapsed into 'Direct / Unknown' — two distinct future
// sources must stay distinguishable in an export).
const SOURCE_PERF_LABELS = {
  fb_lead_ads: 'Facebook',
  facebook_message: 'Facebook Messenger',
  instagram_dm: 'Instagram',
  web_form: 'Website',
  whatsapp_inbound: 'WhatsApp',
  google_sheets: 'Sheets',
  webhook: 'Webhook',
  manual: 'Manual',
  ui: 'Manual',
  excel_import: 'CSV import',
  bulk_import: 'CSV import',
  referral: 'Referral',
  phone_call: 'Phone',
  system: 'System',
  unknown: 'Direct / Unknown',
};

// Pure CSV builder (exported → unit-tested DB-free). Header row is human-readable; one row per
// source + a Total footer (reconciles with the on-screen KPIs). Every cell goes through csvCell so
// a hostile `=cmd` source value is neutered for Excel; a null conversion renders '' (never 'null').
function buildSourcePerformanceCsv(report) {
  const out = [
    ['Source', 'Leads captured', 'Won', 'Conversion %', 'Won value'].map(csvCell).join(','),
  ];
  for (const r of report.rows) {
    out.push([
      SOURCE_PERF_LABELS[r.source] || r.source,
      r.leads, r.won,
      r.conversion == null ? '' : r.conversion,
      r.won_value,
    ].map(csvCell).join(','));
  }
  const t = report.totals;
  out.push(
    ['Total', t.leads, t.won, t.conversion == null ? '' : t.conversion, t.won_value]
      .map(csvCell).join(',')
  );
  return `${out.join('\n')}\n`;
}

// GET /v1/reports/source-performance/export — ADDITIVE CSV variant of the report above: SAME
// guards, filters (?from/?to), scope, and SQL (shared fetchSourcePerformance), every matching row
// (the report is unpaginated by design). Follows the house export contract (the /hr/* reports
// below): text/csv + an attachment filename carrying the surface + range.
router.get(
  '/source-performance/export',
  authRequired,
  tenantContext,
  requireRole('super_admin', 'admin'),
  applyScope,
  async (req, res, next) => {
    try {
      const out = await fetchSourcePerformance(req);
      if (out.error) return res.status(out.status).json({ error: out.error });
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition',
        `attachment; filename="source-performance-${out.range.from}-to-${out.range.to}.csv"`);
      return res.send(buildSourcePerformanceCsv(out.report));
    } catch (e) {
      return next(e);
    }
  }
);

// ════════════════════════════════════════════════════════════════════════════════
// Funnel report (Day 171) — read-only, NO migration. GET /v1/reports/funnel?from&to
//
// The classic sales funnel over a tenant-chosen IST window, built on customers.lifecycle_stage —
// the V1 SOURCE OF TRUTH for pipeline position. (The Pipeline kanban + the win/lose path write
// lifecycle_stage, NOT the vestigial customers.stage_id; see routes/customers.js PATCH and the app's
// moveStage. Building on stage_id under-counts Won and drops NULL-stage leads.) The ladder mirrors
// the kanban columns (pipeline_page.dart): Lead → Opportunity → Customer → Won. 'lost' is leakage,
// reported separately, NOT a step.
//
//   • Each step is a CUMULATIVE count of cohort leads CURRENTLY at-or-past that lifecycle (rank
//     lead<opportunity<customer<won). So the steps decrease monotonically and the WON step
//     reconciles EXACTLY with the Won KPI (both = count(lifecycle_stage='won')). A NULL/legacy
//     stage_id is irrelevant — lifecycle_stage defaults to 'lead', so every lead is counted.
//   • COHORT anchored on customers.created_at (server-stamped, immutable) — whole tenant, every
//     pipeline (lifecycle is pipeline-independent), so an auto-created lead with no pipeline_id is
//     never dropped.
//   • All reads on req.db (RLS, anvatrix_app) + applyScope. {super_admin, admin} only — a strategic,
//     whole-tenant view (a branch-scoped denominator would change what "conversion" means), exactly
//     like the source-performance report.
//
// Conversion is point-in-time: re-running a past window later can show MORE progression as leads
// mature. Snapshot model — a lead that progressed then was LOST is counted in 'lost', not in the
// intermediate step it passed through (the UI states this).
// ════════════════════════════════════════════════════════════════════════════════
const funnelQuerySchema = z
  .object({ from: z.string().regex(YMD_RE).optional(), to: z.string().regex(YMD_RE).optional() })
  .strict();

// Pure shaper: the single aggregate row ({total, opportunity, customer, won, lost, won_value}) → the
// payload. node-pg returns NUMERIC sums + counts as STRINGS — coerce defensively. The 4 ladder steps
// are CUMULATIVE (Lead=total ⊇ Opportunity ⊇ Customer ⊇ Won). pct_of_top (vs the funnel entry) and
// step_conversion (vs the previous step) are null where the denominator is 0 (UI renders '—', no NaN).
function shapeFunnel(row) {
  const total = Number(row && row.total) || 0;
  const opportunity = Number(row && row.opportunity) || 0;
  const customer = Number(row && row.customer) || 0;
  const won = Number(row && row.won) || 0;
  const lost = Number(row && row.lost) || 0;
  const wonValue = Number(row && row.won_value) || 0;
  const ladder = [
    { name: 'Lead', stage_type: 'open', reached: total },
    { name: 'Opportunity', stage_type: 'open', reached: opportunity },
    { name: 'Customer', stage_type: 'open', reached: customer },
    { name: 'Won', stage_type: 'won', reached: won },
  ];
  let prev = null;
  const steps = ladder.map((s) => {
    const pctOfTop = total > 0 ? Math.round((1000 * s.reached) / total) / 10 : null;
    const stepConv = prev === null ? null : prev > 0 ? Math.round((1000 * s.reached) / prev) / 10 : null;
    prev = s.reached;
    return { name: s.name, stage_type: s.stage_type, reached: s.reached, pct_of_top: pctOfTop, step_conversion: stepConv };
  });
  return {
    steps,
    total,
    won,
    lost,
    conversion: total > 0 ? Math.round((1000 * won) / total) / 10 : null,
    won_value: wonValue,
    has_deal_values: wonValue > 0,
  };
}

router.get(
  '/funnel',
  authRequired,
  tenantContext,
  requireRole('super_admin', 'admin'),
  applyScope,
  async (req, res, next) => {
    const parsed = funnelQuerySchema.safeParse(req.query);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_params' });
    const range = resolveRange(parsed.data.from, parsed.data.to);
    if (range.error) return res.status(400).json({ error: range.error });

    const t = req.auth.tenantId;
    const params = [t, range.from, range.to]; // $1..$3
    // Defense-in-depth scope (super_admin/admin → '' whole tenant; a branch role would self-scope).
    const sc = req.scope.customerClause(params, { assignedCol: 'c.assigned_agent_id', branchCol: 'c.branch_id' });

    try {
      const { rows } = await req.db.query(
        `WITH cohort AS (
           SELECT c.lifecycle_stage, c.deal_value
             FROM anvatrix.customers c
            WHERE c.tenant_id = $1 AND c.deleted_at IS NULL
              AND (c.created_at AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $2::date AND $3::date${sc ? ` AND ${sc}` : ''}
         )
         SELECT count(*)::int                                                                  AS total,
                count(*) FILTER (WHERE lifecycle_stage IN ('opportunity','customer','won'))::int AS opportunity,
                count(*) FILTER (WHERE lifecycle_stage IN ('customer','won'))::int               AS customer,
                count(*) FILTER (WHERE lifecycle_stage = 'won')::int                            AS won,
                count(*) FILTER (WHERE lifecycle_stage = 'lost')::int                           AS lost,
                COALESCE(sum(deal_value) FILTER (WHERE lifecycle_stage = 'won'), 0)             AS won_value
           FROM cohort`,
        params
      );
      return res.json({ ...shapeFunnel(rows[0]), from: range.from, to: range.to });
    } catch (e) {
      return next(e);
    }
  }
);

// ════════════════════════════════════════════════════════════════════════════════
// Agent productivity report (Day 172) — read-only, NO migration. GET /v1/reports/agent-productivity?from&to
//
// Per sales agent over an IST window: meetings BOOKED (tasks type='meeting', by created_at), meetings
// COMPLETED (status='completed', by completed_at), deals CLOSED (customers lifecycle_stage='won' — the
// V1 source of truth — by won_at) and REVENUE (sum(deal_value) on those wins). "Calls made" already
// ships on the Call report, so it is not duplicated here.
//
//   • AGENTS = active is_crm_user users, role/branch-SCOPED via req.scope (a manager sees only
//     their branch's agents; admin/owner see all). Meetings/deals attach by agent — an out-of-scope
//     agent's rows are discarded (the LEFT JOIN is onto the scoped agent set).
//   • "closed in window" is dated by COALESCE(won_at, updated_at): won_at is only stamped on an
//     interactive win, so imported/legacy wins (NULL won_at) fall back to updated_at and still count —
//     reconciling with the Funnel's lifecycle_stage='won' (the win source of truth), never silently dropped.
//   • All reads on req.db (RLS, anvatrix_app) + applyScope. Manager-tier {super_admin, admin, manager}.
// ════════════════════════════════════════════════════════════════════════════════
const agentProdQuerySchema = z
  .object({ from: z.string().regex(YMD_RE).optional(), to: z.string().regex(YMD_RE).optional() })
  .strict();

// Pure shaper: raw per-agent rows → payload (per-agent rows + a totals roll-up). pg returns NUMERIC +
// counts as STRINGS — coerce. has_deal_values gates the ₹ column/KPI (else a wall of ₹0), like source-performance.
function shapeAgentProductivity(rawRows) {
  const rows = (rawRows || []).map((r) => ({
    agent_id: r.id,
    name: r.name,
    branch_name: r.branch_name || null,
    meetings_booked: Number(r.meetings_booked) || 0,
    meetings_completed: Number(r.meetings_completed) || 0,
    deals_closed: Number(r.deals_closed) || 0,
    revenue: Number(r.revenue) || 0,
  }));
  const totals = rows.reduce(
    (a, r) => ({
      meetings_booked: a.meetings_booked + r.meetings_booked,
      meetings_completed: a.meetings_completed + r.meetings_completed,
      deals_closed: a.deals_closed + r.deals_closed,
      revenue: a.revenue + r.revenue,
    }),
    { meetings_booked: 0, meetings_completed: 0, deals_closed: 0, revenue: 0 }
  );
  return { rows, totals, has_deal_values: rows.some((r) => r.revenue > 0) };
}

router.get(
  '/agent-productivity',
  authRequired,
  tenantContext,
  requireRole('super_admin', 'admin', 'manager'),
  applyScope,
  async (req, res, next) => {
    const parsed = agentProdQuerySchema.safeParse(req.query);
    if (!parsed.success) return res.status(400).json({ error: 'invalid_params' });
    const range = resolveRange(parsed.data.from, parsed.data.to);
    if (range.error) return res.status(400).json({ error: range.error });
    // A manager with no branch would silently collapse to own-row scope — fail with the same
    // clean 400 the HR reports give for this misconfiguration (the UI renders an explained state).
    if (req.auth.role === 'manager' && req.auth.branchId == null) {
      return res.status(400).json({ error: 'no_branch_assigned' });
    }

    const t = req.auth.tenantId;
    const params = [t, range.from, range.to]; // $1..$3
    // Scope the AGENT set by role: '' (whole tenant) for super_admin/admin; u.branch_id=$N for a
    // manager. The agent's own id IS their "assigned" identity, so customerClause maps cleanly.
    const scA = req.scope.customerClause(params, { assignedCol: 'u.id', branchCol: 'u.branch_id' });

    try {
      const { rows } = await req.db.query(
        `WITH agents AS (
           SELECT u.id, u.name, u.branch_id, b.name AS branch_name
             FROM anvatrix.users u
             LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
            WHERE u.tenant_id = $1 AND u.is_active AND u.is_crm_user = TRUE${scA ? ` AND ${scA}` : ''}
         ),
         meetings AS (
           SELECT assigned_to_user_id AS agent_id,
                  count(*) FILTER (WHERE (created_at AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $2::date AND $3::date) AS booked,
                  count(*) FILTER (WHERE status = 'completed'
                                   AND (completed_at AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $2::date AND $3::date) AS completed
             FROM anvatrix.tasks
            WHERE tenant_id = $1 AND type = 'meeting' AND assigned_to_user_id IS NOT NULL
              AND ((created_at AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $2::date AND $3::date
                   OR (status = 'completed' AND (completed_at AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $2::date AND $3::date))
            GROUP BY assigned_to_user_id
         ),
         deals AS (
           SELECT assigned_agent_id AS agent_id,
                  count(*) AS closed,
                  COALESCE(sum(deal_value), 0) AS revenue
             FROM anvatrix.customers
            WHERE tenant_id = $1 AND deleted_at IS NULL AND lifecycle_stage = 'won'
              AND assigned_agent_id IS NOT NULL
              -- Date the close on COALESCE(won_at, updated_at): won_at is only stamped on an interactive
              -- win, so imported/legacy wins (NULL won_at) would otherwise vanish from every window.
              AND (COALESCE(won_at, updated_at) AT TIME ZONE '${REPORT_TZ}')::date BETWEEN $2::date AND $3::date
            GROUP BY assigned_agent_id
         )
         SELECT a.id, a.name, a.branch_name,
                COALESCE(m.booked, 0)::int    AS meetings_booked,
                COALESCE(m.completed, 0)::int AS meetings_completed,
                COALESCE(d.closed, 0)::int    AS deals_closed,
                COALESCE(d.revenue, 0)        AS revenue
           FROM agents a
           LEFT JOIN meetings m ON m.agent_id = a.id
           LEFT JOIN deals d ON d.agent_id = a.id
          ORDER BY COALESCE(d.revenue, 0) DESC, deals_closed DESC, a.name ASC`,
        params
      );
      return res.json({ ...shapeAgentProductivity(rows), from: range.from, to: range.to });
    } catch (e) {
      return next(e);
    }
  }
);

// ════════════════════════════════════════════════════════════════════════════════
// SLA breach report (Day 174) — read-only, NO migration. GET /v1/reports/sla-breach
//
// A LIVE snapshot of leads currently past their stage SLA — "who missed, by stage, by branch". It
// mirrors the slaSweeper EXACTLY: the SLA budget is per-LIFECYCLE-STAGE from config.sla.stages (NOT
// pipeline_stages.sla_minutes, which is vestigial), measured from customers.stage_entered_at. A lead
// is breaching when its lifecycle_stage has a positive budget and it has dwelled past it. Only
// 'lead'/'opportunity' carry budgets today (customer/won/lost = 0 = never).
//
//   • NOT date-windowed — there is no breach-history log (sla_alert_at is a fire-once dedupe flag), so
//     the honest, actionable view is the current breach state. `alerted` exposes whether the sweeper
//     has already pinged for this dwell.
//   • Detail rows capped at 500 (worst overage first); the aggregates are computed over the returned
//     set, and `capped` flags the pathological >500 case so the UI can say "worst 500".
//   • req.db (RLS) + applyScope. Manager-tier {super_admin, admin, manager} (branch-scoped — a
//     manager sees their branch's breaches; a branchless manager gets a clean 400).
// ════════════════════════════════════════════════════════════════════════════════

// Per-lifecycle-stage SLA budgets (minutes) with a POSITIVE value — mirrors slaSweeper.slaValues.
function slaStageBudgets() {
  return Object.entries(config.sla.stages).filter(([, m]) => m > 0); // [[stage, minutes], ...]
}

// Pure shaper: raw breaching rows → payload (detail + by-stage / by-branch / by-agent roll-ups). pg
// returns counts/intervals as STRINGS — coerce. over_minutes = dwell - budget (floored at 0). The
// aggregates are derived in JS from the (capped) detail set so the SQL stays one pass.
function shapeSlaBreach(rawRows, capped) {
  const rows = (rawRows || []).map((r) => {
    const dwell = Number(r.dwell_minutes) || 0;
    const sla = Number(r.sla_minutes) || 0;
    return {
      customer_id: r.id,
      assigned_agent_id: r.assigned_agent_id || null,
      name: r.name || null,
      lifecycle_stage: r.lifecycle_stage,
      agent_name: r.agent_name || null,
      branch_name: r.branch_name || null,
      dwell_minutes: dwell,
      sla_minutes: sla,
      over_minutes: Number.isFinite(Number(r.over_minutes)) ? Math.max(0, Number(r.over_minutes)) : Math.max(0, dwell - sla),
      alerted: r.sla_alert_at != null,
    };
  });
  const stageMap = new Map();
  const branchMap = new Map();
  const agentMap = new Map();
  const agents = new Set();
  let worst = 0;
  for (const r of rows) {
    worst = Math.max(worst, r.over_minutes);
    if (r.assigned_agent_id) agents.add(r.assigned_agent_id); // distinct PEOPLE, not names
    const s = stageMap.get(r.lifecycle_stage) || { stage: r.lifecycle_stage, count: 0, worst_over_minutes: 0 };
    s.count += 1;
    s.worst_over_minutes = Math.max(s.worst_over_minutes, r.over_minutes);
    stageMap.set(r.lifecycle_stage, s);
    const bk = r.branch_name || '(no branch)'; // group all branchless together under one key (printable sentinel - a literal NUL byte here made the whole file read as BINARY to grep/editors)
    const b = branchMap.get(bk) || { branch_name: r.branch_name, count: 0 };
    b.count += 1;
    branchMap.set(bk, b);
    const ak = r.assigned_agent_id || '(unassigned)'; // printable sentinel (see branch key note above)
    const a = agentMap.get(ak) || { agent_name: r.agent_name, count: 0, worst_over_minutes: 0 };
    a.count += 1;
    a.worst_over_minutes = Math.max(a.worst_over_minutes, r.over_minutes);
    agentMap.set(ak, a);
  }
  const byCountDesc = (x, y) => y.count - x.count || (y.worst_over_minutes || 0) - (x.worst_over_minutes || 0);
  return {
    rows,
    by_stage: [...stageMap.values()].sort(byCountDesc),
    by_branch: [...branchMap.values()].sort(byCountDesc),
    by_agent: [...agentMap.values()].sort(byCountDesc),
    total: rows.length,
    agents_affected: agents.size,
    worst_over_minutes: worst,
    capped: !!capped,
  };
}

const SLA_DETAIL_CAP = 500;

router.get(
  '/sla-breach',
  authRequired,
  tenantContext,
  requireRole('super_admin', 'admin', 'manager'),
  applyScope,
  async (req, res, next) => {
    // A manager with no branch would collapse to own-row scope — fail with the same clean 400
    // the HR reports + agent-productivity give for this misconfiguration.
    if (req.auth.role === 'manager' && req.auth.branchId == null) {
      return res.status(400).json({ error: 'no_branch_assigned' });
    }

    const budgets = slaStageBudgets();
    if (budgets.length === 0) return res.json(shapeSlaBreach([], false)); // no stage has an SLA configured

    const t = req.auth.tenantId;
    const params = [t]; // $1
    // VALUES (stage, minutes) — stage is a server config KEY (safe to interpolate, like slaSweeper);
    // the minutes are parameterised.
    const valuesSql = budgets
      .map(([stage, min]) => {
        params.push(min);
        return `('${stage}'::text, $${params.length}::int)`;
      })
      .join(',');
    const sc = req.scope.customerClause(params, { assignedCol: 'c.assigned_agent_id', branchCol: 'c.branch_id' });

    try {
      const { rows } = await req.db.query(
        `SELECT c.id, c.name, c.lifecycle_stage, c.stage_entered_at, c.sla_alert_at,
                c.assigned_agent_id,
                u.name AS agent_name, b.name AS branch_name,
                sla.minutes AS sla_minutes,
                (EXTRACT(EPOCH FROM (now() - c.stage_entered_at)) / 60)::int AS dwell_minutes,
                -- floor the overage from the EXACT interval (round-then-subtract would show 0 / "<1m"
                -- for a lead a few seconds past budget). >= 0 is guaranteed by the strict WHERE below.
                FLOOR(EXTRACT(EPOCH FROM (now() - c.stage_entered_at)) / 60 - sla.minutes)::int AS over_minutes
           FROM anvatrix.customers c
           JOIN (VALUES ${valuesSql}) AS sla(stage, minutes) ON sla.stage = c.lifecycle_stage
           LEFT JOIN anvatrix.users u ON u.id = c.assigned_agent_id
           LEFT JOIN anvatrix.branches b ON b.id = c.branch_id
          WHERE c.tenant_id = $1
            AND c.deleted_at IS NULL
            AND c.assigned_agent_id IS NOT NULL
            AND c.stage_entered_at IS NOT NULL
            AND c.stage_entered_at < now() - (sla.minutes * interval '1 minute')${sc ? ` AND ${sc}` : ''}
          ORDER BY (EXTRACT(EPOCH FROM (now() - c.stage_entered_at)) / 60 - sla.minutes) DESC
          LIMIT ${SLA_DETAIL_CAP + 1}`,
        params
      );
      const capped = rows.length > SLA_DETAIL_CAP;
      return res.json(shapeSlaBreach(capped ? rows.slice(0, SLA_DETAIL_CAP) : rows, capped));
    } catch (e) {
      return next(e);
    }
  }
);

// ════════════════════════════════════════════════════════════════════════════════
// HRMS Phase 4 — Day 6 — Reporting & export (Epic C + §2.9, item 16).
//
// A discoverable Reports surface needs server endpoints for the standard HR reports. These live
// HERE (already mounted /v1/reports) under HR-prefixed paths so they share ONE landing namespace
// with the CRM source-performance report without a second mount:
//   GET /v1/reports/hr/daily-punch[/export]    — per-employee per-day first-in / last-out / worked
//   GET /v1/reports/hr/working-hours[/export]  — worked + OT minutes rolled up per employee
//   GET /v1/reports/hr/leave-taken[/export]    — approved leave, grouped per employee × leave type
//   GET /v1/reports/hr/corrections[/export]    — C1: corrections grouped by reason_category + outcome
//   GET /v1/reports/hr/overtime[/export]       — C2: OT hours per employee/month (cost column GATED)
//
// CONTRACT (R18 export contract): every export defaults to "download ALL matching" (filters + range
// + role scope, no pagination); filename = surface + range; a >62-day range is a clean 400
// `range_too_large` the UI renders as an inline cap hint (NOT a raw error). All reads run on req.db
// (RLS, anvatrix_app) — never adminPool. Every query is SET-BASED (one pass, no N+1). Every CSV cell
// (header + body) goes through csvCell so a `=cmd` employee name is neutered for Excel.
//
// ROLE SCOPE: {super_admin, admin} read whole-tenant (or a chosen ?branch_id); manager is
// HARD-scoped to their OWN branch server-side — a crafted ?branch_id can never widen it (mirrors the
// /attendance/register guard). The branch list is resolved by hrReportScope below.
// ════════════════════════════════════════════════════════════════════════════════

// Strict real-calendar date (rejects 2026-13-40 before it reaches generate_series → 500).
const HR_DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const HR_MAX_SPAN_DAYS = 62; // LOCKED muster cap — reused so every HR report bounds identically.

const HR_ATTENDANCE_STATUSES = [
  'present', 'late', 'late_fined', 'half_day', 'absent', 'leave', 'holiday',
  'weekly_off', 'missing_punch_out',
];
const HR_REASON_CATEGORIES = [
  'forgot_punch', 'wrong_time', 'on_duty', 'network_issue', 'other',
];

const hrRangeSchema = z
  .object({
    from: z.string().regex(HR_DATE_RE),
    to: z.string().regex(HR_DATE_RE),
    branch_id: z.string().uuid().optional(),
    employee_id: z.string().uuid().optional(),
    search: z.string().trim().max(120).optional(),
    page: z.coerce.number().int().min(1).optional(),
    limit: z.coerce.number().int().min(1).max(200).optional(),
    status: z.enum(HR_ATTENDANCE_STATUSES).optional(),
    leave_type: z.string().trim().min(1).max(120).optional(),
    paid: z.enum(['true', 'false']).optional(),
    reason_category: z.enum(HR_REASON_CATEGORIES).optional(),
  })
  .strict();

// Inclusive day span between two YYYY-MM-DD strings (UTC-anchored so DST never shifts the count).
function hrInclusiveDaySpan(from, to) {
  const a = Date.UTC(+from.slice(0, 4), +from.slice(5, 7) - 1, +from.slice(8, 10));
  const b = Date.UTC(+to.slice(0, 4), +to.slice(5, 7) - 1, +to.slice(8, 10));
  return Math.floor((b - a) / 86400000) + 1;
}

// Validate the {from,to,branch_id,employee_id} query + bound the span. Returns {error, status} or
// {from,to,branch_id,employee_id}. The 62-day cap is a clean 400 (UI → inline hint, R18).
function parseHrRange(query) {
  const parsed = hrRangeSchema.safeParse(query);
  if (!parsed.success) return { status: 400, error: 'invalid_query' };
  const { from, to, branch_id, employee_id } = parsed.data;
  if (from > to) return { status: 400, error: 'invalid_date_range' };
  if (hrInclusiveDaySpan(from, to) > HR_MAX_SPAN_DAYS) return { status: 400, error: 'range_too_large' };
  const result = { from, to, branch_id, employee_id };
  for (const key of [
    'search', 'page', 'limit', 'status', 'leave_type', 'paid', 'reason_category',
  ]) {
    if (parsed.data[key] !== undefined) result[key] = parsed.data[key];
  }
  return result;
}

// Resolve WHICH branches the caller may read (role + ?branch_id), byte-for-byte the register guard:
// a manager is server-forced to their OWN branch (a crafted ?branch_id is ignored; a null
// branch 400s). admin/super_admin get the one chosen branch (404 if not theirs) or ALL in-scope
// branches. Returns { status, error } or { branchIds } (non-empty uuid[]).
async function hrReportScope(req, branchId) {
  const { tenantId, role, branchId: authBranchId } = req.auth;
  if (role === 'manager') {
    if (authBranchId == null) return { status: 400, error: 'no_branch_assigned' };
    return { branchIds: [authBranchId] };
  }
  if (branchId) {
    const found = (await req.db.query(
      'SELECT id FROM anvatrix.branches WHERE id=$1 AND tenant_id=$2',
      [branchId, tenantId]
    )).rows[0];
    if (!found) return { status: 404, error: 'branch_not_found' };
    return { branchIds: [branchId] };
  }
  const all = (await req.db.query(
    'SELECT id FROM anvatrix.branches WHERE tenant_id=$1 ORDER BY name ASC',
    [tenantId]
  )).rows.map((r) => r.id);
  return { branchIds: all };
}

// Formula-injection-safe CSV cell (verbatim from attendance.js csvCell, the locked plumbing): a
// leading =,+,-,@,TAB,CR is prefixed with ' so Excel/Sheets never evaluate user data as a formula;
// quotes are doubled and the whole field is quoted.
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

// pg returns INTEGER as number but SUM/COUNT as STRING — coerce defensively everywhere.
const num = (v) => Number(v) || 0;
// Whole-hours, one-decimal, from minutes (worked/OT are stored as INTEGER minutes).
const minToHours = (mins) => Math.round((num(mins) / 60) * 10) / 10;

// Day-5 reason-category labels (mirror attendance.js CORR_REASON_CATEGORY_LABEL — single source of
// truth duplicated intentionally so reports.js does not import the heavy attendance route module).
const HR_CORR_REASON_CATEGORY_LABEL = {
  forgot_punch: 'Forgot to punch',
  wrong_time: 'Wrong time recorded',
  on_duty: 'On duty / field work',
  network_issue: 'Network issue',
  other: 'Other',
};
const HR_CORR_STATUS_LABEL = {
  pending: 'Pending',
  branch_approved: 'Awaiting company',
  branch_rejected: 'Branch rejected',
  company_rejected: 'Company rejected',
  applied: 'Approved and applied',
};

// ── Shapers (pure, DB-free → unit-tested). Each turns raw pg rows into the report payload. ───────

// Daily Punch: one row per (employee, day) that has a record. first_in / last_out come straight off
// the single attendance_records row (punch_in_at / punch_out_at). worked_hours from worked_minutes.
function shapeDailyPunch(rawRows) {
  return (rawRows || []).map((r) => ({
    user_id: r.user_id,
    employee_code: r.emp_code,
    employee_name: r.name,
    branch: r.branch_name,
    department: r.department,
    designation: r.designation,
    date: r.attendance_date,
    status: r.status,
    punch_in_at: r.punch_in_at,
    punch_out_at: r.punch_out_at,
    worked_hours: minToHours(r.worked_minutes),
    overtime_hours: minToHours(r.overtime_minutes),
    late_minutes: num(r.late_minutes),
  }));
}

// Working Hours: worked + OT minutes rolled up per employee over the window (set-based SUM, no N+1).
function shapeWorkingHours(rawRows) {
  const rows = (rawRows || []).map((r) => ({
    user_id: r.user_id,
    employee_code: r.emp_code,
    employee_name: r.name,
    branch: r.branch_name,
    department: r.department,
    designation: r.designation,
    days_present: num(r.days_present),
    worked_hours: minToHours(r.worked_minutes),
    overtime_hours: minToHours(r.overtime_minutes),
  }));
  const windowRow = (rawRows || [])[0];
  const totals = windowRow && windowRow.report_total_days_present != null
    ? {
        days_present: num(windowRow.report_total_days_present),
        worked_hours: minToHours(windowRow.report_total_worked_minutes),
        overtime_hours: minToHours(windowRow.report_total_overtime_minutes),
      }
    : rows.reduce(
    (a, r) => ({
      days_present: a.days_present + r.days_present,
      worked_hours: Math.round((a.worked_hours + r.worked_hours) * 10) / 10,
      overtime_hours: Math.round((a.overtime_hours + r.overtime_hours) * 10) / 10,
    }),
    { days_present: 0, worked_hours: 0, overtime_hours: 0 }
  );
  return { rows, totals };
}

// Leave Taken: approved leave grouped per (employee, leave type) — total days + request count.
function shapeLeaveTaken(rawRows) {
  return (rawRows || []).map((r) => ({
    user_id: r.user_id,
    employee_code: r.emp_code,
    employee_name: r.name,
    branch: r.branch_name,
    leave_type: r.leave_type_name,
    is_paid: r.is_paid === true || r.is_paid === 't',
    total_days: num(r.total_days),
    request_count: num(r.request_count),
  }));
}

// Correction report C1: grouped by reason_category, each category carries its outcome breakdown
// (applied / pending / rejected) + a total, so the UI shows "why corrections happen & what came of
// them." Rows already arrive one-per-(category) from a GROUP BY with FILTERed counts.
function shapeCorrectionReport(rawRows) {
  const rows = (rawRows || []).map((r) => {
    const total = num(r.total);
    return {
      reason_category: r.reason_category || 'other',
      reason_category_label:
        HR_CORR_REASON_CATEGORY_LABEL[r.reason_category] || r.reason_category || 'Other',
      total,
      applied: num(r.applied),
      pending: num(r.pending),
      rejected: num(r.rejected),
    };
  });
  const windowRow = (rawRows || [])[0];
  const totals = windowRow && windowRow.report_total_corrections != null
    ? {
        total: num(windowRow.report_total_corrections),
        applied: num(windowRow.report_total_applied),
        pending: num(windowRow.report_total_pending),
        rejected: num(windowRow.report_total_rejected),
      }
    : rows.reduce(
    (a, r) => ({
      total: a.total + r.total,
      applied: a.applied + r.applied,
      pending: a.pending + r.pending,
      rejected: a.rejected + r.rejected,
    }),
    { total: 0, applied: 0, pending: 0, rejected: 0 }
  );
  return { rows, totals };
}

// OT-hours report C2: OT hours per employee for the window. The COST column is GATED — Build-2 (Day
// 9) wires OT payout; until then `cost` is null and `cost_available` is false so the UI labels the
// column "available once OT payout configured" rather than rendering a fake ₹0.
function shapeOvertimeReport(rawRows) {
  const rows = (rawRows || []).map((r) => ({
    user_id: r.user_id,
    employee_code: r.emp_code,
    employee_name: r.name,
    branch: r.branch_name,
    overtime_hours: minToHours(r.overtime_minutes),
    days_with_overtime: num(r.days_with_overtime),
    cost: null, // GATED until Day 9 OT payout — never a fabricated 0
  }));
  const windowRow = (rawRows || [])[0];
  const totalOt = windowRow && windowRow.report_total_overtime_minutes != null
    ? minToHours(windowRow.report_total_overtime_minutes)
    : rows.reduce((a, r) => Math.round((a + r.overtime_hours) * 10) / 10, 0);
  return { rows, totals: { overtime_hours: totalOt, cost: null }, cost_available: false };
}

// ── CSV builders (pure) — header + body, every cell through csvCell. ─────────────────────────────
function buildDailyPunchCsv(rows) {
  const out = [
    [
      'Date', 'Employee code', 'Employee name', 'Branch', 'Department', 'Designation',
      'Status', 'First in', 'Last out', 'Worked hours', 'Overtime hours', 'Late minutes',
    ].map(csvCell).join(','),
  ];
  for (const r of rows) {
    out.push([
      r.date, r.employee_code, r.employee_name, r.branch, r.department, r.designation,
      r.status, csvDateTime(r.punch_in_at), csvDateTime(r.punch_out_at),
      r.worked_hours, r.overtime_hours, r.late_minutes,
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

function buildWorkingHoursCsv(rows) {
  const out = [
    ['Employee code', 'Employee name', 'Branch', 'Department', 'Designation', 'Days present', 'Worked hours', 'Overtime hours']
      .map(csvCell).join(','),
  ];
  for (const r of rows) {
    out.push([
      r.employee_code, r.employee_name, r.branch, r.department, r.designation,
      r.days_present, r.worked_hours, r.overtime_hours,
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

function buildLeaveTakenCsv(rows) {
  const out = [
    ['Employee code', 'Employee name', 'Branch', 'Leave type', 'Paid', 'Total days', 'Requests']
      .map(csvCell).join(','),
  ];
  for (const r of rows) {
    out.push([
      r.employee_code, r.employee_name, r.branch, r.leave_type, r.is_paid ? 'Yes' : 'No',
      r.total_days, r.request_count,
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

function buildCorrectionReportCsv(rows) {
  const out = [
    ['Reason category', 'Total', 'Approved & applied', 'Pending', 'Rejected'].map(csvCell).join(','),
  ];
  for (const r of rows) {
    out.push([
      r.reason_category_label, r.total, r.applied, r.pending, r.rejected,
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

function buildOvertimeReportCsv(rows) {
  const out = [
    // Cost column is present but explicitly labelled gated until Day 9 OT payout (R16).
    ['Employee code', 'Employee name', 'Branch', 'Overtime hours', 'Days with overtime',
      'Cost (available once OT payout configured)'].map(csvCell).join(','),
  ];
  for (const r of rows) {
    out.push([
      r.employee_code, r.employee_name, r.branch, r.overtime_hours, r.days_with_overtime, '',
    ].map(csvCell).join(','));
  }
  return `${out.join('\n')}\n`;
}

// ── Set-based fetchers — ONE query each, branch + employee scoped, no per-row subqueries. ────────
// All share: active non-super_admin employees on the in-scope branches; identity columns joined off
// users + departments + designations; the window via attendance_date / from_date BETWEEN $.

// Daily Punch — one row per attendance_records row in range (no fan-out; the record IS the grain).
async function fetchDailyPunch(db, tenantId, branchIds, from, to, employeeId, options = {}) {
  const values = [tenantId, branchIds, from, to, employeeId ?? null];
  const filters = [];
  if (options.search) {
    values.push(`%${options.search}%`);
    const p = `$${values.length}`;
    filters.push(`AND (u.name ILIKE ${p} OR u.emp_code ILIKE ${p} OR b.name ILIKE ${p}
      OR COALESCE(dept.name, '') ILIKE ${p} OR COALESCE(desig.name, '') ILIKE ${p})`);
  }
  if (options.status) {
    values.push(options.status);
    filters.push(`AND ar.status = $${values.length}`);
  }
  let paging = '';
  if (options.paginate !== false) {
    values.push(options.limit ?? 50);
    const limitParam = `$${values.length}`;
    values.push(((options.page ?? 1) - 1) * (options.limit ?? 50));
    paging = `LIMIT ${limitParam} OFFSET $${values.length}`;
  }
  const { rows } = await db.query(
    `SELECT u.id AS user_id, u.name, u.emp_code, b.name AS branch_name,
            dept.name AS department, desig.name AS designation,
            to_char(ar.attendance_date,'YYYY-MM-DD') AS attendance_date, ar.status,
            ar.punch_in_at, ar.punch_out_at, ar.worked_minutes, ar.overtime_minutes, ar.late_minutes,
            COUNT(*) OVER()::int AS report_total_count
       FROM anvatrix.attendance_records ar
       JOIN anvatrix.users u ON u.id = ar.user_id AND u.tenant_id = ar.tenant_id
       JOIN anvatrix.branches b ON b.id = ar.branch_id AND b.tenant_id = ar.tenant_id
       LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = u.tenant_id
       LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = u.tenant_id
      WHERE ar.tenant_id = $1 AND ar.branch_id = ANY($2::uuid[])
        AND ar.attendance_date BETWEEN $3::date AND $4::date
        AND u.role <> 'super_admin'
        AND ($5::uuid IS NULL OR u.id = $5::uuid)
        ${filters.join('\n        ')}
      ORDER BY u.name ASC, u.id ASC, ar.attendance_date ASC, ar.id ASC
      ${paging}`,
    values
  );
  return rows;
}

// Working Hours — SUM worked/OT minutes + count present days per employee (GROUP BY employee).
async function fetchWorkingHours(db, tenantId, branchIds, from, to, employeeId, options = {}) {
  const values = [tenantId, branchIds, from, to, employeeId ?? null];
  const filters = [];
  if (options.search) {
    values.push(`%${options.search}%`);
    const p = `$${values.length}`;
    filters.push(`AND (u.name ILIKE ${p} OR u.emp_code ILIKE ${p} OR b.name ILIKE ${p}
      OR COALESCE(dept.name, '') ILIKE ${p} OR COALESCE(desig.name, '') ILIKE ${p})`);
  }
  let paging = '';
  if (options.paginate !== false) {
    values.push(options.limit ?? 50);
    const limitParam = `$${values.length}`;
    values.push(((options.page ?? 1) - 1) * (options.limit ?? 50));
    paging = `LIMIT ${limitParam} OFFSET $${values.length}`;
  }
  const { rows } = await db.query(
    `WITH grouped AS (
      SELECT u.id AS user_id, u.name, u.emp_code, b.name AS branch_name,
            dept.name AS department, desig.name AS designation,
            COALESCE(SUM(ar.worked_minutes), 0) AS worked_minutes,
            COALESCE(SUM(ar.overtime_minutes), 0) AS overtime_minutes,
            COUNT(*) FILTER (WHERE ar.status IN ('present','late','late_fined','half_day'))::int AS days_present
       FROM anvatrix.users u
       JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
       LEFT JOIN anvatrix.departments dept ON dept.id = u.department_id AND dept.tenant_id = u.tenant_id
       LEFT JOIN anvatrix.designations desig ON desig.id = u.designation_id AND desig.tenant_id = u.tenant_id
       JOIN anvatrix.attendance_records ar ON ar.user_id = u.id AND ar.tenant_id = u.tenant_id
            AND ar.attendance_date BETWEEN $3::date AND $4::date
      WHERE u.tenant_id = $1 AND u.branch_id = ANY($2::uuid[]) AND u.role <> 'super_admin'
        AND ($5::uuid IS NULL OR u.id = $5::uuid)
        ${filters.join('\n        ')}
      GROUP BY u.id, u.name, u.emp_code, b.name, dept.name, desig.name
    )
    SELECT grouped.*,
           COUNT(*) OVER()::int AS report_total_count,
           SUM(days_present) OVER() AS report_total_days_present,
           SUM(worked_minutes) OVER() AS report_total_worked_minutes,
           SUM(overtime_minutes) OVER() AS report_total_overtime_minutes
      FROM grouped
     ORDER BY name ASC, user_id ASC
     ${paging}`,
    values
  );
  return rows;
}

// Leave Taken — approved leave overlapping the window, GROUP BY (employee, leave type). total_days
// sums the request's total_days (already excludes WO/holidays); request_count is the # of requests.
async function fetchLeaveTaken(db, tenantId, branchIds, from, to, employeeId, options = {}) {
  const values = [tenantId, branchIds, from, to, employeeId ?? null];
  const filters = [];
  if (options.search) {
    values.push(`%${options.search}%`);
    const p = `$${values.length}`;
    filters.push(`AND (u.name ILIKE ${p} OR u.emp_code ILIKE ${p} OR b.name ILIKE ${p}
      OR lt.name ILIKE ${p})`);
  }
  if (options.leave_type) {
    values.push(options.leave_type);
    filters.push(`AND lt.name = $${values.length}`);
  }
  if (options.paid != null) {
    values.push(options.paid === true || options.paid === 'true');
    filters.push(`AND lt.is_paid = $${values.length}::boolean`);
  }
  let paging = '';
  if (options.paginate !== false) {
    values.push(options.limit ?? 50);
    const limitParam = `$${values.length}`;
    values.push(((options.page ?? 1) - 1) * (options.limit ?? 50));
    paging = `LIMIT ${limitParam} OFFSET $${values.length}`;
  }
  const { rows } = await db.query(
    `WITH grouped AS (
      SELECT u.id AS user_id, u.name, u.emp_code, b.name AS branch_name,
            lt.id AS leave_type_id, lt.name AS leave_type_name, lt.is_paid,
            COALESCE(SUM(lr.total_days), 0) AS total_days,
            COUNT(*)::int AS request_count
       FROM anvatrix.leave_requests lr
       JOIN anvatrix.users u ON u.id = lr.user_id AND u.tenant_id = lr.tenant_id
       JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
       JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id AND lt.tenant_id = lr.tenant_id
      WHERE lr.tenant_id = $1 AND u.branch_id = ANY($2::uuid[]) AND u.role <> 'super_admin'
        AND lr.status = 'approved'
        AND lr.from_date <= $4::date AND lr.to_date >= $3::date
        AND ($5::uuid IS NULL OR u.id = $5::uuid)
        ${filters.join('\n        ')}
      GROUP BY u.id, u.name, u.emp_code, b.name, lt.id, lt.name, lt.is_paid
    )
    SELECT grouped.*, COUNT(*) OVER()::int AS report_total_count
      FROM grouped
     ORDER BY name ASC, user_id ASC, leave_type_name ASC, leave_type_id ASC
     ${paging}`,
    values
  );
  return rows;
}

async function fetchLeaveTypeOptions(db, tenantId, branchIds, from, to, employeeId) {
  const { rows } = await db.query(
    `SELECT DISTINCT lt.name
       FROM anvatrix.leave_requests lr
       JOIN anvatrix.users u ON u.id = lr.user_id AND u.tenant_id = lr.tenant_id
       JOIN anvatrix.leave_types lt ON lt.id = lr.leave_type_id AND lt.tenant_id = lr.tenant_id
      WHERE lr.tenant_id = $1 AND u.branch_id = ANY($2::uuid[])
        AND u.role <> 'super_admin' AND lr.status = 'approved'
        AND lr.from_date <= $4::date AND lr.to_date >= $3::date
        AND ($5::uuid IS NULL OR u.id = $5::uuid)
      ORDER BY lt.name ASC`,
    [tenantId, branchIds, from, to, employeeId ?? null]
  );
  return rows.map((row) => row.name).filter(Boolean);
}

// Correction report C1 — GROUP BY reason_category with FILTERed outcome counts. Legacy NULL
// reason_category is folded to 'other' (Day-5 backfill default). attendance_date drives the window.
async function fetchCorrectionReport(db, tenantId, branchIds, from, to, employeeId, options = {}) {
  const values = [tenantId, branchIds, from, to, employeeId ?? null];
  const filters = [];
  if (options.reason_category) {
    values.push(options.reason_category);
    filters.push(`AND COALESCE(c.reason_category, 'other') = $${values.length}`);
  }
  if (options.search) {
    const query = options.search.toLowerCase();
    const matching = Object.entries(HR_CORR_REASON_CATEGORY_LABEL)
      .filter(([key, label]) => key.includes(query) || label.toLowerCase().includes(query))
      .map(([key]) => key);
    if (matching.length === 0) filters.push('AND FALSE');
    else {
      values.push(matching);
      filters.push(`AND COALESCE(c.reason_category, 'other') = ANY($${values.length}::text[])`);
    }
  }
  let paging = '';
  if (options.paginate !== false) {
    values.push(options.limit ?? 50);
    const limitParam = `$${values.length}`;
    values.push(((options.page ?? 1) - 1) * (options.limit ?? 50));
    paging = `LIMIT ${limitParam} OFFSET $${values.length}`;
  }
  const { rows } = await db.query(
    `WITH grouped AS (
      SELECT COALESCE(c.reason_category, 'other') AS reason_category,
            COUNT(*)::int AS total,
            COUNT(*) FILTER (WHERE c.final_status = 'applied')::int AS applied,
            COUNT(*) FILTER (WHERE c.final_status = 'pending')::int AS pending,
            COUNT(*) FILTER (WHERE c.final_status IN ('branch_rejected','company_rejected'))::int AS rejected
       FROM anvatrix.attendance_corrections c
       JOIN anvatrix.attendance_records ar ON ar.id = c.attendance_record_id AND ar.tenant_id = c.tenant_id
      WHERE c.tenant_id = $1 AND c.branch_id = ANY($2::uuid[])
        AND ar.attendance_date BETWEEN $3::date AND $4::date
        AND ($5::uuid IS NULL OR c.requested_by_user_id = $5::uuid)
        ${filters.join('\n        ')}
      GROUP BY COALESCE(c.reason_category, 'other')
    )
    SELECT grouped.*,
           COUNT(*) OVER()::int AS report_total_count,
           SUM(total) OVER() AS report_total_corrections,
           SUM(applied) OVER() AS report_total_applied,
           SUM(pending) OVER() AS report_total_pending,
           SUM(rejected) OVER() AS report_total_rejected
      FROM grouped
     ORDER BY total DESC, reason_category ASC
     ${paging}`,
    values
  );
  return rows;
}

// OT-hours report C2 — SUM overtime_minutes per employee over the window; cost is computed in the
// shaper (gated null). days_with_overtime = records with OT > 0.
async function fetchOvertimeReport(db, tenantId, branchIds, from, to, employeeId, options = {}) {
  const values = [tenantId, branchIds, from, to, employeeId ?? null];
  const filters = [];
  if (options.search) {
    values.push(`%${options.search}%`);
    const p = `$${values.length}`;
    filters.push(`AND (u.name ILIKE ${p} OR u.emp_code ILIKE ${p} OR b.name ILIKE ${p})`);
  }
  let paging = '';
  if (options.paginate !== false) {
    values.push(options.limit ?? 50);
    const limitParam = `$${values.length}`;
    values.push(((options.page ?? 1) - 1) * (options.limit ?? 50));
    paging = `LIMIT ${limitParam} OFFSET $${values.length}`;
  }
  const { rows } = await db.query(
    `WITH grouped AS (
      SELECT u.id AS user_id, u.name, u.emp_code, b.name AS branch_name,
            COALESCE(SUM(ar.overtime_minutes), 0) AS overtime_minutes,
            COUNT(*) FILTER (WHERE ar.overtime_minutes > 0)::int AS days_with_overtime
       FROM anvatrix.users u
       JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
       JOIN anvatrix.attendance_records ar ON ar.user_id = u.id AND ar.tenant_id = u.tenant_id
            AND ar.attendance_date BETWEEN $3::date AND $4::date
      WHERE u.tenant_id = $1 AND u.branch_id = ANY($2::uuid[]) AND u.role <> 'super_admin'
        AND ($5::uuid IS NULL OR u.id = $5::uuid)
        ${filters.join('\n        ')}
      GROUP BY u.id, u.name, u.emp_code, b.name
     HAVING COALESCE(SUM(ar.overtime_minutes), 0) > 0
    )
    SELECT grouped.*,
           COUNT(*) OVER()::int AS report_total_count,
           SUM(overtime_minutes) OVER() AS report_total_overtime_minutes
      FROM grouped
     ORDER BY name ASC, user_id ASC
     ${paging}`,
    values
  );
  return rows;
}

// ── Route factory — every HR report is the SAME pipeline (validate → scope → fetch → shape, or
// → CSV on /export). `fetch`+`shape`+`csv`+`surface` differ; everything else is shared so the cap,
// scope guard, and error contract can never drift between reports.
function hrReport({ fetch, shape, csv, surface, filterKeys = [] }) {
  return async (req, res, next) => {
    const range = parseHrRange(req.query);
    if (range.error) return res.status(range.status).json({ error: range.error });
    const unsupported = ['status', 'leave_type', 'paid', 'reason_category']
      .find((key) => range[key] !== undefined && !filterKeys.includes(key));
    if (unsupported) return res.status(400).json({ error: 'invalid_query' });
    const scope = await hrReportScope(req, range.branch_id);
    if (scope.error) return res.status(scope.status).json({ error: scope.error });
    try {
      const isExport = req.path.endsWith('/export');
      const page = range.page ?? 1;
      const limit = range.limit ?? 50;
      const queryOptions = {
        search: range.search,
        status: range.status,
        leave_type: range.leave_type,
        paid: range.paid,
        reason_category: range.reason_category,
        page,
        limit,
        paginate: !isExport,
      };
      const raw = await fetch(
        req.db,
        req.auth.tenantId,
        scope.branchIds,
        range.from,
        range.to,
        range.employee_id,
        queryOptions
      );
      const shaped = shape(raw);
      if (isExport) {
        const rows = Array.isArray(shaped) ? shaped : shaped.rows;
        res.setHeader('Content-Type', 'text/csv; charset=utf-8');
        res.setHeader('Content-Disposition',
          `attachment; filename="${surface}-${range.from}-to-${range.to}.csv"`);
        return res.send(csv(rows));
      }
      const body = Array.isArray(shaped) ? { rows: shaped } : shaped;
      let total = raw.length > 0 ? num(raw[0].report_total_count) : 0;
      // A report is read-only but its source facts can still change between
      // page clicks. Preserve an exact COUNT even if the requested page just
      // became out-of-range, so AppPagedDataTable can clamp to the new last page.
      if (total === 0 && page > 1) {
        const probe = await fetch(
          req.db,
          req.auth.tenantId,
          scope.branchIds,
          range.from,
          range.to,
          range.employee_id,
          { ...queryOptions, page: 1, limit: 1 }
        );
        total = probe.length > 0 ? num(probe[0].report_total_count) : 0;
      }
      return res.json({
        from: range.from,
        to: range.to,
        page,
        limit,
        total,
        ...body,
      });
    } catch (e) {
      return next(e);
    }
  };
}

const HR_ROLES = ['super_admin', 'admin', 'manager'];
const hrGuards = [authRequired, tenantContext, requireRole(...HR_ROLES)];

router.get('/hr/daily-punch', ...hrGuards,
  hrReport({ fetch: fetchDailyPunch, shape: shapeDailyPunch, csv: buildDailyPunchCsv, surface: 'daily-punch', filterKeys: ['status'] }));
router.get('/hr/daily-punch/export', ...hrGuards,
  hrReport({ fetch: fetchDailyPunch, shape: shapeDailyPunch, csv: buildDailyPunchCsv, surface: 'daily-punch', filterKeys: ['status'] }));

router.get('/hr/working-hours', ...hrGuards,
  hrReport({ fetch: fetchWorkingHours, shape: shapeWorkingHours, csv: buildWorkingHoursCsv, surface: 'working-hours' }));
router.get('/hr/working-hours/export', ...hrGuards,
  hrReport({ fetch: fetchWorkingHours, shape: shapeWorkingHours, csv: buildWorkingHoursCsv, surface: 'working-hours' }));

router.get('/hr/leave-taken/options', ...hrGuards, async (req, res, next) => {
  const range = parseHrRange(req.query);
  if (range.error) return res.status(range.status).json({ error: range.error });
  if (range.search || range.status || range.leave_type || range.paid || range.reason_category) {
    return res.status(400).json({ error: 'invalid_query' });
  }
  const scope = await hrReportScope(req, range.branch_id);
  if (scope.error) return res.status(scope.status).json({ error: scope.error });
  try {
    const leaveTypes = await fetchLeaveTypeOptions(
      req.db,
      req.auth.tenantId,
      scope.branchIds,
      range.from,
      range.to,
      range.employee_id
    );
    return res.json({ leave_types: leaveTypes });
  } catch (error) {
    return next(error);
  }
});

router.get('/hr/leave-taken', ...hrGuards,
  hrReport({ fetch: fetchLeaveTaken, shape: shapeLeaveTaken, csv: buildLeaveTakenCsv, surface: 'leave-taken', filterKeys: ['leave_type', 'paid'] }));
router.get('/hr/leave-taken/export', ...hrGuards,
  hrReport({ fetch: fetchLeaveTaken, shape: shapeLeaveTaken, csv: buildLeaveTakenCsv, surface: 'leave-taken', filterKeys: ['leave_type', 'paid'] }));

router.get('/hr/corrections', ...hrGuards,
  hrReport({ fetch: fetchCorrectionReport, shape: shapeCorrectionReport, csv: buildCorrectionReportCsv, surface: 'corrections', filterKeys: ['reason_category'] }));
router.get('/hr/corrections/export', ...hrGuards,
  hrReport({ fetch: fetchCorrectionReport, shape: shapeCorrectionReport, csv: buildCorrectionReportCsv, surface: 'corrections', filterKeys: ['reason_category'] }));

router.get('/hr/overtime', ...hrGuards,
  hrReport({ fetch: fetchOvertimeReport, shape: shapeOvertimeReport, csv: buildOvertimeReportCsv, surface: 'overtime' }));
router.get('/hr/overtime/export', ...hrGuards,
  hrReport({ fetch: fetchOvertimeReport, shape: shapeOvertimeReport, csv: buildOvertimeReportCsv, surface: 'overtime' }));

module.exports = router;
module.exports.shapeReport = shapeReport; // exported pure — unit-tested without a DB
module.exports.buildSourcePerformanceCsv = buildSourcePerformanceCsv; // CSV export builder (pure)
module.exports.resolveRange = resolveRange;
module.exports.shapeFunnel = shapeFunnel; // Day 171 — funnel shaper, unit-tested DB-free
module.exports.shapeAgentProductivity = shapeAgentProductivity; // Day 172 — agent productivity shaper
module.exports.shapeSlaBreach = shapeSlaBreach; // Day 174 — SLA breach shaper
// HRMS Day-6 pure exports (unit-tested DB-free)
module.exports.parseHrRange = parseHrRange;
module.exports.hrInclusiveDaySpan = hrInclusiveDaySpan;
module.exports.csvCell = csvCell;
module.exports.shapeDailyPunch = shapeDailyPunch;
module.exports.shapeWorkingHours = shapeWorkingHours;
module.exports.shapeLeaveTaken = shapeLeaveTaken;
module.exports.shapeCorrectionReport = shapeCorrectionReport;
module.exports.shapeOvertimeReport = shapeOvertimeReport;
module.exports.buildDailyPunchCsv = buildDailyPunchCsv;
module.exports.buildWorkingHoursCsv = buildWorkingHoursCsv;
module.exports.buildLeaveTakenCsv = buildLeaveTakenCsv;
module.exports.buildCorrectionReportCsv = buildCorrectionReportCsv;
module.exports.buildOvertimeReportCsv = buildOvertimeReportCsv;
module.exports.hrReportScope = hrReportScope;
module.exports.fetchDailyPunch = fetchDailyPunch;
module.exports.fetchWorkingHours = fetchWorkingHours;
module.exports.fetchLeaveTaken = fetchLeaveTaken;
module.exports.fetchLeaveTypeOptions = fetchLeaveTypeOptions;
module.exports.fetchCorrectionReport = fetchCorrectionReport;
module.exports.fetchOvertimeReport = fetchOvertimeReport;
