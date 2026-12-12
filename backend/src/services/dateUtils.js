// Shared leave-cycle date helpers (Sprint 13, Day 61).
//
// getLeaveFyStart is the SINGLE source of truth for a leave balance row's fy_start_date —
// the accrual sweeper AND the Day-62 request/balance endpoint MUST both call it, or they
// resolve different fy_start_date values and split-brain the UNIQUE(tenant,user,type,fy) key.
//
// Default cycle = Indian financial year (April 1), overridable per tenant via
// tenants.settings.leave_cycle_start_month ('1'..'12'; e.g. '1' for a calendar-year tenant).
// Input is a 'YYYY-MM-DD' date string (the caller resolves "today" in the right timezone via
// SQL `(now() AT TIME ZONE …)::date` and passes the string) — so this is pure, TZ-free,
// and trivially testable.

// The cycle start month (1-12) for a tenant; defaults to 4 (April / Indian FY).
function leaveCycleStartMonth(tenantSettings) {
  const raw = tenantSettings && tenantSettings.leave_cycle_start_month;
  const n = Number.parseInt(raw, 10);
  return n >= 1 && n <= 12 ? n : 4;
}

// fy_start_date ('YYYY-MM-01') for the leave cycle containing the given 'YYYY-MM-DD' date.
// April default: a June date → 2026-04-01; a February date → 2025-04-01 (prev cycle).
function getLeaveFyStart(ymd, tenantSettings) {
  const startMonth = leaveCycleStartMonth(tenantSettings);
  const parts = String(ymd).split('-');
  const y = Number.parseInt(parts[0], 10);
  const m = Number.parseInt(parts[1], 10);
  if (!(y > 0 && m >= 1 && m <= 12)) {
    throw new Error(`getLeaveFyStart: bad date '${ymd}'`);
  }
  const cycleYear = m >= startMonth ? y : y - 1;
  return `${cycleYear}-${String(startMonth).padStart(2, '0')}-01`;
}

module.exports = { getLeaveFyStart, leaveCycleStartMonth };
