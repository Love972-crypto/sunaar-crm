// ============================================================================
// ERP link — the database side (23-Dec-2026, owner request).
// ============================================================================
// Keeps this company's mirror of the showroom ERP (erp_customers / erp_bills /
// erp_kitty_accounts) and puts a showroom bill on the right CRM person's account.
//
// The DECISION is services/erpBillMatch.js (no database). This file loads what that decision
// needs, and writes the result:
//
//   syncBills / syncCustomers / syncKitty   copy what erpSource read into the mirror
//   matchBills                              decide every unlocked bill in the window
//   creditBill / removeBill / voidConversion   the writes — used by the matcher AND by the
//                                           admin's own buttons (routes/erp.js)
//
// Every function takes the connection to use and the tenant id, and pins tenant_id in every
// statement: the sweeper passes adminPool (cross-tenant), a route passes req.db.
// ============================================================================

const { rulesFromSettings } = require('./incentives');
const { STATUS, isUsableMobile, decideBill, pickLead } = require('./erpBillMatch');

const TZ_SQL = `COALESCE(NULLIF(t.settings->>'timezone', ''), 'Asia/Kolkata')`;
const BATCH = 1000;
const NEVER = '9999-12-31';

const e164 = (mobile10) => `+91${mobile10}`;
const chunks = (list, size) => {
  const out = [];
  for (let i = 0; i < list.length; i += size) out.push(list.slice(i, i + size));
  return out;
};
const addDays = (ymd, n) => {
  const d = new Date(Date.UTC(Number(ymd.slice(0, 4)), Number(ymd.slice(5, 7)) - 1, Number(ymd.slice(8, 10)) + n));
  return d.toISOString().slice(0, 10);
};
const firstOfPreviousMonth = (ymd) => {
  const d = new Date(Date.UTC(Number(ymd.slice(0, 4)), Number(ymd.slice(5, 7)) - 2, 1));
  return d.toISOString().slice(0, 10);
};
const later = (a, b) => (a > b ? a : b);
const earlier = (a, b) => (a < b ? a : b);

// The company's rules, timezone and calendar day.
async function tenantInfo(db, tenantId) {
  const { rows } = await db.query(
    `SELECT t.settings, ${TZ_SQL} AS tz, to_char(now() AT TIME ZONE ${TZ_SQL}, 'YYYY-MM-DD') AS today
       FROM anvatrix.tenants t WHERE t.id = $1`,
    [tenantId]
  );
  if (!rows[0]) return null;
  const rules = rulesFromSettings(rows[0].settings);
  return {
    rules,
    tz: rows[0].tz,
    today: rows[0].today,
    // Bills are put on accounts from the first day of the month the "first month" rule starts.
    creditFrom: rules.month_rule_from ? `${rules.month_rule_from}-01` : NEVER,
  };
}

async function getState(db, tenantId) {
  await db.query(
    `INSERT INTO anvatrix.erp_sync_state (tenant_id) VALUES ($1) ON CONFLICT (tenant_id) DO NOTHING`,
    [tenantId]
  );
  const { rows } = await db.query(
    `SELECT to_char(bills_from, 'YYYY-MM-DD') AS bills_from, bills_synced_at, masters_synced_at,
            to_char(tasks_built_for, 'YYYY-MM-DD') AS tasks_built_for, last_error, last_error_at, counts
       FROM anvatrix.erp_sync_state WHERE tenant_id = $1`,
    [tenantId]
  );
  return rows[0];
}

// Which bills this pull must read. `recentDays` back on an ordinary pull; from the first of last
// month on the daily full pull (a return made weeks later); everything from the start the first
// time, or when the admin moved the start month back.
function billWindow({ state, info, recentDays, full }) {
  const wanted = earlier(info.creditFrom, addDays(info.today, -recentDays));
  const from = state.bills_from ? earlier(state.bills_from, wanted) : wanted;
  const backfill = !state.bills_synced_at || from !== state.bills_from;
  let since;
  if (backfill) since = from;
  else if (full) since = later(from, firstOfPreviousMonth(info.today));
  else since = later(from, addDays(info.today, -recentDays));
  return { from, since };
}

