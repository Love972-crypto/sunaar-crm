'use strict';
// Day 177 — server-side report computation for the scheduled-email sweeper.
//
// The sweeper has NO request scope (schedules are admin-level), so each report is computed WHOLE-TENANT
// on the given pool/client with an EXPLICIT tenant_id, then run through the SAME exported shaper the
// GET /v1/reports/* routes use. We render a generic {title, subtitle, headers, rows, footer} table and
// a CSV string (same Excel formula-injection guard as the HR exports).
//
// ⚠️ KEEP THE SQL IN SYNC with routes/reports.js — these are the WHOLE-TENANT variants (the route's own
//    query is identical for an admin, whose req.scope clause is ''). reportData requires reports.js only
//    for the pure shapers (reports.js does NOT require reportData → no circular dependency).

const { shapeFunnel, shapeAgentProductivity, shapeSlaBreach, shapeReport } = require('../routes/reports');
const { config } = require('../config');

const TZ = 'Asia/Kolkata';

// Today (or N IST-days ago) as YYYY-MM-DD — mirrors reports.js istYmd.
function istYmd(offsetDays = 0) {
  const ms = Date.now() + 5.5 * 3600 * 1000 - offsetDays * 86400000;
  return new Date(ms).toISOString().slice(0, 10);
}

// ── display formatters (mirror the Flutter report pages so the emailed CSV reads the same) ──
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

// 'YYYY-MM-DD' -> 'dd-MMM-yyyy'. The product-wide date contract, mirroring
// app/lib/core/date_format.dart:67-71 so the embed reads like every other
// screen. DISPLAY ONLY: istYmd still feeds the SQL params and the CSV filename,
// where an ISO string is correct because it sorts.
function dmy(ymd) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(ymd || ''));
  return m ? `${m[3]}-${MONTHS[Number(m[2]) - 1]}-${m[1]}` : String(ymd || '');
}

function grp(n) {
  const v = Math.trunc(Number(n) || 0);
  const s = Math.abs(v).toString();
  let out = '';
  for (let i = 0; i < s.length; i += 1) {
    if (i > 0 && (s.length - i) % 3 === 0) out += ',';
    out += s[i];
  }
  return v < 0 ? `-${out}` : out;
}
function money(v) {
  const n = Number(v) || 0;
  if (n <= 0) return '₹0';
  if (n < 1000) return `₹${Math.round(n)}`;
  if (n < 100000) return `₹${(n / 1000).toFixed(n < 10000 ? 1 : 0)}K`;
  if (n < 10000000) return `₹${(n / 100000).toFixed(n < 1000000 ? 1 : 0)}L`;
  return `₹${(n / 10000000).toFixed(2)}Cr`;
}
// Finer Indian-format money matching the app's core/inr_format.dart formatCompactMoney (one
// trailing-zero-trimmed decimal across the whole K/L range). The Agent productivity PAGE renders with
// formatCompactMoney, so its emailed CSV must use THIS, not the coarse money() (which matches the
// Source-performance page's local _money).
function _trim1(x) {
  const s = x.toFixed(1);
  return s.endsWith('.0') ? s.slice(0, -2) : s;
}
function moneyIndian(v) {
  const n = Number(v) || 0;
  if (n < 0) return `-${moneyIndian(-n)}`;
  if (n < 1000) return `₹${grp(Math.round(n))}`;
  if (n < 100000) return `₹${_trim1(n / 1000)}K`;
  if (n < 10000000) return `₹${_trim1(n / 100000)}L`;
  return `₹${(n / 10000000).toFixed(2)}Cr`;
}
function pct(c) {
  if (c === null || c === undefined) return '—';
  const n = Number(c);
  return n % 1 === 0 ? `${n.toFixed(0)}%` : `${n.toFixed(1)}%`;
}
function dur(min) {
  const m = Math.max(0, Math.trunc(Number(min) || 0));
  if (m < 1) return '<1m';
  if (m < 60) return `${m}m`;
  const h = Math.trunc(m / 60);
  const mm = m % 60;
  if (h < 24) return mm === 0 ? `${h}h` : `${h}h ${mm}m`;
  const d = Math.trunc(h / 24);
  const hh = h % 24;
  return hh === 0 ? `${d}d` : `${d}d ${hh}h`;
}
function titleCase(s) {
  return s && s.length ? s[0].toUpperCase() + s.slice(1) : '—';
}

