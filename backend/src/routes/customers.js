// ============================================================================
// Anvatrix AI CRM — Customer (lead) REST endpoints  (apptask Day 8 · §7.3/§7.5/§7.12.1)
// ============================================================================
// Unified lead+customer model: a "lead" IS a customer at lifecycle_stage='lead'.
// Every handler runs authRequired → tenantContext, so req.db is a tenant-scoped
// transaction (RLS pins every row to req.auth.tenantId). We still lead each query
// with `tenant_id = $1` so it uses the (tenant_id, …)-leading composite indexes.
//
//   POST   /v1/customers       create (idempotent) — normalize → dedup → race-safe upsert
//   GET    /v1/customers       list: ?stage=&assigned_to=&search=&page=&limit=  (paginated)
//   GET    /v1/customers/:id   360° profile: customer + sources + stage history
//   PATCH  /v1/customers/:id   partial update (whitelisted columns)
//   DELETE /v1/customers/:id   soft delete (deleted_at = now())
//
// RBAC note: Day 8 gates only on authentication; role-scoped visibility (agent sees
// own / manager sees branch / admin sees all) lands Day 9 (apptask Day-9 T5).

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { idempotency } = require('../middleware/idempotency');
const { normalizePhone, normalizeEmail } = require('../services/normalize');
const { dedupCustomer, classifyReengagement } = require('../services/dedup');
const { assertLeadCapacity, PlanLimitError } = require('../services/planLimits');
const { applyScope, defaultOwnership, effectiveScopeKind } = require('../middleware/scope');
const { validateAgainstDefs } = require('../services/templates');
const { getFieldDefsForTenant } = require('../services/customFields');
const consentManager = require('../services/consentManager');
const { notifyLeadAssigned, notifyLeadsAssigned } = require('../services/notify');
const realtime = require('../services/realtime');
const eventBus = require('../services/eventBus');
const { markLeadWorked } = require('../services/leadWorkState');
const logger = require('../logger');

const router = express.Router();

// Real-time: ANY successful mutating customer request (create / update / stage-move / delete /
// consent / task) pings 'customers' so the Lead inbox + Pipeline of other agents refresh on their
// own. One hook covers every route — can't-forget, and GET + error responses are skipped. Coalesced
// downstream, so a bulk operation can't storm the channel. (req.auth is populated by the time the
// response 'finish'es.)
router.use((req, res, next) => {
  if (req.method !== 'GET') {
    res.on('finish', () => {
      if (res.statusCode < 300 && req.auth && req.auth.tenantId) {
        realtime.emit(req.auth.tenantId, 'customers');
      }
    });
  }
  next();
});

// Best-effort lead.assigned notification (Day 107), isolated by a SAVEPOINT so a notify error
// (a bad recipient, an RLS hiccup) ROLLS BACK ONLY the notify — never the assignment itself.
// The phone push is post-commit (services/notify.js dispatch + tenantContext.afterCommit).
// Distinct savepoint name ('lead_notify') from attendance's 'corr_notify' / leave's 'leave_notify'.
async function notifySafe(req, build) {
  try {
    await req.db.query('SAVEPOINT lead_notify');
    await build();
    await req.db.query('RELEASE SAVEPOINT lead_notify');
  } catch (e) {
    await req.db.query('ROLLBACK TO SAVEPOINT lead_notify').catch(() => {});
    logger.warn({ err: e.message }, '[lead notify] soft-failed — assignment preserved');
  }
}