async function syncBills(db, tenantId, bills, { from }) {
  for (const part of chunks(bills, BATCH)) {
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      `INSERT INTO anvatrix.erp_bills
         (tenant_id, erp_bill_key, branch_code, invoice_no, bill_date, erp_customer_key,
          customer_name, mobile10, net_amount, is_sale, is_fully_returned, synced_at)
       SELECT $1, x.erp_bill_key, x.branch_code, x.invoice_no, x.bill_date, x.erp_customer_key,
              x.customer_name, x.mobile10, COALESCE(x.net_amount, 0), x.is_sale, x.is_fully_returned, now()
         FROM jsonb_to_recordset($2::jsonb) AS x(
              erp_bill_key text, branch_code text, invoice_no text, bill_date date, erp_customer_key text,
              customer_name text, mobile10 text, net_amount numeric, is_sale boolean, is_fully_returned boolean)
        WHERE x.erp_bill_key IS NOT NULL AND x.invoice_no IS NOT NULL AND x.bill_date IS NOT NULL
       ON CONFLICT (tenant_id, erp_bill_key) DO UPDATE SET
         branch_code = EXCLUDED.branch_code, invoice_no = EXCLUDED.invoice_no, bill_date = EXCLUDED.bill_date,
         erp_customer_key = EXCLUDED.erp_customer_key, customer_name = EXCLUDED.customer_name,
         mobile10 = EXCLUDED.mobile10, net_amount = EXCLUDED.net_amount, is_sale = EXCLUDED.is_sale,
         is_fully_returned = EXCLUDED.is_fully_returned, synced_at = now()`,
      [tenantId, JSON.stringify(part)]
    );
  }
  await db.query(
    `UPDATE anvatrix.erp_sync_state
        SET bills_from = $2::date, bills_synced_at = now(), updated_at = now()
      WHERE tenant_id = $1`,
    [tenantId, from]
  );
  return bills.length;
}

async function syncCustomers(db, tenantId, customers) {
  for (const part of chunks(customers, BATCH)) {
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      `INSERT INTO anvatrix.erp_customers
         (tenant_id, erp_customer_key, branch_code, cust_id, name, mobile10, birthday, anniversary,
          first_purchase_date, do_not_contact, synced_at)
       SELECT $1, x.erp_customer_key, x.branch_code, x.cust_id, x.name, x.mobile10, x.birthday,
              x.anniversary, x.first_purchase_date, COALESCE(x.do_not_contact, FALSE), now()
         FROM jsonb_to_recordset($2::jsonb) AS x(
              erp_customer_key text, branch_code text, cust_id text, name text, mobile10 text,
              birthday date, anniversary date, first_purchase_date date, do_not_contact boolean)
        WHERE x.erp_customer_key IS NOT NULL AND x.cust_id IS NOT NULL
       ON CONFLICT (tenant_id, erp_customer_key) DO UPDATE SET
         branch_code = EXCLUDED.branch_code, cust_id = EXCLUDED.cust_id, name = EXCLUDED.name,
         mobile10 = EXCLUDED.mobile10, birthday = EXCLUDED.birthday, anniversary = EXCLUDED.anniversary,
         first_purchase_date = EXCLUDED.first_purchase_date, do_not_contact = EXCLUDED.do_not_contact,
         synced_at = now()
       WHERE (erp_customers.branch_code, erp_customers.cust_id, erp_customers.name, erp_customers.mobile10,
              erp_customers.birthday, erp_customers.anniversary, erp_customers.first_purchase_date,
              erp_customers.do_not_contact)
             IS DISTINCT FROM
             (EXCLUDED.branch_code, EXCLUDED.cust_id, EXCLUDED.name, EXCLUDED.mobile10,
              EXCLUDED.birthday, EXCLUDED.anniversary, EXCLUDED.first_purchase_date, EXCLUDED.do_not_contact)`,
      [tenantId, JSON.stringify(part)]
    );
  }
  return customers.length;
}

