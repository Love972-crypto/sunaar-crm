'use strict';
// ============================================================================
// Industry templates (apptask Day 37 · Finalblueprint §8.1/§8.2). A template is a
// validated JSON config stored in the RLS-FREE anvatrix.industry_templates catalog;
// applyTemplate() seeds it into a fresh tenant (1 pipeline + stages + sample leads).
//
// Day-37 scope = DATA SEED ONLY. The V1 board stays lifecycle_stage-based; the seeded
// pipeline_stages are config-for-later. workflows / compliance / notifications are stored
// as INERT config (no engine exists yet, Phase 3+) — applyTemplate SKIPS them.
// ============================================================================
const { z } = require('zod');

// ── zod schema (the runtime read-guard; rejects a malformed/hand-edited config) ──
const stageSchema = z.object({
  key: z.string().min(1),
  label: z.string().min(1),
  color: z.string().optional(),
  sla_hours: z.number().optional(),
  is_won: z.boolean().optional(),
  is_lost: z.boolean().optional(),
});

const fieldSchema = z.object({
  key: z.string().min(1),
  label: z.string().optional(),
  type: z.enum(['string', 'number', 'currency_inr', 'enum', 'multi_select', 'boolean', 'date']),
  options: z.array(z.string()).optional(),
  required: z.boolean().optional(),
  audit: z.boolean().optional(),
  required_for_outbound: z.boolean().optional(),
});

const sampleSchema = z.object({
  name: z.string().min(1),
  city: z.string().optional(),
  lifecycle_stage: z.enum(['lead', 'opportunity', 'customer', 'won', 'lost']),
  stage_key: z.string().optional(),
  custom_fields: z.record(z.any()).optional(),
});

// Required top-level keys (template_id, industry, pipelines, custom_fields) → missing one
// is rejected (satisfies the Day-36 test stub). Extra keys are allowed (forward-compat).
const configSchema = z.object({
  template_id: z.string().min(1),
  version: z.number().int().optional(),
  industry: z.string().min(1),
  pipelines: z
    .array(z.object({ name: z.string().min(1), stages: z.array(stageSchema).min(1) }))
    .min(1),
  custom_fields: z.array(fieldSchema),
  default_tags: z.array(z.string()).optional(),
  workflows: z.array(z.any()).optional(), // INERT (no engine yet)
  reports: z.array(z.any()).optional(), // INERT
  compliance: z.record(z.any()).optional(), // INERT
  notifications: z.record(z.any()).optional(), // INERT
  sample_data: z.array(sampleSchema).optional(),
});