// Day-18: the SLA columns (customers.sla_alert_at + customer_stage_transitions.
// from_lifecycle/to_lifecycle) ship in the Day-18 migration, which Vipin runs
// separately. Until then, writing them would 500 a stage change (the risk rule
// says code must stay safe BEFORE the migration). So we DETECT the column once
// (cached) and gate those writes on it — the feature auto-activates the moment the
// migration lands, with no manual flag to flip. (`true` after migrate; `false`
// before → SLA writes are skipped but every stage change still works.)
// Latch ONLY on a confirmed `true` (the column is permanent once it exists). A
// `false`/error result is NEVER cached — otherwise a single probe that ran inside
// an already-aborted request txn (transient) would wrongly disable the SLA writes
// for the WHOLE process. So pre-migration we re-probe each call (cheap, catalog
// hit); post-migration the first success latches `true` forever.
let _slaColsReady = false;
async function slaColumnsReady(db) {
  if (_slaColsReady) return true;
  try {
    const r = await db.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'customers'
          AND column_name = 'sla_alert_at' LIMIT 1`
    );
    if (r.rowCount > 0) _slaColsReady = true;
    return _slaColsReady;
  } catch (_) {
    return false; // never cache a failure; never let detection break a request
  }
}

const LIFECYCLE = ['lead', 'opportunity', 'customer', 'won', 'lost'];
const TEMPERATURE = ['cold', 'warm', 'hot'];
const MARITAL = ['single', 'married', 'divorced', 'widowed', 'unknown']; // anvatrix.marital_status enum

// Day-18 T1: linear lifecycle order for the backward-move reason rule. 'lost' is
// intentionally ABSENT — it is terminal/out-of-order and handled explicitly (do NOT
// rank by the LIFECYCLE array, where 'lost' at index 4 would falsely outrank 'won').
const LIFECYCLE_RANK = { lead: 0, opportunity: 1, customer: 2, won: 3 };
// A regression that REQUIRES a reason: a lower-rank move, or anything to/from 'lost'.
function isBackwardLifecycle(from, to) {
  if (from === to) return false;
  if (to === 'lost') return true; // a loss must be explained
  if (from === 'lost') return true; // reopening a lost record is a regression
  return LIFECYCLE_RANK[to] < LIFECYCLE_RANK[from]; // won->lead, opportunity->lead, …
}
const TASK_TYPES = ['call', 'meeting', 'whatsapp', 'email', 'sms', 'site_visit', 'demo', 'other'];
const TASK_STATUS = ['pending', 'in_progress', 'completed', 'cancelled'];

// Compact card shape for the lead-inbox list (Day-12 LeadInboxPage) — keeps the
// list payload small vs. SELECT *. Full row is returned by GET /:id, POST, PATCH.
const LIST_COLS = `id, name, phone_e164, email, lifecycle_stage, temperature,
  assigned_agent_id, branch_id, pipeline_id, stage_id, city, tags, score_current,
  score_computed,
  next_follow_up_at, last_contacted_at, created_at, stage_entered_at`;

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/; // dob / doa are DATE columns

// A calendar-VALID YYYY-MM-DD. The bare regex admits impossible dates
// (2021-02-29, 2023-04-31) which then throw 22008 at a `$n::date` cast → a 500
// instead of a clean 400. Use for every DATE-column input / date-window filter.
const calendarDate = () =>
  z.string().regex(ISO_DATE).refine((s) => {
    const [y, m, d] = s.split('-').map(Number);
    const dt = new Date(Date.UTC(y, m - 1, d));
    return dt.getUTCFullYear() === y && dt.getUTCMonth() === m - 1 && dt.getUTCDate() === d;
  }, { message: 'invalid calendar date' });

// A lead may only be assigned to an ACTIVE user in THIS tenant. A deactivated
// (or cross-tenant / nonexistent) assignee silently swallows the lead — it never
// appears in that user's 'own' list and is never worked. Returns an error string
// (→ 400) or null when the assignee is OK. Only an EXPLICIT assignee is checked;
// the server-derived owner default is always valid.
async function invalidAssignee(db, tenantId, agentId) {
  if (!agentId) return null;
  const { rows } = await db.query(
    'SELECT is_active FROM anvatrix.users WHERE id = $1 AND tenant_id = $2',
    [agentId, tenantId]
  );
  if (!rows.length) return 'assigned_agent_not_found';
  if (rows[0].is_active !== true) return 'assigned_agent_inactive';
  return null;
}

// ── validation ───────────────────────────────────────────────────────────────
const sourceSchema = z.object({
  source: z.string().min(1).max(60).default('manual'),
  source_subtype: z.string().max(60).optional(),
  campaign_id: z.string().max(120).optional(),
  utm_source: z.string().max(120).optional(),
  utm_medium: z.string().max(120).optional(),
  utm_campaign: z.string().max(120).optional(),
  referrer_url: z.string().max(2048).optional(),
  captured_at: z.coerce.date().optional(),
  metadata: z.record(z.any()).optional(),
});

const createSchema = z.object({
  name: z.string().trim().min(1).max(200),
  first_name: z.string().max(120).optional(),
  last_name: z.string().max(120).optional(),
  phone: z.string().max(40).optional(),
  email: z.string().max(320).optional(),
  assigned_agent_id: z.string().uuid().optional(),
  branch_id: z.string().uuid().optional(),
  lifecycle_stage: z.enum(LIFECYCLE).default('lead'),
  temperature: z.enum(TEMPERATURE).optional(),
  pipeline_id: z.string().uuid().optional(),
  stage_id: z.string().uuid().optional(),
  tags: z.array(z.string().min(1)).max(50).optional(),
  notes: z.string().max(5000).optional(),
  city: z.string().max(120).optional(),
  state: z.string().max(120).optional(),
  pincode: z.string().max(20).optional(),
  country: z.string().max(80).optional(),
  language_pref: z.string().max(10).optional(),
  gender: z.string().max(20).optional(),
  dob: calendarDate().optional(),
  doa: calendarDate().optional(),
  marital_status: z.enum(MARITAL).optional(),
  next_follow_up_at: z.coerce.date().optional(),
  custom_fields: z.record(z.any()).optional(),
  consent_whatsapp_promo: z.boolean().optional(),
  consent_sms_promo: z.boolean().optional(),
  consent_email_promo: z.boolean().optional(),
  consent_call: z.boolean().optional(),
  do_not_contact: z.boolean().optional(),
  consent_source: z.string().max(120).optional(),
  source: sourceSchema.optional(),
});

// PATCH: every field optional; map of column → validator. Phone/email are handled
// specially (normalized into their canonical columns). Reject an empty patch.
const patchSchema = z
  .object({
    name: z.string().trim().min(1).max(200),
    first_name: z.string().max(120).nullable(),
    last_name: z.string().max(120).nullable(),
    phone: z.string().max(40).nullable(),
    email: z.string().max(320).nullable(),
    assigned_agent_id: z.string().uuid().nullable(),
    branch_id: z.string().uuid().nullable(),
    lifecycle_stage: z.enum(LIFECYCLE),
    temperature: z.enum(TEMPERATURE).nullable(),
    pipeline_id: z.string().uuid().nullable(),
    stage_id: z.string().uuid().nullable(),
    tags: z.array(z.string().min(1)).max(50),
    notes: z.string().max(5000).nullable(),
    city: z.string().max(120).nullable(),
    state: z.string().max(120).nullable(),
    pincode: z.string().max(20).nullable(),
    country: z.string().max(80).nullable(),
    language_pref: z.string().max(10).nullable(),
    gender: z.string().max(20).nullable(),
    dob: calendarDate().nullable(),
    doa: calendarDate().nullable(),
    marital_status: z.enum(MARITAL).nullable(),
    next_follow_up_at: z.coerce.date().nullable(),
    score_current: z.number().int(),
    deal_value: z.number().nonnegative().nullable(),
    custom_fields: z.record(z.any()),
    // Day-78: consent booleans + do_not_contact are NO LONGER accepted via the generic PATCH.
    // The blind setP loop wrote ONLY the boolean (never consent_status / consent_logged_at / audit),
    // leaving a split-brain the TTL gate can't trust. ALL consent changes now go through the single
    // twin-write path: PATCH /v1/customers/:id/consent → consentManager.applyConsent. (.strict()
    // below means any consent field in a generic PATCH body is now a 400 — by design.)
    // Day-18 T1: request-only metadata for a backward lifecycle move. NOT a column —
    // it's stripped before the UPDATE and stored on the transition history row.
    stage_change_reason: z.string().trim().max(500),
  })
  .partial()
  .strict();

const listSchema = z.object({
  stage: z.enum(LIFECYCLE).optional(),
  assigned_to: z.string().optional(), // uuid or the literal 'me'
  search: z.string().trim().min(1).max(120).optional(),
  // Day-19 pipeline filters: a created-date window (inclusive, YYYY-MM-DD) + the
  // lead source (matched against customer_sources). All optional & additive.
  created_from: calendarDate().optional(),
  created_to: calendarDate().optional(),
  source: z.string().trim().min(1).max(60).optional(),
  // Lead Inbox atomic-column filters. `inbox_source` deliberately targets the
  // latest touch shown in its Source cell; historical `source` semantics stay
  // unchanged for Pipeline callers. City is an exact, case-insensitive option.
  inbox_source: z.string().trim().min(1).max(60).optional(),
  city: z.string().trim().min(1).max(120).optional(),
  // Per-column identity funnels (16-Jul-2026): independent contains-matches so
  // the desktop table headers can filter one atomic column each (global
  // `search` still ORs across all of them).
  name: z.string().trim().min(1).max(120).optional(),
  phone: z.string().trim().min(1).max(30).optional(),
  email: z.string().trim().min(1).max(160).optional(),
  // 21-Dec-2026 — the CRM performance dashboard's two "unconnected" piles, as a list the owner can
  // act on (select → assign). Open leads only; same definitions as services/crmPerformance.js.
  call_state: z.enum(['never_called', 'not_connected']).optional(),
  // D166/D167 — list ordering. 'recent' (default) = newest first; 'score' = hottest lead first.
  sort: z.enum(['recent', 'score']).default('recent'),
  page: z.coerce.number().int().min(1).default(1),
  limit: z.coerce.number().int().min(1).max(100).default(25),
});

// ── helpers ────────────────────────────────────────────────────────────────--
// Resolve raw phone/email into their canonical columns. Returns an `error` code
// string for a non-empty-but-invalid value (so the caller can 400 with specifics).
function resolveContact({ phone, email }) {
  const out = { phoneE164: null, phoneType: null, emailNormalized: null, hasEmail: false, error: null };
  if (phone != null && String(phone).trim() !== '') {
    const p = normalizePhone(phone);
    if (!p) return { ...out, error: 'invalid_phone' };
    out.phoneE164 = p.e164;
    out.phoneType = p.type;
  }
  if (email != null && String(email).trim() !== '') {
    const e = normalizeEmail(email);
    if (!e) return { ...out, error: 'invalid_email' };
    out.emailNormalized = e;
    out.hasEmail = true;
  }
  return out;
}

// Append a lead-source attribution row; the newest row becomes the sole last_touch.
async function recordSource(db, { tenantId, customerId, src, isFirstTouch }) {
  await db.query(
    `UPDATE anvatrix.customer_sources
        SET is_last_touch = FALSE
      WHERE tenant_id = $1 AND customer_id = $2 AND is_last_touch = TRUE`,
    [tenantId, customerId]
  );
  await db.query(
    `INSERT INTO anvatrix.customer_sources
       (tenant_id, customer_id, source, source_subtype, campaign_id,
        utm_source, utm_medium, utm_campaign, referrer_url,
        is_first_touch, is_last_touch, captured_at, metadata)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,TRUE, COALESCE($11::timestamptz, now()), $12::jsonb)`,
    [
      tenantId,
      customerId,
      src.source || 'manual',
      src.source_subtype || null,
      src.campaign_id || null,
      src.utm_source || null,
      src.utm_medium || null,
      src.utm_campaign || null,
      src.referrer_url || null,
      !!isFirstTouch,
      src.captured_at ? new Date(src.captured_at) : null,
      JSON.stringify(src.metadata || {}),
    ]
  );
}

// Apply any consent fields present in a create body via the SINGLE consent writer
// (consentManager.applyConsent) — used by BOTH the genuinely-new insert AND the dedup-merge path
// (A2/P6), so a requested opt-in/opt-out is never silently dropped on a merge. D4: only an admin
// may GRANT; a withdrawal (channel=false, or do_not_contact=true) is recorded for any role. No-op
// pre-migration (auditReady false) so an un-migrated env behaves exactly as before.
async function applyCreateConsent(req, { tenantId, customerId, data }) {
  if (!(await consentManager.auditReady(req.db))) return;
  const isAdmin = ['super_admin', 'admin'].includes(req.auth.role);
  const ip = req.ip || null;
  const ua = req.get('user-agent') || null;
  for (const channel of ['whatsapp_promo', 'sms_promo', 'email_promo', 'call']) {
    const v = data[`consent_${channel}`];
    if (v === undefined || (v === true && !isAdmin)) continue;
    // eslint-disable-next-line no-await-in-loop
    await consentManager.applyConsent(req.db, {
      tenantId, customerId, channel, granted: v,
      source: 'ui', ip, userAgent: ua, changedBy: req.auth.userId,
    });
  }
  if (data.do_not_contact !== undefined && (data.do_not_contact === true || isAdmin)) {
    await consentManager.applyConsent(req.db, {
      tenantId, customerId, channel: 'do_not_contact', granted: !data.do_not_contact,
      source: 'ui', ip, userAgent: ua, changedBy: req.auth.userId,
    });
  }
}

// ── POST /v1/customers ─────────────────────────────────────────────────────--
router.post('/', authRequired, tenantContext, idempotency, async (req, res, next) => {
  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const data = parsed.data;
  const tenantId = req.auth.tenantId;

  const contact = resolveContact(data);
  if (contact.error) return res.status(400).json({ error: contact.error });

  try {
    // ── Dedup (§7.3). A hard/strong match is the SAME person → don't make a new
    // lead; attach a fresh source touch and (re-)engage the existing record.
    const match = await dedupCustomer(req.db, {
      tenantId,
      phoneE164: contact.phoneE164,
      emailNormalized: contact.emailNormalized,
      name: data.name,
      city: data.city || null,
    });

    if (match && match.action === 'auto_merge') {
      // D1: an 'own'-scope agent must not READ or WRITE a lead owned by another agent via the dedup
      // path. If the hard-matched lead is outside the creator's scope, refuse with a bare 'duplicate'
      // (no data leak, no silent touch) instead of merging into / returning someone else's row.
      const kind = effectiveScopeKind(req.auth);
      const inScope =
        kind === 'all' ||
        (kind === 'branch' && match.customer.branch_id === req.auth.branchId) ||
        (kind === 'own' && match.customer.assigned_agent_id === req.auth.userId);
      if (!inScope) return res.status(409).json({ error: 'duplicate' });
      const reeng = classifyReengagement(match.customer.last_engaged_at);
      await recordSource(req.db, {
        tenantId,
        customerId: match.customer.id,
        src: data.source || { source: 'manual' },
        isFirstTouch: false,
      });
      // <24h ⇒ just a new touch (don't reset lifecycle); older ⇒ re-engage.
      // Fill-blanks enrich: a re-add that carries personal fields (gender / dob /
      // anniversary / marital) backfills any column still empty on the matched row
      // WITHOUT clobbering data already there (COALESCE existing-wins, mirroring the
      // ON CONFLICT policy). Otherwise these fields would be silently dropped while
      // the client shows a "Merged" success — a data-loss trap.
      const { rows } = await req.db.query(
        `UPDATE anvatrix.customers
            SET gender         = COALESCE(gender, $3),
                dob            = COALESCE(dob, $4::date),
                doa            = COALESCE(doa, $5::date),
                marital_status = COALESCE(NULLIF(marital_status, 'unknown'),
                                          $6::anvatrix.marital_status),
                last_contacted_at = now(), last_engaged_at = now(), updated_at = now()
          WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL
          RETURNING *`,
        [
          tenantId,
          match.customer.id,
          data.gender || null,
          data.dob || null,
          data.doa || null,
          // 'unknown' is the form's neutral default — treat it as absent so it
          // never overwrites a real status, and never fails the enum cast.
          (data.marital_status && data.marital_status !== 'unknown')
            ? data.marital_status
            : null,
        ]
      );
      // A2: apply any consent the request carried to the MERGED-INTO existing lead too — a merge
      // must not silently drop a requested opt-in/opt-out (the UPDATE above touches no consent cols).
      await applyCreateConsent(req, { tenantId, customerId: match.customer.id, data });
      return res.status(200).json({
        customer: rows[0] || match.customer,
        deduped: true,
        dedup: { tier: match.tier, reason: match.reason, window: reeng.window },
      });
    }

    // Not a merge → a genuinely new lead. Gate on the plan's max_leads (402 → upgrade).
    await assertLeadCapacity(req.db, tenantId);

    // ── Create. Build the INSERT from provided fields only (so DB column defaults
    // — country, consents, custom_fields, … — apply to anything omitted). When a
    // phone is present, ON CONFLICT makes it race-safe against a concurrent insert
    // of the same number (the dedup SELECT → INSERT gap, §7.3).
    const cols = [];
    const vals = [];
    const params = [];
    const addP = (col, val) => { cols.push(col); params.push(val); vals.push(`$${params.length}`); };
    const addJson = (col, obj) => { cols.push(col); params.push(JSON.stringify(obj)); vals.push(`$${params.length}::jsonb`); };
    const addRaw = (col, expr) => { cols.push(col); vals.push(expr); };

    addP('tenant_id', tenantId);
    addP('name', data.name);
    addP('created_by', req.auth.userId);
    if (contact.phoneE164) { addP('phone_e164', contact.phoneE164); addP('phone_type', contact.phoneType); }
    if (contact.hasEmail) { addP('email', String(data.email).trim().toLowerCase()); addP('email_normalized', contact.emailNormalized); }
    addP('lifecycle_stage', data.lifecycle_stage);
    const passthrough = {
      first_name: data.first_name, last_name: data.last_name,
      temperature: data.temperature,
      pipeline_id: data.pipeline_id, stage_id: data.stage_id, notes: data.notes,
      city: data.city, state: data.state, pincode: data.pincode, country: data.country,
      language_pref: data.language_pref, gender: data.gender, dob: data.dob, doa: data.doa,
      marital_status: data.marital_status,
      consent_whatsapp_promo: data.consent_whatsapp_promo, consent_sms_promo: data.consent_sms_promo,
      consent_email_promo: data.consent_email_promo, consent_call: data.consent_call,
      do_not_contact: data.do_not_contact, consent_source: data.consent_source,
    };
    for (const [col, val] of Object.entries(passthrough)) {
      if (val !== undefined) addP(col, val);
    }
    // Ownership default derived from the creator's EFFECTIVE scope (scope.js), NOT the literal
    // role 'user' — otherwise every other 'own'-scope role (e.g. a branchless manager) creates a
    // lead with assigned_agent_id=NULL that their own list
    // filter then hides. Explicit assignee/branch in the request still win. (§5.5)
    const owner = defaultOwnership(req.auth);
    // Block assigning a NEW lead to a deactivated / cross-tenant user (only the
    // explicit request assignee — the derived owner default is always valid).
    if (data.assigned_agent_id) {
      const bad = await invalidAssignee(req.db, tenantId, data.assigned_agent_id);
      if (bad) return res.status(400).json({ error: bad });
    }
    const assignedAgentId = data.assigned_agent_id || owner.assignedAgentId;
    if (assignedAgentId) addP('assigned_agent_id', assignedAgentId);
    addP('branch_id', data.branch_id || owner.branchId);
    if (data.tags !== undefined) addP('tags', data.tags);
    if (data.next_follow_up_at !== undefined) addP('next_follow_up_at', data.next_follow_up_at);
    // Typed custom_fields: validate + coerce against the tenant's industry template (§7.23).
    // Only queries when the payload includes custom_fields (no extra query on plain creates).
    if (data.custom_fields !== undefined) {
      const { rows: tind } = await req.db.query(
        'SELECT industry FROM anvatrix.tenants WHERE id = $1', [tenantId]);
      const defs = await getFieldDefsForTenant(
        req.db, tenantId, tind.length ? tind[0].industry : null);
      const cf = validateAgainstDefs(defs, data.custom_fields);
      if (!cf.ok) return res.status(400).json({ error: 'invalid_custom_fields', details: cf.errors });
      addJson('custom_fields', cf.value);
    }
    // Day-18: start the SLA dwell clock at creation so a never-moved lead is
    // SLA-sweepable from day one (lead=24h measured from here).
    addRaw('stage_entered_at', 'now()');
    addRaw('first_contacted_at', 'now()');
    addRaw('last_contacted_at', 'now()');
    addRaw('last_engaged_at', 'now()');

    const onConflict = contact.phoneE164
      ? `ON CONFLICT (tenant_id, phone_e164) WHERE phone_e164 IS NOT NULL AND deleted_at IS NULL
         DO UPDATE SET
           email             = COALESCE(c.email, EXCLUDED.email),
           email_normalized  = COALESCE(c.email_normalized, EXCLUDED.email_normalized),
           phone_type        = COALESCE(c.phone_type, EXCLUDED.phone_type),
           assigned_agent_id = COALESCE(c.assigned_agent_id, EXCLUDED.assigned_agent_id),
           branch_id         = COALESCE(c.branch_id, EXCLUDED.branch_id),
           gender            = COALESCE(c.gender, EXCLUDED.gender),
           dob               = COALESCE(c.dob, EXCLUDED.dob),
           doa               = COALESCE(c.doa, EXCLUDED.doa),
           marital_status    = COALESCE(NULLIF(c.marital_status, 'unknown'), EXCLUDED.marital_status),
           last_contacted_at = now(), last_engaged_at = now(), updated_at = now()`
      : '';

    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.customers AS c (${cols.join(', ')})
       VALUES (${vals.join(', ')})
       ${onConflict}
       RETURNING c.*, (xmax = 0) AS inserted`,
      params
    );
    const customer = rows[0];
    const inserted = customer.inserted === true;
    delete customer.inserted;

    await recordSource(req.db, {
      tenantId,
      customerId: customer.id,
      src: data.source || { source: 'manual' },
      isFirstTouch: inserted,
    });

    // Day-78: a genuinely-new lead created WITH explicit consent must twin-write consent_status +
    // an audit row (the bare INSERT set only the boolean → the first grant would be invisible to
    // both the TTL gate and the audit trail). Only on insert; only for fields the request sent.
    // Gated on the audit table existing → PRE-migration the create path behaves exactly as before
    // (boolean via INSERT only), so this can never regress an un-migrated environment.
    if (inserted) {
      await applyCreateConsent(req, { tenantId, customerId: customer.id, data });
      // Day 121 — domain event for the automation bus. ONLY on a genuine insert (the
      // dedup/auto_merge branch returned earlier at status 200), AFTER the row + consent
      // are written. emit() is SAVEPOINT-isolated and queues its NOTIFY on req.afterCommit
      // (post-COMMIT) — a bus hiccup can never roll back the lead create.
      await eventBus.emit(req, {
        eventType: 'customer.created',
        entityType: 'customer',
        entityId: customer.id,
        payload: {
          lifecycle_stage: customer.lifecycle_stage,
          assigned_agent_id: customer.assigned_agent_id,
          branch_id: customer.branch_id,
          city: customer.city,
          temperature: customer.temperature,
          source: (data.source && data.source.source) || 'manual',
        },
      });
      // 21-Dec-2026 — the lead form's "Assign to" promises "they are notified as soon as the lead
      // is saved", but only a later REASSIGN notified. Tell the chosen person here too — unless
      // they made the lead themselves (a CRM user's own new lead is theirs by default).
      const assignee = customer.assigned_agent_id;
      if (assignee && assignee !== req.auth.userId) {
        await notifySafe(req, () => notifyLeadAssigned(req, { recipients: [assignee], customer }));
      }
    }

    const body = { customer, deduped: !inserted };
    // review / warn_similar: a likely-but-not-certain match. Create the lead, but
    // hand the UI a heads-up so an agent can merge manually (§7.3 tiers 3/4).
    if (match && match.action !== 'auto_merge') {
      body.dedup_warning = { tier: match.tier, level: match.level, reason: match.reason, customer_id: match.customer.id };
    }
    return res.status(inserted ? 201 : 200).json(body);
  } catch (e) {
    if (e instanceof PlanLimitError) {
      return res.status(402).json({
        error: 'plan_limit_reached', resource: e.resource, limit: e.limit, current: e.current,
      });
    }
    return next(e);
  }
});

