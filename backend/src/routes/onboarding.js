// ============================================================================
// Self-serve onboarding tour progress (apptask Day 40 T1/T2 · §7.22.6)
// ============================================================================
//   GET   /v1/onboarding/progress   the 4 step flags + tour_completed (zero-state if new)
//   PATCH /v1/onboarding/progress   mark ONE step done {step: <enum>}
//
// Per-tenant record of the 4-step welcome tour. The row is created LAZILY on first
// touch (upsert) — provisionTenant does NOT seed it, so a not-yet-run migration can
// never break a signup, and legacy (pre-Day-40) tenants self-heal on first GET.
// Tenant-scoped: both handlers run authRequired + tenantContext and query req.db
// (the RLS-scoped pool) ONLY — NEVER adminPool. No idempotency key: flipping a boolean
// is naturally idempotent (DAY40-PLAN.md D4/D6/D7).

const express = require('express');
const { z } = require('zod');

const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

// The 4 Day-40 tour steps + the overall completion flag. This list is the ONLY source
// of column names interpolated into SQL below, so a value here is always a safe column.
const STEPS = ['welcome_seen', 'invite_team', 'import_leads', 'wa_template', 'tour_completed'];

function shape(row) {
  return {
    welcome_seen: !!(row && row.welcome_seen),
    invite_team: !!(row && row.invite_team),
    import_leads: !!(row && row.import_leads),
    wa_template: !!(row && row.wa_template),
    tour_completed: !!(row && row.tour_completed),
  };
}

async function readProgress(db, tenantId) {
  const { rows } = await db.query(
    `SELECT welcome_seen, invite_team, import_leads, wa_template, tour_completed
       FROM anvatrix.tenant_onboarding_progress WHERE tenant_id = $1`,
    [tenantId]
  );
  return shape(rows[0]);
}

// ── GET /v1/onboarding/progress ─────────────────────────────────────────────────
// Upsert-then-read so the first call for a fresh/legacy tenant NEVER 404s — it returns
// a zeroed row. WITH CHECK on the RLS policy passes because tenant_id = current tenant.
router.get('/progress', authRequired, tenantContext, async (req, res, next) => {
  try {
    await req.db.query(
      `INSERT INTO anvatrix.tenant_onboarding_progress (tenant_id) VALUES ($1)
         ON CONFLICT (tenant_id) DO NOTHING`,
      [req.auth.tenantId]
    );
    return res.json({ progress: await readProgress(req.db, req.auth.tenantId) });
  } catch (e) {
    return next(e);
  }
});

const patchSchema = z.object({ step: z.enum(STEPS) }).strict();

// ── PATCH /v1/onboarding/progress ────────────────────────────────────────────────
// Mark ONE step complete. Idempotent UPSERT (re-marking a done step is harmless).
router.patch('/progress', authRequired, tenantContext, async (req, res, next) => {
  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { step } = parsed.data; // one of the 5 fixed STEPS — safe to interpolate as a column
  const stampCol = step === 'tour_completed' ? ', tour_completed_at' : '';
  const stampVal = step === 'tour_completed' ? ', now()' : '';
  const stampSet = step === 'tour_completed' ? ', tour_completed_at = now()' : '';
  try {
    await req.db.query(
      `INSERT INTO anvatrix.tenant_onboarding_progress (tenant_id, ${step}${stampCol})
            VALUES ($1, TRUE${stampVal})
       ON CONFLICT (tenant_id) DO UPDATE
            SET ${step} = TRUE${stampSet}, updated_at = now()`,
      [req.auth.tenantId]
    );
    return res.json({ progress: await readProgress(req.db, req.auth.tenantId) });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
