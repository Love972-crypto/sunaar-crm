'use strict';
// ============================================================================
// Invoice generation (apptask Day 34 · §7.15). Builds a GST-compliant invoice
// record from a paid charge: place-of-supply split (gst.js) + an atomic per-FY
// sequential number + the billing_invoices row + its line item.
//
// `db` MUST be a client inside a transaction (the number reservation + the insert
// must commit together). Generation runs system-side (admin/webhook pool), so it
// is NOT RLS-scoped — tenant_id is passed explicitly.
// ============================================================================
const gst = require('./gst');

/** Anvatrix's own seller GST profile (the single platform row). */
async function platformGst(db) {
  const { rows } = await db.query(
    `SELECT legal_name, trade_name, gstin, state_code, address, pan, email
       FROM anvatrix.gst_settings WHERE scope = 'platform' LIMIT 1`
  );
  return rows[0] || null;
}

/** A tenant's buyer GST profile (GSTIN + state), or null for B2C / unregistered. */
async function tenantGst(db, tenantId) {
  const { rows } = await db.query(
    `SELECT legal_name, gstin, state_code, address
       FROM anvatrix.gst_settings WHERE scope = 'tenant' AND tenant_id = $1 LIMIT 1`,
    [tenantId]
  );
  return rows[0] || null;
}

/**
 * Atomically reserve + format the next invoice number for the FY of [when].
 * The `INSERT … ON CONFLICT DO UPDATE … RETURNING` takes a row lock on the FY
 * counter, so concurrent charges can never collide or skip a number.
 */
async function nextInvoiceNumber(db, when = new Date()) {
  const fy = gst.fyEndYearFor(when);
  const { rows } = await db.query(
    `INSERT INTO anvatrix.invoice_counters (fy_end_year, last_seq)
          VALUES ($1, 1)
     ON CONFLICT (fy_end_year)
          DO UPDATE SET last_seq = anvatrix.invoice_counters.last_seq + 1,
                        updated_at = now()
       RETURNING last_seq`,
    [fy]
  );
  return gst.formatInvoiceNumber(fy, rows[0].last_seq);
}

/**
 * Create a GST invoice for a paid charge.
 * @param db a transaction-scoped client.
 * @param {object} o
 *   tenantId, totalPaise (the amount charged), when, razorpayPaymentId,
 *   subscriptionId, planCode, description, taxInclusive (default true — the charged
 *   amount already includes GST, so we extract it and the total stays exact).
 * @returns {{invoice, calc}}
 */
async function createInvoice(db, o) {
  const {
    tenantId,
    totalPaise,
    when = new Date(),
    razorpayPaymentId = null,
    subscriptionId = null,
    planCode = null,
    description = 'Anvatrix subscription',
    taxInclusive = true,
    status = 'paid',       // Day 77: 'pending' for an un-collected overage invoice (no auto-charge)
    invoiceType = null,    // Day 77: 'whatsapp_overage' (NULL = a normal subscription invoice)
    billingMonth = null,   // Day 77: the YYYY-MM-01 an overage invoice bills (its dedup key)
  } = o;

  const seller = await platformGst(db);
  if (!seller) {
    throw new Error(
      'gst_settings platform (seller) row missing — seed Anvatrix GST profile before invoicing'
    );
  }
  const buyer = await tenantGst(db, tenantId); // null → B2C / no GSTIN

  const calc = taxInclusive
    ? gst.computeGstInclusive({
        totalPaise,
        sellerStateCode: seller.state_code,
        buyerStateCode: buyer ? buyer.state_code : null,
      })
    : gst.computeGst({
        amountPaise: totalPaise,
        sellerStateCode: seller.state_code,
        buyerStateCode: buyer ? buyer.state_code : null,
      });

  const number = await nextInvoiceNumber(db, when);

  // Build the INSERT dynamically: the Day-77 overage columns (invoice_type, billing_month) exist
  // only AFTER migrate-wa-overage-invoice.sql, so reference them ONLY for an overage invoice — the
  // existing subscription path then stays valid pre- AND post-migration. paid_at follows status.
  const cols = [
    'tenant_id', 'invoice_number', 'subscription_id', 'plan_code',
    'taxable_paise', 'cgst_paise', 'sgst_paise', 'igst_paise', 'gst_paise', 'total_paise',
    'place_of_supply', 'hsn_sac', 'intra_state',
    'seller_gstin', 'seller_state_code', 'buyer_gstin', 'buyer_state_code', 'buyer_legal_name',
    'razorpay_payment_id', 'status', 'issued_at', 'paid_at',
  ];
  const vals = [
    tenantId, number, subscriptionId, planCode,
    calc.taxablePaise, calc.cgstPaise, calc.sgstPaise, calc.igstPaise, calc.gstPaise, calc.totalPaise,
    calc.placeOfSupply, calc.hsnSac, calc.intraState,
    seller.gstin, calc.sellerStateCode, buyer ? buyer.gstin : null, calc.buyerStateCode,
    buyer ? buyer.legal_name : null,
    razorpayPaymentId, status, when, status === 'paid' ? when : null,
  ];
  if (invoiceType != null || billingMonth != null) {
    cols.push('invoice_type', 'billing_month');
    vals.push(invoiceType, billingMonth);
  }
  const placeholders = vals.map((_, i) => `$${i + 1}`).join(',');
  const { rows } = await db.query(
    `INSERT INTO anvatrix.billing_invoices (${cols.join(', ')})
     VALUES (${placeholders})
     RETURNING *`,
    vals
  );
  const invoice = rows[0];

  await db.query(
    `INSERT INTO anvatrix.invoice_line_items
       (tenant_id, invoice_id, line_no, description, hsn_sac, quantity,
        unit_paise, taxable_paise, cgst_paise, sgst_paise, igst_paise)
     VALUES ($1,$2,1,$3,$4,1, $5,$5,$6,$7,$8)`,
    [
      tenantId, invoice.id, description, calc.hsnSac,
      calc.taxablePaise, calc.cgstPaise, calc.sgstPaise, calc.igstPaise,
    ]
  );

  return { invoice, calc };
}

module.exports = { platformGst, tenantGst, nextInvoiceNumber, createInvoice };
