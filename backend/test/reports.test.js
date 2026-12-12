'use strict';
// Day 119 — source-performance report shaping + range-bounding (pure, DB-free). The first-touch
// DISTINCT-ON dedup SQL is verified by inspection + the owner's integration DB; here we lock the
// math that turns raw rows into the payload, and the date-window guardrails.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  shapeReport,
  buildSourcePerformanceCsv,
  shapeFunnel,
  shapeAgentProductivity,
  shapeSlaBreach,
  resolveRange,
  parseHrRange,
  hrReportScope,
  shapeCorrectionReport,
  shapeOvertimeReport,
  shapeWorkingHours,
  buildDailyPunchCsv,
  buildCorrectionReportCsv,
  buildOvertimeReportCsv,
} = require('../src/routes/reports');

test('shapeReport: conversion %, totals, and node-pg string coercion', () => {
  // node-pg returns COUNT as a string and the NUMERIC sum as a string — feed strings on purpose.
  const out = shapeReport([
    { source: 'web_form', leads: '40', won: '2', won_value: '0' },
    { source: 'fb_lead_ads', leads: '10', won: '5', won_value: '150000.00' },
  ]);
  assert.equal(out.rows[0].conversion, 5); // 2/40
  assert.equal(out.rows[1].conversion, 50); // 5/10
  assert.equal(out.rows[1].won_value, 150000);
  assert.deepEqual(out.totals, { leads: 50, won: 7, won_value: 150000, conversion: 14 });
  assert.equal(out.has_deal_values, true);
});

test('shapeReport: one-decimal rounding', () => {
  const out = shapeReport([{ source: 'x', leads: '3', won: '1', won_value: '0' }]);
  assert.equal(out.rows[0].conversion, 33.3);
});

test('shapeReport: leads=0 → conversion null (no NaN/Infinity), and empty input', () => {
  const zero = shapeReport([{ source: 'x', leads: '0', won: '0', won_value: '0' }]);
  assert.equal(zero.rows[0].conversion, null);
  const empty = shapeReport([]);
  assert.deepEqual(empty.totals, { leads: 0, won: 0, won_value: 0, conversion: null });
  assert.equal(empty.has_deal_values, false);
});

test('shapeReport: has_deal_values false when every won_value is 0', () => {
  const out = shapeReport([{ source: 'web_form', leads: '5', won: '1', won_value: '0' }]);
  assert.equal(out.has_deal_values, false);
});

// ── Source-performance CSV export (additive /export variant) — the pure builder ──
test('buildSourcePerformanceCsv: human-readable header + labels, Total footer, null conversion → blank', () => {
  const csv = buildSourcePerformanceCsv(shapeReport([
    { source: 'fb_lead_ads', leads: '10', won: '5', won_value: '150000.00' },
    { source: 'unknown', leads: '0', won: '0', won_value: '0' }, // conversion null → '' (never "null")
    { source: 'some_future_source', leads: '2', won: '0', won_value: '0' }, // unmapped → raw key kept
  ]));
  const lines = csv.trim().split('\n');
  assert.equal(lines[0], '"Source","Leads captured","Won","Conversion %","Won value"');
  assert.equal(lines[1], '"Facebook","10","5","50","150000"'); // label mirrors the app's leadSourceLabel
  assert.equal(lines[2], '"Direct / Unknown","0","0","","0"'); // 'unknown' bucket label; blank conversion
  assert.equal(lines[3], '"some_future_source","2","0","0","0"'); // never collapsed into Direct/Unknown
  assert.equal(lines[4], '"Total","12","5","41.7","150000"'); // footer reconciles with shapeReport totals
});

test('buildSourcePerformanceCsv: a hostile `=cmd` source value is formula-injection neutered', () => {
  const csv = buildSourcePerformanceCsv(shapeReport([
    { source: '=cmd|/c calc', leads: '1', won: '0', won_value: '0' },
  ]));
  assert.match(csv, /"'=cmd\|\/c calc"/); // csvCell prefixes the leading '=' with a quote
});

test('buildSourcePerformanceCsv: empty report is header + zero Total (never throws)', () => {
  const csv = buildSourcePerformanceCsv(shapeReport([]));
  const lines = csv.trim().split('\n');
  assert.equal(lines.length, 2);
  assert.equal(lines[1], '"Total","0","0","","0"');
});

