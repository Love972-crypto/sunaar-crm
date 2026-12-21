// ============================================================================
// CRM incentive + the Conversion report export — 20-Dec-2026, owner request.
// ============================================================================
//   GET /v1/incentives?month=YYYY-MM          the month's incentive per CRM user + every purchase
//                                             entry of that month with why it counted or not.
//                                             Owner/admin: the whole workspace (scope "all").
//                                             Anyone else: ONLY their own row and entries (scope
//                                             "mine") — 21-Dec-2026, owner request.
//   GET /v1/incentives/rules                  the rules in force (defaults until the owner saves)
//   PUT /v1/incentives/rules                  save them — the OWNER (super_admin) only
//   GET /v1/incentives/conversions/export     the old site's Conversion report CSV (?from=&to=)
//
// The incentive is CALCULATED, never stored: every read applies the rules (services/incentives.js)
// to the workspace's lead_conversions, so there is nothing to keep in step and no migration.
// The rules live in tenants.settings.incentive_rules (JSON, merged in SQL like every other setting).
//
// The whole-workspace money view, the rules endpoint and the CSV are owner/admin. Every other
// signed-in user can read GET /v1/incentives, and gets their own incentive only. The table arrives with
// db/migrate-lead-conversions.sql; until then every read answers `available: false`, never a 500.

const express = require('express');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const {
  validateRules, rulesFromSettings, classifyEntries, summarizeMonth, scopeToAgent, buildConversionCsv,
} = require('../services/incentives');

const router = express.Router();

const ADMIN = requireRole('super_admin', 'admin');
const OWNER = requireRole('super_admin');
const MONTH_RE = /^\d{4}-(0[1-9]|1[0-2])$/;
const DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const TZ_SQL = `COALESCE(NULLIF(t.settings->>'timezone', ''), 'Asia/Kolkata')`;

// The app's source labels (kept in step with reports.js SOURCE_PERF_LABELS / core/lead_source.dart).
const SOURCE_LABELS = {
  fb_lead_ads: 'Facebook',
  facebook_message: 'Facebook Messenger',
  instagram_dm: 'Instagram',
  web_form: 'Website',
  whatsapp_inbound: 'WhatsApp',
  google_sheets: 'Sheets',
  webhook: 'Webhook',
  manual: 'Manual',
  ui: 'Manual',
  excel_import: 'CSV import',
  bulk_import: 'CSV import',
  referral: 'Referral',
  phone_call: 'Phone',
  system: 'System',
};

async function tableReady(db) {
  const { rows } = await db.query(`SELECT to_regclass('anvatrix.lead_conversions') IS NOT NULL AS ready`);
  return rows[0].ready === true;
}

async function tenantInfo(db, tenantId) {
  const { rows } = await db.query(
    `SELECT t.settings, to_char(now() AT TIME ZONE ${TZ_SQL}, 'YYYY-MM') AS this_month
       FROM anvatrix.tenants t WHERE t.id = $1`,
    [tenantId]
  );
  return rows[0] || null;
}

// Every purchase entry of the workspace, oldest first — the duplicate rule is "for all time".
async function purchaseRows(db, tenantId) {
  const { rows } = await db.query(
    `SELECT lc.id, lc.customer_id, c.name AS lead_name, lc.agent_id, u.name AS agent_name, u.emp_code,
            COALESCE(b.code, lc.showroom_name) AS showroom_code, lc.store_customer_id, lc.customer_mobile,
            lc.purchase_amount, lc.invoices, to_char(lc.bill_date, 'YYYY-MM-DD') AS bill_date, lc.created_at
       FROM anvatrix.lead_conversions lc
       JOIN anvatrix.customers c ON c.id = lc.customer_id AND c.tenant_id = lc.tenant_id
       LEFT JOIN anvatrix.branches b ON b.id = lc.branch_id AND b.tenant_id = lc.tenant_id
       LEFT JOIN anvatrix.users u ON u.id = lc.agent_id AND u.tenant_id = lc.tenant_id
      WHERE lc.tenant_id = $1 AND lc.conversion_type IN ('purchase', 'both')
      ORDER BY lc.created_at, lc.id`,
    [tenantId]
  );
  return rows;
}

const publicRules = (r) => ({
  slabs: r.slabs,
  big_bill_tiers: r.big_bill_tiers,
  split_window_days: r.split_window_days,
  is_default: r.is_default === true,
});