// ── shared list predicate ────────────────────────────────────────────────────
// The Lead Inbox list and its per-stage tab counts MUST narrow rows identically - a tab that says
// "Won 12" while its own table shows 9 rows is worse than showing no count at all. Both call this
// one builder, so the two cannot drift the way two hand-copied WHERE clauses eventually do.
//
// `skipStage` is what the counts need: every other filter still applies, but the stage predicate is
// left off so ONE GROUP BY can return all five buckets for the SAME filtered population.
// Returns { where, params } with $1 already bound to the tenant, or { invalid } for a bad input.
function buildCustomerListWhere(req, filters, { skipStage = false } = {}) {
  const {
    stage, assigned_to: assignedTo, search, created_from: createdFrom, created_to: createdTo,
    source, inbox_source: inboxSource, city, name, phone, email, call_state: callState,
  } = filters;
  const where = ['tenant_id = $1', 'deleted_at IS NULL'];
  const params = [req.auth.tenantId];
  if (callState) {
    // `id IN (subquery)` rather than a correlated EXISTS: the callers name the customers table
    // differently (bare / aliased), and an unqualified `id` INSIDE the subquery would be the call's.
    const dialled = `SELECT cl.customer_id FROM anvatrix.call_logs cl
                      WHERE cl.tenant_id = $1 AND cl.customer_id IS NOT NULL AND cl.call_type = 'outgoing'`;
    const connected = `SELECT cl.customer_id FROM anvatrix.call_logs cl
                        WHERE cl.tenant_id = $1 AND cl.customer_id IS NOT NULL
                          AND cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds > 0`;
    where.push(`lifecycle_stage IN ('lead', 'opportunity')`);
    where.push(`id NOT IN (${connected})`);
    where.push(callState === 'never_called' ? `id NOT IN (${dialled})` : `id IN (${dialled})`);
  }
  if (stage && !skipStage) { params.push(stage); where.push(`lifecycle_stage = $${params.length}`); }
  if (assignedTo) {
    if (assignedTo === 'unassigned') {
      where.push('assigned_agent_id IS NULL');
    } else {
      const agentId = assignedTo === 'me' ? req.auth.userId : assignedTo;
      if (!/^[0-9a-f-]{36}$/i.test(agentId)) return { invalid: 'invalid_assigned_to' };
      params.push(agentId);
      where.push(`assigned_agent_id = $${params.length}`);
    }
  }
  if (search) {
    params.push(`%${search}%`);
    where.push(`(name ILIKE $${params.length} OR phone_e164 ILIKE $${params.length}
      OR email_normalized ILIKE $${params.length} OR email ILIKE $${params.length})`);
  }
  if (name) {
    params.push(`%${name}%`);
    where.push(`name ILIKE $${params.length}`);
  }
  if (phone) {
    params.push(`%${phone}%`);
    where.push(`phone_e164 ILIKE $${params.length}`);
  }
  if (email) {
    params.push(`%${email}%`);
    where.push(`(email_normalized ILIKE $${params.length} OR email ILIKE $${params.length})`);
  }
  // Day-19 filters (additive; narrow only — they can't widen role visibility below).
  if (createdFrom) {
    params.push(createdFrom);
    where.push(`created_at >= $${params.length}::date`);
  }
  if (createdTo) {
    params.push(createdTo);
    where.push(`created_at < ($${params.length}::date + interval '1 day')`); // inclusive of the to-date
  }
  if (source) {
    params.push(source);
    where.push(`EXISTS (SELECT 1 FROM anvatrix.customer_sources cs
      WHERE cs.tenant_id = $1 AND cs.customer_id = customers.id AND cs.source = $${params.length})`);
  }
  if (inboxSource) {
    params.push(inboxSource);
    where.push(`(SELECT cs.source FROM anvatrix.customer_sources cs
      WHERE cs.tenant_id = $1 AND cs.customer_id = customers.id
      ORDER BY cs.is_last_touch DESC, cs.captured_at DESC, cs.id DESC LIMIT 1) = $${params.length}`);
  }
  if (city) {
    params.push(city);
    where.push(`lower(btrim(city)) = lower($${params.length})`);
  }
  // Role visibility (agent → own, manager → branch, admin → all). ANDed in
  // ADDITION to any assigned_to filter, so a narrower request can't widen access.
  const scopeClause = req.scope.customerClause(params);
  if (scopeClause) where.push(scopeClause);
  return { where, params };
}