// Only running accounts are read from the ERP, so one that is missing from this pull has been
// closed or matured there: it stops being actionable here too.
async function syncKitty(db, tenantId, accounts) {
  const { rows } = await db.query('SELECT now() AS started');
  const { started } = rows[0];
  for (const part of chunks(accounts, BATCH)) {
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      `INSERT INTO anvatrix.erp_kitty_accounts
         (tenant_id, account_key, branch_code, cust_id, customer_name, mobile10, scheme_type,
          scheme_account_no, installment_amount, total_installments, paid_installments,
          pending_installments, draw_date, last_payment_date, is_actionable, synced_at)
       SELECT $1, x.account_key, x.branch_code, x.cust_id, x.customer_name, x.mobile10, x.scheme_type,
              x.scheme_account_no, x.installment_amount, x.total_installments, x.paid_installments,
              GREATEST(COALESCE(x.pending_installments, 0), 0), x.draw_date, x.last_payment_date, TRUE, now()
         FROM jsonb_to_recordset($2::jsonb) AS x(
              account_key text, branch_code text, cust_id text, customer_name text, mobile10 text,
              scheme_type text, scheme_account_no text, installment_amount numeric, total_installments int,
              paid_installments int, pending_installments int, draw_date date, last_payment_date date)
        WHERE x.account_key IS NOT NULL
       ON CONFLICT (tenant_id, account_key) DO UPDATE SET
         branch_code = EXCLUDED.branch_code, cust_id = EXCLUDED.cust_id, customer_name = EXCLUDED.customer_name,
         mobile10 = EXCLUDED.mobile10, scheme_type = EXCLUDED.scheme_type,
         scheme_account_no = EXCLUDED.scheme_account_no, installment_amount = EXCLUDED.installment_amount,
         total_installments = EXCLUDED.total_installments, paid_installments = EXCLUDED.paid_installments,
         pending_installments = EXCLUDED.pending_installments, draw_date = EXCLUDED.draw_date,
         last_payment_date = EXCLUDED.last_payment_date, is_actionable = TRUE, synced_at = now()`,
      [tenantId, JSON.stringify(part)]
    );
  }
  await db.query(
    `UPDATE anvatrix.erp_kitty_accounts
        SET is_actionable = FALSE, pending_installments = 0
      WHERE tenant_id = $1 AND is_actionable AND synced_at < $2`,
    [tenantId, started]
  );
  await db.query(
    `UPDATE anvatrix.erp_sync_state SET masters_synced_at = now(), updated_at = now() WHERE tenant_id = $1`,
    [tenantId]
  );
  return accounts.length;
}

// A lead's deal value = everything converted on it that has not been cancelled.
async function refreshDealValue(db, tenantId, leadId) {
  await db.query(
    `UPDATE anvatrix.customers c
        SET deal_value = (SELECT COALESCE(sum(lc.kitty_amount + lc.purchase_amount), 0)
                            FROM anvatrix.lead_conversions lc
                           WHERE lc.tenant_id = $1 AND lc.customer_id = $2 AND lc.voided_at IS NULL),
            updated_at = now()
      WHERE c.tenant_id = $1 AND c.id = $2`,
    [tenantId, leadId]
  );
}

const rupees = (n) => `₹${Math.round(Number(n) || 0).toLocaleString('en-IN')}`;

/**
 * Put one ERP bill on a lead's account. Call INSIDE a transaction.
 * bill: a row of erp_bills (erp_bill_key, branch_code, invoice_no, bill_date 'YYYY-MM-DD',
 *       erp_customer_key, mobile10, net_amount)
 * opts: { agentId — who gets it (default: whoever holds the lead), actorUserId + reason — set
 *         when an admin did it by hand, which also LOCKS the bill against the matcher }
 * → null when the lead is gone, else { conversionId, agentId, leadId, leadName, created }
 */