// ── Real Estate template config (§8.1 verbatim + 1 synthetic Lost stage) ─────────
const REAL_ESTATE_CONFIG = {
  template_id: 'real_estate_broker_v1',
  version: 1,
  industry: 'real_estate',
  pipelines: [
    {
      name: 'Primary Sales',
      stages: [
        { key: 'inquiry', label: 'Inquiry', color: '#94A3B8', sla_hours: 0.5 },
        { key: 'qualified', label: 'Qualified', color: '#60A5FA', sla_hours: 24 },
        { key: 'site_visit_booked', label: 'Site Visit Booked', color: '#FBBF24', sla_hours: 48 },
        { key: 'visited', label: 'Visited', color: '#A78BFA', sla_hours: 24 },
        { key: 'negotiation', label: 'Negotiation', color: '#F472B6', sla_hours: 72 },
        { key: 'token_paid', label: 'Token Paid', color: '#34D399', sla_hours: 168 },
        { key: 'booking', label: 'Booking', color: '#10B981' },
        { key: 'registration', label: 'Registration', color: '#1B9E5A', is_won: true },
        { key: 'lost', label: 'Lost', color: '#FF5963', is_lost: true }, // synthetic (board stays lifecycle-based)
      ],
    },
  ],
  custom_fields: [
    { key: 'budget_min', label: 'Budget Min (₹)', type: 'currency_inr', required: true },
    { key: 'budget_max', label: 'Budget Max (₹)', type: 'currency_inr', required: true },
    { key: 'configuration', label: 'Configuration', type: 'enum', options: ['1BHK', '2BHK', '2.5BHK', '3BHK', '4BHK', 'Villa', 'Plot'] },
    { key: 'purpose', label: 'Purpose', type: 'enum', options: ['Investment', 'End-Use', 'Rental'] },
    { key: 'locality_preference', label: 'Locality Preference', type: 'multi_select', options: [] },
    { key: 'possession_timeline', label: 'Possession Timeline', type: 'enum', options: ['Ready to Move', 'Under 1 year', '1-3 years', 'Over 3 years'] },
    { key: 'loan_required', label: 'Loan Required', type: 'boolean' },
    { key: 'rera_number_shown', label: 'RERA Number', type: 'string', audit: true, required_for_outbound: true },
  ],
  default_tags: ['hot', 'warm', 'cold', 'NRI', 'investor', 'end_user', 'walk_in', 'loan_dependent', 'urgent', 'repeat_buyer', 'referral'],
  // INERT (Phase 3+ engine) — stored but NOT executed by applyTemplate.
  workflows: [
    {
      name: 'Portal lead auto-ack',
      trigger: { event: 'lead_created', source_in: ['99acres', 'magicbricks', 'housing'] },
      actions: [
        { type: 'assign_round_robin', criteria: 'locality_match' },
        { type: 'send_whatsapp_template', template_id: 'wa_re_ack_v1', delay_seconds: 0 },
        { type: 'create_task', title: 'Call within 30 min', due_in_minutes: 30 },
      ],
    },
  ],
  compliance: { rera_disclosure_required: true, outbound_window: '08:00-21:00 IST' },
  notifications: { birthday: { enabled: true, channel: 'whatsapp', time: '09:00' } },
  // 5 demo leads — spread across lifecycle buckets so the board looks alive.
  sample_data: [
    { name: 'Rohan Mehta', city: 'Bengaluru', lifecycle_stage: 'lead', stage_key: 'inquiry', custom_fields: { budget_min: 5000000, budget_max: 8000000, configuration: '2BHK', purpose: 'End-Use', loan_required: true } },
    { name: 'Priya Nair', city: 'Pune', lifecycle_stage: 'lead', stage_key: 'qualified', custom_fields: { budget_min: 8000000, budget_max: 12000000, configuration: '3BHK', purpose: 'End-Use', loan_required: false } },
    { name: 'Imran Shaikh', city: 'Mumbai', lifecycle_stage: 'opportunity', stage_key: 'site_visit_booked', custom_fields: { budget_min: 15000000, budget_max: 22000000, configuration: 'Villa', purpose: 'Investment', loan_required: true } },
    { name: 'Anjali Rao', city: 'Hyderabad', lifecycle_stage: 'customer', stage_key: 'token_paid', custom_fields: { budget_min: 9000000, budget_max: 11000000, configuration: '2.5BHK', purpose: 'End-Use', loan_required: true } },
    { name: 'Vikram Singh', city: 'Gurugram', lifecycle_stage: 'won', stage_key: 'registration', custom_fields: { budget_min: 20000000, budget_max: 20000000, configuration: '4BHK', purpose: 'Investment', loan_required: false } },
  ],
};

// ── INERT compliance/notifications contract ─────────────────────────────────────
// config.compliance + config.notifications are STORED but NOT enforced (applyTemplate
// SKIPS them — no engine exists). A flag is a DECLARATION, never an active guard.
// Enforcement homes (later): parental consent ~Day 143 (§10.2.1); call-recording
// disclosure §10.4 (Phase 2); RBI KYC + payment-data residency are Phase 2.

