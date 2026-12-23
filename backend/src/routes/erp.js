// ============================================================================
// ERP bills — the admin's view of what the ERP link did (23-Dec-2026, owner request).
// ============================================================================
//   GET  /v1/erp/status          is the link set up, when did it last run, what went wrong
//   POST /v1/erp/sync            run it now ({ full: true } = customers + kitty + calling list too)
//   GET  /v1/erp/bills           every mirrored bill with what was decided and why
//                                (?status=&from=&to=&q=&page=)
//   POST /v1/erp/bills/credit    put a bill on a lead's account by hand   { erp_bill_key, customer_id, agent_id?, reason }
//   POST /v1/erp/bills/remove    take a bill off                           { erp_bill_key, reason }
//   POST /v1/erp/bills/auto      hand a bill back to the automatic rules   { erp_bill_key }
//
// Owner/admin only. A bill an admin decided is LOCKED: the automatic matcher never touches it
// again until it is handed back with /auto. Every hand decision is written to the audit log.
// The ERP itself is never written — these change only this company's own mirror and accounts.
// ============================================================================

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { config } = require('../config');
const logger = require('../logger');
const eventBus = require('../services/eventBus');
const erpSource = require('../services/erpSource');
const erpLink = require('../services/erpLink');
const erpSyncSweeper = require('../jobs/erpSyncSweeper');

const router = express.Router();

const ADMIN = requireRole('super_admin', 'admin');
const DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const STATUSES = ['pending', 'before_start', 'credited', 'no_lead', 'no_call', 'old_customer', 'later_month',
  'not_a_sale', 'no_customer', 'removed'];
const PAGE_SIZE = 50;

const linked = (req) => erpSource.isConfigured() && config.erp.tenantId === req.auth.tenantId;

const billKey = z.string().trim().min(1).max(120);
const reason = z.string().trim().min(3).max(300);
const creditSchema = z.object({
  erp_bill_key: billKey,
  customer_id: z.string().uuid(),
  agent_id: z.string().uuid().nullable().optional(),
  reason,
}).strict();
const removeSchema = z.object({ erp_bill_key: billKey, reason }).strict();
const autoSchema = z.object({ erp_bill_key: billKey }).strict();

function shape(r) {
  return {
    erp_bill_key: r.erp_bill_key,
    showroom_code: r.branch_code,
    invoice_no: r.invoice_no,
    bill_date: r.bill_date,
    erp_customer_id: r.erp_customer_key,
    customer_name: r.customer_name,
    customer_mobile: r.mobile10,
    net_amount: Number(r.net_amount),
    is_sale: r.is_sale,
    is_fully_returned: r.is_fully_returned,
    status: r.match_status,
    lead_id: r.matched_customer_id,
    lead_name: r.lead_name || null,
    agent_id: r.matched_agent_id,
    agent_name: r.agent_name || null,
    conversion_id: r.conversion_id,
    locked: r.locked_by != null,
    locked_by_name: r.locked_by_name || null,
    lock_reason: r.lock_reason || null,
    decided_at: r.decided_at,
  };
}

const LIST_SQL = `
  SELECT ${erpLink.BILL_COLS}, b.lock_reason, b.decided_at,
         c.name AS lead_name, u.name AS agent_name, lb.name AS locked_by_name
    FROM anvatrix.erp_bills b
    LEFT JOIN anvatrix.customers c ON c.id = b.matched_customer_id AND c.tenant_id = b.tenant_id
    LEFT JOIN anvatrix.users u ON u.id = b.matched_agent_id AND u.tenant_id = b.tenant_id
    LEFT JOIN anvatrix.users lb ON lb.id = b.locked_by AND lb.tenant_id = b.tenant_id`;

async function oneBill(req, key, { lock = false } = {}) {
  const { rows } = await req.db.query(
    `SELECT ${erpLink.BILL_COLS} FROM anvatrix.erp_bills b
      WHERE b.tenant_id = $1 AND b.erp_bill_key = $2 ${lock ? 'FOR UPDATE' : ''}`,
    [req.auth.tenantId, key]
  );
  return rows[0] || null;
}

async function shaped(req, key) {
  const { rows } = await req.db.query(
    `${LIST_SQL} WHERE b.tenant_id = $1 AND b.erp_bill_key = $2`,
    [req.auth.tenantId, key]
  );
  return rows[0] ? shape(rows[0]) : null;
}

