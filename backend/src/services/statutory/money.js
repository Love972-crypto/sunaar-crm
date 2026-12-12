'use strict';
// ============================================================================
// Shared rounding for the statutory engines (Sprint 32). PURE.
// ============================================================================
// Indian payroll rounds differently per statute, so each rule names its mode:
//   round2     — 2-decimal money (paisa). Intermediate maths / display.
//   roundRupee — round half-up to the nearest WHOLE rupee (EPF, PT, TDS amounts).
//   ceilRupee  — round UP to the next rupee. ESIC rounds each contribution up.
// A tiny epsilon guards against binary-float drift (e.g. 74.0000000001 → 74, not 75).

const EPS = 1e-9;

function round2(n) {
  return Math.round((Number(n) + Number.EPSILON) * 100) / 100;
}

function roundRupee(n) {
  return Math.round(Number(n) + EPS);
}

function ceilRupee(n) {
  return Math.ceil(Number(n) - EPS);
}

module.exports = { round2, roundRupee, ceilRupee };
