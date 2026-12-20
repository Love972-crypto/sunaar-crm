// ============================================================================
// Anvatrix AI CRM — Workspace (tenant) settings  (apptask Day 28 T1)
// ============================================================================
//   GET   /v1/settings   workspace name + industry + plan + timezone + working days
//   PATCH /v1/settings   edit name / timezone / working_days  (admin-tier only)
//
// The tenant's flexible prefs live in `tenants.settings` (JSONB); name/industry/plan
// are columns. industry + plan are READ-ONLY here (set at signup / billing). Reads
// are open to any signed-in member (everyone should see the workspace name/timezone);
// writes are super_admin/admin. `tenants` is platform-level (NOT RLS-scoped), so every
// query is explicitly bound to the caller's own tenant via WHERE id = req.auth.tenantId.

const express = require('express');
const crypto = require('node:crypto');
const { z } = require('zod');

const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const { authRequired, requireRole } = require('../middleware/auth');
const { ipGate } = require('../middleware/ipGate');
const { tenantContext } = require('../middleware/tenantContext');
const r2 = require('../services/r2');
const { encrypt, isConfigured } = require('../services/encrypt');
const {
  clearPendingEmbeddedSignupVerifier,
  getTenantCommsConfig,
  invalidateTenantCommsConfig,
  registerPendingEmbeddedSignupVerifier,
  tableReady,
} = require('../services/whatsapp');
const metaGraph = require('../services/metaGraph');
const { ROUTABLE_SOURCES } = require('../services/leadRouter');
const {
  shapeRecordingDisclosure,
  officeSimFilteringEnabled,
  isRegulatedIndustry,
  DPA_VERSION,
  dpaSignedVersion,
  dpaNeedsResign,
} = require('../services/compliance');

const router = express.Router();

const DEFAULT_TZ = 'Asia/Kolkata';
const DEFAULT_WORKING_DAYS = [1, 2, 3, 4, 5, 6]; // Mon–Sat (0=Sun … 6=Sat)

function shapeTenant(row) {
  const s = (row && row.settings) || {};
  const recordingDisclosure = shapeRecordingDisclosure(row);
  return {
    name: row.name,
    industry: row.industry, // read-only (chosen at signup)
    plan: row.plan, // read-only (billing)
    logo_url: row.logo_url || null, // brand logo (R2 public URL) or null
    timezone: typeof s.timezone === 'string' && s.timezone ? s.timezone : DEFAULT_TZ,
    working_days: Array.isArray(s.working_days) ? s.working_days : DEFAULT_WORKING_DAYS,
    // Day 142 (DPDP §13.3) — the tenant's published Grievance Officer (captured at signup,
    // editable here). Both are non-empty for any tenant provisioned on/after Day 142; older
    // tenants read null until an admin fills them in.
    grievance_officer_name: typeof s.grievance_officer_name === 'string' && s.grievance_officer_name
      ? s.grievance_officer_name : null,
    grievance_officer_email: typeof s.grievance_officer_email === 'string' && s.grievance_officer_email
      ? s.grievance_officer_email : null,
    // Day 149 — DPA signing status, so the app can prompt a re-sign when the agreement is updated.
    dpa_current_version: DPA_VERSION,
    dpa_signed_version: dpaSignedVersion(row),
    dpa_needs_resign: dpaNeedsResign(row),
    recording_disclosure_required: recordingDisclosure.required,
    recording_disclosure_configured: recordingDisclosure.configured,
    recording_disclosure_auto_attest: recordingDisclosure.auto_attest,
    recording_disclosure_preamble: recordingDisclosure.preamble,
    recording_disclosure_default_text: recordingDisclosure.default_text,
    recording_disclosure: {
      required: recordingDisclosure.required,
      preamble_configured: recordingDisclosure.configured,
      auto_attest: recordingDisclosure.auto_attest,
      preamble: recordingDisclosure.preamble,
      default_text: recordingDisclosure.default_text,
      min_recording_duration_ms: 3000,
      languages: ['en', 'hi'],
    },
    // Office-SIM-only call tracking: the resolved tenant master switch the app reads
    // to decide whether to apply the device-side SIM filter, plus whether this tenant
    // is a regulated industry (so the app can warn a regulated admin that non-office-SIM
    // business calls won't be captured).
    office_sim_filtering_enabled: officeSimFilteringEnabled(row),
    office_sim_regulated: isRegulatedIndustry(row),
    // Owner menu preference: when true the super_admin's navigation hides the HR module
    // (attendance / leave / payroll / HR config / HR reports). Presentation-only — no HR
    // API, data or other role's navigation changes. JSON-only, no migration; default OFF.
    hr_hidden_for_owner: s.hr_hidden_for_owner === true,
    // HRMS Phase 3 (Day 8) — the tenant payslip-template (company name/address/contact shown on
    // the payslip PDF masthead). JSON-only, no migration; null until an admin configures it.
    payslip_template: shapePayslipTemplate(s),
  };
}

// The payslip-template shape persisted under tenants.settings.payslip_template (Day 8). Strings only,
// trimmed; an absent key reads null so the PDF falls back to the workspace name. NO money / NO PII here.
function shapePayslipTemplate(s) {
  const t = (s && typeof s.payslip_template === 'object' && s.payslip_template) || {};
  const str = (v) => (typeof v === 'string' && v.trim() ? v.trim() : null);
  return {
    company_name: str(t.company_name),
    address: str(t.address),
    contact: str(t.contact),
  };
}

// ── GET /v1/settings ─────────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT name, industry, plan, logo_url, settings FROM anvatrix.tenants WHERE id = $1`,
      [req.auth.tenantId]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ tenant: shapeTenant(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

const patchSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    timezone: z.string().trim().min(1).max(60),
    // 0=Sunday … 6=Saturday; at least 1 working day, ≤7 (a workspace with NO working
    // days is not a sensible state — the UI also blocks an empty selection).
    working_days: z.array(z.number().int().min(0).max(6)).min(1).max(7),
    // Brand logo: a public URL under OUR R2 bucket (validated below), or null to clear.
    logo_url: z.string().url().max(600).nullable(),
    // Day 89: tenant-level recording disclosure controls. Regulated industries
    // stay required; an empty/null preamble means "not configured".
    recording_disclosure_required: z.boolean().nullable(),
    recording_disclosure_preamble: z.string().trim().max(800).nullable(),
    // Day 101: admin's one-time "auto-attest disclosure for all calls" switch. ON → agents'
    // apps stamp the standing disclosure proof on every recording (no per-call attestation).
    recording_disclosure_auto_attest: z.boolean().nullable(),
    // Office-SIM-only call tracking master switch (admin). null = reset to the
    // industry default (ON for normal tenants, OFF for regulated industries).
    office_sim_filtering_enabled: z.boolean().nullable(),
    // Owner menu preference (super_admin only — enforced below): hide the HR module from
    // the owner's own navigation.
    hr_hidden_for_owner: z.boolean(),
    // Day 142 (DPDP §13.3) — edit the published Grievance Officer. NOT nullable: a tenant
    // must always have one (mandatory at signup), so an admin can change it but never clear it.
    grievance_officer_name: z.string().trim().min(1).max(160),
    grievance_officer_email: z.string().trim().email().max(254),
    // Day 8 — payslip-template (company name/address/contact for the payslip PDF). Each field is
    // optional + nullable (null clears it); merged into settings.payslip_template (JSON, no migration).
    payslip_template: z
      .object({
        company_name: z.string().trim().max(160).nullable().optional(),
        address: z.string().trim().max(400).nullable().optional(),
        contact: z.string().trim().max(200).nullable().optional(),
      })
      .strict()
      .nullable(),
  })
  .partial()
  .strict();