// ── Edu-tech / Coaching template (§8.2 #2) ──────────────────────────────────────
// COMPLIANCE: handles CHILD data → NOT cleared for go-live until the parental-consent
// UX ships (~Day 143, §10.2.1). Day 39 must render this as a disabled "Coming soon" card.
const EDUTECH_CONFIG = {
  template_id: 'edutech_coaching_v1',
  version: 1,
  industry: 'edutech',
  pipelines: [
    {
      name: 'Admissions',
      stages: [
        { key: 'inquiry', label: 'Inquiry', color: '#94A3B8', sla_hours: 1 },
        { key: 'counselled', label: 'Counselled', color: '#60A5FA', sla_hours: 24 },
        { key: 'demo_taken', label: 'Demo Taken', color: '#A78BFA', sla_hours: 48 },
        { key: 'fee_discussion', label: 'Fee Discussion', color: '#FBBF24', sla_hours: 72 },
        { key: 'enrolled', label: 'Enrolled', color: '#1B9E5A', is_won: true },
        { key: 'active', label: 'Active', color: '#34D399' },
        { key: 'renewed', label: 'Renewed', color: '#10B981' },
        { key: 'dropped', label: 'Dropped', color: '#FF5963', is_lost: true },
      ],
    },
  ],
  custom_fields: [
    { key: 'student_name', label: 'Student Name', type: 'string' },
    { key: 'parent_name', label: 'Parent / Guardian Name', type: 'string', required: true },
    { key: 'grade', label: 'Grade / Class', type: 'string' },
    { key: 'course_interested', label: 'Course Interested', type: 'enum', options: ['JEE', 'NEET', 'Foundation', 'Olympiad', 'Board Tuition', 'Spoken English', 'Other'] },
    { key: 'target_exam', label: 'Target Exam', type: 'enum', options: ['JEE Main', 'JEE Advanced', 'NEET', 'CUET', 'Boards', 'None'] },
    { key: 'fee_budget', label: 'Fee Budget (₹)', type: 'currency_inr' },
    { key: 'batch_timing_pref', label: 'Batch Timing', type: 'enum', options: ['Morning', 'Afternoon', 'Evening', 'Weekend'] },
    { key: 'competitor', label: 'Competitor', type: 'string' },
  ],
  default_tags: ['hot', 'warm', 'cold', 'scholarship', 'repeat', 'referral', 'walk_in'],
  workflows: [], // INERT
  compliance: { requires_parental_consent: true }, // INERT — child-data go-live gate (§10.2.1)
  notifications: {
    demo_reminder: { channel: 'whatsapp', trigger: 'demo_scheduled', template_id: 'wa_edu_demo_v1', body: 'Your demo class is scheduled.' },
    fee_followup: { channel: 'sms', trigger: 'fee_discussion_3d', template_id: 'sms_edu_fee_v1', body: 'Complete your enrollment.' },
  },
  // Sample rows carry the PARENT identity ONLY — NO student_name/grade (DPDP §9: no child PII at rest).
  sample_data: [
    { name: 'Sunita Sharma (Parent)', city: 'Bengaluru', lifecycle_stage: 'lead', stage_key: 'inquiry', custom_fields: { parent_name: 'Sunita Sharma', course_interested: 'JEE', target_exam: 'JEE Main', fee_budget: 90000, batch_timing_pref: 'Evening' } },
    { name: 'Rakesh Verma (Parent)', city: 'Kota', lifecycle_stage: 'lead', stage_key: 'counselled', custom_fields: { parent_name: 'Rakesh Verma', course_interested: 'NEET', target_exam: 'NEET', fee_budget: 120000, batch_timing_pref: 'Morning' } },
    { name: 'Meena Iyer (Parent)', city: 'Chennai', lifecycle_stage: 'opportunity', stage_key: 'demo_taken', custom_fields: { parent_name: 'Meena Iyer', course_interested: 'Foundation', target_exam: 'Boards', fee_budget: 60000, batch_timing_pref: 'Weekend' } },
    { name: 'Arjun Reddy (Parent)', city: 'Hyderabad', lifecycle_stage: 'customer', stage_key: 'fee_discussion', custom_fields: { parent_name: 'Arjun Reddy', course_interested: 'JEE', target_exam: 'JEE Advanced', fee_budget: 150000, batch_timing_pref: 'Evening' } },
    { name: 'Pooja Singh (Parent)', city: 'Pune', lifecycle_stage: 'won', stage_key: 'enrolled', custom_fields: { parent_name: 'Pooja Singh', course_interested: 'Spoken English', target_exam: 'None', fee_budget: 40000, batch_timing_pref: 'Afternoon' } },
  ],
};

