'use strict';
// Day 177 — scheduled-report cadence math. PURE (no DB, no clock dependency beyond the passed `from`),
// so it is unit-tested DB-free and shared by the schedule CRUD route (initial next_run_at) and the
// reportScheduleSweeper (advance after a send). All arithmetic is UTC.

// The catalogs the CRUD route validates against + the sweeper maps to a report computer.
const CADENCES = ['daily', 'weekly', 'monthly'];
const REPORT_KEYS = ['funnel', 'agent_productivity', 'sla_breach', 'source_performance'];

// The next send time after `from` for a cadence. daily=+1d, weekly=+7d, monthly=+1 calendar month with
// end-of-month clamping (Jan 31 -> Feb 28/29, never rolling into March). Time-of-day is preserved.
// Returns a Date, or null for an unknown cadence (the caller rejects it).
function nextRunAt(cadence, from) {
  const d = new Date(from.getTime());
  switch (cadence) {
    case 'daily':
      d.setUTCDate(d.getUTCDate() + 1);
      return d;
    case 'weekly':
      d.setUTCDate(d.getUTCDate() + 7);
      return d;
    case 'monthly': {
      const y = d.getUTCFullYear();
      const m = d.getUTCMonth();
      const day = d.getUTCDate();
      // Last day of the TARGET month (day 0 of the month after it). JS normalises month/year overflow,
      // so December correctly rolls to January of the next year.
      const lastDayOfTarget = new Date(Date.UTC(y, m + 2, 0)).getUTCDate();
      d.setUTCFullYear(y, m + 1, Math.min(day, lastDayOfTarget));
      return d;
    }
    default:
      return null;
  }
}

module.exports = { CADENCES, REPORT_KEYS, nextRunAt };
