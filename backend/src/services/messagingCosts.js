'use strict';
// ============================================================================
// WhatsApp messaging cost tracking.
//   getRate           - the active per-delivered-message rate for a category on a date.
//   isNewConversation - legacy 24h probe retained for older callers/tests.
//   recordCost        - write ONE communication_costs row per send. SAVEPOINT-isolated +
//                       best-effort: a cost-write failure NEVER aborts the send.
//   computeOverage    - pure: billable messages beyond the included allowance.
//   runOverage        - month-end: a tenant's overage creates a PENDING billing_invoices row
//                       (NO auto-charge). Idempotent per (tenant, billing_month).
//
// Meta Cloud API charges on delivered messages, by category/market. This ledger records the
// outbound estimate first; final settlement reconciles against delivery receipts/Meta billing.
// Rates are SUB-PAISE (NUMERIC) - round to integer paise ONLY at the invoice boundary.
// Billing month uses IST (Asia/Kolkata) consistently (India-only V1).
// ============================================================================
const { adminPool } = require('../db');
const logger = require('../logger');
const invoices = require('./invoices');

const BILLING_TZ = 'Asia/Kolkata';
const PAID_CATEGORIES = ['marketing', 'utility', 'authentication'];

// The active per-message rate for a category on `atDate` (Date|null = now, IST).
// service → 0 without a query. NUMERIC comes back as a string → coerce to a JS number.
async function getRate(db, category, atDate = null) {
  if (category === 'service') return 0;
  const { rows } = await db.query(
    `SELECT rate_inr FROM anvatrix.messaging_rate_cards
      WHERE category = $1
        AND effective_from <= COALESCE($2::date, (now() AT TIME ZONE $3)::date)
        AND (effective_to IS NULL OR effective_to > COALESCE($2::date, (now() AT TIME ZONE $3)::date))
      ORDER BY effective_from DESC
      LIMIT 1`,
    [category, atDate, BILLING_TZ],
  );
  return rows[0] ? Number(rows[0].rate_inr) : 0;
}

// Does a BILLABLE outbound send of this category already exist for (tenant, customer) in the
// last 24h? Yes → this send EXTENDS that conversation (0-cost). No → it OPENS a new one.
// service is never billable, so it is always "not new" for cost purposes.
async function isNewConversation(db, tenantId, customerId, category) {
  if (category === 'service' || !customerId) return false;
  const { rows } = await db.query(
    `SELECT 1 FROM anvatrix.communication_costs
      WHERE tenant_id = $1 AND customer_id = $2 AND category = $3 AND cost_inr > 0
        AND created_at >= now() - INTERVAL '24 hours'
      LIMIT 1`,
    [tenantId, customerId, category],
  );
  return rows.length === 0;
}

// Write one cost row for a just-sent message. Best-effort + SAVEPOINT-isolated so a cost
// failure never aborts the send transaction. `category` is lowercase ('marketing'…'service').
async function recordCost(db, { tenantId, customerId, commId, commCreatedAt, category, provider }) {
  try {
    await db.query('SAVEPOINT wa_cost');
    // Keep paid message writes ordered per customer/category while the legacy schema still
    // names the billable marker `is_new_conversation`.
    if (customerId && category !== 'service') {
      await db.query(
        "SELECT pg_advisory_xact_lock(hashtext($1::text), hashtext(($2::text) || ':' || ($3::text)))",
        [tenantId, customerId, category],
      );
    }
    const cardRate = await getRate(db, category); // 0 for service
    const billableCategory = category !== 'service' && cardRate > 0;
    // Meta bills per 24h CONVERSATION, not per message: a billable message only COSTS when it
    // OPENS a new conversation for this customer+category. Later messages inside the same open
    // window are free. The advisory lock above serialises this per (tenant,customer,category) so
    // two concurrent sends can't both bank a "new conversation". cost_inr drives the overage
    // ledger (runOverage counts cost_inr > 0), so gating cost here makes overage = conversations.
    const opensConversation = billableCategory
      ? await isNewConversation(db, tenantId, customerId, category)
      : false;
    const cost = opensConversation ? cardRate : 0;
    await db.query(
      `INSERT INTO anvatrix.communication_costs
         (tenant_id, customer_id, comm_id, comm_created_at, channel, category, provider,
          is_new_conversation, rate_inr, cost_inr, billing_month)
       VALUES ($1,$2,$3,$4,'whatsapp',$5,$6,$7,$8,$9,
               date_trunc('month', (now() AT TIME ZONE $10))::date)`,
      [tenantId, customerId || null, commId, commCreatedAt, category, provider || null,
        opensConversation, cardRate, cost, BILLING_TZ],
    );
    await db.query('RELEASE SAVEPOINT wa_cost');
  } catch (e) {
    try { await db.query('ROLLBACK TO SAVEPOINT wa_cost'); } catch (_) { /* txn already gone */ }
    logger.error({ err: e.message, tenantId, customerId }, '[wa-cost] cost write failed');
  }
}

