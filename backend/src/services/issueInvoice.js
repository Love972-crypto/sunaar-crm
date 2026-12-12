'use strict';
// ============================================================================
// Orchestrates GST-invoice issuance for a Razorpay `subscription.charged` event
// (Day 34): idempotent record creation (in a txn) → best-effort PDF → R2 store →
// email. Runs system-side (admin pool), so it is NOT RLS-scoped.
//
// Delivery (PDF/R2/email) is best-effort and degrades gracefully: if R2 or SMTP
// is not configured (or the platform GST row is unseeded), the invoice RECORD is
// still created — the webhook must never fail because a side-channel is down.
// ============================================================================
const invoices = require('./invoices');
const { renderInvoicePdf } = require('./invoicePdf');
const r2 = require('./r2');
const mail = require('../mail');

/**
 * @param pool an admin (non-RLS) pg Pool.
 * @param {{subscription, payment, log}} ctx
 *   subscription — Razorpay subscription entity (.id == razorpay_subscription_id).
 *   payment      — Razorpay payment entity (.id, .amount in paise, .created_at sec).
 */
async function issueInvoiceForCharge(pool, { subscription, payment, log }) {
  if (!subscription || !subscription.id || !payment || !payment.id || !payment.amount) {
    return { skipped: 'incomplete' };
  }

  const client = await pool.connect();
  let invoice = null;
  let tenantId = null;
  try {
    await client.query('BEGIN');
    // Idempotency — Razorpay delivers at-least-once; one payment → one invoice.
    const dup = await client.query(
      'SELECT id FROM anvatrix.billing_invoices WHERE razorpay_payment_id = $1 LIMIT 1',
      [payment.id]
    );
    if (dup.rows.length) {
      await client.query('ROLLBACK');
      return { skipped: 'duplicate' };
    }

    // tenant_subscriptions has NO plan_code column — it stores plan_id (UUID). Derive the
    // plan code from the RLS-free subscription_plans catalog via the FK. (Mirrors the
    // subscription.activated handler in routes/billing.js, which already joins this way.)
    const subRow = await client.query(
      `SELECT s.id, s.tenant_id, p.code AS plan_code
         FROM anvatrix.tenant_subscriptions s
         JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
        WHERE s.razorpay_subscription_id = $1 LIMIT 1`,
      [subscription.id]
    );
    if (!subRow.rows.length) {
      await client.query('ROLLBACK');
      return { skipped: 'no_subscription' };
    }
    const row = subRow.rows[0];
    tenantId = row.tenant_id;

    const out = await invoices.createInvoice(client, {
      tenantId,
      totalPaise: payment.amount,
      razorpayPaymentId: payment.id,
      subscriptionId: row.id,
      planCode: row.plan_code,
      taxInclusive: true,
      when: payment.created_at ? new Date(payment.created_at * 1000) : new Date(),
    });
    await client.query('COMMIT');
    invoice = out.invoice;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }

  // Best-effort delivery — never undoes the committed invoice record.
  await _deliver(pool, invoice, tenantId, log).catch((e) =>
    log && log.error
      ? log.error({ err: e.message, invoice: invoice.invoice_number }, '[invoice] delivery failed')
      : null
  );
  return { created: invoice.invoice_number };
}

async function _deliver(pool, invoice, tenantId, log) {
  const seller = await invoices.platformGst(pool);
  const items = await pool.query(
    'SELECT * FROM anvatrix.invoice_line_items WHERE invoice_id = $1 ORDER BY line_no',
    [invoice.id]
  );
  const pdf = await renderInvoicePdf({ invoice, seller, buyer: null, lineItems: items.rows });

  // Store the PDF in the PRIVATE R2 bucket (if configured) + record its key.
  if (r2.isConfigured()) {
    const key = `invoices/${tenantId}/${invoice.invoice_number}.pdf`;
    await r2.putObjectBytes(key, pdf, 'application/pdf');
    await pool.query('UPDATE anvatrix.billing_invoices SET pdf_storage_key = $1 WHERE id = $2', [
      key,
      invoice.id,
    ]);
  }

  // Email the tenant's primary admin (if SMTP is configured).
  if (mail.isEnabled()) {
    const u = await pool.query(
      `SELECT email, name FROM anvatrix.users
        WHERE tenant_id = $1 AND role = 'super_admin' AND is_active = TRUE
        ORDER BY created_at LIMIT 1`,
      [tenantId]
    );
    const to = u.rows[0] && u.rows[0].email;
    if (to) await mail.sendInvoiceEmail(to, u.rows[0].name, invoice, pdf);
  }
}

module.exports = { issueInvoiceForCharge };
