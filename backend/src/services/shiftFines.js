// ============================================================================
// Tiered late fines — pure model + validation + the fine-calc engine  (§7.13)
// ============================================================================
// DB-free + side-effect-free so it can be unit-tested directly AND reused by the future
// attendance engine. The shift route (routes/shifts.js) imports the schema + validators;
// classifyLate() is the single producer of attendance_records.{status, late_fine_amount}
// and is mirrored 1:1 by the Flutter live preview (app/lib/core/shift_fines.dart).
//
//   BOUNDARY CONVENTION (stated ONCE, every layer derives from it):
//   • a slab's `upto_min` is the INCLUSIVE last minute-late it is charged;
//   • half_day_after_late_min / absent_after_late_min are the FIRST minute of that outcome;
//   • therefore the last/only slab MUST end exactly one minute below half-day
//     (upto_min === half_day_after_late_min - HALF_DAY_GAP). Maps the owner's
//     "46–90 = ₹100, after that half-day" literally (half-day = 91).

const { z } = require('zod');

const MONEY_RE = /^(0|[1-9]\d{0,7})\.\d{2}$/; // canonical 2dp money string
const HALF_DAY_GAP = 1;
const MAX_SLABS = 8;
const MAX_FINE = 100000;

// fine is a STRING (never a float) — node-pg returns NUMERIC as String and IEEE-754 must
// never touch payroll money.
const slabSchema = z
  .object({
    upto_min: z.number().int().min(1).max(1440),
    fine: z
      .string()
      .regex(MONEY_RE, 'amount must look like 29.00')
      .refine((s) => parseFloat(s) <= MAX_FINE, 'fine too large'),
  })
  .strict();

// The DB column defaults for the attendance-rule spine — used to evaluate ladder coherence
// at CREATE when the client omits a threshold (so what we validate equals what the DB stores).
const LADDER_DEFAULTS = {
  late_grace_min: 15,
  half_day_after_late_min: 60,
  absent_after_late_min: 240,
  late_fine_slabs: [],
};

// Merge an incoming patch over a base spine (DB defaults at create, the stored row at patch),
// so cross-field rules always see the COMPLETE picture (R17). Slabs are atomic — replaced whole.
function effectiveSpine(data, base) {
  return {
    late_grace_min: data.late_grace_min ?? base.late_grace_min,
    half_day_after_late_min: data.half_day_after_late_min ?? base.half_day_after_late_min,
    absent_after_late_min: data.absent_after_late_min ?? base.absent_after_late_min,
    late_fine_slabs: data.late_fine_slabs ?? base.late_fine_slabs,
  };
}

// Cross-field ladder coherence (R8–R12, R15, R16). zod has already proven each field's
// type/range and each slab's money form; THIS enforces the relationships between them.
// Returns the FIRST problem as { message, slabIndex? } (so the client can point at the
// offending tier) or null when the ladder is sound.
function validateLadder({ late_grace_min: grace, half_day_after_late_min: half,
  absent_after_late_min: absent, late_fine_slabs: slabs }) {
  // R15 — the spine must strictly escalate: grace < half-day < absent (equality = two outcomes).
  if (!(half > grace)) return { message: 'Half-day must be after the grace period.' };
  if (!(absent > half)) return { message: 'Absent must be after the half-day threshold.' };

  const list = Array.isArray(slabs) ? slabs : [];
  if (list.length === 0) return null; // a no-fine policy is intentional; spine already checked.
  // R3 — at most MAX_SLABS tiers (zod also caps this; kept here so the validator mirrors the
  // Flutter one 1:1 and any direct caller is covered).
  if (list.length > MAX_SLABS) return { message: `Use at most ${MAX_SLABS} fine tiers.` };

  // R16 — the fine band (grace, half-1] must hold ≥1 chargeable minute (no dead fine).
  if (half - grace < 2) {
    return { message: 'No minute would be fined — widen the gap between grace and half-day.' };
  }
  // R9 — the first tier must begin after the grace period.
  if (!(list[0].upto_min > grace)) {
    return { message: `The first tier must end after the ${grace}-minute grace period.`, slabIndex: 0 };
  }
  for (let i = 0; i < list.length; i++) {
    // R8 — strictly ascending ceilings (kills duplicate / descending / overlap / gap).
    if (i >= 1 && !(list[i].upto_min > list[i - 1].upto_min)) {
      return { message: `Tier ${i + 1} must end after tier ${i}.`, slabIndex: i };
    }
    // R11 — no tier may reach the half-day threshold.
    if (list[i].upto_min >= half) {
      return { message: `Tier ${i + 1} is at or past the half-day threshold (${half}).`, slabIndex: i };
    }
    // R12 — a free (0.00) tier may only be the FIRST slab (parse-based, not string compare).
    if (i >= 1 && parseFloat(list[i].fine) === 0) {
      return { message: 'A free (0.00) tier may only be the first tier.', slabIndex: i };
    }
  }
  // R10 — the last tier ends EXACTLY one minute below half-day (welds the band to the flip).
  const last = list[list.length - 1];
  if (last.upto_min !== half - HALF_DAY_GAP) {
    return {
      message: `The last tier must end at ${half - HALF_DAY_GAP} (one minute below half-day).`,
      slabIndex: list.length - 1,
    };
  }
  return null;
}

// late_fine_slabs is a JSONB column — node-pg would coerce a bare JS array into a Postgres
// ARRAY literal, so it MUST be JSON.stringify'd; Postgres casts the text → jsonb on assign.
const toParam = (col, v) => (col === 'late_fine_slabs' ? JSON.stringify(v) : v);

// THE fine-calc. `lateMin` is a non-negative integer (computed upstream with floor()).
// Terminal outcomes are checked FIRST so a stale/edited ladder can never shadow a
// half-day/absent. Every integer minute resolves to EXACTLY one outcome. Mirrors the
// Flutter classifyLate exactly (preview == engine == charge).
function classifyLate(lateMin, shift) {
  if (lateMin >= shift.absent_after_late_min) return { status: 'absent', fine: '0.00' };
  if (lateMin >= shift.half_day_after_late_min) return { status: 'half_day', fine: '0.00' };
  if (lateMin <= shift.late_grace_min) return { status: 'present', fine: '0.00' };
  for (const s of shift.late_fine_slabs) {
    if (lateMin <= s.upto_min) return { status: 'late_fined', fine: s.fine };
  }
  return { status: 'late', fine: '0.00' }; // past grace, unfined (empty ladder)
}

module.exports = {
  MONEY_RE, HALF_DAY_GAP, MAX_SLABS, MAX_FINE,
  slabSchema, LADDER_DEFAULTS,
  effectiveSpine, validateLadder, toParam, classifyLate,
};