// ── PATCH /v1/settings ─────────────────────────────────────────────────────────
router.patch('/', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = patchSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    if (Object.keys(data).length === 0) return res.status(400).json({ error: 'empty_update' });

    // The HR-menu preference only affects the OWNER's navigation, so only the owner may
    // change it (an admin must not be able to hide or re-show the owner's HR menu).
    if (data.hr_hidden_for_owner !== undefined && req.auth.role !== 'super_admin') {
      return res.status(403).json({ error: 'forbidden' });
    }

    // A logo_url, when set (non-null), MUST point at THIS tenant's own logo path in our
    // public bucket — never an external / javascript: URL, nor another tenant's object.
    // null is allowed (clears the logo).
    if (data.logo_url != null
        && !r2.isOwnTenantPublicUrl(data.logo_url, { tenantId: req.auth.tenantId, purpose: 'logo', scope: 'workspace' })) {
      return res.status(400).json({ error: 'invalid_body', details: { logo_url: 'must be an uploaded image URL' } });
    }

    // The JSONB-backed prefs (timezone / working_days) merge into `settings`; name + logo_url
    // are columns. De-dupe + sort working_days so storage is canonical.
    const settingsPatch = {};
    if (data.timezone !== undefined) settingsPatch.timezone = data.timezone;
    if (data.working_days !== undefined) {
      settingsPatch.working_days = [...new Set(data.working_days)].sort((a, b) => a - b);
    }
    if (data.recording_disclosure_required !== undefined) {
      settingsPatch.recording_disclosure_required = data.recording_disclosure_required;
    }
    if (data.recording_disclosure_preamble !== undefined) {
      const preamble = data.recording_disclosure_preamble;
      settingsPatch.recording_disclosure_preamble =
        typeof preamble === 'string' && preamble.trim() ? preamble.trim() : null;
    }
    if (data.recording_disclosure_auto_attest !== undefined) {
      settingsPatch.recording_disclosure_auto_attest = data.recording_disclosure_auto_attest;
    }
    if (data.office_sim_filtering_enabled !== undefined) {
      settingsPatch.office_sim_filtering_enabled = data.office_sim_filtering_enabled;
    }
    if (data.hr_hidden_for_owner !== undefined) {
      settingsPatch.hr_hidden_for_owner = data.hr_hidden_for_owner;
    }
    if (data.grievance_officer_name !== undefined) {
      settingsPatch.grievance_officer_name = data.grievance_officer_name;
    }
    if (data.grievance_officer_email !== undefined) {
      settingsPatch.grievance_officer_email = data.grievance_officer_email.toLowerCase();
    }
    // Day 8 — payslip-template merge. The `settings || jsonb` top-level merge REPLACES the whole
    // payslip_template key, so build the canonical sub-object from the prior value + the patch (a
    // null field clears that field, null whole-object clears the template). Read the prior value
    // first so a partial PATCH (e.g. only address) does not wipe the other fields.
    if (data.payslip_template !== undefined) {
      if (data.payslip_template === null) {
        settingsPatch.payslip_template = {};
      } else {
        const prior = (
          await req.db.query('SELECT settings FROM anvatrix.tenants WHERE id = $1', [req.auth.tenantId])
        ).rows[0];
        const cur = (prior && prior.settings && prior.settings.payslip_template) || {};
        const merged = { ...cur };
        for (const k of ['company_name', 'address', 'contact']) {
          if (data.payslip_template[k] !== undefined) {
            const v = data.payslip_template[k];
            if (typeof v === 'string' && v.trim()) merged[k] = v.trim();
            else delete merged[k]; // null/empty clears the field
          }
        }
        settingsPatch.payslip_template = merged;
      }
    }

    const sets = [];
    const params = [req.auth.tenantId];
    if (data.name !== undefined) { params.push(data.name); sets.push(`name = $${params.length}`); }
    if (data.logo_url !== undefined) { params.push(data.logo_url); sets.push(`logo_url = $${params.length}`); }
    if (Object.keys(settingsPatch).length > 0) {
      params.push(JSON.stringify(settingsPatch));
      sets.push(`settings = settings || $${params.length}::jsonb`);
    }

    try {
      await req.db.query(
        `UPDATE anvatrix.tenants SET ${sets.join(', ')} WHERE id = $1`,
        params
      );
      const { rows } = await req.db.query(
        `SELECT name, industry, plan, logo_url, settings FROM anvatrix.tenants WHERE id = $1`,
        [req.auth.tenantId]
      );
      // Mirror the GET guard — a vanished tenant (0-row UPDATE + empty re-SELECT) is a
      // clean 404, not a shapeTenant(undefined) TypeError → 500.
      if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
      return res.json({ tenant: shapeTenant(rows[0]) });
    } catch (e) {
      return next(e);
    }
  });

// ════════════════════════════════════════════════════════════════════════════════
// HR Policy — tenant-level HRMS toggles  (Phase-4 Day 2, Epic A; Risks R1/R8/R13)
// ════════════════════════════════════════════════════════════════════════════════
// ONE admin screen owning the *genuinely tenant-level* policy keys, persisted in
// `tenants.settings` (JSONB). It is a NAVIGATOR — NOT a writer — for engine rules that live
// per-shift (late-fine ladder) or per-group (off-day multiplier / daily-wage basis / statutory);
// those are deliberately NOT here (R1: a tenant-level write of them would be a silent money no-op).
//
// BACK-COMPAT (R8/R13): every key DEFAULTS to today's behaviour. A tenant that never opens this
// screen has these keys UNSET, and the resolved values below reproduce the pre-Phase-4 baseline
// exactly (`corrections_enabled=true`, OT/comp-off off, auto-approve unset/off, photo-punch on,
// daily-wage default = calendar_days). PATCH merges ONLY the changed keys via `settings || $n::jsonb`
// — it never overwrites the whole settings blob (which holds timezone/working_days/payslip/etc.).

const DAILY_WAGE_BASES = ['calendar_days', 'working_days', 'fixed_26']; // mirrors payrollGroups.js