async function creditBill(db, tenantId, bill, leadId, opts = {}) {
  const { rows: leadRows } = await db.query(
    `SELECT id, name, lifecycle_stage, assigned_agent_id
       FROM anvatrix.customers
      WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL
      FOR UPDATE`,
    [tenantId, leadId]
  );
  const lead = leadRows[0];
  if (!lead) return null;
  const agentId = opts.agentId || lead.assigned_agent_id || null;
  const net = Math.round((Number(bill.net_amount) || 0) * 100) / 100;

  // The same bill typed in by hand earlier (before the link was switched on) is the same bill:
  // point at that entry instead of adding the money a second time.
  const { rows: typed } = await db.query(
    `SELECT lc.id FROM anvatrix.lead_conversions lc
      WHERE lc.tenant_id = $1 AND lc.customer_id = $2 AND lc.voided_at IS NULL
        AND (lc.erp_bill_key = $3
             OR (lc.source = 'manual' AND EXISTS (
                   SELECT 1 FROM jsonb_array_elements(lc.invoices) i
                    WHERE upper(regexp_replace(i->>'number', '\\s', '', 'g')) = upper(regexp_replace($4, '\\s', '', 'g')))))
      ORDER BY lc.created_at LIMIT 1`,
    [tenantId, leadId, bill.erp_bill_key, bill.invoice_no]
  );
  let conversionId = typed[0] ? typed[0].id : null;
  const created = !conversionId;

  if (created) {
    const { rows: br } = await db.query(
      `SELECT id, name FROM anvatrix.branches WHERE tenant_id = $1 AND upper(code) = upper($2) LIMIT 1`,
      [tenantId, bill.branch_code || '']
    );
    const custId = String(bill.erp_customer_key || '').split('/').pop() || String(bill.erp_customer_key || '-');
    const ins = await db.query(
      `INSERT INTO anvatrix.lead_conversions
         (tenant_id, customer_id, branch_id, showroom_name, conversion_type, store_customer_id,
          customer_mobile, invoices, purchase_amount, bill_date, agent_id, recorded_by, source, erp_bill_key)
       VALUES ($1, $2, $3, $4, 'purchase', $5, $6, $7::jsonb, $8, $9, $10, $11, 'erp', $12)
       RETURNING id`,
      [tenantId, leadId, br[0] ? br[0].id : null, br[0] ? br[0].name : (bill.branch_code || 'ERP'), custId,
       bill.mobile10, JSON.stringify([{ number: bill.invoice_no, amount: net }]), net, bill.bill_date,
       agentId, opts.actorUserId || null, bill.erp_bill_key]
    );
    conversionId = ins.rows[0].id;
  }

  if (lead.lifecycle_stage !== 'won') {
    await db.query(
      `UPDATE anvatrix.customers
          SET lifecycle_stage = 'won', won_at = COALESCE(won_at, now()), stage_entered_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, leadId]
    );
  }
  await refreshDealValue(db, tenantId, leadId);

  await db.query(
    `UPDATE anvatrix.erp_bills
        SET match_status = 'credited', matched_customer_id = $3, matched_agent_id = $4, conversion_id = $5,
            decided_at = now(), locked_by = $6, lock_reason = $7
      WHERE tenant_id = $1 AND erp_bill_key = $2`,
    [tenantId, bill.erp_bill_key, leadId, agentId, conversionId, opts.actorUserId || null, opts.reason || null]
  );

  if (created && agentId) {
    await db.query(
      `INSERT INTO anvatrix.notifications
         (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
       VALUES ($1, $2, 'incentive.bill_credited', $3, $4, $5, $6, 'MED')`,
      [tenantId, agentId, 'Bill added to your account',
       `${lead.name || 'Your lead'} bought for ${rupees(net)} (bill ${bill.invoice_no}).`,
       `anvatrix://lead/${leadId}`, { erp_bill_key: bill.erp_bill_key, conversion_id: conversionId }]
    );
  }
  return { conversionId, agentId, leadId, leadName: lead.name, created, amount: net };
}

// Cancel a conversion without deleting it: it stops counting everywhere, the row stays as history.
async function voidConversion(db, tenantId, conversionId, { by = null, reason = null } = {}) {
  const { rows } = await db.query(
    `UPDATE anvatrix.lead_conversions
        SET voided_at = now(), voided_by = $3, void_reason = $4
      WHERE tenant_id = $1 AND id = $2 AND voided_at IS NULL
      RETURNING customer_id`,
    [tenantId, conversionId, by, reason]
  );
  if (rows[0]) await refreshDealValue(db, tenantId, rows[0].customer_id);
  return rows[0] || null;
}

// Take a bill off whoever has it. `status` says why it is off; an admin's removal also locks it.
async function removeBill(db, tenantId, bill, { status, by = null, reason = null } = {}) {
  if (bill.conversion_id) {
    await db.query(
      `UPDATE anvatrix.lead_conversions
          SET voided_at = now(), voided_by = $3, void_reason = $4
        WHERE tenant_id = $1 AND id = $2 AND voided_at IS NULL AND source = 'erp'`,
      [tenantId, bill.conversion_id, by, reason]
    );
    if (bill.matched_customer_id) await refreshDealValue(db, tenantId, bill.matched_customer_id);
  }
  await db.query(
    `UPDATE anvatrix.erp_bills
        SET match_status = $3, conversion_id = NULL, decided_at = now(), locked_by = $4, lock_reason = $5
      WHERE tenant_id = $1 AND erp_bill_key = $2`,
    [tenantId, bill.erp_bill_key, status, by, by ? reason : null]
  );
}

const BILL_COLS = `b.erp_bill_key, b.branch_code, b.invoice_no, to_char(b.bill_date, 'YYYY-MM-DD') AS bill_date,
  b.erp_customer_key, b.customer_name, b.mobile10, b.net_amount, b.is_sale, b.is_fully_returned,
  b.match_status, b.matched_customer_id, b.matched_agent_id, b.conversion_id, b.locked_by`;

/**
 * Decide every unlocked bill dated on or after `since`. `withTransaction(fn)` must run fn(client)
 * inside one transaction (each credit is its own, so one bad bill cannot undo the others).
 * `onlyKey` narrows it to one bill (an admin handing a bill back to the rules).
 * → { looked, credited, removed, changed, pushes: [{ userId, title, body, leadId }] }
 */
async function matchBills(db, tenantId, { since, withTransaction, onlyKey = null }) {
  const info = await tenantInfo(db, tenantId);
  const out = { looked: 0, credited: 0, removed: 0, changed: 0, pushes: [] };
  if (!info) return out;

  const { rows: bills } = await db.query(
    `SELECT ${BILL_COLS},
            (SELECT count(*)::int FROM anvatrix.erp_customers ec
              WHERE ec.tenant_id = b.tenant_id AND ec.mobile10 = b.mobile10) AS shared_by
       FROM anvatrix.erp_bills b
      WHERE b.tenant_id = $1 AND b.locked_by IS NULL AND b.bill_date >= $2::date
        AND ($3::text IS NULL OR b.erp_bill_key = $3)
      ORDER BY b.bill_date, b.erp_bill_key`,
    [tenantId, since, onlyKey]
  );
  out.looked = bills.length;

  // Pass 1 — everything that needs no lead: before the start, not a sale, nobody to match.
  const decisions = new Map();
  const needLead = [];
  for (const b of bills) {
    if (b.bill_date < info.creditFrom) { decisions.set(b.erp_bill_key, { status: 'before_start' }); continue; }
    const mobileUsable = isUsableMobile(b.mobile10, b.shared_by);
    const quick = decideBill(b, { lead: null, mobileUsable }, info.rules);
    if (quick.status === STATUS.NO_LEAD) needLead.push(b);
    else decisions.set(b.erp_bill_key, quick);
  }

  // Pass 2 — the leads carrying those numbers (one query), then each lead's calls and the
  // customer's first purchase (cached: a customer's bills share both).
  const leadsByMobile = new Map();
  for (const part of chunks([...new Set(needLead.map((b) => b.mobile10))], 2000)) {
    // eslint-disable-next-line no-await-in-loop
    const { rows } = await db.query(
      `SELECT c.id, c.assigned_agent_id, c.phone_e164, c.phone_alt_e164,
              to_char(c.created_at AT TIME ZONE $3, 'YYYY-MM-DD') AS created_date
         FROM anvatrix.customers c
        WHERE c.tenant_id = $1 AND c.deleted_at IS NULL
          AND (c.phone_e164 = ANY($2::text[]) OR c.phone_alt_e164 = ANY($2::text[]))
        ORDER BY c.created_at, c.id`,
      [tenantId, part.map(e164), info.tz]
    );
    for (const r of rows) {
      for (const phone of [r.phone_e164, r.phone_alt_e164]) {
        const m = String(phone || '').replace(/\D/g, '').slice(-10);
        if (m.length !== 10 || !part.includes(m)) continue;
        if (!leadsByMobile.has(m)) leadsByMobile.set(m, []);
        if (!leadsByMobile.get(m).some((x) => x.id === r.id)) leadsByMobile.get(m).push(r);
      }
    }
  }

  const callCache = new Map();
  const callDates = async (lead, mobile) => {
    if (!lead.assigned_agent_id) return [];
    const key = `${lead.id}|${lead.assigned_agent_id}|${mobile}`;
    if (!callCache.has(key)) {
      const { rows } = await db.query(
        `SELECT DISTINCT to_char(cl.occurred_at AT TIME ZONE $5, 'YYYY-MM-DD') AS d
           FROM anvatrix.call_logs cl
          WHERE cl.tenant_id = $1 AND cl.agent_user_id = $2 AND cl.duration_seconds > 0
            AND (cl.customer_id = $3 OR cl.phone_e164 = $4)
          ORDER BY 1`,
        [tenantId, lead.assigned_agent_id, lead.id, e164(mobile), info.tz]
      );
      callCache.set(key, rows.map((r) => r.d));
    }
    return callCache.get(key);
  };
  const firstCache = new Map();
  const firstPurchase = async (b) => {
    const key = `${b.erp_customer_key}|${b.mobile10}`;
    if (!firstCache.has(key)) {
      const { rows } = await db.query(
        `SELECT to_char(LEAST(
                  (SELECT min(ec.first_purchase_date) FROM anvatrix.erp_customers ec
                    WHERE ec.tenant_id = $1 AND (ec.erp_customer_key = $2 OR ec.mobile10 = $3)),
                  (SELECT min(eb.bill_date) FROM anvatrix.erp_bills eb
                    WHERE eb.tenant_id = $1 AND (eb.erp_customer_key = $2 OR eb.mobile10 = $3)
                      AND eb.is_sale AND eb.net_amount > 0 AND NOT eb.is_fully_returned)
                ), 'YYYY-MM-DD') AS first`,
        [tenantId, b.erp_customer_key, b.mobile10]
      );
      firstCache.set(key, rows[0].first);
    }
    return firstCache.get(key);
  };

  for (const b of needLead) {
    const leads = leadsByMobile.get(b.mobile10) || [];
    if (leads.length === 0) { decisions.set(b.erp_bill_key, { status: STATUS.NO_LEAD }); continue; }
    // eslint-disable-next-line no-await-in-loop
    const first = await firstPurchase(b);
    const candidates = [];
    for (const lead of leads) {
      // eslint-disable-next-line no-await-in-loop
      candidates.push({ lead, callDates: await callDates(lead, b.mobile10), firstPurchaseDate: first, mobileUsable: true });
    }
    decisions.set(b.erp_bill_key, pickLead(b, candidates, info.rules));
  }

  // Pass 3 — write what changed.
  const statusOnly = [];
  for (const b of bills) {
    const d = decisions.get(b.erp_bill_key);
    const has = b.match_status === 'credited' && b.conversion_id;
    if (d.status === STATUS.CREDITED) {
      if (has) {
        // Still this person's. A part-return changes the value; keep the entry in step.
        // eslint-disable-next-line no-await-in-loop
        const upd = await db.query(
          `UPDATE anvatrix.lead_conversions
              SET purchase_amount = $3, invoices = $4::jsonb
            WHERE tenant_id = $1 AND id = $2 AND source = 'erp' AND voided_at IS NULL AND purchase_amount <> $3
            RETURNING customer_id`,
          [tenantId, b.conversion_id, b.net_amount, JSON.stringify([{ number: b.invoice_no, amount: Number(b.net_amount) }])]
        );
        if (upd.rows[0]) {
          // eslint-disable-next-line no-await-in-loop
          await refreshDealValue(db, tenantId, upd.rows[0].customer_id);
          out.changed += 1;
        }
        continue;
      }
      // eslint-disable-next-line no-await-in-loop
      const done = await withTransaction((tx) => creditBill(tx, tenantId, b, d.lead.id));
      if (done) {
        out.credited += 1;
        if (done.created && done.agentId) {
          out.pushes.push({
            userId: done.agentId,
            leadId: done.leadId,
            title: 'Bill added to your account',
            body: `${done.leadName || 'Your lead'} bought for ${rupees(done.amount)} (bill ${b.invoice_no}).`,
          });
        }
      }
      continue;
    }
    if (has) {
      // On somebody's account already. It comes off only when the sale itself is gone (returned
      // in full / cancelled) — never because a lead was moved or a call log changed later.
      if (d.status === STATUS.NOT_A_SALE) {
        // eslint-disable-next-line no-await-in-loop
        await withTransaction((tx) => removeBill(tx, tenantId, b, { status: STATUS.NOT_A_SALE, reason: 'Returned or cancelled in the ERP' }));
        out.removed += 1;
      }
      continue;
    }
    const leadId = d.lead ? d.lead.id : null;
    const agentId = d.lead ? d.lead.assigned_agent_id || null : null;
    if (b.match_status !== d.status || b.matched_customer_id !== leadId || b.matched_agent_id !== agentId) {
      statusOnly.push({ erp_bill_key: b.erp_bill_key, match_status: d.status, lead_id: leadId, agent_id: agentId });
    }
  }
  for (const part of chunks(statusOnly, BATCH)) {
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      `UPDATE anvatrix.erp_bills b
          SET match_status = x.match_status, matched_customer_id = x.lead_id, matched_agent_id = x.agent_id,
              conversion_id = NULL, decided_at = now()
         FROM jsonb_to_recordset($2::jsonb) AS x(erp_bill_key text, match_status text, lead_id uuid, agent_id uuid)
        WHERE b.tenant_id = $1 AND b.erp_bill_key = x.erp_bill_key AND b.locked_by IS NULL`,
      [tenantId, JSON.stringify(part)]
    );
  }
  out.changed += statusOnly.length;
  return out;
}

async function recordRun(db, tenantId, { counts = null, error = null } = {}) {
  if (error) {
    await db.query(
      `UPDATE anvatrix.erp_sync_state
          SET last_error = left($2, 500), last_error_at = now(), updated_at = now()
        WHERE tenant_id = $1`,
      [tenantId, String(error)]
    );
    return;
  }
  await db.query(
    `UPDATE anvatrix.erp_sync_state
        SET last_error = NULL, last_error_at = NULL, counts = COALESCE($2::jsonb, counts), updated_at = now()
      WHERE tenant_id = $1`,
    [tenantId, counts ? JSON.stringify(counts) : null]
  );
}

module.exports = {
  tenantInfo, getState, billWindow, syncBills, syncCustomers, syncKitty, matchBills,
  creditBill, removeBill, voidConversion, refreshDealValue, recordRun, BILL_COLS,
  _test: { addDays, firstOfPreviousMonth },
};