// ── GET /v1/customers ──────────────────────────────────────────────────────--
router.get('/', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  }
  const { sort, page, limit } = parsed.data; // every narrowing filter is applied by the builder

  const built = buildCustomerListWhere(req, parsed.data);
  if (built.invalid) return res.status(400).json({ error: built.invalid });
  const { where, params } = built;
  params.push(limit, (page - 1) * limit);

  // D166/D167 — "Hottest first" sort. `sort` is a validated enum, so it is safe to interpolate.
  // NULLS LAST keeps un-scored leads (sweeper not run yet) below scored ones. UUID is the final
  // deterministic tie-breaker so exact offset pages never shuffle equal-time/equal-score leads.
  const orderBy =
    sort === 'score'
      ? 'score_computed DESC NULLS LAST, created_at DESC, id DESC'
      : 'created_at DESC, id DESC';

  try {
    const { rows } = await req.db.query(
      `SELECT ${LIST_COLS},
              (SELECT cs.source FROM anvatrix.customer_sources cs
                 WHERE cs.tenant_id = $1 AND cs.customer_id = customers.id
                 ORDER BY cs.is_last_touch DESC, cs.captured_at DESC, cs.id DESC LIMIT 1) AS source,
              (SELECT u.name FROM anvatrix.users u
                WHERE u.tenant_id = $1 AND u.id = customers.assigned_agent_id) AS assigned_agent_name,
              COUNT(*) OVER() AS total_count
         FROM anvatrix.customers
        WHERE ${where.join(' AND ')}
        ORDER BY ${orderBy}
        LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params
    );
    let total = rows.length > 0 ? Number(rows[0].total_count) : 0;
    // D206 - COUNT(*) OVER() lies on an EMPTY page: a client paging one past the end got
    // total 0, flipping "Page X of Y" to a lie and killing hasMore math. Fall back to a
    // plain COUNT over the SAME where/params (minus LIMIT/OFFSET) only in that rare case.
    if (rows.length === 0 && page > 1) {
      const { rows: cnt } = await req.db.query(
        `SELECT count(*)::int AS total FROM anvatrix.customers WHERE ${where.join(' AND ')}`,
        params.slice(0, -2)
      );
      total = cnt[0].total;
    }
    const data = rows.map(({ total_count, ...c }) => c); // eslint-disable-line no-unused-vars
    return res.json({ data, page, limit, total });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/customers/filter-options ────────────────────────────────────────
// Full role-scoped option catalog for Lead Inbox funnels. It is intentionally
// independent of the visible page/current filters: deriving options from 50
// loaded rows would hide valid values on later pages and make filters lie.
// Registered before /:id so `filter-options` is never parsed as a customer id.
router.get('/filter-options', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const params = [req.auth.tenantId];
  const where = ['c.tenant_id = $1', 'c.deleted_at IS NULL'];
  const scopeClause = req.scope.customerClause(params, {
    assignedCol: 'c.assigned_agent_id',
    branchCol: 'c.branch_id',
  });
  if (scopeClause) where.push(scopeClause);

  try {
    const { rows } = await req.db.query(
      `WITH visible AS MATERIALIZED (
         SELECT c.id, c.city, c.assigned_agent_id,
                (SELECT cs.source FROM anvatrix.customer_sources cs
                  WHERE cs.tenant_id = $1 AND cs.customer_id = c.id
                  ORDER BY cs.is_last_touch DESC, cs.captured_at DESC, cs.id DESC
                  LIMIT 1) AS source
           FROM anvatrix.customers c
          WHERE ${where.join(' AND ')}
       )
       SELECT
         COALESCE((
           SELECT jsonb_agg(jsonb_build_object('value', s.source, 'label', s.source)
                            ORDER BY s.source)
             FROM (SELECT DISTINCT source FROM visible WHERE source IS NOT NULL) s
         ), '[]'::jsonb) AS sources,
         COALESCE((
           SELECT jsonb_agg(jsonb_build_object('value', a.id, 'label', a.name)
                            ORDER BY lower(a.name), a.id)
             FROM (
               SELECT DISTINCT u.id, u.name
                 FROM visible v
                 JOIN anvatrix.users u
                   ON u.tenant_id = $1 AND u.id = v.assigned_agent_id
             ) a
         ), '[]'::jsonb) AS assignees,
         COALESCE((
           SELECT jsonb_agg(jsonb_build_object('value', x.city, 'label', x.city)
                            ORDER BY lower(x.city))
             FROM (
               SELECT min(btrim(city)) AS city
                 FROM visible
                WHERE city IS NOT NULL AND btrim(city) <> ''
                GROUP BY lower(btrim(city))
             ) x
         ), '[]'::jsonb) AS cities,
         EXISTS (SELECT 1 FROM visible WHERE assigned_agent_id IS NULL) AS has_unassigned`,
      params
    );
    return res.json(rows[0] || {
      sources: [], assignees: [], cities: [], has_unassigned: false,
    });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/customers/field-defs  (this tenant's industry custom-field schema · §7.23) ──
// Registered BEFORE /:id so "field-defs" is never matched as a customer id. Read-only — the
// definitions come from the in-code template catalog (resolved from tenants.industry); the
// VALUES live per-customer in customers.custom_fields. No tenant-editable defs in V1.
// ── GET /v1/customers/stage-counts ────────────────────────────────────────────
// How many leads sit in each lifecycle stage FOR THE CURRENT VIEW. The Lead Inbox shows these on
// its stage tabs, so they must answer "how many rows would this tab show right now" - which means
// obeying the same search, column funnels, date window, source, city, assignee and role scope the
// list itself obeys. It reuses buildCustomerListWhere with skipStage so all five buckets describe
// one identical population; a count computed from its own hand-written WHERE would eventually
// disagree with the table underneath it.
//
// Every stage is always present (zeroes included) so the tab row never changes width as the user
// filters - a tab that appears and disappears is the "UI jumping" the constitution forbids.
router.get('/stage-counts', authRequired, tenantContext, applyScope, async (req, res, next) => {
  // The tabs themselves are the stage selector, so `stage` is ignored here rather than rejected -
  // a client that sends its active tab back still gets the full set.
  const parsed = listSchema.safeParse(req.query);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_query', details: parsed.error.flatten() });
  }
  const built = buildCustomerListWhere(req, parsed.data, { skipStage: true });
  if (built.invalid) return res.status(400).json({ error: built.invalid });
  try {
    const { rows } = await req.db.query(
      `SELECT lifecycle_stage, COUNT(*)::int AS n
         FROM anvatrix.customers
        WHERE ${built.where.join(' AND ')}
        GROUP BY lifecycle_stage`,
      built.params
    );
    const counts = Object.fromEntries(LIFECYCLE.map((k) => [k, 0]));
    let total = 0;
    for (const row of rows) {
      const n = Number(row.n) || 0;
      total += n;
      // A row whose stage predates the current vocabulary must not vanish from the totals.
      if (Object.prototype.hasOwnProperty.call(counts, row.lifecycle_stage)) {
        counts[row.lifecycle_stage] = n;
      }
    }
    return res.json({ counts, total });
  } catch (e) {
    return next(e);
  }
});

router.get('/field-defs', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT industry FROM anvatrix.tenants WHERE id = $1`,
      [req.auth.tenantId]
    );
    const industry = rows.length ? rows[0].industry : null;
    const fields = await getFieldDefsForTenant(req.db, req.auth.tenantId, industry);
    return res.json({ industry, fields });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/customers/lookup-phones  (which dialed numbers are already leads?) ──
// Powers the call-logs screen (Part B): a device call whose number already maps to a
// customer shows an "existing lead" badge (tap → open the 360° profile); an unknown
// number shows "Add as lead". Existence is checked TENANT-WIDE (RLS pins the tenant) —
// the agent already dialed these numbers from the office phone, and this only decides
// whether to OFFER "Add as lead" for a number that is not yet a lead. Returns the
// minimal {id,name,lifecycle_stage}; the actual profile read via GET /:id is still
// applyScope-gated. Registered BEFORE /:id; it is a POST (body carries the number
// list), so there is no route collision with the GET /:id param route.
const lookupPhonesSchema = z.object({
  phones: z.array(z.string().trim().min(1).max(40)).min(1).max(500),
});
router.post('/lookup-phones', authRequired, tenantContext, async (req, res, next) => {
  const parsed = lookupPhonesSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  // Normalize each raw input to E.164 to find the customer, but return the result keyed
  // by the ORIGINAL input string so the client looks up by call.number directly — no
  // client-side phone normalization, the server's normalizePhone stays authoritative.
  // Un-normalizable / private numbers are dropped (a stored phone is always E.164).
  const rawsByE164 = new Map(); // e164 -> [original input, ...]
  const e164s = [];
  for (const raw of parsed.data.phones) {
    const p = normalizePhone(raw);
    if (!p) continue;
    if (!rawsByE164.has(p.e164)) { rawsByE164.set(p.e164, []); e164s.push(p.e164); }
    rawsByE164.get(p.e164).push(raw);
  }
  if (e164s.length === 0) return res.json({ matches: {} });
  try {
    const { rows } = await req.db.query(
      `SELECT id, name, phone_e164, lifecycle_stage
         FROM anvatrix.customers
        WHERE tenant_id = $1
          AND deleted_at IS NULL
          AND phone_e164 = ANY($2::text[])`,
      [req.auth.tenantId, e164s]
    );
    // phone_e164 is unique per tenant among live rows (ux_cust_tenant_phone), so each
    // number maps to at most one customer. Fan the hit back out to every raw input that
    // normalized to it.
    const matches = {};
    for (const r of rows) {
      const match = { id: r.id, name: r.name, lifecycle_stage: r.lifecycle_stage };
      for (const raw of rawsByE164.get(r.phone_e164) || []) matches[raw] = match;
    }
    return res.json({ matches });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/customers/assignment-summary  (23-Aug-2026) ───────────────────────
// The lead book at a glance: every active CRM user, what they hold, what they picked up today, and
// whether they are on duty — plus the unassigned pile. Admin tier; registered before '/:id'.
router.get('/assignment-summary', authRequired, requireRole('super_admin', 'admin'), tenantContext, async (req, res, next) => {
  try {
    const tenantId = req.auth.tenantId;
    const { rows: agents } = await req.db.query(
      `SELECT u.id, u.name, u.role, u.receives_leads, COALESCE(b.name, '') AS branch,
              (SELECT COUNT(*) FROM anvatrix.customers c
                WHERE c.tenant_id = $1 AND c.assigned_agent_id = u.id AND c.deleted_at IS NULL)::int AS leads,
              (SELECT COUNT(*) FROM anvatrix.customers c
                WHERE c.tenant_id = $1 AND c.assigned_agent_id = u.id AND c.deleted_at IS NULL
                  AND (c.created_at AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date
                      = (now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date)::int AS leads_today,
              EXISTS (
                SELECT 1 FROM anvatrix.attendance_records ar
                 WHERE ar.tenant_id = $1 AND ar.user_id = u.id AND ar.punch_in_at IS NOT NULL
                   AND ar.attendance_date = (now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date
              ) AS on_duty
         FROM anvatrix.users u
         LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
        WHERE u.tenant_id = $1 AND u.is_active = TRUE AND u.is_crm_user = TRUE
        ORDER BY leads DESC, lower(u.name)`,
      [tenantId],
    );
    const { rows: un } = await req.db.query(
      `SELECT COUNT(*)::int AS n FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL AND assigned_agent_id IS NULL`,
      [tenantId],
    );
    return res.json({ agents, unassigned: un[0] ? un[0].n : 0 });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/customers/bulk-assign  (23-Aug-2026) ─────────────────────────────
// Re-owning leads in bulk. ONE agent → everything goes to them; SEVERAL → the batch is split so the
// team ends up level, counting the leads each person already holds (not just this batch). Admin
// tier only, registered BEFORE '/:id' so the literal path always wins.
const bulkAssignSchema = z.object({
  // Either name the leads…
  customer_ids: z.array(z.string().uuid()).max(500).optional(),
  // …or describe them: everything one person holds, or everything nobody holds.
  from_agent_id: z.string().uuid().optional(),
  from_unassigned: z.boolean().optional(),
  // …or (20-Dec-2026) the leads one import run brought in that nobody owns yet. Leads the import
  // merged into an already-owned record keep their owner.
  import_run_id: z.string().uuid().optional(),
  limit: z.coerce.number().int().min(1).max(500).optional().default(500),
  agent_ids: z.array(z.string().uuid()).min(1).max(50),
  only_if_unassigned: z.boolean().optional().default(false),
  // 20-Dec-2026: share THIS batch equally between the chosen people ("give these 10 to my best
  // two" → 5 and 5), ignoring what each already holds. Default (false) = level the whole book.
  split_evenly: z.boolean().optional().default(false),
}).strict().refine(
  (d) => (d.customer_ids && d.customer_ids.length) || d.from_agent_id || d.from_unassigned === true
    || d.import_run_id,
  'choose the leads: customer_ids, from_agent_id, from_unassigned or import_run_id',
);

router.post('/bulk-assign', authRequired, requireRole('super_admin', 'admin'), tenantContext, async (req, res, next) => {
  const parsed = bulkAssignSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const tenantId = req.auth.tenantId;
  const customerIds = [...new Set(parsed.data.customer_ids || [])];
  const agentIds = [...new Set(parsed.data.agent_ids)];
  try {
    // Every target must be an ACTIVE CRM user of this tenant — otherwise the leads would land
    // somewhere nobody can see them.
    const { rows: agents } = await req.db.query(
      `SELECT u.id, u.name,
              (SELECT COUNT(*) FROM anvatrix.customers c
                WHERE c.tenant_id = $1 AND c.assigned_agent_id = u.id AND c.deleted_at IS NULL)::int AS held
         FROM anvatrix.users u
        WHERE u.tenant_id = $1 AND u.id = ANY($2::uuid[])
          AND u.is_active = TRUE AND u.is_crm_user = TRUE`,
      [tenantId, agentIds],
    );
    if (agents.length !== agentIds.length) {
      return res.status(400).json({ error: 'invalid_assignee', detail: 'every agent must be an active CRM user' });
    }

    // Only the leads that really exist — named explicitly, or taken from one person / the
    // unassigned pile (oldest first, so the longest-waiting leads move first).
    const source = customerIds.length
      ? { sql: 'AND id = ANY($2::uuid[])', params: [customerIds] }
      : parsed.data.from_agent_id
        ? { sql: 'AND assigned_agent_id = $2', params: [parsed.data.from_agent_id] }
        : parsed.data.import_run_id
          ? { sql: 'AND import_run_id = $2 AND assigned_agent_id IS NULL', params: [parsed.data.import_run_id] }
          : { sql: 'AND assigned_agent_id IS NULL', params: [] };
    const { rows: targets } = await req.db.query(
      `SELECT id, assigned_agent_id FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL ${source.sql}
        ORDER BY created_at ASC
        LIMIT ${source.params.length ? '$3' : '$2'}`,
      [tenantId, ...source.params, parsed.data.limit],
    );
    const pool = parsed.data.only_if_unassigned
      ? targets.filter((t) => !t.assigned_agent_id)
      : targets;
    if (!pool.length) {
      return res.json({ assigned: 0, skipped: targets.length, per_agent: [] });
    }

    // Level the whole book, not just this batch: each lead goes to whoever is carrying the least
    // right now. Deterministic — ties break on the order the caller listed the agents in.
    // With split_evenly everyone starts from zero, so the batch itself is what gets shared.
    const load = new Map(agents.map((a) => [a.id, parsed.data.split_evenly ? 0 : Number(a.held) || 0]));
    const order = agentIds.filter((id) => load.has(id));
    const plan = new Map(order.map((id) => [id, []]));
    for (const lead of pool) {
      let pick = order[0];
      for (const id of order) if (load.get(id) < load.get(pick)) pick = id;
      plan.get(pick).push(lead.id);
      load.set(pick, load.get(pick) + 1);
    }

    const perAgent = [];
    let assigned = 0;
    for (const [agentId, ids] of plan) {
      if (!ids.length) continue;
      // eslint-disable-next-line no-await-in-loop
      const { rows: changed } = await req.db.query(
        `UPDATE anvatrix.customers
            SET assigned_agent_id = $3, updated_at = now()
          WHERE tenant_id = $1 AND id = ANY($2::uuid[]) AND deleted_at IS NULL
            AND assigned_agent_id IS DISTINCT FROM $3
          RETURNING id, name`,
        [tenantId, ids, agentId],
      );
      if (!changed.length) continue;
      assigned += changed.length;
      const who = agents.find((a) => a.id === agentId);
      perAgent.push({ user_id: agentId, name: (who && who.name) || null, count: changed.length });
      // ONE notification per person ("12 leads assigned to you"), never one per lead.
      // eslint-disable-next-line no-await-in-loop
      await notifyLeadsAssigned(req, { recipient: agentId, count: changed.length });
      for (const row of changed) {
        // The same automation trigger a single assignment fires, so rules keep working.
        // eslint-disable-next-line no-await-in-loop
        await eventBus.emit(req, {
          eventType: 'customer.assigned',
          entityType: 'customer',
          entityId: row.id,
          payload: { assigned_agent_id: agentId, by: 'bulk_assign' },
        });
      }
    }
    realtime.emit(tenantId, 'customers');
    return res.json({ assigned, skipped: Math.max(0, pool.length - assigned), per_agent: perAgent });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/customers/:id  (360° profile) ──────────────────────────────────--
router.get('/:id', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const { id } = req.params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    const cparams = [tenantId, id];
    const cscope = req.scope.customerClause(cparams);
    const { rows } = await req.db.query(
      `SELECT *,
              (SELECT cs.source FROM anvatrix.customer_sources cs
                 WHERE cs.customer_id = customers.id
                 ORDER BY cs.is_last_touch DESC, cs.captured_at DESC LIMIT 1) AS source,
              (SELECT u.name FROM anvatrix.users u WHERE u.id = customers.assigned_agent_id) AS assigned_agent_name
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}`,
      cparams
    );
    const customer = rows[0];
    if (!customer) return res.status(404).json({ error: 'not_found' });

    const [sources, transitions, tasks, win] = await Promise.all([
      req.db.query(
        `SELECT * FROM anvatrix.customer_sources
          WHERE tenant_id = $1 AND customer_id = $2
          ORDER BY captured_at DESC`,
        [tenantId, id]
      ),
      req.db.query(
        `SELECT * FROM anvatrix.customer_stage_transitions
          WHERE tenant_id = $1 AND customer_id = $2
          ORDER BY changed_at DESC
          LIMIT 50`,
        [tenantId, id]
      ),
      // Customer already scope-gated above, so all of its tasks are safe to surface
      // (open first, then soonest-due) for the 360° panel.
      req.db.query(
        `SELECT id, title, type, status, due_at, completed_at, assigned_to_user_id, created_at
           FROM anvatrix.tasks
          WHERE tenant_id = $1 AND customer_id = $2
          ORDER BY (status IN ('completed','cancelled')) ASC, due_at ASC NULLS LAST, created_at DESC
          LIMIT 50`,
        [tenantId, id]
      ),
      // WhatsApp 24h service window (Day 75): DERIVED from the latest inbound WhatsApp (no stored
      // column). customer_communications is present from Day 71 onward (no .catch — a bare .catch on
      // this shared-txn client would poison the transaction; a genuine absence is a real 500).
      req.db.query(
        `SELECT MAX(created_at) AS last_inbound,
                MAX(created_at) + INTERVAL '24 hours' AS expires_at,
                GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (MAX(created_at) + INTERVAL '24 hours' - now())) / 60))::int AS minutes_remaining
           FROM anvatrix.customer_communications
          WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp' AND direction = 'inbound'
            AND created_at >= now() - INTERVAL '24 hours'`,
        [tenantId, id]
      ),
    ]);

    const w = win.rows[0];
    const whatsappWindow = w && w.last_inbound
      ? { open: true, last_inbound_at: w.last_inbound, expires_at: w.expires_at, minutes_remaining: w.minutes_remaining }
      : { open: false, last_inbound_at: null, expires_at: null, minutes_remaining: 0 };

    return res.json({
      customer,
      sources: sources.rows,
      stage_transitions: transitions.rows,
      tasks: tasks.rows,
      // The WhatsApp 24h service window (Day 75) — a live-countdown chip on CustomerDetailPage.
      whatsapp_window: whatsappWindow,
      // Stable forward-compatible shape for Day-13 CustomerDetailPage:
      recent_communications: [], // comms tables land in Phase 2 (Day 76 thread)
    });
  } catch (e) {
    return next(e);
  }
});

// ── Day-78 consent (T1/T4) — the SINGLE consent read/write surface ─────────────
// Distinct two-segment paths (`/:id/consent`), so they never collide with `/:id`.
const CONSENT_FIELD = z.enum([
  'whatsapp_promo', 'whatsapp_txn', 'sms_promo', 'sms_txn', 'email_promo', 'email_txn', 'call',
  'do_not_contact',
]);
const consentPatchSchema = z
  .object({
    channel: CONSENT_FIELD,
    granted: z.boolean(), // ALWAYS the permissive direction (true = opted-in / contactable)
    // Restricted to the consent_audit_log CHECK values — a free-form string would 23514-crash the
    // audit INSERT. The UI only ever sends 'ui'; an invalid value now cleanly 400s (not a 500).
    source: z.enum(['ui', 'whatsapp_stop', 'bulk_import', 'system']).optional(),
  })
  .strict();

// GET /v1/customers/:id/consent — the 7 channel booleans + do_not_contact (live gate values)
// merged with the latest consent_audit_log row per channel (timestamp + human source for the UI).
router.get('/:id/consent', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const { id } = req.params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    const cparams = [tenantId, id];
    const cscope = req.scope.customerClause(cparams);
    const { rows } = await req.db.query(
      `SELECT consent_whatsapp_promo, consent_whatsapp_txn, consent_sms_promo, consent_sms_txn,
              consent_email_promo, consent_email_txn, consent_call, do_not_contact,
              consent_status, consent_logged_at, phone_e164, email
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}`,
      cparams,
    );
    const c = rows[0];
    if (!c) return res.status(404).json({ error: 'not_found' });

    // Latest audit row per channel (guarded → {} pre-migration). source distinguishes a customer
    // STOP ('whatsapp_stop') from an agent toggle ('ui') from a bulk import ('bulk_import').
    const audit = {};
    if (await consentManager.auditReady(req.db)) {
      const { rows: ar } = await req.db.query(
        `SELECT DISTINCT ON (channel) channel, action, source, effective_at
           FROM anvatrix.consent_audit_log
          WHERE tenant_id = $1 AND customer_id = $2 AND channel IS NOT NULL
          ORDER BY channel, created_at DESC`,
        [tenantId, id],
      );
      for (const r of ar) audit[r.channel] = { action: r.action, source: r.source, at: r.effective_at };
    }
    return res.json({
      channels: {
        whatsapp_promo: c.consent_whatsapp_promo, whatsapp_txn: c.consent_whatsapp_txn,
        sms_promo: c.consent_sms_promo, sms_txn: c.consent_sms_txn,
        email_promo: c.consent_email_promo, email_txn: c.consent_email_txn, call: c.consent_call,
      },
      do_not_contact: c.do_not_contact,
      has_phone: !!c.phone_e164,
      has_email: !!c.email,
      consent_logged_at: c.consent_logged_at,
      audit,
    });
  } catch (e) {
    return next(e);
  }
});

// PATCH /v1/customers/:id/consent — the SINGLE consent write path. RBAC (D4): granting
// (granted=true) is admin/super_admin only; withdrawal (granted=false) is open to every role
// that can already see this customer (DPDP: withdrawal must be as easy as giving). idempotency
// (Idempotency-Key) guards against double-tap duplicate audit rows. applyConsent does the atomic
// twin-write (boolean + consent_status[cat] + consent_logged_at + audit) in this tenant txn.
router.patch('/:id/consent', authRequired, tenantContext, applyScope, idempotency, async (req, res, next) => {
  const { id } = req.params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const parsed = consentPatchSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const { channel, granted, source } = parsed.data;
  const tenantId = req.auth.tenantId;

  if (granted && !['super_admin', 'admin'].includes(req.auth.role)) {
    return res.status(403).json({ error: 'consent_grant_requires_admin' });
  }
  try {
    // Scope-gate + lock the row (serialize concurrent consent writes; confirm visibility).
    const cparams = [tenantId, id];
    const cscope = req.scope.customerClause(cparams);
    const cur = await req.db.query(
      `SELECT id FROM anvatrix.customers
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}
        FOR UPDATE`,
      cparams,
    );
    if (cur.rows.length === 0) return res.status(404).json({ error: 'not_found' });

    await consentManager.applyConsent(req.db, {
      tenantId, customerId: id, channel, granted,
      source: source || 'ui',
      ip: req.ip || null, userAgent: req.get('user-agent') || null, changedBy: req.auth.userId,
    });

    const { rows } = await req.db.query(
      `SELECT consent_whatsapp_promo, consent_whatsapp_txn, consent_sms_promo, consent_sms_txn,
              consent_email_promo, consent_email_txn, consent_call, do_not_contact
         FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2`,
      [tenantId, id],
    );
    const c = rows[0];
    return res.json({
      ok: true,
      channels: {
        whatsapp_promo: c.consent_whatsapp_promo, whatsapp_txn: c.consent_whatsapp_txn,
        sms_promo: c.consent_sms_promo, sms_txn: c.consent_sms_txn,
        email_promo: c.consent_email_promo, email_txn: c.consent_email_txn, call: c.consent_call,
      },
      do_not_contact: c.do_not_contact,
    });
  } catch (e) {
    return next(e);
  }
});

// ── PATCH /v1/customers/:id ────────────────────────────────────────────────--
router.patch('/:id', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const { id } = req.params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });

  const parsed = patchSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  // stage_change_reason is request-only metadata — pull it out so it is NEVER
  // written as a customers column (a non-existent column would throw 42703).
  const { stage_change_reason: stageReason, ...data } = parsed.data;

  // ── Day-18 T1: lifecycle-change hook. When the patch changes lifecycle_stage,
  // lock the row, enforce the backward-reason rule, and capture the before-image
  // (so we can reset the SLA dwell clock + dedupe flag and append a history row). ──
  // Day-18 lifecycle move AND Day-107 lead.assigned both need the BEFORE-image under a row lock.
  // An assignment-only PATCH took NO lock before Day 107 → two concurrent reassignments could both
  // read the same old assignee and both fire lead.assigned (double-notify + lost-update TOCTOU).
  // Lock ONCE when EITHER lifecycle_stage OR assigned_agent_id is being changed.
  let lifecycleMove = null; // { from, to, prevEnteredAt } when lifecycle_stage actually changes
  let assignmentChange = null; // { oldAssignee } when assigned_agent_id is in the patch
  if ('lifecycle_stage' in data || 'assigned_agent_id' in data) {
    const cparams = [req.auth.tenantId, id];
    const cscope = req.scope.customerClause(cparams);
    const cur = await req.db.query(
      `SELECT lifecycle_stage, stage_entered_at, assigned_agent_id FROM anvatrix.customers
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}
        FOR UPDATE`,
      cparams
    );
    if (cur.rows.length === 0) return res.status(404).json({ error: 'not_found' });
    if ('assigned_agent_id' in data) {
      assignmentChange = { oldAssignee: cur.rows[0].assigned_agent_id };
    }
    if ('lifecycle_stage' in data) {
      const from = cur.rows[0].lifecycle_stage;
      const to = data.lifecycle_stage;
      if (from !== to) {
        if (isBackwardLifecycle(from, to) && (!stageReason || stageReason.trim() === '')) {
          return res.status(400).json({ error: 'stage_change_reason_required', from, to });
        }
        lifecycleMove = { from, to, prevEnteredAt: cur.rows[0].stage_entered_at };
      }
    }
  }

  const sets = [];
  const params = [];
  const setP = (col, val) => { params.push(val); sets.push(`${col} = $${params.length}`); };
  const setJson = (col, obj) => { params.push(JSON.stringify(obj)); sets.push(`${col} = $${params.length}::jsonb`); };

  // phone/email → canonical columns (re-normalized). null clears them.
  if ('phone' in data) {
    if (data.phone == null || String(data.phone).trim() === '') {
      setP('phone_e164', null); setP('phone_type', null);
    } else {
      const p = normalizePhone(data.phone);
      if (!p) return res.status(400).json({ error: 'invalid_phone' });
      setP('phone_e164', p.e164); setP('phone_type', p.type);
    }
  }
  if ('email' in data) {
    if (data.email == null || String(data.email).trim() === '') {
      setP('email', null); setP('email_normalized', null);
    } else {
      const e = normalizeEmail(data.email);
      if (!e) return res.status(400).json({ error: 'invalid_email' });
      setP('email', String(data.email).trim().toLowerCase()); setP('email_normalized', e);
    }
  }

  // Typed custom_fields: validate + coerce against the tenant's industry template (§7.23).
  // Handled before the loop (it's async) — only when the patch touches custom_fields.
  if ('custom_fields' in data) {
    const { rows: tind } = await req.db.query(
      'SELECT industry FROM anvatrix.tenants WHERE id = $1', [req.auth.tenantId]);
    const defs = await getFieldDefsForTenant(
      req.db, req.auth.tenantId, tind.length ? tind[0].industry : null);
    const cf = validateAgainstDefs(defs, data.custom_fields);
    if (!cf.ok) return res.status(400).json({ error: 'invalid_custom_fields', details: cf.errors });
    setJson('custom_fields', cf.value);
  }

  // Re-assigning a lead to a deactivated / cross-tenant user swallows it — block
  // it (a null assignee = deliberate unassign, allowed).
  if ('assigned_agent_id' in data && data.assigned_agent_id != null) {
    const bad = await invalidAssignee(req.db, req.auth.tenantId, data.assigned_agent_id);
    if (bad) return res.status(400).json({ error: bad });
  }

  for (const [col, val] of Object.entries(data)) {
    if (col === 'phone' || col === 'email' || col === 'custom_fields') continue; // handled above
    setP(col, val);
  }

  if (sets.length === 0) return res.status(400).json({ error: 'empty_patch' });
  sets.push('updated_at = now()');

  // Day-18: on an actual lifecycle move, re-arm the SLA window for the new stage
  // (fresh dwell clock + cleared dedupe flag) and stamp won_at/lost_at/lost_reason
  // to match POST /:id/stage. Only on a real change (from !== to). The sla_alert_at
  // reset is gated on the column existing (pre-migration safety — see slaColumnsReady).
  const slaReady = lifecycleMove ? await slaColumnsReady(req.db) : false;
  if (lifecycleMove) {
    sets.push('stage_entered_at = now()');
    if (slaReady) sets.push('sla_alert_at = NULL');
    if (lifecycleMove.to === 'won') sets.push('won_at = now()');
    if (lifecycleMove.to === 'lost') {
      sets.push('lost_at = now()');
      params.push(stageReason); sets.push(`lost_reason = $${params.length}`);
    }
  }

  params.push(req.auth.tenantId, id);
  const tenantIdx = params.length - 1;
  const idIdx = params.length;
  const scopeClause = req.scope.customerClause(params);

  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.customers SET ${sets.join(', ')}
        WHERE tenant_id = $${tenantIdx} AND id = $${idIdx} AND deleted_at IS NULL${scopeClause ? ` AND ${scopeClause}` : ''}
        RETURNING *`,
      params
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });

    // Append the lifecycle-keyed history row (UUID stage cols left NULL — a lifecycle
    // PATCH carries no pipeline stage). Same tenant txn → atomic with the UPDATE.
    // Gated on the from_lifecycle/to_lifecycle columns existing (Day-18 migration).
    if (lifecycleMove && slaReady) {
      await req.db.query(
        `INSERT INTO anvatrix.customer_stage_transitions
           (tenant_id, customer_id, from_lifecycle, to_lifecycle, duration_ms, changed_by, reason)
         VALUES ($1, $2, $3, $4,
                 CASE WHEN $5::timestamptz IS NULL THEN NULL
                      ELSE (EXTRACT(EPOCH FROM (now() - $5::timestamptz)) * 1000)::bigint END,
                 $6, $7)`,
        [req.auth.tenantId, id, lifecycleMove.from, lifecycleMove.to,
         lifecycleMove.prevEnteredAt, req.auth.userId, stageReason || null]
      );
    }
    // Day-107 lead.assigned producer. Fire ONLY on a real assignee change to a different,
    // non-null user — using the COMMITTED RETURNING value, never the request body (the scope
    // clause or a COALESCE could differ). Placed HERE, after the successful UPDATE + 404 guard,
    // because tenantContext COMMITs on any status < 500 and then drains req.afterCommit: a notify
    // on an earlier 4xx/validation path would leak an orphan row + a real push for an assignment
    // that never happened. dispatch self-suppresses the actor's own push; notifySafe isolates it.
    if (assignmentChange) {
      const newAssignee = rows[0].assigned_agent_id;
      if (newAssignee && newAssignee !== assignmentChange.oldAssignee) {
        await notifySafe(req, () =>
          notifyLeadAssigned(req, { recipients: [newAssignee], customer: rows[0] })
        );
        // Day 121 — automation domain trigger. DISTINCT from the lead.assigned NOTIFICATION
        // above (eventTypes.js): this is a bus event a future rule engine acts on.
        await eventBus.emit(req, {
          eventType: 'customer.assigned',
          entityType: 'customer',
          entityId: rows[0].id,
          payload: { assigned_agent_id: newAssignee, previous_agent_id: assignmentChange.oldAssignee },
        });
      }
    }
    // Day 121 — lifecycle-move trigger (mirrors the history row written above). Placed here,
    // after the UPDATE + 404 guard, for the SAME 4xx-COMMIT reason as the lead.assigned producer.
    if (lifecycleMove) {
      await eventBus.emit(req, {
        eventType: 'customer.stage_changed',
        entityType: 'customer',
        entityId: rows[0].id,
        payload: { kind: 'lifecycle', from: lifecycleMove.from, to: lifecycleMove.to },
      });
    }
    return res.json({ customer: rows[0] });
  } catch (e) {
    if (e.code === '23505') return res.status(409).json({ error: 'duplicate', field: 'phone' });
    return next(e);
  }
});

// ── DELETE /v1/customers/sample  (bulk-clear the seeded demo leads · Day 37) ───
// Soft-deletes every lead carrying the reserved custom_fields._sample marker that
// applyTemplate set. Admin-tier only. Registered BEFORE /:id so "sample" is never
// matched as a customer id. RLS (tenantContext) already confines it to this tenant.
router.delete('/sample', authRequired, requireRole('super_admin', 'admin'), tenantContext, async (req, res, next) => {
  try {
    const { rowCount } = await req.db.query(
      `UPDATE anvatrix.customers
          SET deleted_at = now(), updated_at = now()
        WHERE tenant_id = $1
          AND deleted_at IS NULL
          AND custom_fields @> '{"_sample": true}'::jsonb`,
      [req.auth.tenantId]
    );
    (req.log || console).info?.({ deleted: rowCount, by: req.auth.userId }, '[customers] sample data cleared');
    return res.json({ ok: true, deleted: rowCount });
  } catch (e) {
    return next(e);
  }
});

// ── DELETE /v1/customers/:id  (soft delete) ────────────────────────────────--
router.delete('/:id', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const { id } = req.params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const params = [req.auth.tenantId, id];
  const scopeClause = req.scope.customerClause(params);
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.customers
          SET deleted_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${scopeClause ? ` AND ${scopeClause}` : ''}
        RETURNING id`,
      params
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    (req.log || console).info?.({ customerId: id, by: req.auth.userId }, '[customers] soft-deleted');
    return res.json({ ok: true, id });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/customers/:id/stage  (atomic pipeline-stage transition · §6.2/§7.5) ──
// Moves the customer to a new pipeline stage, appends an immutable history row
// (from→to, dwell time, who, why), and — when the target is a won/lost stage —
// reflects that on the customer (lifecycle_stage + won_at/lost_at). The history
// INSERT and the customer UPDATE run inside the request's tenant txn (tenantContext),
// so they commit together or roll back together — never a half-applied move.
const stageSchema = z.object({
  to_stage_id: z.string().uuid(),
  reason: z.string().max(500).optional(),
  lifecycle_stage: z.enum(LIFECYCLE).optional(), // explicit override (else derived from stage_type)
});

router.post('/:id/stage', authRequired, tenantContext, applyScope, idempotency, async (req, res, next) => {
  const { id } = req.params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });

  const parsed = stageSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { to_stage_id, reason, lifecycle_stage } = parsed.data;
  const tenantId = req.auth.tenantId;

  try {
    // Lock the customer for the txn so two concurrent moves can't race on the
    // stage_entered_at / dwell math. Scope-gated (a 'not visible' customer → 404).
    const cparams = [tenantId, id];
    const cscope = req.scope.customerClause(cparams);
    const cur = await req.db.query(
      `SELECT id, stage_id, stage_entered_at, pipeline_id, lifecycle_stage
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}
        FOR UPDATE`,
      cparams
    );
    const customer = cur.rows[0];
    if (!customer) return res.status(404).json({ error: 'not_found' });

    // Target stage must belong to this tenant. Its stage_type lets a move into a
    // won/lost column update the customer's coarse lifecycle bucket automatically.
    const st = await req.db.query(
      `SELECT id, pipeline_id, stage_type FROM anvatrix.pipeline_stages
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, to_stage_id]
    );
    const stage = st.rows[0];
    if (!stage) return res.status(400).json({ error: 'invalid_stage' });

    // No-op: already in this stage. Don't write a phantom zero-dwell history row.
    if (customer.stage_id === to_stage_id) {
      return res.status(200).json({ customer, changed: false });
    }

    // Append history. dwell = time since entering the prior stage (NULL on first move).
    await req.db.query(
      `INSERT INTO anvatrix.customer_stage_transitions
         (tenant_id, customer_id, from_stage_id, to_stage_id, duration_ms, changed_by, reason)
       VALUES ($1, $2, $3, $4,
               CASE WHEN $5::timestamptz IS NULL THEN NULL
                    ELSE (EXTRACT(EPOCH FROM (now() - $5::timestamptz)) * 1000)::bigint END,
               $6, $7)`,
      [tenantId, id, customer.stage_id, to_stage_id, customer.stage_entered_at, req.auth.userId, reason || null]
    );

    // Reflect on the customer. lifecycle: explicit body wins; else derive won/lost
    // from the target stage type; else leave the coarse bucket untouched.
    const derivedLifecycle =
      lifecycle_stage ||
      (stage.stage_type === 'won' ? 'won' : stage.stage_type === 'lost' ? 'lost' : null);

    // Reset the SLA dwell-dedupe flag on the stage entry — gated on the column
    // existing (Day-18 migration; safe before it lands).
    const slaReset = (await slaColumnsReady(req.db)) ? 'sla_alert_at = NULL,' : '';
    const upd = await req.db.query(
      `UPDATE anvatrix.customers
          SET stage_id         = $3,
              pipeline_id      = COALESCE($4, pipeline_id),
              stage_entered_at = now(),
              ${slaReset}
              lifecycle_stage  = COALESCE($5, lifecycle_stage),
              won_at           = CASE WHEN $5 = 'won'  THEN now() ELSE won_at  END,
              lost_at          = CASE WHEN $5 = 'lost' THEN now() ELSE lost_at END,
              updated_at       = now()
        WHERE tenant_id = $1 AND id = $2
        RETURNING *`,
      [tenantId, id, to_stage_id, stage.pipeline_id, derivedLifecycle]
    );

    // Day 121 — pipeline stage-move trigger. NOT reached on the no-op branch (already in
    // this stage → returned changed:false above). payload.kind separates it from a lifecycle
    // move so a future rule can target either. Emitted on the COMMITTED upd row.
    await eventBus.emit(req, {
      eventType: 'customer.stage_changed',
      entityType: 'customer',
      entityId: id,
      payload: {
        kind: 'pipeline',
        from_stage_id: customer.stage_id,
        to_stage_id,
        lifecycle_stage: derivedLifecycle || null,
      },
    });
    return res.status(200).json({ customer: upd.rows[0], changed: true });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/customers/:id/tasks  (create a follow-up task on a customer · §7.5) ──
const createTaskSchema = z.object({
  title: z.string().trim().min(1).max(200),
  type: z.enum(TASK_TYPES).optional(),
  description: z.string().max(5000).optional(),
  due_at: z.coerce.date().optional(),
  assigned_to_user_id: z.string().uuid().optional(),
  status: z.enum(TASK_STATUS).optional(),
});

router.post('/:id/tasks', authRequired, tenantContext, applyScope, idempotency, async (req, res, next) => {
  const { id } = req.params;
  if (!/^[0-9a-f-]{36}$/i.test(id)) return res.status(400).json({ error: 'invalid_id' });

  const parsed = createTaskSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const data = parsed.data;
  const tenantId = req.auth.tenantId;

  try {
    // Customer must exist AND be visible to the caller before we hang a task off it.
    const cparams = [tenantId, id];
    const cscope = req.scope.customerClause(cparams);
    const c = await req.db.query(
      `SELECT id, assigned_agent_id FROM anvatrix.customers
        WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${cscope ? ` AND ${cscope}` : ''}`,
      cparams
    );
    const customer = c.rows[0];
    if (!customer) return res.status(404).json({ error: 'not_found' });

    // Assignee default: explicit > the customer's owner > the creator. Never NULL, so
    // the task is always actionable and shows up in someone's "my tasks" list.
    const assignee = data.assigned_to_user_id || customer.assigned_agent_id || req.auth.userId;

    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.tasks
         (tenant_id, customer_id, assigned_to_user_id, title, type, description, due_at, status, created_by)
       VALUES ($1, $2, $3, $4, $5, $6, $7, COALESCE($8::anvatrix.task_status, 'pending'), $9)
       RETURNING *`,
      [tenantId, id, assignee, data.title, data.type || null, data.description || null,
       data.due_at || null, data.status || null, req.auth.userId]
    );
    const task = rows[0];

    // Creating a task for a lead IS working it, so it must not keep sitting in the New bucket.
    // Same tenant txn as the task itself, and a no-op unless the lead is still at 'lead'.
    await markLeadWorked(req.db, {
      tenantId, customerId: id, trigger: 'task', actorId: req.auth.userId,
    });

    // Day 17 — schedule reminders inside the SAME tenant txn so they commit
    // atomically with the task (a 5xx rolls both back). No-op when no due_at.
    await require('../services/reminders').schedule(req.db, task);

    // The lead's "Next follow-up" follows its open tasks (same txn as the task itself).
    await require('../services/followUpSync').syncNextFollowUp(req.db, tenantId, id);

    // Day 121 — task.created trigger. (Task CREATION lives HERE on the customer, NOT in
    // tasks.js, which only has GET + PATCH.) Emitted after the INSERT + reminders, before 201.
    await eventBus.emit(req, {
      eventType: 'task.created',
      entityType: 'task',
      entityId: task.id,
      payload: {
        customer_id: id,
        title: task.title,
        type: task.type,
        assigned_to_user_id: task.assigned_to_user_id,
        due_at: task.due_at,
      },
    });
    return res.status(201).json({ task });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