// Resolve the HR-policy block from the raw `tenants.settings`, applying baseline defaults so a
// fresh tenant reads exactly today's behaviour. `correction_auto_approve_max_min` ships UNSET
// (null) — auto-approve stays OFF until an admin opts in (locked decision).
function shapeHrPolicy(s) {
  const obj = (s && typeof s === 'object') ? s : {};
  // JSON null / undefined / non-numeric ⇒ null (NOT 0 — Number(null) is 0, which would silently
  // turn a "cleared" auto-approve/threshold/cap key back into a real 0). Only an actual number reads through.
  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const boolWithDefault = (v, dflt) => (typeof v === 'boolean' ? v : dflt);
  return {
    // Corrections (A1/A2/A6) — caps already consumed by attendance.js correctionSettings().
    corrections_enabled: boolWithDefault(obj.corrections_enabled, true), // baseline: ON
    correction_max_per_month: num(obj.correction_max_per_month) ?? 5,   // matches attendance.js default
    correction_window_days: num(obj.correction_window_days) ?? 7,        // matches attendance.js default
    correction_auto_approve_max_min: num(obj.correction_auto_approve_max_min), // null = off (consumed Day 5)
    // Overtime (A3/A4/A6) — persisted now, consumed by the Day-9 MONEY build.
    overtime_enabled: boolWithDefault(obj.overtime_enabled, false),     // baseline: off
    overtime_threshold_min: num(obj.overtime_threshold_min),            // null = use engine default
    overtime_pre_approval: boolWithDefault(obj.overtime_pre_approval, false),
    overtime_monthly_cap_hours: num(obj.overtime_monthly_cap_hours),    // null = no cap
    // Comp-off toggle (A7) — mechanism is Day 9; this only persists the switch.
    compoff_enabled: boolWithDefault(obj.compoff_enabled, false),       // baseline: off
    // §2.6 Petpooja-confirmed tenant-wide keys (genuinely tenant-level).
    photo_punch_enabled: boolWithDefault(obj.photo_punch_enabled, true), // baseline: on
    daily_wage_basis_default: typeof obj.daily_wage_basis_default === 'string'
      && DAILY_WAGE_BASES.includes(obj.daily_wage_basis_default)
      ? obj.daily_wage_basis_default : 'calendar_days', // tenant DEFAULT only (groups still own the live value)
  };
}

// Range/value validation lives in the schema (cap ≥1, window ≥1, threshold ≥0, OT cap ≥0). All keys
// optional → a no-op PATCH ({}) is rejected as empty_update; only present keys are merged.
const hrPolicySchema = z
  .object({
    corrections_enabled: z.boolean(),
    correction_max_per_month: z.number().int().min(1).max(100),  // cap ≥1 (R13: cap=0 bricks self-correction)
    correction_window_days: z.number().int().min(1).max(365),    // window ≥1 (R13)
    // auto-approve threshold (minutes). null clears it (→ auto-approve off). ≥1 when set.
    correction_auto_approve_max_min: z.number().int().min(1).max(480).nullable(),
    overtime_enabled: z.boolean(),
    // OT threshold (minutes worked beyond shift before OT accrues). ≥0. null = engine default.
    overtime_threshold_min: z.number().int().min(0).max(600).nullable(),
    overtime_pre_approval: z.boolean(),
    // OT monthly cap (hours). ≥0. null = no cap.
    overtime_monthly_cap_hours: z.number().int().min(0).max(400).nullable(),
    compoff_enabled: z.boolean(),
    photo_punch_enabled: z.boolean(),
    daily_wage_basis_default: z.enum(DAILY_WAGE_BASES),
  })
  .partial()
  .strict();

// The set of keys we own, mapped from the public API name → the stored `tenants.settings` key.
// (`daily_wage_basis_default` is exposed under that name to make it unmistakable in the UI that it
//  is a tenant DEFAULT, not the per-group live value the engine reads.)
const HR_POLICY_KEYS = [
  'corrections_enabled', 'correction_max_per_month', 'correction_window_days',
  'correction_auto_approve_max_min', 'overtime_enabled', 'overtime_threshold_min',
  'overtime_pre_approval', 'overtime_monthly_cap_hours', 'compoff_enabled',
  'photo_punch_enabled', 'daily_wage_basis_default',
];

// ════════════════════════════════════════════════════════════════════════════════
// Lead routing rules — "leads from <source> go to these people"  (20-Dec-2026)
// ════════════════════════════════════════════════════════════════════════════════
// Stored as tenants.settings.lead_source_routing = { "<source>": ["<userId>", …] } (JSON, no
// migration). services/leadRouter consults it FIRST for every new inbound lead; a source with no
// rule keeps the normal auto-assignment. Admin tier (the same tier that distributes leads).

async function shapeLeadRouting(db, tenantId, settings) {
  const stored = (settings && typeof settings.lead_source_routing === 'object'
    && settings.lead_source_routing) || {};
  const wanted = [...new Set(Object.values(stored).flat().filter((v) => typeof v === 'string'))];
  const people = new Map();
  if (wanted.length) {
    const { rows } = await db.query(
      `SELECT id, name, (is_active AND is_crm_user) AS usable
         FROM anvatrix.users
        WHERE tenant_id = $1 AND id::text = ANY($2::text[])`,
      [tenantId, wanted]
    );
    for (const r of rows) people.set(r.id, r);
  }
  const rules = {};
  for (const { key } of ROUTABLE_SOURCES) {
    const ids = Array.isArray(stored[key]) ? stored[key] : [];
    // A person who was deleted outright drops out; one who was deactivated (or lost CRM access)
    // stays listed as not usable so the owner can see why the rule stopped applying to them.
    rules[key] = ids.filter((id) => people.has(id)).map((id) => ({
      id, name: people.get(id).name, usable: people.get(id).usable === true,
    }));
  }
  return { sources: ROUTABLE_SOURCES, rules };
}

// ── GET /v1/settings/lead-routing ──────────────────────────────────────────────
router.get('/lead-routing', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    try {
      const { rows } = await req.db.query(
        `SELECT settings FROM anvatrix.tenants WHERE id = $1`, [req.auth.tenantId]
      );
      if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
      return res.json({ lead_routing: await shapeLeadRouting(req.db, req.auth.tenantId, rows[0].settings) });
    } catch (e) {
      return next(e);
    }
  });

const leadRoutingSchema = z.object({
  // The WHOLE rule set: a source that is absent or has an empty list has no rule.
  rules: z.record(z.array(z.string().uuid()).max(20)),
}).strict();

// ── PUT /v1/settings/lead-routing ──────────────────────────────────────────────
router.put('/lead-routing', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = leadRoutingSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const allowed = new Set(ROUTABLE_SOURCES.map((s) => s.key));
    const next_ = {};
    for (const [key, ids] of Object.entries(parsed.data.rules)) {
      if (!allowed.has(key)) {
        return res.status(400).json({ error: 'invalid_body', details: { rules: `unknown source: ${key}` } });
      }
      const unique = [...new Set(ids)];
      if (unique.length) next_[key] = unique;
    }
    try {
      // Every person named must be an ACTIVE CRM user of this workspace — the same rule a bulk
      // assignment applies, so a rule can never send leads somewhere nobody can see them.
      const everyone = [...new Set(Object.values(next_).flat())];
      if (everyone.length) {
        const { rows: ok } = await req.db.query(
          `SELECT id FROM anvatrix.users
            WHERE tenant_id = $1 AND id = ANY($2::uuid[]) AND is_active = TRUE AND is_crm_user = TRUE`,
          [req.auth.tenantId, everyone]
        );
        if (ok.length !== everyone.length) {
          return res.status(400).json({ error: 'invalid_assignee', detail: 'every person must be an active CRM user' });
        }
      }
      const { rows } = await req.db.query(
        `UPDATE anvatrix.tenants
            SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{lead_source_routing}', $2::jsonb, true)
          WHERE id = $1
          RETURNING settings`,
        [req.auth.tenantId, JSON.stringify(next_)]
      );
      if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
      return res.json({ lead_routing: await shapeLeadRouting(req.db, req.auth.tenantId, rows[0].settings) });
    } catch (e) {
      return next(e);
    }
  });