// ── CSV (same guard as routes/reports.js csvCell): neuter a leading =,+,-,@ + double quotes ──
function csvCell(s) {
  let v = s == null ? '' : String(s);
  if (v.length && '=+-@\t\r'.includes(v[0])) v = `'${v}`;
  return `"${v.replace(/"/g, '""')}"`;
}
// Render a {title, subtitle, headers, rows, footer} table to CSV text (with a leading UTF-8 BOM so Excel
// decodes ₹ + Indic names; matches the Flutter export).
function tableToCsv(t) {
  const lines = [csvCell(t.title)];
  if (t.subtitle) lines.push(csvCell(t.subtitle));
  lines.push('');
  lines.push(t.headers.map(csvCell).join(','));
  for (const r of t.rows) lines.push(r.map(csvCell).join(','));
  if (t.footer) lines.push(t.footer.map(csvCell).join(','));
  return `﻿${lines.join('\r\n')}\r\n`;
}

// ── per-report compute (whole-tenant) + table shaping ──

async function funnelTable(db, tenantId) {
  const from = istYmd(89);
  const to = istYmd(0);
  const { rows } = await db.query(
    `WITH cohort AS (
       SELECT c.lifecycle_stage, c.deal_value
         FROM anvatrix.customers c
        WHERE c.tenant_id = $1 AND c.deleted_at IS NULL
          AND (c.created_at AT TIME ZONE '${TZ}')::date BETWEEN $2::date AND $3::date
     )
     SELECT count(*)::int                                                                  AS total,
            count(*) FILTER (WHERE lifecycle_stage IN ('opportunity','customer','won'))::int AS opportunity,
            count(*) FILTER (WHERE lifecycle_stage IN ('customer','won'))::int               AS customer,
            count(*) FILTER (WHERE lifecycle_stage = 'won')::int                            AS won,
            count(*) FILTER (WHERE lifecycle_stage = 'lost')::int                           AS lost,
            COALESCE(sum(deal_value) FILTER (WHERE lifecycle_stage = 'won'), 0)             AS won_value
       FROM cohort`,
    [tenantId, from, to]
  );
  const r = shapeFunnel(rows[0]);
  return {
    title: 'Funnel report',
    subtitle: `${dmy(from)} - ${dmy(to)}  ·  ${grp(r.total)} leads · ${grp(r.won)} won · ${pct(r.conversion)} conversion`,
    headers: ['Stage', 'Reached', '% of entry', 'Step conversion'],
    rows: r.steps.map((s) => [s.name, grp(s.reached), pct(s.pct_of_top), s.step_conversion == null ? '—' : pct(s.step_conversion)]),
    footer: r.lost > 0 ? ['Lost (leakage)', grp(r.lost), '—', '—'] : null,
  };
}

