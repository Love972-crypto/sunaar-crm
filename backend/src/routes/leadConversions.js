// ============================================================================
// Conversion Details ("the bill") of a Won lead — 20-Dec-2026, owner request.
// ============================================================================
//   GET  /v1/customers/:id/conversions   the lead's conversions (oldest first) + the showroom list
//   POST /v1/customers/:id/conversions   record one (a lead may carry several)
//
// Mirrors the old site's Conversion Details form: once a lead is Won the person working it
// records what was sold —
//   • always:            the showroom's Customer ID, the 10-digit mobile that ID was made with,
//                        and the showroom (a branch);
//   • Kitty / Both:      one or more (group no, account no, amount) + the enrolment date;
//   • Purchase / Both:   one or more (invoice number, amount) + the bill date (never in the future);
//   • optionally:        a Bill URL (a link — the old site had no file upload either).
// The two totals are always the server's own sum of the lines, never a number the client sent.
//
// Who: anyone who can SEE the lead (authRequired → tenantContext → applyScope: an agent their
// own leads, a manager their branch's, admin tier all). A lead the caller cannot see is a 404,
// exactly like the rest of /v1/customers/:id/*.
//
// Append-only: there is no update or delete, so the rows stay the record of what was entered
// (the incentive calculation reads them). customers.deal_value is kept equal to the lead's
// total converted amount in the same transaction, so the existing Won-value reports fill in.
//
// The table arrives with db/migrate-lead-conversions.sql. Until that has run the list answers
// with `available: false` (and an empty list) and a save answers 503 — never a 500 on the lead's page.

const express = require('express');
const { z } = require('zod');

const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { applyScope } = require('../middleware/scope');
const { idempotency } = require('../middleware/idempotency');

const router = express.Router();

const UUID_RE = /^[0-9a-f-]{36}$/i;
const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const TYPES = ['kitty', 'purchase', 'both'];
const MAX_LINES = 20;
const MAX_AMOUNT = 999999999999; // fits NUMERIC(14,2)