// ── GET /v1/settings/hr-policy ─────────────────────────────────────────────────
// Read is open to any signed-in member: the employee punch/correction screen reads
// `corrections_enabled` (and photo_punch_enabled) to decide whether to show its CTA.
router.get('/hr-policy', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT settings FROM anvatrix.tenants WHERE id = $1`,
      [req.auth.tenantId]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ hr_policy: shapeHrPolicy(rows[0].settings) });
  } catch (e) {
    return next(e);
  }
});

// ── PATCH /v1/settings/hr-policy ───────────────────────────────────────────────
// Admin-tier only. Merges ONLY the changed keys (never the whole blob). A null on a nullable key
// clears it (auto-approve / OT threshold / OT cap → off / engine default). Returns the resolved
// block so the UI shows the new effective values.
router.patch('/hr-policy', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const parsed = hrPolicySchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const data = parsed.data;
    if (Object.keys(data).length === 0) return res.status(400).json({ error: 'empty_update' });

    // Build the JSON patch from ONLY the present keys. A `null` is written through (clears the key)
    // for the nullable ones; the `settings || $n::jsonb` merge then sets that key to JSON null,
    // which shapeHrPolicy() reads back as null (= off / engine default). Booleans/numbers persist
    // as-is. The rest of `tenants.settings` is untouched.
    const settingsPatch = {};
    for (const k of HR_POLICY_KEYS) {
      if (data[k] !== undefined) settingsPatch[k] = data[k];
    }

    try {
      await req.db.query(
        `UPDATE anvatrix.tenants SET settings = settings || $2::jsonb WHERE id = $1`,
        [req.auth.tenantId, JSON.stringify(settingsPatch)]
      );
      const { rows } = await req.db.query(
        `SELECT settings FROM anvatrix.tenants WHERE id = $1`,
        [req.auth.tenantId]
      );
      if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
      return res.json({ hr_policy: shapeHrPolicy(rows[0].settings) });
    } catch (e) {
      return next(e);
    }
  });

// ── Per-user notification preferences (apptask Day-28 T3/T4) ──────────────────────
// Self-service (any signed-in member, no role gate). `muted_push_events` = the
// event_types whose PUSH the user turned off; quiet hours suppress push in a window
// (evaluated in the tenant tz by the sweepers). In-app notifications are unaffected.
const NOTIF_TIME_RE = /^([01]\d|2[0-3]):[0-5]\d$/;

function shapeNotif(row) {
  return {
    muted_push_events: (row && row.muted_push_events) || [],
    quiet_hours_enabled: (row && row.quiet_hours_enabled) || false,
    quiet_start: (row && row.quiet_start) || null,
    quiet_end: (row && row.quiet_end) || null,
  };
}

async function fetchNotif(db, userId) {
  const { rows } = await db.query(
    `SELECT muted_push_events, quiet_hours_enabled,
        to_char(quiet_start, 'HH24:MI') AS quiet_start,
        to_char(quiet_end,   'HH24:MI') AS quiet_end
       FROM anvatrix.notification_preferences WHERE user_id = $1`,
    [userId]
  );
  return rows[0] || null;
}

router.get('/notifications', authRequired, tenantContext, async (req, res, next) => {
  try {
    return res.json({ notifications: shapeNotif(await fetchNotif(req.db, req.auth.userId)) });
  } catch (e) {
    return next(e);
  }
});

const notifSchema = z
  .object({
    muted_push_events: z.array(z.string().trim().min(1).max(60)).max(40),
    quiet_hours_enabled: z.boolean(),
    quiet_start: z.string().regex(NOTIF_TIME_RE).nullable().optional(),
    quiet_end: z.string().regex(NOTIF_TIME_RE).nullable().optional(),
  })
  .strict()
  .refine((d) => !d.quiet_hours_enabled || (d.quiet_start && d.quiet_end), {
    message: 'quiet hours need a start and end time',
    path: ['quiet_start'],
  });

router.put('/notifications', authRequired, tenantContext, async (req, res, next) => {
  const parsed = notifSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const d = parsed.data;
  const muted = [...new Set(d.muted_push_events)];
  // Canonical: clear the window when quiet hours are off.
  const qStart = d.quiet_hours_enabled ? (d.quiet_start ?? null) : null;
  const qEnd = d.quiet_hours_enabled ? (d.quiet_end ?? null) : null;
  try {
    await req.db.query(
      `INSERT INTO anvatrix.notification_preferences
         (tenant_id, user_id, muted_push_events, quiet_hours_enabled, quiet_start, quiet_end, updated_at)
       VALUES ($1, $2, $3, $4, $5, $6, now())
       ON CONFLICT (user_id) DO UPDATE SET
         muted_push_events   = EXCLUDED.muted_push_events,
         quiet_hours_enabled = EXCLUDED.quiet_hours_enabled,
         quiet_start         = EXCLUDED.quiet_start,
         quiet_end           = EXCLUDED.quiet_end,
         updated_at          = now()`,
      [req.auth.tenantId, req.auth.userId, muted, d.quiet_hours_enabled, qStart, qEnd]
    );
    return res.json({ notifications: shapeNotif(await fetchNotif(req.db, req.auth.userId)) });
  } catch (e) {
    return next(e);
  }
});

// ── WhatsApp Cloud API connection (§7.6) ──────────────────────────────────────
// A tenant connects their OWN WhatsApp Business number via Meta's Cloud API directly
// (Phone number ID + WABA ID + a System User access token) — no BSP in the middle.
// Stored in tenant_comms_config: the token AES-256-GCM-encrypted at rest, the two IDs in
// clear (not secret). The send path (bspClient 'cloud_api') reads this via getTenantCommsConfig
// (adminPool + a short TTL cache), so every write here invalidates that cache. We use adminPool
// with an explicit tenant_id filter — the SAME way every other tenant_comms_config access works
// (bspClient.setActiveBsp, getTenantCommsConfig, seedCommsConfig) — never the RLS pool. Admin-tier
// only; the GET never returns the raw token (only whether one is set + the non-secret IDs).
const WA_ID_RE = /^\d{5,25}$/;
// Meta lets the verify token be any caller-chosen string. Keep it URL-safe in practice by
// accepting visible non-space ASCII; this allows common strong tokens such as ***REDACTED***.
const WA_SECRET_RE = /^[!-~]{8,256}$/;

async function cloudSettingsReady() {
  if (!(await tableReady(adminPool))) return false;
  const { rows } = await adminPool.query(
    `SELECT COUNT(*)::int AS n
       FROM information_schema.columns
      WHERE table_schema = 'anvatrix'
        AND table_name = 'tenant_comms_config'
        AND column_name = ANY($1::text[])`,
    [[
      'wa_cloud_phone_number_id',
      'wa_cloud_waba_id',
      'wa_cloud_access_token_enc',
      'wa_cloud_webhook_verify_token_enc',
      'wa_cloud_app_secret_enc',
    ]],
  );
  return rows[0].n === 5;
}

async function cloudPinColumnReady() {
  if (!(await tableReady(adminPool))) return false;
  const { rows } = await adminPool.query(
    `SELECT EXISTS (
       SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'anvatrix'
          AND table_name = 'tenant_comms_config'
          AND column_name = 'wa_cloud_pin_enc'
     ) AS ready`,
  );
  return rows[0].ready === true;
}

const WA_CONNECT_MODE_COLUMNS = Object.freeze([
  'wa_cloud_connect_mode',
  'wa_cloud_registration_state',
  'wa_cloud_webhook_state',
]);

// Owner ask 22-Aug-2026 (own-Cloud-API connect + PIN-tolerant Embedded Signup). Probed per
// request like the other column guards so every route degrades cleanly pre-migration.
async function cloudConnectModeReady() {
  if (!(await tableReady(adminPool))) return false;
  const { rows } = await adminPool.query(
    `SELECT COUNT(*)::int AS n
       FROM information_schema.columns
      WHERE table_schema = 'anvatrix'
        AND table_name = 'tenant_comms_config'
        AND column_name = ANY($1::text[])`,
    [WA_CONNECT_MODE_COLUMNS],
  );
  return rows[0].n === WA_CONNECT_MODE_COLUMNS.length;
}

// Meta's OAuth errors can ECHO the offending token ("Malformed access token EAA…"). Every
// detail string that reaches a response body or a log line passes through here with the
// secrets in play, so a credential can never leak through an error path.
function redactSecrets(text, secrets = []) {
  let out = String(text || '');
  for (const secret of secrets) {
    if (typeof secret === 'string' && secret.length >= 8) out = out.split(secret).join('[redacted]');
  }
  return out;
}

function cloudApiFailureDetail(err, secrets = []) {
  if (err instanceof metaGraph.GraphError) {
    const parts = [redactSecrets(err.message, secrets)];
    if (err.code != null) parts.push(`code ${err.code}`);
    return parts.join(' · ').slice(0, 300);
  }
  return 'Meta did not respond.';
}

function tenantWebhookUrl(tenantId) {
  return `${config.apiBaseUrl}/v1/webhooks/whatsapp/cloud/${tenantId}`;
}

// Live Cloud API facts for a (phone, WABA, token) triple — shared by POST /verify (pre-save)
// and GET /health (post-connect). Never persists anything. The phone read is the hard
// requirement (a token that cannot read the number cannot send from it); the WABA-level
// reads are best-effort so a narrowly-scoped token still verifies.
async function inspectCloudApi({ phoneNumberId, wabaId, accessToken, expectedCallbackUrl }) {
  const phone = await metaGraph.fetchWhatsAppPhoneNumber(phoneNumberId, accessToken);
  const [app, subscribedApps, wabaPhoneIds] = await Promise.all([
    metaGraph.fetchWhatsAppTokenApp(accessToken).catch(() => null),
    metaGraph.fetchWhatsAppSubscribedApps(wabaId, accessToken).catch(() => null),
    metaGraph.fetchWhatsAppWabaPhoneNumberIds(wabaId, accessToken).catch(() => null),
  ]);
  const appSubscription = app && Array.isArray(subscribedApps)
    ? subscribedApps.find((row) => row.appId === app.id) || null
    : null;
  return {
    phone: {
      phone_number_id: phone.id,
      display_phone_number: phone.displayPhoneNumber,
      verified_name: phone.verifiedName,
      quality_rating: phone.qualityRating,
      status: phone.status,
      code_verification_status: phone.codeVerificationStatus,
      name_status: phone.nameStatus,
      platform_type: phone.platformType,
    },
    app: app ? { id: app.id, name: app.name } : null,
    // null = Meta did not answer the WABA phone list (token lacks WABA read) — not a mismatch.
    waba_phone_match: Array.isArray(wabaPhoneIds) ? wabaPhoneIds.includes(String(phoneNumberId)) : null,
    webhook: {
      app_subscribed: !!appSubscription,
      override_callback_uri: appSubscription ? appSubscription.overrideCallbackUri : null,
      points_to_crm: !!(appSubscription && expectedCallbackUrl
        && appSubscription.overrideCallbackUri === expectedCallbackUrl),
      subscribed_app_count: Array.isArray(subscribedApps) ? subscribedApps.length : null,
    },
  };
}

function shapeWhatsapp(row, tenantId = null) {
  const connected = !!(row && row.wa_active_bsp === 'cloud_api'
    && row.wa_cloud_access_token_enc && row.wa_cloud_phone_number_id);
  const webhookConfigured = !!(row && row.wa_cloud_webhook_verify_token_enc && row.wa_cloud_app_secret_enc);
  const webhookPath = tenantId ? `/v1/webhooks/whatsapp/cloud/${tenantId}` : null;
  return {
    connected,
    webhook_configured: webhookConfigured,
    provider: (row && row.wa_active_bsp) || null,
    phone_number_id: (row && row.wa_cloud_phone_number_id) || null,
    waba_id: (row && row.wa_cloud_waba_id) || null,
    access_token_set: !!(row && row.wa_cloud_access_token_enc), // never the token itself
    webhook_verify_token_set: !!(row && row.wa_cloud_webhook_verify_token_enc),
    app_secret_set: !!(row && row.wa_cloud_app_secret_enc),
    webhook_path: webhookPath,
    webhook_url: webhookPath ? `${config.apiBaseUrl}${webhookPath}` : null,
    embedded_signup_configured: !!(
      config.meta
      && config.meta.appId
      && config.meta.appSecret
      && config.meta.whatsappEmbeddedSignupConfigId
    ),
    embedded_signup_app_id: config.meta && config.meta.appId ? config.meta.appId : null,
    embedded_signup_config_id:
      config.meta && config.meta.whatsappEmbeddedSignupConfigId
        ? config.meta.whatsappEmbeddedSignupConfigId
        : null,
    graph_api_version: (config.bsp && config.bsp.graphApiVersion) || 'v26.0',
    // Owner ask 22-Aug-2026 — which path connected this number, and the two post-connect
    // states the UI must be able to finish: an existing number's two-step PIN, and a webhook
    // the CRM could not set automatically.
    connect_mode: (row && row.wa_cloud_connect_mode) || (connected ? 'embedded_signup' : null),
    registration_state: (row && row.wa_cloud_registration_state) || null,
    pin_required: !!(row && row.wa_cloud_registration_state === 'pin_required'),
    webhook_state: (row && row.wa_cloud_webhook_state) || null,
    own_cloud_api_supported: true,
  };
}

async function fetchWaRow(tenantId) {
  // SELECT * so the connect-mode columns read as undefined (not an error) pre-migration.
  const { rows } = await adminPool.query(
    'SELECT * FROM anvatrix.tenant_comms_config WHERE tenant_id = $1',
    [tenantId],
  );
  return rows[0] || null;
}

router.get('/whatsapp', authRequired, ipGate, requireRole('super_admin', 'admin'), async (req, res, next) => {
  try {
    if (!(await cloudSettingsReady())) {
      return res.json({ whatsapp: shapeWhatsapp(null, req.auth.tenantId), not_migrated: true });
    }
    return res.json({ whatsapp: shapeWhatsapp(await fetchWaRow(req.auth.tenantId), req.auth.tenantId) });
  } catch (e) {
    return next(e);
  }
});

const waConnectSchema = z
  .object({
    phone_number_id: z.string().trim().regex(WA_ID_RE),
    waba_id: z.string().trim().regex(WA_ID_RE),
    access_token: z.string().trim().min(20).max(1000),
    webhook_verify_token: z.string().trim().regex(WA_SECRET_RE),
    app_secret: z.string().trim().min(16).max(256),
    // Default true: use the client's own token to subscribe their app to the WABA and set the
    // per-tenant webhook override, so the admin never edits their Meta dashboard by hand.
    auto_webhook: z.boolean().optional().default(true),
  })
  .strict();

const waVerifySchema = z
  .object({
    phone_number_id: z.string().trim().regex(WA_ID_RE),
    waba_id: z.string().trim().regex(WA_ID_RE),
    access_token: z.string().trim().min(20).max(1000),
  })
  .strict();

const waRegisterSchema = z.object({ pin: z.string().trim().regex(/^\d{6}$/) }).strict();

const waEmbeddedCompleteSchema = z
  .object({
    code: z.string().trim().min(20).max(5000),
    phone_number_id: z.string().trim().regex(WA_ID_RE),
    waba_id: z.string().trim().regex(WA_ID_RE),
    business_id: z.string().trim().regex(WA_ID_RE).optional().nullable(),
    redirect_uri: z.string().trim().url().max(500).optional().nullable(),
    // An existing number's two-step PIN, when the admin already knows it.
    two_step_pin: z.string().trim().regex(/^\d{6}$/).optional().nullable(),
  })
  .strict();

const EMBEDDED_SIGNUP_STAGE_DETAIL = Object.freeze({
  code_exchange: 'Meta did not return a usable business access token. Restart WhatsApp setup.',
  waba_subscription: 'Meta could not subscribe this business account to message events. Retry setup.',
  webhook_override: 'Meta could not verify the CRM webhook callback. Retry setup.',
  phone_registration: 'Meta could not register the selected phone number. Check the number in Meta and retry.',
  credential_save: 'Meta setup finished, but the CRM could not save the connection. Retry to reconcile it.',
});

function embeddedSignupFailureResponse(req, res, stage, err) {
  const upstreamTimeout = err instanceof metaGraph.GraphError && err.status === 504;
  const status = upstreamTimeout ? 504 : stage === 'credential_save' ? 500 : 502;
  const log = req.log || logger;
  const fields = {
    stage,
    upstreamStatus: err instanceof metaGraph.GraphError ? err.status : null,
    metaCode: err instanceof metaGraph.GraphError ? err.code : null,
    metaType: err instanceof metaGraph.GraphError ? err.fbType : null,
  };
  if (status >= 500) log.error(fields, '[wa-embedded-signup] setup stage failed');
  else log.warn(fields, '[wa-embedded-signup] setup stage rejected');
  return res.status(status).json({
    error: 'embedded_signup_setup_failed',
    stage,
    detail: EMBEDDED_SIGNUP_STAGE_DETAIL[stage] || 'Meta could not complete WhatsApp setup.',
    ...(req.id !== undefined && req.id !== null ? { error_id: String(req.id) } : {}),
  });
}

// POST /v1/settings/whatsapp/verify — dry-run an own-Cloud-API connection BEFORE anything is
// saved (owner ask 22-Aug-2026): proves the token can read the phone number, shows the admin
// the verified name/number Meta knows, confirms the number belongs to the WABA, and reports
// whether the token's app is already subscribed to the WABA and where its webhooks point.
// Nothing is persisted; the token travels only in this request.
router.post('/whatsapp/verify', authRequired, ipGate, requireRole('super_admin', 'admin'), async (req, res, next) => {
  const parsed = waVerifySchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const { phone_number_id, waba_id, access_token } = parsed.data;
  try {
    const report = await inspectCloudApi({
      phoneNumberId: phone_number_id,
      wabaId: waba_id,
      accessToken: access_token,
      expectedCallbackUrl: tenantWebhookUrl(req.auth.tenantId),
    });
    return res.json({ verified: true, ...report });
  } catch (e) {
    if (e instanceof metaGraph.GraphError) {
      return res.status(e.status === 504 ? 504 : 400).json({
        error: 'cloud_api_verify_failed',
        detail: cloudApiFailureDetail(e, [access_token]),
        meta_code: e.code,
      });
    }
    return next(e);
  }
});

// PUT /v1/settings/whatsapp — connect (or update) the tenant's OWN Cloud API number: the client
// already runs WhatsApp Cloud API on their own Meta app (owner ask 22-Aug-2026). Upserts the
// config row + flips the active provider to 'cloud_api'. Token / app secret / verify token are
// encrypted; the two IDs are stored in clear. With auto_webhook (default) the CRM then uses the
// client's token to subscribe THEIR app to the WABA and set a per-tenant webhook override, so
// the admin never edits their Meta dashboard; if Meta refuses, the row is kept with
// webhook_state='manual' and the UI shows the callback URL + verify token to paste instead.
router.put('/whatsapp', authRequired, ipGate, requireRole('super_admin', 'admin'), async (req, res, next) => {
  const parsed = waConnectSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  const {
    phone_number_id, waba_id, access_token, webhook_verify_token, app_secret, auto_webhook,
  } = parsed.data;
  try {
    if (!(await cloudSettingsReady())) return res.status(503).json({ error: 'not_migrated' });
    const modeReady = await cloudConnectModeReady();
    const extraCols = modeReady
      ? ', wa_cloud_connect_mode, wa_cloud_registration_state, wa_cloud_webhook_state'
      : '';
    const extraVals = modeReady ? ", 'own_cloud_api', 'registered', NULL" : '';
    const extraUpdates = modeReady
      ? `, wa_cloud_connect_mode = 'own_cloud_api', wa_cloud_registration_state = 'registered',
         wa_cloud_webhook_state = NULL`
      : '';
    await adminPool.query(
      `INSERT INTO anvatrix.tenant_comms_config
         (tenant_id, wa_cloud_phone_number_id, wa_cloud_waba_id, wa_cloud_access_token_enc,
          wa_cloud_webhook_verify_token_enc, wa_cloud_app_secret_enc, wa_active_bsp, updated_at${extraCols})
       VALUES ($1, $2, $3, $4, $5, $6, 'cloud_api', now()${extraVals})
       ON CONFLICT (tenant_id) DO UPDATE SET
         wa_cloud_phone_number_id          = EXCLUDED.wa_cloud_phone_number_id,
         wa_cloud_waba_id                  = EXCLUDED.wa_cloud_waba_id,
         wa_cloud_access_token_enc         = EXCLUDED.wa_cloud_access_token_enc,
         wa_cloud_webhook_verify_token_enc = EXCLUDED.wa_cloud_webhook_verify_token_enc,
         wa_cloud_app_secret_enc           = EXCLUDED.wa_cloud_app_secret_enc,
         wa_active_bsp                     = 'cloud_api',
         updated_at                        = now()${extraUpdates}`,
      [req.auth.tenantId, phone_number_id, waba_id, encrypt(access_token), encrypt(webhook_verify_token), encrypt(app_secret)],
    );
    invalidateTenantCommsConfig(req.auth.tenantId); // the send path's TTL cache must read the new creds

    // Webhook auto-setup rides AFTER the save on purpose: Meta verifies the override callback by
    // calling our GET with the verify token, which the webhook route reads from the row just saved.
    const webhookSetup = {
      attempted: auto_webhook !== false, subscribed: false, overridden: false, error: null,
    };
    if (auto_webhook !== false) {
      try {
        webhookSetup.subscribed = await metaGraph.subscribeWhatsAppBusinessAccount(waba_id, access_token);
        webhookSetup.overridden = await metaGraph.overrideWhatsAppWebhook({
          wabaId: waba_id,
          accessToken: access_token,
          callbackUrl: tenantWebhookUrl(req.auth.tenantId),
          verifyToken: webhook_verify_token,
        });
      } catch (e) {
        if (!(e instanceof metaGraph.GraphError)) throw e;
        const secrets = [access_token, app_secret, webhook_verify_token];
        webhookSetup.error = cloudApiFailureDetail(e, secrets);
        (req.log || logger).warn(
          { err: redactSecrets(e.message, secrets), metaCode: e.code },
          '[wa-connect] own-Cloud-API webhook auto-setup failed; manual webhook required',
        );
      }
      if (modeReady) {
        await adminPool.query(
          `UPDATE anvatrix.tenant_comms_config
              SET wa_cloud_webhook_state = $2, updated_at = now()
            WHERE tenant_id = $1`,
          [req.auth.tenantId, webhookSetup.overridden ? 'overridden' : 'manual'],
        );
      }
    }
    return res.json({
      whatsapp: shapeWhatsapp(await fetchWaRow(req.auth.tenantId), req.auth.tenantId),
      webhook_setup: webhookSetup,
    });
  } catch (e) {
    return next(e);
  }
});

// POST /v1/settings/whatsapp/embedded-signup/complete - finalize Meta Embedded Signup.
// The browser returns an exchangeable code + WABA/phone IDs. The server exchanges the code for
// the customer's business token, stores it encrypted, subscribes this app to the customer's WABA,
// applies a tenant-specific webhook override, and registers the phone for Cloud API sending.
router.post('/whatsapp/embedded-signup/complete', authRequired, ipGate, requireRole('super_admin', 'admin'), async (req, res, next) => {
  const parsed = waEmbeddedCompleteSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  const meta = config.meta || {};
  if (!meta.appId || !meta.appSecret || !meta.whatsappEmbeddedSignupConfigId) {
    return res.status(503).json({ error: 'embedded_signup_not_configured' });
  }

  const { code, phone_number_id, waba_id, redirect_uri } = parsed.data;
  const verifyToken = crypto.randomBytes(24).toString('base64url');
  const pin = parsed.data.two_step_pin || String(crypto.randomInt(0, 1000000)).padStart(6, '0');
  const webhookPath = `/v1/webhooks/whatsapp/cloud/${req.auth.tenantId}`;
  const webhookUrl = `${config.apiBaseUrl}${webhookPath}`;
  let stage = 'code_exchange';

  try {
    if (!(await cloudSettingsReady())) return res.status(503).json({ error: 'not_migrated' });

    stage = 'code_exchange';
    const token = await metaGraph.exchangeEmbeddedSignupCode(code, redirect_uri || null);
    const pinReady = await cloudPinColumnReady();

    // Do not write any readiness-looking credentials before Meta confirms every
    // external step. The callback challenge uses a short-lived in-memory
    // verifier without a temporary DB row (routes/webhooks.js).
    stage = 'waba_subscription';
    const subscribed = await metaGraph.subscribeWhatsAppBusinessAccount(waba_id, token.accessToken);
    stage = 'webhook_override';
    registerPendingEmbeddedSignupVerifier(req.auth.tenantId, verifyToken);
    let webhookOverridden;
    try {
      webhookOverridden = await metaGraph.overrideWhatsAppWebhook({
        wabaId: waba_id,
        accessToken: token.accessToken,
        callbackUrl: webhookUrl,
        verifyToken,
      });
    } finally {
      clearPendingEmbeddedSignupVerifier(req.auth.tenantId, verifyToken);
    }
    stage = 'phone_registration';
    // Owner ask 22-Aug-2026: a number that already lives on Cloud API (the client's existing
    // setup, or another provider) keeps its own two-step PIN, so registering with a fresh
    // random PIN is rejected. Skip registration when Meta already reports the number
    // CONNECTED; otherwise try the supplied/generated PIN and, on rejection, finish the
    // connection anyway in registration_state='pin_required' — the admin enters the number's
    // existing PIN via POST /whatsapp/register instead of losing the whole setup.
    let registered = false;
    let registrationError = null;
    const phoneStatus = await metaGraph.fetchWhatsAppPhoneNumber(phone_number_id, token.accessToken)
      .then((phone) => phone.status)
      .catch(() => null);
    if (String(phoneStatus || '').toUpperCase() === 'CONNECTED') {
      registered = true;
    } else {
      try {
        registered = await metaGraph.registerWhatsAppPhone({
          phoneNumberId: phone_number_id,
          accessToken: token.accessToken,
          pin,
        });
      } catch (e) {
        if (!(e instanceof metaGraph.GraphError)) throw e;
        registrationError = cloudApiFailureDetail(e, [token.accessToken, pin]);
        (req.log || logger).warn(
          { err: redactSecrets(e.message, [token.accessToken, pin]), metaCode: e.code },
          '[wa-embedded-signup] phone registration deferred — existing two-step PIN required',
        );
      }
    }

    const cols = [
      'tenant_id',
      'wa_cloud_phone_number_id',
      'wa_cloud_waba_id',
      'wa_cloud_access_token_enc',
      'wa_cloud_webhook_verify_token_enc',
      'wa_cloud_app_secret_enc',
      'wa_active_bsp',
      'updated_at',
    ];
    const values = [
      req.auth.tenantId,
      phone_number_id,
      waba_id,
      encrypt(token.accessToken),
      encrypt(verifyToken),
      encrypt(meta.appSecret),
      'cloud_api',
      'now()',
    ];
    if (pinReady) {
      cols.splice(6, 0, 'wa_cloud_pin_enc');
      values.splice(6, 0, encrypt(pin));
    }
    const modeReady = await cloudConnectModeReady();
    if (modeReady) {
      // Insert BEFORE the trailing updated_at/'now()' pair: valueSql numbers placeholders by
      // array index, so anything appended after the 'now()' marker would be mis-numbered.
      const nowIndex = values.indexOf('now()');
      cols.splice(nowIndex, 0, 'wa_cloud_connect_mode', 'wa_cloud_registration_state', 'wa_cloud_webhook_state');
      values.splice(
        nowIndex,
        0,
        'embedded_signup',
        registered ? 'registered' : 'pin_required',
        webhookOverridden ? 'overridden' : 'manual',
      );
    }
    const valueSql = values.map((_, i) => (values[i] === 'now()' ? 'now()' : `$${i + 1}`)).join(', ');
    const params = values.filter((v) => v !== 'now()');
    const updates = [
      'wa_cloud_phone_number_id = EXCLUDED.wa_cloud_phone_number_id',
      'wa_cloud_waba_id = EXCLUDED.wa_cloud_waba_id',
      'wa_cloud_access_token_enc = EXCLUDED.wa_cloud_access_token_enc',
      'wa_cloud_webhook_verify_token_enc = EXCLUDED.wa_cloud_webhook_verify_token_enc',
      'wa_cloud_app_secret_enc = EXCLUDED.wa_cloud_app_secret_enc',
      "wa_active_bsp = 'cloud_api'",
      'updated_at = now()',
    ];
    if (pinReady) updates.splice(5, 0, 'wa_cloud_pin_enc = EXCLUDED.wa_cloud_pin_enc');
    if (modeReady) {
      updates.push(
        "wa_cloud_connect_mode = 'embedded_signup'",
        'wa_cloud_registration_state = EXCLUDED.wa_cloud_registration_state',
        'wa_cloud_webhook_state = EXCLUDED.wa_cloud_webhook_state',
      );
    }

    stage = 'credential_save';
    await adminPool.query(
      `INSERT INTO anvatrix.tenant_comms_config (${cols.join(', ')})
       VALUES (${valueSql})
       ON CONFLICT (tenant_id) DO UPDATE SET ${updates.join(', ')}`,
      params,
    );
    invalidateTenantCommsConfig(req.auth.tenantId);

    return res.json({
      whatsapp: shapeWhatsapp(await fetchWaRow(req.auth.tenantId), req.auth.tenantId),
      embedded_signup: {
        subscribed,
        webhook_overridden: webhookOverridden,
        registered,
        pin_required: !registered,
        registration_error: registrationError,
      },
    });
  } catch (e) {
    if (e instanceof metaGraph.GraphError || stage === 'credential_save') {
      return embeddedSignupFailureResponse(req, res, stage, e);
    }
    return next(e);
  }
});

// POST /v1/settings/whatsapp/register — finish a connection Meta left in pin_required: register
// the stored phone with the number's EXISTING two-step PIN (or the PIN the admin just set in
// WhatsApp Manager). Uses the stored business token; the PIN is then kept encrypted like the
// Embedded Signup one.
router.post('/whatsapp/register', authRequired, ipGate, requireRole('super_admin', 'admin'), async (req, res, next) => {
  const parsed = waRegisterSchema.safeParse(req.body || {});
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  if (!isConfigured()) return res.status(503).json({ error: 'encryption_not_configured' });
  try {
    if (!(await cloudSettingsReady())) return res.status(503).json({ error: 'not_migrated' });
    const cfg = await getTenantCommsConfig(req.auth.tenantId);
    if (!cfg || !cfg.cloudAccessToken || !cfg.cloudPhoneNumberId) {
      return res.status(409).json({ error: 'whatsapp_not_connected' });
    }
    try {
      await metaGraph.registerWhatsAppPhone({
        phoneNumberId: cfg.cloudPhoneNumberId,
        accessToken: cfg.cloudAccessToken,
        pin: parsed.data.pin,
      });
    } catch (e) {
      if (!(e instanceof metaGraph.GraphError)) throw e;
      return res.status(e.status === 504 ? 504 : 400).json({
        error: 'phone_registration_failed',
        detail: cloudApiFailureDetail(e, [cfg.cloudAccessToken, parsed.data.pin]),
        meta_code: e.code,
      });
    }
    const sets = ['updated_at = now()'];
    const params = [req.auth.tenantId];
    if (await cloudPinColumnReady()) {
      params.push(encrypt(parsed.data.pin));
      sets.push(`wa_cloud_pin_enc = $${params.length}`);
    }
    if (await cloudConnectModeReady()) sets.push("wa_cloud_registration_state = 'registered'");
    await adminPool.query(
      `UPDATE anvatrix.tenant_comms_config SET ${sets.join(', ')} WHERE tenant_id = $1`,
      params,
    );
    invalidateTenantCommsConfig(req.auth.tenantId);
    return res.json({
      registered: true,
      whatsapp: shapeWhatsapp(await fetchWaRow(req.auth.tenantId), req.auth.tenantId),
    });
  } catch (e) {
    return next(e);
  }
});

// GET /v1/settings/whatsapp/health — live Meta facts for the connected number (closes the old
// "richer post-connect diagnostics" gap): display number / verified name / quality / number
// status, plus whether the subscribed app's webhooks point at this tenant. Read-only; a Meta
// failure is reported in the body, never thrown.
router.get('/whatsapp/health', authRequired, ipGate, requireRole('super_admin', 'admin'), async (req, res, next) => {
  try {
    if (!(await cloudSettingsReady())) return res.status(503).json({ error: 'not_migrated' });
    const cfg = await getTenantCommsConfig(req.auth.tenantId);
    if (!cfg || !cfg.cloudAccessToken || !cfg.cloudPhoneNumberId) {
      return res.json({ ok: false, error: 'whatsapp_not_connected' });
    }
    try {
      const report = await inspectCloudApi({
        phoneNumberId: cfg.cloudPhoneNumberId,
        wabaId: cfg.cloudWabaId,
        accessToken: cfg.cloudAccessToken,
        expectedCallbackUrl: tenantWebhookUrl(req.auth.tenantId),
      });
      return res.json({ ok: true, checked_at: new Date().toISOString(), ...report });
    } catch (e) {
      if (!(e instanceof metaGraph.GraphError)) throw e;
      return res.json({
        ok: false,
        error: 'cloud_api_unreachable',
        detail: cloudApiFailureDetail(e, [cfg.cloudAccessToken]),
        meta_code: e.code,
      });
    }
  } catch (e) {
    return next(e);
  }
});

// DELETE /v1/settings/whatsapp - disconnect: clear the Cloud API creds. Keep cloud_api as the
// active provider so the app never silently falls back to a BSP after Meta direct was chosen.
router.delete('/whatsapp', authRequired, ipGate, requireRole('super_admin', 'admin'), async (req, res, next) => {
  try {
    if (!(await cloudSettingsReady())) {
      return res.json({ whatsapp: shapeWhatsapp(null, req.auth.tenantId), not_migrated: true });
    }
    const extraClears = [];
    if (await cloudPinColumnReady()) extraClears.push('wa_cloud_pin_enc = NULL');
    if (await cloudConnectModeReady()) {
      extraClears.push(
        'wa_cloud_connect_mode = NULL',
        'wa_cloud_registration_state = NULL',
        'wa_cloud_webhook_state = NULL',
      );
    }
    await adminPool.query(
      `UPDATE anvatrix.tenant_comms_config
          SET wa_cloud_phone_number_id = NULL, wa_cloud_waba_id = NULL,
              wa_cloud_access_token_enc = NULL,
              wa_cloud_webhook_verify_token_enc = NULL,
              wa_cloud_app_secret_enc = NULL,
              wa_active_bsp = 'cloud_api', updated_at = now()${extraClears.length ? ', ' + extraClears.join(', ') : ''}
        WHERE tenant_id = $1`,
      [req.auth.tenantId],
    );
    invalidateTenantCommsConfig(req.auth.tenantId);
    return res.json({ whatsapp: shapeWhatsapp(await fetchWaRow(req.auth.tenantId), req.auth.tenantId) });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