// ── Funnel report (Day 171) — the pure shaper (lifecycle ladder Lead→Opportunity→Customer→Won) ──
test('shapeFunnel: cumulative ladder, pct-of-top + step conversion, Won reconciles, pg coercion', () => {
  const out = shapeFunnel({
    total: '100', opportunity: '60', customer: '30', won: '18', lost: '12', won_value: '250000.00',
  });
  assert.deepEqual(out.steps.map((s) => s.name), ['Lead', 'Opportunity', 'Customer', 'Won']);
  assert.deepEqual(out.steps.map((s) => s.reached), [100, 60, 30, 18]); // cumulative + pg string coercion
  assert.equal(out.steps[3].stage_type, 'won');
  assert.deepEqual(out.steps.map((s) => s.pct_of_top), [100, 60, 30, 18]); // vs the entry (Lead = total)
  assert.equal(out.steps[0].step_conversion, null); // first step has no previous
  assert.equal(out.steps[1].step_conversion, 60); // 60/100
  assert.equal(out.steps[2].step_conversion, 50); // 30/60
  assert.equal(out.steps[3].step_conversion, 60); // 18/30
  assert.equal(out.steps[3].reached, out.won); // the Won step reconciles EXACTLY with the Won KPI
  assert.equal(out.total, 100);
  assert.equal(out.won, 18);
  assert.equal(out.lost, 12);
  assert.equal(out.conversion, 18); // 18/100
  assert.equal(out.won_value, 250000);
  assert.equal(out.has_deal_values, true);
});

test('shapeFunnel: empty + null rows are safe (4 zero steps, conversion null, no NaN)', () => {
  const empty = shapeFunnel({ total: '0', opportunity: '0', customer: '0', won: '0', lost: '0', won_value: '0' });
  assert.deepEqual(empty.steps.map((s) => s.reached), [0, 0, 0, 0]);
  assert.deepEqual(empty.steps.map((s) => s.pct_of_top), [null, null, null, null]);
  assert.equal(empty.steps[1].step_conversion, null); // previous (Lead) = 0
  assert.equal(empty.total, 0);
  assert.equal(empty.conversion, null);
  assert.equal(empty.has_deal_values, false);

  const none = shapeFunnel(null); // defensive — must never throw
  assert.equal(none.total, 0);
  assert.equal(none.conversion, null);
  assert.deepEqual(none.steps.map((s) => s.reached), [0, 0, 0, 0]);
});

test('shapeFunnel: one-decimal rounding on pct + step conversion', () => {
  const out = shapeFunnel({ total: '3', opportunity: '1', customer: '0', won: '0', lost: '0', won_value: '0' });
  assert.equal(out.steps[1].pct_of_top, 33.3); // 1/3
  assert.equal(out.steps[1].step_conversion, 33.3); // 1/3
  assert.equal(out.conversion, 0); // 0 won / 3 total → 0 (total > 0, so not null)
});

test('resolveRange: a non-calendar date (the loose-regex hole) is a clean invalid_params, not a 500', () => {
  assert.equal(resolveRange('2026-13-40', '2026-13-40').error, 'invalid_params'); // month/day out of range
  assert.equal(resolveRange('2026-00-00', '2026-06-01').error, 'invalid_params');
  assert.equal(resolveRange('2026-02-30', '2026-03-01').error, 'invalid_params'); // Feb 30 rolls over → rejected
  assert.deepEqual(resolveRange('2026-06-01', '2026-06-23'), { from: '2026-06-01', to: '2026-06-23' }); // still ok
});

// ── Agent productivity (Day 172) — the pure shaper: per-agent rows + totals + ₹ gate ──
test('shapeAgentProductivity: per-agent rows + totals roll-up, pg string coercion, ₹ gate', () => {
  const out = shapeAgentProductivity([
    { id: 'a1', name: 'Asha', branch_name: 'HQ', meetings_booked: '5', meetings_completed: '3', deals_closed: '2', revenue: '150000.00' },
    { id: 'a2', name: 'Bal', branch_name: null, meetings_booked: '1', meetings_completed: '0', deals_closed: '0', revenue: '0' },
  ]);
  assert.equal(out.rows[0].meetings_booked, 5); // coerced from string
  assert.equal(out.rows[0].deals_closed, 2);
  assert.equal(out.rows[0].revenue, 150000);
  assert.equal(out.rows[1].branch_name, null);
  assert.deepEqual(out.totals, { meetings_booked: 6, meetings_completed: 3, deals_closed: 2, revenue: 150000 });
  assert.equal(out.has_deal_values, true);
});