const text = (max) => z.string().trim().min(1).max(max);
const amount = z.number().positive().max(MAX_AMOUNT);
// A real calendar date, not just the shape (2026-02-31 is refused).
const isoDate = z.string().regex(ISO_DATE).refine((s) => {
  const d = new Date(`${s}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === s;
});

const createSchema = z.object({
  conversion_type: z.enum(TYPES),
  store_customer_id: text(60),
  customer_mobile: z.string().trim().regex(/^[0-9]{10}$/),
  branch_id: z.string().uuid(),
  kitty_entries: z.array(z.object({
    group_no: text(60),
    account_no: text(60),
    amount,
  }).strict()).max(MAX_LINES).optional().default([]),
  kitty_enrolment_date: isoDate.nullable().optional(),
  invoices: z.array(z.object({
    number: text(60),
    amount,
  }).strict()).max(MAX_LINES).optional().default([]),
  bill_date: isoDate.nullable().optional(),
  bill_url: z.string().trim().max(500).url().refine((u) => /^https?:\/\//i.test(u)).nullable().optional(),
}).strict();

// The per-type rules of the form, as field → reason (so the app can point at the field).
function typeProblems(d) {
  const problems = {};
  const kitty = d.conversion_type === 'kitty' || d.conversion_type === 'both';
  const purchase = d.conversion_type === 'purchase' || d.conversion_type === 'both';
  if (kitty) {
    if (d.kitty_entries.length === 0) problems.kitty_entries = 'required';
    if (!d.kitty_enrolment_date) problems.kitty_enrolment_date = 'required';
  } else {
    if (d.kitty_entries.length > 0) problems.kitty_entries = 'not_for_this_type';
    if (d.kitty_enrolment_date) problems.kitty_enrolment_date = 'not_for_this_type';
  }
  if (purchase) {
    if (d.invoices.length === 0) problems.invoices = 'required';
    if (!d.bill_date) problems.bill_date = 'required';
    const seen = new Set();
    for (const inv of d.invoices) {
      const key = inv.number.toLowerCase();
      if (seen.has(key)) problems.invoices = 'duplicate_invoice_number';
      seen.add(key);
    }
  } else {
    if (d.invoices.length > 0) problems.invoices = 'not_for_this_type';
    if (d.bill_date) problems.bill_date = 'not_for_this_type';
  }
  return problems;
}

// Money: sum in paise so 0.1 + 0.2 style float drift can never reach the stored total.
const toPaise = (n) => Math.round(Number(n) * 100);
const sumAmount = (lines) => lines.reduce((acc, l) => acc + toPaise(l.amount), 0) / 100;

const dateOnly = (v) => {
  if (v == null) return null;
  if (typeof v === 'string') return v.slice(0, 10);
  // pg returns DATE as a local-midnight Date; format its LOCAL parts (never toISOString, which
  // would shift the day in a timezone ahead of UTC).
  const p = (n) => String(n).padStart(2, '0');
  return `${v.getFullYear()}-${p(v.getMonth() + 1)}-${p(v.getDate())}`;
};

function shape(r) {
  return {
    id: r.id,
    customer_id: r.customer_id,
    conversion_type: r.conversion_type,
    store_customer_id: r.store_customer_id,
    customer_mobile: r.customer_mobile,
    branch_id: r.branch_id,
    showroom_code: r.showroom_code || null,
    showroom_name: r.showroom_name,
    kitty_entries: r.kitty_entries || [],
    kitty_amount: Number(r.kitty_amount),
    kitty_enrolment_date: dateOnly(r.kitty_enrolment_date),
    invoices: r.invoices || [],
    purchase_amount: Number(r.purchase_amount),
    bill_date: dateOnly(r.bill_date),
    bill_url: r.bill_url,
    total_amount: (toPaise(r.kitty_amount) + toPaise(r.purchase_amount)) / 100,
    agent_id: r.agent_id,
    agent_name: r.agent_name || null,
    recorded_by: r.recorded_by,
    recorded_by_name: r.recorded_by_name || null,
    created_at: r.created_at,
  };
}

const SELECT_SQL = `
  SELECT lc.*, b.code AS showroom_code, ag.name AS agent_name, rb.name AS recorded_by_name
    FROM anvatrix.lead_conversions lc
    LEFT JOIN anvatrix.branches b ON b.id = lc.branch_id AND b.tenant_id = lc.tenant_id
    LEFT JOIN anvatrix.users ag   ON ag.id = lc.agent_id AND ag.tenant_id = lc.tenant_id
    LEFT JOIN anvatrix.users rb   ON rb.id = lc.recorded_by AND rb.tenant_id = lc.tenant_id`;

// The lead, only if the caller may see it. `lock` serialises two saves for the same lead so the
// deal_value roll-up below can never lose one of them.
async function visibleLead(req, id, { lock = false } = {}) {
  const params = [req.auth.tenantId, id];
  const scope = req.scope.customerClause(params);
  const { rows } = await req.db.query(
    `SELECT id, lifecycle_stage, assigned_agent_id
       FROM anvatrix.customers
      WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL${scope ? ` AND ${scope}` : ''}
      ${lock ? 'FOR UPDATE' : ''}`,
    params
  );
  return rows[0] || null;
}

async function tableReady(db) {
  const { rows } = await db.query(`SELECT to_regclass('anvatrix.lead_conversions') IS NOT NULL AS ready`);
  return rows[0].ready === true;
}

// ── GET /v1/customers/:id/conversions ─────────────────────────────────────────
router.get('/:id/conversions', authRequired, tenantContext, applyScope, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  const tenantId = req.auth.tenantId;
  try {
    const lead = await visibleLead(req, id);
    if (!lead) return res.status(404).json({ error: 'not_found' });

    const available = await tableReady(req.db);
    const data = available
      ? (await req.db.query(
          `${SELECT_SQL} WHERE lc.tenant_id = $1 AND lc.customer_id = $2 ORDER BY lc.created_at, lc.id`,
          [tenantId, id]
        )).rows.map(shape)
      : [];

    // The Showroom dropdown. Listed here (not via GET /v1/branches, which is manager-and-up)
    // because every agent who can record a conversion needs it.
    const showrooms = (await req.db.query(
      `SELECT id, code, name FROM anvatrix.branches
        WHERE tenant_id = $1 AND is_active = TRUE
        ORDER BY name, id`,
      [tenantId]
    )).rows;

    return res.json({
      data,
      showrooms,
      available,
      // The form opens only for a Won lead (owner decision, 20-Dec-2026).
      can_record: available && lead.lifecycle_stage === 'won',
      lifecycle_stage: lead.lifecycle_stage,
    });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/customers/:id/conversions ────────────────────────────────────────
router.post('/:id/conversions', authRequired, tenantContext, applyScope, idempotency, async (req, res, next) => {
  const { id } = req.params;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });

  const parsed = createSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const data = parsed.data;
  const problems = typeProblems(data);
  if (Object.keys(problems).length > 0) {
    return res.status(400).json({ error: 'invalid_body', details: { fieldErrors: problems } });
  }
  const tenantId = req.auth.tenantId;

  try {
    if (!(await tableReady(req.db))) {
      return res.status(503).json({ error: 'conversions_unavailable' });
    }

    const lead = await visibleLead(req, id, { lock: true });
    if (!lead) return res.status(404).json({ error: 'not_found' });
    if (lead.lifecycle_stage !== 'won') return res.status(409).json({ error: 'lead_not_won' });

    const br = await req.db.query(
      `SELECT id, name FROM anvatrix.branches WHERE tenant_id = $1 AND id = $2 AND is_active = TRUE`,
      [tenantId, data.branch_id]
    );
    if (br.rows.length === 0) return res.status(400).json({ error: 'invalid_showroom' });

    // A bill cannot be dated after today — "today" being the company's own calendar day.
    if (data.bill_date) {
      const { rows } = await req.db.query(
        `SELECT $2::date > (now() AT TIME ZONE COALESCE(NULLIF(t.settings->>'timezone', ''), 'Asia/Kolkata'))::date AS future
           FROM anvatrix.tenants t WHERE t.id = $1`,
        [tenantId, data.bill_date]
      );
      if (rows[0] && rows[0].future) return res.status(400).json({ error: 'bill_date_in_future' });
    }

    const ins = await req.db.query(
      `INSERT INTO anvatrix.lead_conversions
         (tenant_id, customer_id, branch_id, showroom_name, conversion_type, store_customer_id,
          customer_mobile, kitty_entries, kitty_amount, kitty_enrolment_date, invoices,
          purchase_amount, bill_date, bill_url, agent_id, recorded_by)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9, $10, $11::jsonb, $12, $13, $14, $15, $16)
       RETURNING id`,
      [tenantId, id, data.branch_id, br.rows[0].name, data.conversion_type, data.store_customer_id,
       data.customer_mobile, JSON.stringify(data.kitty_entries), sumAmount(data.kitty_entries),
       data.kitty_enrolment_date || null, JSON.stringify(data.invoices), sumAmount(data.invoices),
       data.bill_date || null, data.bill_url || null, lead.assigned_agent_id, req.auth.userId]
    );

    // The lead's deal value = everything converted on it so far (same txn, under the lead lock).
    await req.db.query(
      `UPDATE anvatrix.customers c
          SET deal_value = (SELECT COALESCE(sum(lc.kitty_amount + lc.purchase_amount), 0)
                              FROM anvatrix.lead_conversions lc
                             WHERE lc.tenant_id = $1 AND lc.customer_id = $2),
              updated_at = now()
        WHERE c.tenant_id = $1 AND c.id = $2`,
      [tenantId, id]
    );

    const { rows } = await req.db.query(
      `${SELECT_SQL} WHERE lc.tenant_id = $1 AND lc.id = $2`,
      [tenantId, ins.rows[0].id]
    );
    return res.status(201).json({ conversion: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
module.exports._test = { createSchema, typeProblems, sumAmount };