// ── Loan DSA template (§8.2 #5) ─────────────────────────────────────────────────
// COMPLIANCE: RBI-regulated. Ships the CRM PIPELINE only (no payment/disbursement data,
// which is what RBI regulates); payment/KYC data is DEFERRED to Phase 2 (India mirror).
const LOAN_DSA_CONFIG = {
  template_id: 'loan_dsa_v1',
  version: 1,
  industry: 'loan_dsa',
  pipelines: [
    {
      name: 'Loan Origination',
      stages: [
        { key: 'inquiry', label: 'Inquiry', color: '#94A3B8', sla_hours: 2 },
        { key: 'eligibility_check', label: 'Eligibility Check', color: '#60A5FA', sla_hours: 24 },
        { key: 'document_collection', label: 'Document Collection', color: '#FBBF24', sla_hours: 72 },
        { key: 'application', label: 'Application', color: '#A78BFA', sla_hours: 48 },
        { key: 'sanction', label: 'Sanction', color: '#F472B6', sla_hours: 168 },
        { key: 'disbursement', label: 'Disbursement', color: '#1B9E5A', is_won: true },
        { key: 'closure', label: 'Closure', color: '#10B981' },
        { key: 'rejected', label: 'Rejected', color: '#FF5963', is_lost: true },
      ],
    },
  ],
  custom_fields: [
    { key: 'loan_type', label: 'Loan Type', type: 'enum', options: ['Home', 'Personal', 'Business', 'Auto', 'Loan Against Property'] },
    { key: 'loan_amount', label: 'Loan Amount (₹)', type: 'currency_inr', required: true },
    { key: 'cibil_score', label: 'CIBIL Score', type: 'number' }, // 300-900 (range is metadata-only today)
    { key: 'monthly_income', label: 'Monthly Income (₹)', type: 'currency_inr' },
    { key: 'employment_type', label: 'Employment Type', type: 'enum', options: ['Salaried', 'Self-Employed', 'Business Owner'] },
    { key: 'bank_preference', label: 'Bank Preference', type: 'string' },
    { key: 'commission_amount', label: 'Commission (₹)', type: 'currency_inr' },
  ],
  default_tags: ['hot', 'warm', 'cold', 'self_employed', 'salaried', 'balance_transfer', 'referral'],
  workflows: [], // INERT
  compliance: {
    rbi_kyc_required: true, // INERT
    recording_disclosure_required: true, // INERT (enforcement: §10.4 telephony, Phase 2)
    payment_data_residency: 'deferred_phase2', // CRM pipeline ships; payment/KYC data deferred to India mirror
  },
  notifications: {
    doc_reminder: { channel: 'whatsapp', trigger: 'document_collection_2d', template_id: 'wa_loan_doc_v1', body: 'Please submit your documents.' },
    sanction_alert: { channel: 'sms', trigger: 'sanction', template_id: 'sms_loan_sanction_v1', body: 'Your loan is sanctioned.' },
  },
  sample_data: [
    { name: 'Rajesh Kumar', city: 'Delhi', lifecycle_stage: 'lead', stage_key: 'inquiry', custom_fields: { loan_type: 'Home', loan_amount: 5000000, cibil_score: 760, monthly_income: 120000, employment_type: 'Salaried' } },
    { name: 'Fatima Khan', city: 'Mumbai', lifecycle_stage: 'lead', stage_key: 'eligibility_check', custom_fields: { loan_type: 'Personal', loan_amount: 800000, cibil_score: 710, monthly_income: 90000, employment_type: 'Salaried' } },
    { name: 'Suresh Patel', city: 'Ahmedabad', lifecycle_stage: 'opportunity', stage_key: 'document_collection', custom_fields: { loan_type: 'Business', loan_amount: 3000000, cibil_score: 690, monthly_income: 250000, employment_type: 'Business Owner' } },
    { name: 'Lakshmi Menon', city: 'Kochi', lifecycle_stage: 'customer', stage_key: 'sanction', custom_fields: { loan_type: 'Loan Against Property', loan_amount: 7500000, cibil_score: 800, monthly_income: 180000, employment_type: 'Self-Employed' } },
    { name: 'Amit Joshi', city: 'Jaipur', lifecycle_stage: 'won', stage_key: 'disbursement', custom_fields: { loan_type: 'Auto', loan_amount: 1200000, cibil_score: 745, monthly_income: 110000, employment_type: 'Salaried', commission_amount: 18000 } },
  ],
};