test('shapeAgentProductivity: empty + zero-revenue are safe (totals 0, ₹ gate off)', () => {
  const empty = shapeAgentProductivity([]);
  assert.deepEqual(empty.rows, []);
  assert.deepEqual(empty.totals, { meetings_booked: 0, meetings_completed: 0, deals_closed: 0, revenue: 0 });
  assert.equal(empty.has_deal_values, false);

  const noMoney = shapeAgentProductivity([
    { id: 'a1', name: 'Asha', branch_name: 'HQ', meetings_booked: '4', meetings_completed: '2', deals_closed: '1', revenue: '0' },
  ]);
  assert.equal(noMoney.has_deal_values, false); // a closed deal but no recorded deal value → ₹ gated off
  assert.equal(noMoney.totals.deals_closed, 1);
});

// ── SLA breach (Day 174) — the pure shaper: over_minutes + by-stage/branch/agent roll-ups ──
test('shapeSlaBreach: over_minutes + by-stage/branch/agent roll-ups + alerted flag', () => {
  const out = shapeSlaBreach(
    [
      { id: 'c1', assigned_agent_id: 'ag1', name: 'Lead A', lifecycle_stage: 'lead', agent_name: 'Asha', branch_name: 'HQ', sla_minutes: '1440', dwell_minutes: '3000', over_minutes: '1560', sla_alert_at: '2026-06-29T00:00:00Z' },
      { id: 'c2', assigned_agent_id: 'ag1', name: 'Lead B', lifecycle_stage: 'lead', agent_name: 'Asha', branch_name: 'HQ', sla_minutes: '1440', dwell_minutes: '1500', over_minutes: '60', sla_alert_at: null },
      { id: 'c3', assigned_agent_id: 'ag2', name: 'Opp C', lifecycle_stage: 'opportunity', agent_name: 'Bal', branch_name: null, sla_minutes: '4320', dwell_minutes: '5000', over_minutes: '680', sla_alert_at: null },
    ],
    false
  );
  assert.equal(out.rows[0].over_minutes, 1560); // 3000 - 1440
  assert.equal(out.rows[0].alerted, true); // sla_alert_at present
  assert.equal(out.rows[1].alerted, false);
  assert.equal(out.rows[2].over_minutes, 680); // 5000 - 4320
  const lead = out.by_stage.find((s) => s.stage === 'lead');
  assert.equal(lead.count, 2);
  assert.equal(lead.worst_over_minutes, 1560);
  assert.equal(out.by_branch.find((b) => b.branch_name === 'HQ').count, 2);
  assert.equal(out.by_branch.find((b) => b.branch_name === null).count, 1); // branchless grouped
  assert.equal(out.by_agent[0].agent_name, 'Asha'); // most breaches first
  assert.equal(out.by_agent[0].count, 2);
  assert.equal(out.total, 3);
  assert.equal(out.agents_affected, 2);
  assert.equal(out.worst_over_minutes, 1560);
  assert.equal(out.capped, false);
});

test('shapeSlaBreach: empty is safe; capped passes through; over floors at 0; null agent not counted', () => {
  const empty = shapeSlaBreach([], false);
  assert.deepEqual(empty.rows, []);
  assert.deepEqual(empty.by_stage, []);
  assert.equal(empty.total, 0);
  assert.equal(empty.agents_affected, 0);
  assert.equal(empty.worst_over_minutes, 0);
  assert.equal(empty.capped, false);

  const floored = shapeSlaBreach(
    [{ id: 'c1', name: 'X', lifecycle_stage: 'lead', agent_name: null, branch_name: null, sla_minutes: '1440', dwell_minutes: '1000', sla_alert_at: null }],
    true
  );
  assert.equal(floored.rows[0].over_minutes, 0); // dwell < sla → floored, never negative
  assert.equal(floored.capped, true);
  assert.equal(floored.agents_affected, 0); // a null agent is not counted
});