async function agentProductivityTable(db, tenantId) {
  const from = istYmd(29);
  const to = istYmd(0);
  const { rows } = await db.query(
    `WITH agents AS (
       SELECT u.id, u.name, u.branch_id, b.name AS branch_name
         FROM anvatrix.users u
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = $1
        WHERE u.tenant_id = $1 AND u.is_active AND u.is_crm_user = TRUE
     ),
     meetings AS (
       SELECT assigned_to_user_id AS agent_id,
              count(*) FILTER (WHERE (created_at AT TIME ZONE '${TZ}')::date BETWEEN $2::date AND $3::date) AS booked,
              count(*) FILTER (WHERE status = 'completed'
                               AND (completed_at AT TIME ZONE '${TZ}')::date BETWEEN $2::date AND $3::date) AS completed
         FROM anvatrix.tasks
        WHERE tenant_id = $1 AND type = 'meeting' AND assigned_to_user_id IS NOT NULL
          AND ((created_at AT TIME ZONE '${TZ}')::date BETWEEN $2::date AND $3::date
               OR (status = 'completed' AND (completed_at AT TIME ZONE '${TZ}')::date BETWEEN $2::date AND $3::date))
        GROUP BY assigned_to_user_id
     ),
     deals AS (
       SELECT assigned_agent_id AS agent_id, count(*) AS closed, COALESCE(sum(deal_value), 0) AS revenue
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL AND lifecycle_stage = 'won' AND assigned_agent_id IS NOT NULL
          AND (COALESCE(won_at, updated_at) AT TIME ZONE '${TZ}')::date BETWEEN $2::date AND $3::date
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
    [tenantId, from, to]
  );
  const r = shapeAgentProductivity(rows);
  const hasMoney = r.has_deal_values;
  const t = r.totals;
  return {
    title: 'Agent productivity',
    subtitle: `${dmy(from)} - ${dmy(to)}`,
    headers: ['Agent', 'Branch', 'Meetings booked', 'Meetings done', 'Deals closed', ...(hasMoney ? ['Revenue'] : [])],
    rows: r.rows.map((a) => [
      a.name || 'Unnamed',
      a.branch_name || '—',
      grp(a.meetings_booked),
      grp(a.meetings_completed),
      grp(a.deals_closed),
      ...(hasMoney ? [moneyIndian(a.revenue)] : []),
    ]),
    footer: ['Total', '—', grp(t.meetings_booked), grp(t.meetings_completed), grp(t.deals_closed), ...(hasMoney ? [moneyIndian(t.revenue)] : [])],
  };
}

async function slaBreachTable(db, tenantId) {
  const budgets = Object.entries(config.sla.stages).filter(([, m]) => m > 0);
  if (budgets.length === 0) {
    const r = shapeSlaBreach([], false);
    return { title: 'SLA breach', subtitle: '0 breaching', headers: ['Lead', 'Stage', 'Agent', 'Branch', 'Over SLA', 'Status'], rows: [], footer: null, empty: true };
  }
  const params = [tenantId];
  const valuesSql = budgets.map(([stage, m]) => { params.push(m); return `('${stage}'::text, $${params.length}::int)`; }).join(',');
  const { rows } = await db.query(
    `SELECT c.id, c.name, c.lifecycle_stage, c.stage_entered_at, c.sla_alert_at, c.assigned_agent_id,
            u.name AS agent_name, b.name AS branch_name, sla.minutes AS sla_minutes,
            (EXTRACT(EPOCH FROM (now() - c.stage_entered_at)) / 60)::int AS dwell_minutes,
            FLOOR(EXTRACT(EPOCH FROM (now() - c.stage_entered_at)) / 60 - sla.minutes)::int AS over_minutes
       FROM anvatrix.customers c
       JOIN (VALUES ${valuesSql}) AS sla(stage, minutes) ON sla.stage = c.lifecycle_stage
       LEFT JOIN anvatrix.users u ON u.id = c.assigned_agent_id AND u.tenant_id = $1
       LEFT JOIN anvatrix.branches b ON b.id = c.branch_id AND b.tenant_id = $1
      WHERE c.tenant_id = $1 AND c.deleted_at IS NULL AND c.assigned_agent_id IS NOT NULL
        AND c.stage_entered_at IS NOT NULL AND c.stage_entered_at < now() - (sla.minutes * interval '1 minute')
      ORDER BY (EXTRACT(EPOCH FROM (now() - c.stage_entered_at)) / 60 - sla.minutes) DESC
      LIMIT 501`,
    params
  );
  const capped = rows.length > 500;
  const r = shapeSlaBreach(capped ? rows.slice(0, 500) : rows, capped);
  return {
    title: 'SLA breach',
    subtitle: `${r.total} breaching · ${r.agents_affected} agents · worst ${dur(r.worst_over_minutes)} over${r.capped ? ' · worst 500 shown' : ''}`,
    headers: ['Lead', 'Stage', 'Agent', 'Branch', 'Over SLA', 'Status'],
    rows: r.rows.map((row) => [
      row.name || 'Unnamed lead',
      titleCase(row.lifecycle_stage),
      row.agent_name || '—',
      row.branch_name || '—',
      `+${dur(row.over_minutes)}`,
      row.alerted ? 'alerted' : 'pending',
    ]),
    footer: null,
    empty: r.total === 0,
  };
}

async function sourcePerformanceTable(db, tenantId) {
  const from = istYmd(89);
  const to = istYmd(0);
  const { rows } = await db.query(
    `WITH cohort AS (
       SELECT c.id, c.lifecycle_stage, c.deal_value
         FROM anvatrix.customers c
        WHERE c.tenant_id = $1 AND c.deleted_at IS NULL
          AND (c.created_at AT TIME ZONE '${TZ}')::date BETWEEN $2::date AND $3::date
     )
     SELECT COALESCE(fs.source, 'unknown')                                    AS source,
            count(*)::int                                                     AS leads,
            count(*) FILTER (WHERE co.lifecycle_stage = 'won')::int           AS won,
            COALESCE(sum(co.deal_value) FILTER (WHERE co.lifecycle_stage = 'won'), 0) AS won_value
       FROM cohort co
       LEFT JOIN LATERAL (
         SELECT cs.source FROM anvatrix.customer_sources cs
          WHERE cs.tenant_id = $1 AND cs.customer_id = co.id
          ORDER BY cs.is_first_touch DESC NULLS LAST, cs.captured_at ASC, cs.id ASC
          LIMIT 1
       ) fs ON true
      GROUP BY COALESCE(fs.source, 'unknown')
      ORDER BY won DESC, leads DESC`,
    [tenantId, from, to]
  );
  const r = shapeReport(rows);
  const hasMoney = r.has_deal_values;
  return {
    title: 'Source performance',
    subtitle: `${dmy(from)} - ${dmy(to)}  ·  ${grp(r.totals.leads)} leads · ${grp(r.totals.won)} won · ${pct(r.totals.conversion)} conversion`,
    headers: ['Source', 'Leads', 'Won', 'Conversion', ...(hasMoney ? ['Won value'] : [])],
    rows: r.rows.map((row) => [row.source, grp(row.leads), grp(row.won), pct(row.conversion), ...(hasMoney ? [money(row.won_value)] : [])]),
    footer: ['Total', grp(r.totals.leads), grp(r.totals.won), pct(r.totals.conversion), ...(hasMoney ? [money(r.totals.won_value)] : [])],
  };
}

const BUILDERS = {
  funnel: funnelTable,
  agent_productivity: agentProductivityTable,
  sla_breach: slaBreachTable,
  source_performance: sourcePerformanceTable,
};

const REPORT_LABELS = {
  funnel: 'Funnel report',
  agent_productivity: 'Agent productivity',
  sla_breach: 'SLA breach',
  source_performance: 'Source performance',
};

// Compute a report → { label, filename, csv, isEmpty }. Throws on an unknown reportKey.
async function buildReportCsv(db, tenantId, reportKey) {
  const builder = BUILDERS[reportKey];
  if (!builder) throw new Error(`unknown report_key: ${reportKey}`);
  const table = await builder(db, tenantId);
  return {
    label: REPORT_LABELS[reportKey],
    filename: `${reportKey.replace(/_/g, '-')}-${istYmd(0)}.csv`,
    csv: tableToCsv(table),
    isEmpty: !!table.empty || table.rows.length === 0,
  };
}

module.exports = { buildReportCsv, tableToCsv, csvCell, grp, money, moneyIndian, pct, dur, dmy, REPORT_LABELS, BUILDERS };