// ── Jewellery / Retail Jeweller template (§8.2 #4) ──────────────────────────────
// Day 41 (Sprint 9). LIVE since 2026-06-11: selectable in the wizard + accepted by the
// self-serve industry_key enum (per-seat pricing resolved 2026-06-05; custom-fields render
// at parity with real_estate/loan_dsa). docs/DAY41-PLAN.md has the original deferral note.
// compliance.pmla_* is INERT (V1 has no cash/transaction entity) — a declaration, never
// a guard. NO billing change: per-seat is the only pricing model (decided 2026-06-05).
const JEWELLERY_CONFIG = {
  template_id: 'jewellery_retail_v1',
  version: 1,
  industry: 'jewellery',
  pipelines: [
    {
      name: 'Showroom Sales',
      stages: [
        { key: 'walked_in', label: 'Walked In', color: '#94A3B8', sla_hours: 0.5 },
        { key: 'showed_interest', label: 'Showed Interest', color: '#60A5FA', sla_hours: 24 },
        { key: 'quote', label: 'Quote', color: '#FBBF24', sla_hours: 48 },
        { key: 'negotiation', label: 'Negotiation', color: '#F472B6', sla_hours: 72 },
        { key: 'purchased', label: 'Purchased', color: '#1B9E5A', is_won: true },
        { key: 'repeat_cycle', label: 'Repeat Cycle', color: '#10B981', sla_hours: 720 },
        { key: 'lost', label: 'Lost', color: '#FF5963', is_lost: true }, // synthetic (board stays lifecycle-based)
      ],
    },
  ],
  // Owner trim (22-Jul-2026): anniversary (duplicate of the main customer form),
  // spouse_birthday + ring_size (unused clutter — admins add them back as custom fields
  // if a jeweller wants them), lifetime_value (must be COMPUTED from purchases, never
  // hand-typed), family_member/"Buying For" (Occasion already answers it). Existing
  // jewellery tenants are deactivated via migrate-jewellery-preset-trim.sql.
  custom_fields: [
    { key: 'occasion', label: 'Occasion', type: 'enum', options: ['Engagement', 'Wedding', 'Anniversary', 'Festival', 'Birthday', 'Gift', 'Self-Purchase'] },
    { key: 'gold_preference', label: 'Metal / Gold Preference', type: 'enum', options: ['22K Gold', '18K Gold', 'Platinum', 'Diamond', 'Silver', 'Mixed'] },
    { key: 'scheme_member', label: 'Savings-Scheme Member', type: 'boolean' },
  ],
  default_tags: ['hot', 'warm', 'cold', 'walk_in', 'repeat_buyer', 'scheme_member', 'high_value', 'festival', 'referral'],
  workflows: [], // INERT (no engine yet)
  // INERT — stored, never enforced. PMLA cash-reporting is a DECLARATION (V1 has no cash/txn entity).
  compliance: {
    pmla_required: true,
    pmla_cash_threshold_inr: 200000, // cash > ₹2L → PMLA reporting (enforcement deferred; no engine)
  },
  notifications: {
    festival_greeting: { channel: 'whatsapp', trigger: 'seasonal_calendar', template_id: 'wa_jwl_festival_v1', body: 'Wishing you a sparkling festive season.' },
    anniversary_reminder: { channel: 'whatsapp', trigger: 'anniversary_7d', template_id: 'wa_jwl_anniv_v1', body: 'A special date is coming up.' },
    seasonal_calendar: ['akshaya_tritiya', 'dhanteras', 'diwali', 'wedding_season'], // INERT positioning
  },
  // 5 demo customers across occasions (wedding / engagement / anniversary / festival / gift) + lifecycle buckets.
  sample_data: [
    { name: 'Aarti Deshmukh', city: 'Pune', lifecycle_stage: 'lead', stage_key: 'walked_in', custom_fields: { occasion: 'Wedding', gold_preference: '22K Gold' } },
    { name: 'Karan Malhotra', city: 'Delhi', lifecycle_stage: 'lead', stage_key: 'showed_interest', custom_fields: { occasion: 'Engagement', gold_preference: 'Diamond' } },
    { name: 'Sneha Pillai', city: 'Kochi', lifecycle_stage: 'opportunity', stage_key: 'quote', custom_fields: { occasion: 'Anniversary', gold_preference: 'Platinum' } },
    { name: 'Ramesh Gupta', city: 'Jaipur', lifecycle_stage: 'customer', stage_key: 'negotiation', custom_fields: { occasion: 'Festival', gold_preference: '22K Gold', scheme_member: true } },
    { name: 'Divya Reddy', city: 'Hyderabad', lifecycle_stage: 'won', stage_key: 'purchased', custom_fields: { occasion: 'Gift', gold_preference: '18K Gold', scheme_member: true } },
  ],
};

