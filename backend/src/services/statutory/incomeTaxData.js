'use strict';
// ============================================================================
// Income-tax (TDS) statutory data — FY 2025-26 / AY 2026-27 (Sprint 32 · Day 159).
// ============================================================================
// FY-VERSIONED CONSTANTS (the single source of truth for the TDS engine). These are central
// statutory values that change yearly and are NOT tenant/admin-editable, so they live in code
// (like the EPF/ESI rates) rather than a DB table. Add a new top-level FY key for FY 2026-27.
//
// Slab shape: ordered [{ upto, rate }] where `upto` is the INCLUSIVE upper bound of the bracket
// (null = top bracket). Tax is progressive (each band taxed at its own rate).
//
// NEW regime (default) — revised by Budget 2025: nil up to ₹4L, then 5/10/15/20/25/30% in ₹4L
// steps; std deduction ₹75,000; §87A makes tax NIL up to ₹12,00,000 taxable (rebate up to ₹60,000);
// surcharge capped at 25% (no 37%). Age-agnostic.
// OLD regime — unchanged: 0/5/20/30% with age-based basic exemption; std deduction ₹50,000;
// §87A nil up to ₹5,00,000 taxable (rebate up to ₹12,500); surcharge up to 37%.
// Cess: 4% Health & Education on (tax + surcharge), both regimes.

const DATA = {
  '2025-26': {
    new: {
      standardDeduction: 75000,
      rebate: { incomeLimit: 1200000, maxAmount: 60000 }, // §87A — nil up to ₹12L taxable
      cessPct: 4,
      // surcharge thresholds (income over → rate). New regime caps at 25%.
      surcharge: [
        { over: 5000000, rate: 10 },
        { over: 10000000, rate: 15 },
        { over: 20000000, rate: 25 },
      ],
      // Age-agnostic: every age category uses the same slabs.
      slabs: {
        below_60: [
          { upto: 400000, rate: 0 },
          { upto: 800000, rate: 5 },
          { upto: 1200000, rate: 10 },
          { upto: 1600000, rate: 15 },
          { upto: 2000000, rate: 20 },
          { upto: 2400000, rate: 25 },
          { upto: null, rate: 30 },
        ],
      },
    },
    old: {
      standardDeduction: 50000,
      rebate: { incomeLimit: 500000, maxAmount: 12500 }, // §87A — nil up to ₹5L taxable
      cessPct: 4,
      surcharge: [
        { over: 5000000, rate: 10 },
        { over: 10000000, rate: 15 },
        { over: 20000000, rate: 25 },
        { over: 50000000, rate: 37 },
      ],
      // Age-based basic exemption: ₹2.5L (below 60), ₹3L (60–80), ₹5L (80+).
      slabs: {
        below_60: [
          { upto: 250000, rate: 0 },
          { upto: 500000, rate: 5 },
          { upto: 1000000, rate: 20 },
          { upto: null, rate: 30 },
        ],
        senior_60_80: [
          { upto: 300000, rate: 0 },
          { upto: 500000, rate: 5 },
          { upto: 1000000, rate: 20 },
          { upto: null, rate: 30 },
        ],
        super_senior_80: [
          { upto: 500000, rate: 0 },
          { upto: 1000000, rate: 20 },
          { upto: null, rate: 30 },
        ],
      },
    },
  },
};

const AGE_CATEGORIES = ['below_60', 'senior_60_80', 'super_senior_80'];

module.exports = { INCOME_TAX_DATA: DATA, AGE_CATEGORIES };