// Pure: billable messages beyond the included monthly allowance.
// includedMessages == null -> unlimited -> 0 overage.
function computeOverage(billableMessages, includedMessages) {
  if (includedMessages == null || !Number.isFinite(includedMessages)) return 0;
  return Math.max(0, billableMessages - includedMessages);
}

// Month-end: compute a tenant's overage for `billingMonth` ('YYYY-MM-01') and create a PENDING
// billing_invoices row (NO auto-charge — razorpay_payment_id = null). Date-INJECTABLE (tests pass
// billingMonth + when directly, bypassing the sweeper's clock gate). Idempotent per (tenant,
// month) via a pre-check + the partial unique index. Pass-through overage cost = average cost per
// billable message x overage count (proportional; simple + fair for V1, auto-charge is OFF).
// Returns: 'invoiced' | 'no-overage' | 'no-allowance' | 'already-ran' | 'error'.
async function runOverage({ tenantId, billingMonth, when = null } = {}) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');

    // Resolve the billing plan + allowance (active/past_due only — paying or owing).
    const { rows: subRows } = await client.query(
      `SELECT ts.id AS sub_id, sp.code AS plan_code, sp.limits
         FROM anvatrix.tenant_subscriptions ts
         JOIN anvatrix.subscription_plans sp ON sp.id = ts.plan_id
        WHERE ts.tenant_id = $1 AND ts.status IN ('active','past_due')`,
      [tenantId],
    );
    const sub = subRows[0];
    if (!sub) { await client.query('COMMIT'); return 'no-allowance'; }
    const includedRaw = sub.limits ? sub.limits.wa_msgs_per_mo : null;
    const included = includedRaw == null ? null : Number(includedRaw);
    if (included == null || !Number.isFinite(included)) { await client.query('COMMIT'); return 'no-allowance'; }

    // Idempotency PRE-CHECK (not ON CONFLICT on the INSERT — so nextInvoiceNumber never burns a
    // sequential number on a skipped re-run, which would gap the GST ledger).
    const { rows: dup } = await client.query(
      `SELECT 1 FROM anvatrix.billing_invoices
        WHERE tenant_id = $1 AND billing_month = $2 AND invoice_type = 'whatsapp_overage' LIMIT 1`,
      [tenantId, billingMonth],
    );
    if (dup.length) { await client.query('COMMIT'); return 'already-ran'; }

    // Sum the month's billable messages + their (sub-paise) cost.
    const { rows: agg } = await client.query(
      `SELECT COUNT(*)::int AS billable, COALESCE(SUM(cost_inr),0)::numeric AS total_inr
         FROM anvatrix.communication_costs
        WHERE tenant_id = $1 AND billing_month = $2 AND cost_inr > 0`,
      [tenantId, billingMonth],
    );
    const billable = agg[0].billable;
    const overageConvos = computeOverage(billable, included);
    if (overageConvos <= 0) { await client.query('COMMIT'); return 'no-overage'; }

    // Proportional pass-through: avg cost/message x overage count. Computed in SQL with NUMERIC
    // (rates are sub-paise) → round to integer paise ONCE, here — no JS float drift on the sum.
    const { rows: pz } = await client.query(
      'SELECT ROUND($1::numeric * $2::int / NULLIF($3::int, 0) * 100)::bigint AS paise',
      [agg[0].total_inr, overageConvos, billable],
    );
    const overagePaise = Number(pz[0].paise);
    if (!overagePaise || overagePaise <= 0) { await client.query('COMMIT'); return 'no-overage'; }

    const monthLabel = String(billingMonth).slice(0, 7); // YYYY-MM
    await invoices.createInvoice(client, {
      tenantId,
      totalPaise: overagePaise,        // NET — taxInclusive:false adds 18% GST on top
      taxInclusive: false,
      when: when || new Date(),
      status: 'pending',               // NO auto-charge (Razorpay collection deferred)
      razorpayPaymentId: null,
      subscriptionId: sub.sub_id,
      planCode: sub.plan_code,
      invoiceType: 'whatsapp_overage',
      billingMonth,
      description: `WhatsApp overage - ${overageConvos} message${overageConvos === 1 ? '' : 's'} (${monthLabel})`,
    });
    await client.query('COMMIT');
    logger.info({ tenantId, billingMonth, overageConvos, overagePaise }, '[wa-overage] pending invoice created');
    return 'invoiced';
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    // A concurrent run (multi-instance) lost the race to the partial unique index — the other run
    // created the invoice, so this is idempotent success, not a failure.
    if (e.code === '23505') {
      logger.info({ tenantId, billingMonth }, '[wa-overage] concurrent run — already invoiced');
      return 'already-ran';
    }
    logger.error({ err: e.message, tenantId, billingMonth }, '[wa-overage] runOverage failed');
    return 'error';
  } finally {
    client.release();
  }
}

module.exports = {
  BILLING_TZ,
  PAID_CATEGORIES,
  getRate,
  isNewConversation,
  recordCost,
  computeOverage,
  runOverage,
};