// The catalog the owner seed script writes into industry_templates (all 4 V1 templates).
const TEMPLATE_CATALOG = [
  { key: 'real_estate', name: 'Real Estate', version: 1, config: REAL_ESTATE_CONFIG },
  { key: 'edutech', name: 'Edu-tech', version: 1, config: EDUTECH_CONFIG },
  { key: 'loan_dsa', name: 'Loan DSA', version: 1, config: LOAN_DSA_CONFIG },
  { key: 'jewellery', name: 'Jewellery', version: 1, config: JEWELLERY_CONFIG },
];

function stageType(s) {
  if (s.is_won) return 'won';
  if (s.is_lost) return 'lost';
  return 'open';
}

/**
 * Seed an industry template into a tenant. INTERNAL service — NOT an HTTP route.
 * @param client an ALREADY-OPEN pg client (caller owns the transaction — Day-39
 *   provisioning calls this inline inside its own BEGIN/COMMIT). Runs NO txn control.
 * @param {object} o tenantId, templateKey, includeSampleData (default true), createdBy.
 * @returns {{alreadyApplied:boolean, pipelineId?, stages?, sampleLeads?}}
 */
async function applyTemplate(client, o) {
  const { tenantId, templateKey, includeSampleData = true, createdBy = null } = o;

  // Serialize concurrent applies for this tenant (single-arg lock — distinct keyspace
  // from planLimits.js's 2-arg lock, so no false collision).
  await client.query('SELECT pg_advisory_xact_lock(hashtext($1::text))', [tenantId]);

  // Sentinel idempotency: if the tenant already has a pipeline, this is a re-apply → no-op.
  const existing = await client.query(
    'SELECT 1 FROM anvatrix.pipelines WHERE tenant_id = $1 LIMIT 1',
    [tenantId]
  );
  if (existing.rows.length) return { alreadyApplied: true };

  const tpl = await client.query(
    'SELECT config FROM anvatrix.industry_templates WHERE key = $1 AND is_active = TRUE LIMIT 1',
    [templateKey]
  );
  if (!tpl.rows.length) throw new Error('template_not_found');
  const config = configSchema.parse(tpl.rows[0].config); // throws ZodError on a malformed row

  const pipe = config.pipelines[0];
  const { rows: pr } = await client.query(
    `INSERT INTO anvatrix.pipelines (tenant_id, name, is_default, industry_template)
     VALUES ($1, $2, TRUE, $3) RETURNING id`,
    [tenantId, pipe.name, templateKey]
  );
  const pipelineId = pr[0].id;

  const stageIdByKey = {};
  let position = 1;
  for (const s of pipe.stages) {
    const sla = s.sla_hours != null ? Math.round(s.sla_hours * 60) : null;
    const { rows: sr } = await client.query(
      `INSERT INTO anvatrix.pipeline_stages
         (tenant_id, pipeline_id, name, position, stage_type, color, sla_minutes)
       VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING id`,
      [tenantId, pipelineId, s.label, position, stageType(s), s.color || null, sla]
    );
    stageIdByKey[s.key] = sr[0].id;
    position += 1;
  }

  let sampleLeads = 0;
  if (includeSampleData && Array.isArray(config.sample_data)) {
    for (const lead of config.sample_data) {
      const stageId = lead.stage_key ? stageIdByKey[lead.stage_key] || null : null;
      const cf = { ...(lead.custom_fields || {}), _sample: true }; // reserved marker → bulk-deletable
      await client.query(
        `INSERT INTO anvatrix.customers
           (tenant_id, name, city, lifecycle_stage, pipeline_id, stage_id, stage_entered_at,
            custom_fields, do_not_contact, consent_source, assigned_agent_id, created_by)
         VALUES ($1, $2, $3, $4, $5, $6, now(), $7, TRUE, 'sample_seed', NULL, $8)`,
        [tenantId, lead.name, lead.city || null, lead.lifecycle_stage, pipelineId, stageId,
          JSON.stringify(cf), createdBy]
      );
      sampleLeads += 1;
    }
  }

  return { alreadyApplied: false, pipelineId, stages: pipe.stages.length, sampleLeads };
}