test('shapeSlaBreach: by_agent keys on agent id, not name (two same-named agents stay distinct)', () => {
  const out = shapeSlaBreach(
    [
      { id: 'c1', assigned_agent_id: 'ag1', name: 'L1', lifecycle_stage: 'lead', agent_name: 'Amit Kumar', branch_name: 'HQ', sla_minutes: '1440', dwell_minutes: '2000', over_minutes: '560', sla_alert_at: null },
      { id: 'c2', assigned_agent_id: 'ag2', name: 'L2', lifecycle_stage: 'lead', agent_name: 'Amit Kumar', branch_name: 'HQ', sla_minutes: '1440', dwell_minutes: '1600', over_minutes: '160', sla_alert_at: null },
      { id: 'c3', assigned_agent_id: 'ag2', name: 'L3', lifecycle_stage: 'opportunity', agent_name: 'Amit Kumar', branch_name: 'HQ', sla_minutes: '4320', dwell_minutes: '4400', over_minutes: '80', sla_alert_at: null },
    ],
    false
  );
  // Two DIFFERENT people both named 'Amit Kumar' (ag1, ag2) must NOT collapse into one bucket.
  assert.equal(out.agents_affected, 2);
  assert.equal(out.by_agent.length, 2);
  assert.equal(out.by_agent[0].count, 2); // ag2 has the most breaches
  assert.equal(out.by_agent[0].agent_name, 'Amit Kumar');
});

test('resolveRange: defaults to a 90-day window (from < to)', () => {
  const r = resolveRange(undefined, undefined);
  assert.match(r.from, /^\d{4}-\d{2}-\d{2}$/);
  assert.match(r.to, /^\d{4}-\d{2}-\d{2}$/);
  assert.ok(r.from < r.to);
  const span = Math.round((Date.parse(r.to) - Date.parse(r.from)) / 86400000);
  assert.equal(span, 89); // 90 inclusive IST days
});

test('resolveRange: swaps a reversed range', () => {
  const r = resolveRange('2026-06-30', '2026-06-01');
  assert.deepEqual(r, { from: '2026-06-01', to: '2026-06-30' });
});

test('resolveRange: rejects an over-wide span', () => {
  assert.equal(resolveRange('2000-01-01', '2030-01-01').error, 'range_too_large');
});

test('resolveRange: accepts a normal in-bounds window', () => {
  assert.deepEqual(resolveRange('2026-06-01', '2026-06-23'), { from: '2026-06-01', to: '2026-06-23' });
});

test('resolveRange: a single-day window is valid (from == to)', () => {
  assert.deepEqual(resolveRange('2026-06-23', '2026-06-23'), { from: '2026-06-23', to: '2026-06-23' });
});

// ── HRMS Phase 4 Day 6 — report endpoints (range cap, role scope, shapes, CSV escaping) ──────────

test('parseHrRange: 62-day cap is a clean range_too_large 400 (UI → inline hint)', () => {
  const ok = parseHrRange({ from: '2026-06-01', to: '2026-07-31' }); // 61 days inclusive
  assert.deepEqual(ok, { from: '2026-06-01', to: '2026-07-31', branch_id: undefined, employee_id: undefined });
  const over = parseHrRange({ from: '2026-06-01', to: '2026-08-31' }); // 92 days
  assert.equal(over.error, 'range_too_large');
  assert.equal(over.status, 400);
});

test('parseHrRange: rejects a bad calendar date and a reversed range', () => {
  assert.equal(parseHrRange({ from: '2026-13-40', to: '2026-06-01' }).error, 'invalid_query');
  assert.equal(parseHrRange({ from: '2026-06-30', to: '2026-06-01' }).error, 'invalid_date_range');
});

test('hrReportScope: manager is HARD-scoped to own branch (crafted branch_id ignored)', async () => {
  const req = { auth: { tenantId: 't1', role: 'manager', branchId: 'bm-branch' }, db: null };
  const scope = await hrReportScope(req, 'attacker-branch'); // attempt to widen
  assert.deepEqual(scope, { branchIds: ['bm-branch'] });
});

test('hrReportScope: manager with no branch → 400 no_branch_assigned', async () => {
  const req = { auth: { tenantId: 't1', role: 'manager', branchId: null }, db: null };
  const scope = await hrReportScope(req, undefined);
  assert.equal(scope.status, 400);
  assert.equal(scope.error, 'no_branch_assigned');
});

