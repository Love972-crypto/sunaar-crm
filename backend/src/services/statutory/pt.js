'use strict';
// ============================================================================
// Professional Tax (PT) engine (Sprint 32 · Day 158). PURE — slab-driven.
// ============================================================================
// State-aware: the caller passes the professional_tax_slabs rows for the state (Day 158 master) and
// the engine resolves the bracket. A state with NO slabs returns ₹0 (the no-PT states: Delhi,
// Haryana, UP, etc. simply have no rows). Maharashtra is gender-specific (women have a higher
// exemption), so a `gender` column selects the right slab set; a "special month" (MH Feb, MP March)
// charges a different amount that one month → annual = 11 × monthly + 1 × special.
//
// All slab numeric fields are Number()-coerced so DB-string values (pg returns NUMERIC as text)
// and plain-number fixtures both work.

const { roundRupee } = require('./money');

// Pick the slab rows for the employee's gender: exact gender → 'all' → (gendered state, unknown
// gender) the 'male' baseline.
function genderRows(slabs, gender) {
  const exact = slabs.filter((s) => s.gender === gender);
  if (exact.length) return exact;
  const all = slabs.filter((s) => s.gender === 'all');
  if (all.length) return all;
  return slabs.filter((s) => s.gender === 'male');
}

// The bracket whose [income_from, income_to] contains gross (income_to NULL = no ceiling).
function pickBracket(rows, gross) {
  for (const s of rows) {
    const from = Number(s.income_from) || 0;
    const to = s.income_to === null || s.income_to === undefined ? Infinity : Number(s.income_to);
    if (gross >= from && gross <= to) return s;
  }
  return null;
}

/**
 * @param {object} o
 * @param {Array<object>} o.slabs  professional_tax_slabs rows for ONE state
 * @param {number} o.grossMonthly  monthly gross (PT is levied on gross/total salary)
 * @param {string} [o.gender='all']  'male' | 'female' | 'all'
 * @param {number|null} [o.month=null]  1–12 — to get the exact PT for that month (special-month aware)
 * @returns {object} { levied, monthly_tax, this_month_tax, annual, special_month, ... }
 */
function computePt({ slabs = [], grossMonthly, gender = 'all', month = null } = {}) {
  const gross = Math.max(0, Number(grossMonthly) || 0);
  const g = gender === 'male' || gender === 'female' ? gender : 'all';
  const rows = genderRows(slabs, g);

  const base = {
    gross_monthly: gross,
    gender_applied: rows.length ? rows[0].gender : g,
    state_code: rows.length ? rows[0].state_code || null : null,
    levied: rows.length > 0, // does this state levy PT at all
    monthly_tax: 0,
    special_month: null,
    special_month_tax: null,
    this_month_tax: 0,
    annual: 0,
  };
  if (!rows.length) return base;

  const bracket = pickBracket(rows, gross);
  if (!bracket) return base; // below the first bracket's floor (shouldn't happen with a 0-start row)

  const monthly = Number(bracket.monthly_tax) || 0;
  const sMonth = bracket.special_month == null ? null : Number(bracket.special_month);
  const sTax = bracket.special_month_tax == null ? null : Number(bracket.special_month_tax);
  const hasSpecial = sMonth != null && sTax != null;

  const annual = roundRupee(hasSpecial ? monthly * 11 + sTax : monthly * 12);
  const thisMonth = month != null && hasSpecial && Number(month) === sMonth ? sTax : monthly;

  return {
    ...base,
    monthly_tax: roundRupee(monthly),
    special_month: sMonth,
    special_month_tax: sTax == null ? null : roundRupee(sTax),
    this_month_tax: roundRupee(thisMonth),
    annual,
  };
}

module.exports = { computePt };