// The industry custom-field DEFINITIONS for a tenant (keyed by tenants.industry). Read-only,
// served from the in-code catalog (§7.23 V1 — definitions are not yet a per-tenant table).
// Returns [] for an unknown/absent industry so the app renders an empty section, never crashes.
function getFieldsForIndustry(industry) {
  if (!industry) return [];
  const entry = TEMPLATE_CATALOG.find(
    (t) => t.key === industry || t.config.industry === industry
  );
  return entry ? entry.config.custom_fields : [];
}

// Coerce + type-check ONE custom-field value against its definition. Returns {value} or {error}.
function coerceCustomField(def, raw) {
  switch (def.type) {
    case 'string':
      return { value: String(raw) };
    case 'number':
    case 'currency_inr': {
      const n = typeof raw === 'number' ? raw : Number(raw);
      return Number.isFinite(n) ? { value: n } : { error: 'not_a_number' };
    }
    case 'boolean':
      if (typeof raw === 'boolean') return { value: raw };
      if (raw === 'true' || raw === 1) return { value: true };
      if (raw === 'false' || raw === 0) return { value: false };
      return { error: 'not_a_boolean' };
    case 'date': {
      const s = String(raw);
      if (!/^\d{4}-\d{2}-\d{2}/.test(s) || Number.isNaN(Date.parse(s))) return { error: 'invalid_date' };
      return { value: s.slice(0, 10) }; // canonical YYYY-MM-DD
    }
    case 'enum': {
      const v = String(raw);
      const opts = def.options || [];
      return opts.length && !opts.includes(v) ? { error: 'not_in_options' } : { value: v };
    }
    case 'multi_select': {
      if (!Array.isArray(raw)) return { error: 'not_an_array' };
      const opts = def.options || [];
      const vals = raw.map(String);
      return opts.length && !vals.every((v) => opts.includes(v)) ? { error: 'not_in_options' } : { value: vals };
    }
    default:
      return { value: raw };
  }
}

// Validate + coerce a customer's custom_fields against its industry template (§7.23 typed V1).
//  • no industry / no defs → pass through unchanged (back-compat; non-template tenants).
//  • known keys → coerced + type/enum-checked; a bad value → an error entry (caller → 400).
//  • unknown keys → STRIPPED (never persisted) so the JSONB stays clean — no 400.
//  • null value → kept (an explicit clear). `required` is NOT enforced here (a form concern;
//    enforcing it would 400 the generic create that omits custom_fields). Returns {ok,value,errors}.
// Core: validate + coerce a custom_fields map against a RESOLVED list of definitions
// (works for both the in-code industry presets and the per-tenant DB defs, §7.23 Approach B).
function validateAgainstDefs(defs, input) {
  if (!defs.length || input == null || typeof input !== 'object' || Array.isArray(input)) {
    return { ok: true, value: input == null ? {} : input };
  }
  const byKey = new Map(defs.map((d) => [d.key, d]));
  const out = {};
  const errors = [];
  for (const [key, raw] of Object.entries(input)) {
    if (key.startsWith('_')) { out[key] = raw; continue; } // reserved marker (e.g. _sample) — preserve
    const def = byKey.get(key);
    if (!def) continue; // unknown key → strip
    if (raw === null) { out[key] = null; continue; } // explicit clear
    const r = coerceCustomField(def, raw);
    if (r.error) errors.push({ field: key, error: r.error });
    else out[key] = r.value;
  }
  return errors.length ? { ok: false, errors } : { ok: true, value: out };
}

// Back-compat wrapper: validate against the in-code presets for an industry (unchanged API).
function validateCustomFields(industry, input) {
  return validateAgainstDefs(getFieldsForIndustry(industry), input);
}

module.exports = {
  configSchema,
  applyTemplate,
  getFieldsForIndustry,
  validateCustomFields,
  validateAgainstDefs,
  REAL_ESTATE_CONFIG,
  EDUTECH_CONFIG,
  LOAN_DSA_CONFIG,
  JEWELLERY_CONFIG,
  TEMPLATE_CATALOG,
};