test('hrReportScope: admin with no branch_id fans out to all in-scope branches', async () => {
  const db = { query: async () => ({ rows: [{ id: 'b1' }, { id: 'b2' }] }) };
  const req = { auth: { tenantId: 't1', role: 'admin', branchId: null }, db };
  const scope = await hrReportScope(req, undefined);
  assert.deepEqual(scope, { branchIds: ['b1', 'b2'] });
});

test('hrReportScope: admin with an unknown branch_id → 404 branch_not_found', async () => {
  const db = { query: async () => ({ rows: [] }) };
  const req = { auth: { tenantId: 't1', role: 'admin', branchId: null }, db };
  const scope = await hrReportScope(req, 'nope');
  assert.equal(scope.status, 404);
  assert.equal(scope.error, 'branch_not_found');
});

test('shapeCorrectionReport (C1): groups by reason_category with outcome breakdown + totals', () => {
  const out = shapeCorrectionReport([
    { reason_category: 'forgot_punch', total: '5', applied: '3', pending: '1', rejected: '1' },
    { reason_category: null, total: '2', applied: '0', pending: '2', rejected: '0' }, // legacy → 'other'
  ]);
  assert.equal(out.rows[0].reason_category, 'forgot_punch');
  assert.equal(out.rows[0].reason_category_label, 'Forgot to punch');
  assert.equal(out.rows[1].reason_category, 'other'); // NULL folded to other
  assert.equal(out.rows[1].reason_category_label, 'Other');
  assert.deepEqual(out.totals, { total: 7, applied: 3, pending: 3, rejected: 1 });
});

test('shapeOvertimeReport (C2): OT hours from minutes; cost column GATED (null, cost_available false)', () => {
  const out = shapeOvertimeReport([
    { user_id: 'u1', emp_code: 'E1', name: 'Asha', branch_name: 'HQ', overtime_minutes: '90', days_with_overtime: 2 },
  ]);
  assert.equal(out.rows[0].overtime_hours, 1.5); // 90 min → 1.5h
  assert.equal(out.rows[0].cost, null); // gated until Day 9 OT payout
  assert.equal(out.cost_available, false);
  assert.equal(out.totals.cost, null);
});

test('shapeWorkingHours: SUM minutes → hours with rolled-up totals (pg string coercion)', () => {
  const out = shapeWorkingHours([
    { user_id: 'u1', emp_code: 'E1', name: 'Asha', branch_name: 'HQ', worked_minutes: '600', overtime_minutes: '60', days_present: '2' },
    { user_id: 'u2', emp_code: 'E2', name: 'Bal', branch_name: 'HQ', worked_minutes: '300', overtime_minutes: '0', days_present: '1' },
  ]);
  assert.equal(out.rows[0].worked_hours, 10);
  assert.deepEqual(out.totals, { days_present: 3, worked_hours: 15, overtime_hours: 1 });
});

test('CSV: a formula-injection employee name is neutered and quotes are doubled', () => {
  const csv = buildDailyPunchCsv([
    {
      date: '2026-06-01', employee_code: 'E1', employee_name: '=cmd|/c calc',
      branch: 'HQ "Main"', department: 'Ops', designation: 'Lead',
      status: 'present', punch_in_at: null, punch_out_at: null,
      worked_hours: 8, overtime_hours: 0, late_minutes: 0,
    },
  ]);
  // leading '=' prefixed with a single quote (Excel formula guard)
  assert.match(csv, /"'=cmd\|\/c calc"/);
  // embedded double-quote doubled
  assert.match(csv, /"HQ ""Main"""/);
});

test('CSV: corrections C1 export carries the outcome columns; OT export labels the gated cost column', () => {
  const corr = buildCorrectionReportCsv([
    { reason_category_label: 'Forgot to punch', total: 5, applied: 3, pending: 1, rejected: 1 },
  ]);
  assert.match(corr.split('\n')[0], /Reason category/);
  assert.match(corr.split('\n')[0], /Approved & applied/);
  assert.match(corr, /"Forgot to punch","5","3","1","1"/);

  const ot = buildOvertimeReportCsv([
    { employee_code: 'E1', employee_name: 'Asha', branch: 'HQ', overtime_hours: 1.5, days_with_overtime: 2 },
  ]);
  assert.match(ot, /available once OT payout configured/); // cost column gated label
});