// The audit trail of a hand decision. Isolated: a hiccup here must not undo the decision.
async function audit(req, eventType, key, payload) {
  await req.db.query('SAVEPOINT erp_audit');
  try {
    await eventBus.insertEvent(req.db, {
      tenantId: req.auth.tenantId,
      eventType,
      entityType: 'erp_bill',
      actorUserId: req.auth.userId,
      payload: { erp_bill_key: key, ...payload },
      source: 'human',
    });
    await req.db.query('RELEASE SAVEPOINT erp_audit');
  } catch (e) {
    await req.db.query('ROLLBACK TO SAVEPOINT erp_audit').catch(() => {});
    logger.warn({ err: e.message }, '[erp] audit event failed (isolated)');
  }
}

// ── GET /v1/erp/status ────────────────────────────────────────────────────────
router.get('/status', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  try {
    const info = await erpLink.tenantInfo(req.db, req.auth.tenantId);
    if (!info) return res.status(404).json({ error: 'not_found' });
    const { rows } = await req.db.query(
      `SELECT to_char(bills_from, 'YYYY-MM-DD') AS bills_from, bills_synced_at, masters_synced_at,
              to_char(tasks_built_for, 'YYYY-MM-DD') AS tasks_built_for, last_error, last_error_at, counts
         FROM anvatrix.erp_sync_state WHERE tenant_id = $1`,
      [req.auth.tenantId]
    );
    const s = rows[0] || {};
    return res.json({
      connected: linked(req),
      syncing: erpSyncSweeper.isBusy(),
      today: info.today,
      credit_from: info.rules.month_rule_from ? `${info.rules.month_rule_from}-01` : null,
      bills_from: s.bills_from || null,
      bills_synced_at: s.bills_synced_at || null,
      masters_synced_at: s.masters_synced_at || null,
      calling_built_for: s.tasks_built_for || null,
      last_error: s.last_error || null,
      last_error_at: s.last_error_at || null,
      last_run: s.counts || {},
    });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/erp/sync ─────────────────────────────────────────────────────────
router.post('/sync', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  if (!linked(req)) return res.status(409).json({ error: 'erp_not_connected' });
  if (erpSyncSweeper.isBusy()) return res.status(409).json({ error: 'sync_running' });
  try {
    const counts = await erpSyncSweeper.tick({ masters: !!(req.body && req.body.full === true) });
    if (counts == null) return res.status(409).json({ error: 'sync_running' });
    return res.json({ ok: true, counts });
  } catch (e) {
    logger.error({ err: e.message }, '[erp] manual sync failed');
    return res.status(502).json({ error: 'erp_sync_failed' });
  }
});

// ── GET /v1/erp/bills ─────────────────────────────────────────────────────────
router.get('/bills', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const { status, from, to } = req.query;
  const q = String(req.query.q || '').trim().slice(0, 60);
  for (const d of [from, to]) {
    if (d !== undefined && !DATE_RE.test(String(d))) return res.status(400).json({ error: 'invalid_date' });
  }
  if (status !== undefined && status !== 'all' && !STATUSES.includes(String(status))) {
    return res.status(400).json({ error: 'invalid_status' });
  }
  const page = Math.max(1, Math.min(10000, parseInt(req.query.page, 10) || 1));
  const tenantId = req.auth.tenantId;
  try {
    const info = await erpLink.tenantInfo(req.db, tenantId);
    if (!info) return res.status(404).json({ error: 'not_found' });
    const dateFrom = from || `${info.today.slice(0, 7)}-01`;
    const dateTo = to || info.today;
    if (dateFrom > dateTo) return res.status(400).json({ error: 'invalid_date_range' });

    const params = [tenantId, dateFrom, dateTo];
    let where = `b.tenant_id = $1 AND b.bill_date BETWEEN $2::date AND $3::date`;
    if (q) {
      params.push(`%${q.replace(/[\\%_]/g, '\\$&')}%`);
      where += ` AND (b.invoice_no ILIKE $${params.length} OR b.customer_name ILIKE $${params.length}
                      OR b.mobile10 LIKE $${params.length} OR b.erp_customer_key ILIKE $${params.length})`;
    }
    const counts = (await req.db.query(
      `SELECT b.match_status AS status, count(*)::int AS bills, COALESCE(sum(b.net_amount), 0) AS amount
         FROM anvatrix.erp_bills b WHERE ${where} GROUP BY 1`,
      params
    )).rows.map((r) => ({ status: r.status, bills: r.bills, amount: Number(r.amount) }));

    let listWhere = where;
    if (status && status !== 'all') {
      params.push(status);
      listWhere += ` AND b.match_status = $${params.length}`;
    }
    params.push(PAGE_SIZE + 1, (page - 1) * PAGE_SIZE);
    const { rows } = await req.db.query(
      `${LIST_SQL} WHERE ${listWhere}
        ORDER BY b.bill_date DESC, b.erp_bill_key DESC
        LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params
    );
    return res.json({
      connected: linked(req),
      from: dateFrom,
      to: dateTo,
      credit_from: info.rules.month_rule_from ? `${info.rules.month_rule_from}-01` : null,
      counts,
      page,
      has_more: rows.length > PAGE_SIZE,
      data: rows.slice(0, PAGE_SIZE).map(shape),
    });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/erp/bills/credit ─────────────────────────────────────────────────
router.post('/bills/credit', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = creditSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  const tenantId = req.auth.tenantId;
  try {
    const bill = await oneBill(req, d.erp_bill_key, { lock: true });
    if (!bill) return res.status(404).json({ error: 'not_found' });
    if (!bill.is_sale || bill.is_fully_returned || !(Number(bill.net_amount) > 0)) {
      return res.status(409).json({ error: 'not_a_sale' });
    }
    if (!/^[0-9]{10}$/.test(String(bill.mobile10 || ''))) return res.status(409).json({ error: 'bill_has_no_mobile' });
    if (d.agent_id) {
      const { rows } = await req.db.query(
        `SELECT 1 FROM anvatrix.users WHERE tenant_id = $1 AND id = $2 AND is_active`,
        [tenantId, d.agent_id]
      );
      if (rows.length === 0) return res.status(400).json({ error: 'invalid_agent' });
    }
    const { rows: leadRows } = await req.db.query(
      `SELECT assigned_agent_id FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
      [tenantId, d.customer_id]
    );
    if (leadRows.length === 0) return res.status(404).json({ error: 'lead_not_found' });
    // Somebody has to get it: the lead's owner, or the person picked here.
    if (!d.agent_id && !leadRows[0].assigned_agent_id) return res.status(400).json({ error: 'agent_required' });
    // Moving it from one account to another: the old entry is cancelled, a new one is made.
    if (bill.conversion_id) {
      await erpLink.removeBill(req.db, tenantId, bill, { status: 'removed', by: req.auth.userId, reason: d.reason });
    }
    const done = await erpLink.creditBill(req.db, tenantId, { ...bill, conversion_id: null }, d.customer_id, {
      agentId: d.agent_id || null, actorUserId: req.auth.userId, reason: d.reason,
    });
    if (!done) return res.status(404).json({ error: 'lead_not_found' });
    await audit(req, 'erp_bill.credited', d.erp_bill_key, {
      conversion_id: done.conversionId, lead_id: done.leadId, agent_id: done.agentId, reason: d.reason,
    });
    return res.json({ bill: await shaped(req, d.erp_bill_key) });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/erp/bills/remove ─────────────────────────────────────────────────
router.post('/bills/remove', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = removeSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const d = parsed.data;
  try {
    const bill = await oneBill(req, d.erp_bill_key, { lock: true });
    if (!bill) return res.status(404).json({ error: 'not_found' });
    await erpLink.removeBill(req.db, req.auth.tenantId, bill, { status: 'removed', by: req.auth.userId, reason: d.reason });
    await audit(req, 'erp_bill.removed', d.erp_bill_key, {
      conversion_id: bill.conversion_id, lead_id: bill.matched_customer_id, agent_id: bill.matched_agent_id, reason: d.reason,
    });
    return res.json({ bill: await shaped(req, d.erp_bill_key) });
  } catch (e) {
    return next(e);
  }
});

// ── POST /v1/erp/bills/auto ───────────────────────────────────────────────────
router.post('/bills/auto', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = autoSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  const key = parsed.data.erp_bill_key;
  const tenantId = req.auth.tenantId;
  try {
    const bill = await oneBill(req, key, { lock: true });
    if (!bill) return res.status(404).json({ error: 'not_found' });
    await req.db.query(
      `UPDATE anvatrix.erp_bills
          SET locked_by = NULL, lock_reason = NULL,
              match_status = CASE WHEN conversion_id IS NULL THEN 'pending' ELSE match_status END
        WHERE tenant_id = $1 AND erp_bill_key = $2`,
      [tenantId, key]
    );
    await erpLink.matchBills(req.db, tenantId, {
      since: bill.bill_date, onlyKey: key, withTransaction: (fn) => fn(req.db),
    });
    return res.json({ bill: await shaped(req, key) });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