// ── GET /v1/incentives ────────────────────────────────────────────────────────
router.get('/', authRequired, tenantContext, async (req, res, next) => {
  const asked = req.query.month;
  if (asked !== undefined && !MONTH_RE.test(String(asked))) {
    return res.status(400).json({ error: 'invalid_month' });
  }
  try {
    const info = await tenantInfo(req.db, req.auth.tenantId);
    if (!info) return res.status(404).json({ error: 'not_found' });
    const rules = rulesFromSettings(info.settings);
    const month = asked ? String(asked) : info.this_month;
    // Owner/admin see everyone; any other role sees only what is theirs.
    const mine = !['super_admin', 'admin'].includes(req.auth.role);
    const base = {
      month,
      rules: publicRules(rules),
      can_edit_rules: req.auth.role === 'super_admin',
      scope: mine ? 'mine' : 'all',
    };

    if (!(await tableReady(req.db))) {
      return res.json({
        ...base, available: false, agents: [], entries: [],
        totals: { entries: 0, customers: 0, big_bills: 0, removed: 0, bills: 0, amount: 0 },
      });
    }

    const all = classifyEntries(await purchaseRows(req.db, req.auth.tenantId), rules);
    const { agents, totals } = summarizeMonth(all, month, rules);
    // Where each counted entry lives, so a duplicate can say WHOSE bill it repeats.
    const byId = new Map(all.map((e) => [e.id, e]));
    const entries = all.filter((e) => e.month === month).map((e) => {
      const kept = byId.get(e.counted_entry_id);
      return {
        id: e.id,
        customer_id: e.customer_id,
        lead_name: e.lead_name,
        agent_id: e.agent_id,
        agent_name: e.agent_name,
        showroom_code: e.showroom_code,
        store_customer_id: e.store_customer_id,
        customer_mobile: e.customer_mobile,
        unique_id: e.unique_id,
        unique_id_2: e.unique_id_2,
        bill_date: e.bill_date,
        purchase_amount: e.purchase_amount,
        status: e.status,
        counted_bills: e.counted_bills,
        counted_value: e.counted_value,
        counted_bill_date: e.status === 'counted' ? null : e.counted_bill_date,
        counted_agent_name: e.status === 'counted' ? null : (kept && kept.agent_name) || null,
        counted_agent_id: e.status === 'counted' ? null : (kept && kept.agent_id) || null,
        created_at: e.created_at,
      };
    }).sort((a, b) => (a.bill_date || '').localeCompare(b.bill_date || '')
      || (new Date(a.created_at) - new Date(b.created_at)));

    if (mine) {
      return res.json({ ...base, available: true, ...scopeToAgent({ agents, entries }, req.auth.userId) });
    }
    // The id was only needed to scope a personal view; the workspace view keeps its old shape.
    const plain = entries.map(({ counted_agent_id: _id, ...e }) => e);
    return res.json({ ...base, available: true, agents, totals, entries: plain });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/incentives/rules ──────────────────────────────────────────────────
router.get('/rules', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const info = await tenantInfo(req.db, req.auth.tenantId);
    if (!info) return res.status(404).json({ error: 'not_found' });
    return res.json({ rules: publicRules(rulesFromSettings(info.settings)) });
  } catch (e) {
    return next(e);
  }
});

// ── PUT /v1/incentives/rules ──────────────────────────────────────────────────
// The whole rule set. Owner only: it changes what every CRM user is paid.
router.put('/rules', authRequired, tenantContext, OWNER, async (req, res, next) => {
  const v = validateRules(req.body);
  if (!v.rules) return res.status(400).json({ error: 'invalid_rules', detail: v.error });
  try {
    const { rows } = await req.db.query(
      `UPDATE anvatrix.tenants
          SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{incentive_rules}', $2::jsonb, true)
        WHERE id = $1
        RETURNING settings`,
      [req.auth.tenantId, JSON.stringify(v.rules)]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    return res.json({ rules: publicRules(rulesFromSettings(rows[0].settings)) });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/incentives/conversions/export ─────────────────────────────────────
// The old site's Conversion report CSV: every conversion entered between ?from and ?to (both
// optional, the workspace's own calendar days), one line per kitty / invoice.
router.get('/conversions/export', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { from, to } = req.query;
  for (const d of [from, to]) {
    if (d !== undefined && !DATE_RE.test(String(d))) return res.status(400).json({ error: 'invalid_date' });
  }
  if (from && to && String(from) > String(to)) return res.status(400).json({ error: 'invalid_range' });
  try {
    const records = !(await tableReady(req.db)) ? [] : (await req.db.query(
      `SELECT u.name AS agent_name, u.emp_code, c.name AS lead_name, c.phone_e164 AS phone, c.email::text AS email,
              c.city, c.notes,
              (SELECT cs.source FROM anvatrix.customer_sources cs
                WHERE cs.tenant_id = lc.tenant_id AND cs.customer_id = lc.customer_id
                ORDER BY cs.is_first_touch DESC, cs.captured_at LIMIT 1) AS source,
              lc.conversion_type, lc.store_customer_id, lc.customer_mobile,
              COALESCE(b.code, lc.showroom_name) AS showroom_code,
              lc.kitty_entries, to_char(lc.kitty_enrolment_date, 'YYYY-MM-DD') AS kitty_enrolment_date,
              lc.invoices, to_char(lc.bill_date, 'YYYY-MM-DD') AS bill_date, lc.bill_url,
              to_char(c.created_at AT TIME ZONE ${TZ_SQL}, 'YYYY-MM-DD') AS lead_created_on,
              to_char(lc.created_at AT TIME ZONE ${TZ_SQL}, 'YYYY-MM-DD') AS converted_on
         FROM anvatrix.lead_conversions lc
         JOIN anvatrix.tenants t ON t.id = lc.tenant_id
         JOIN anvatrix.customers c ON c.id = lc.customer_id AND c.tenant_id = lc.tenant_id
         LEFT JOIN anvatrix.branches b ON b.id = lc.branch_id AND b.tenant_id = lc.tenant_id
         LEFT JOIN anvatrix.users u ON u.id = lc.agent_id AND u.tenant_id = lc.tenant_id
        WHERE lc.tenant_id = $1
          AND ($2::date IS NULL OR (lc.created_at AT TIME ZONE ${TZ_SQL})::date >= $2::date)
          AND ($3::date IS NULL OR (lc.created_at AT TIME ZONE ${TZ_SQL})::date <= $3::date)
        ORDER BY lc.created_at, lc.id`,
      [req.auth.tenantId, from || null, to || null]
    )).rows.map((r) => ({ ...r, source: SOURCE_LABELS[r.source] || r.source || '' }));

    const today = new Date().toISOString().slice(0, 10);
    res.setHeader('Content-Type', 'text/csv; charset=utf-8');
    res.setHeader('Content-Disposition', `attachment; filename="conversion-report-${today}.csv"`);
    // A UTF-8 BOM so Excel on Windows reads ₹ and Hindi/Punjabi names correctly.
    return res.send(`\uFEFF${buildConversionCsv(records)}`);
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
