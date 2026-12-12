'use strict';
// ============================================================================
// GST tax-invoice PDF (Day 34 · §7.15) via pdfkit (pure-JS, no headless browser).
// Renders to a Buffer so the caller can store it in R2 + attach to the email.
//
// Note: the standard PDF font (Helvetica) has no ₹ glyph, so money is shown as
// "Rs. 1,23,456.78" (Indian digit grouping) — always renders, no font embedding.
// ============================================================================
const PDFDocument = require('pdfkit');

const INDIGO = '#4B39EF';
const INK = '#14181B';
const MUTED = '#57636C';
const LINE = '#DBE2EA';
const WASH = '#F1F4F8';

const money = (paise) =>
  'Rs. ' +
  (Number(paise || 0) / 100).toLocaleString('en-IN', {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });

const fmtDate = (d) => {
  const dt = d instanceof Date ? d : new Date(d || Date.now());
  return dt.toLocaleDateString('en-IN', {
    day: '2-digit',
    month: 'short',
    year: 'numeric',
    timeZone: 'Asia/Kolkata',
  });
};

/**
 * @param {{invoice, seller, buyer, lineItems}} o
 *   invoice  — a billing_invoices row (amounts in paise, GSTIN snapshots).
 *   seller   — gst_settings platform row (legal_name, gstin, state_code, address, pan).
 *   buyer    — gst_settings tenant row OR null (B2C / unregistered).
 *   lineItems— invoice_line_items rows.
 * @returns {Promise<Buffer>}
 */
function renderInvoicePdf({ invoice, seller, buyer, lineItems = [] }) {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: 'A4', margin: 48 });
    const chunks = [];
    doc.on('data', (c) => chunks.push(c));
    doc.on('end', () => resolve(Buffer.concat(chunks)));
    doc.on('error', reject);
    try {
      _draw(doc, { invoice, seller: seller || {}, buyer, lineItems });
      doc.end();
    } catch (e) {
      reject(e);
    }
  });
}

function _draw(doc, { invoice, seller, buyer, lineItems }) {
  const left = doc.page.margins.left;
  const right = doc.page.width - doc.page.margins.right;
  const width = right - left;

  // ── Masthead ──────────────────────────────────────────────────────────────
  doc.fillColor(INDIGO).font('Helvetica-Bold').fontSize(22).text('Anvatrix', left, 48);
  doc
    .fillColor(MUTED)
    .font('Helvetica')
    .fontSize(9)
    .text('AI CRM + HRMS', left, 74);
  doc
    .fillColor(INK)
    .font('Helvetica-Bold')
    .fontSize(16)
    .text('TAX INVOICE', left, 50, { width, align: 'right' });
  doc
    .fillColor(MUTED)
    .font('Helvetica')
    .fontSize(9)
    .text(`HSN/SAC ${invoice.hsn_sac || '998314'}  ·  GST 18%`, left, 72, {
      width,
      align: 'right',
    });

  doc.moveTo(left, 96).lineTo(right, 96).strokeColor(LINE).lineWidth(1).stroke();

  // ── Invoice meta ────────────────────────────────────────────────────────────
  let y = 112;
  const metaRow = (label, value) => {
    doc.fillColor(MUTED).font('Helvetica').fontSize(9).text(label, left, y, { width: width / 2 });
    doc
      .fillColor(INK)
      .font('Helvetica-Bold')
      .fontSize(10)
      .text(value, left, y - 1, { width: width / 2 - 8, align: 'right' });
    y += 16;
  };
  metaRow('Invoice number', invoice.invoice_number || '—');
  metaRow('Invoice date', fmtDate(invoice.issued_at));
  metaRow(
    'Place of supply',
    `${invoice.place_of_supply || '—'} (${invoice.intra_state ? 'Intra-state' : 'Inter-state'})`
  );

  // ── Seller / Buyer cards ──────────────────────────────────────────────────
  y += 8;
  const colW = (width - 16) / 2;
  const cardTop = y;
  _party(doc, left, cardTop, colW, 'From (Seller)', {
    name: seller.legal_name || 'Anvatrix',
    lines: [
      seller.address,
      seller.gstin ? `GSTIN: ${seller.gstin}` : null,
      seller.pan ? `PAN: ${seller.pan}` : null,
      seller.state_code ? `State code: ${seller.state_code}` : null,
    ],
  });
  _party(doc, left + colW + 16, cardTop, colW, 'Bill to (Buyer)', {
    name: invoice.buyer_legal_name || (buyer && buyer.legal_name) || 'Customer',
    lines: [
      invoice.buyer_gstin ? `GSTIN: ${invoice.buyer_gstin}` : 'GSTIN: Unregistered',
      invoice.buyer_state_code ? `State code: ${invoice.buyer_state_code}` : null,
    ],
  });

  // ── Line-items table ──────────────────────────────────────────────────────
  y = cardTop + 96;
  const cols = [
    { x: left, w: width - 250, label: 'Description', align: 'left' },
    { x: left + width - 250, w: 70, label: 'HSN/SAC', align: 'left' },
    { x: left + width - 180, w: 40, label: 'Qty', align: 'right' },
    { x: left + width - 140, w: 140, label: 'Taxable', align: 'right' },
  ];
  doc.rect(left, y, width, 22).fill(WASH);
  doc.fillColor(MUTED).font('Helvetica-Bold').fontSize(9);
  for (const c of cols) doc.text(c.label, c.x + 6, y + 7, { width: c.w - 12, align: c.align });
  y += 22;

  const rows = lineItems.length
    ? lineItems
    : [
        {
          description: invoice.plan_code
            ? `${invoice.plan_code} plan subscription`
            : 'Anvatrix subscription',
          hsn_sac: invoice.hsn_sac || '998314',
          quantity: 1,
          taxable_paise: invoice.taxable_paise,
        },
      ];
  doc.font('Helvetica').fontSize(10).fillColor(INK);
  for (const r of rows) {
    doc.text(r.description || 'Subscription', cols[0].x + 6, y + 7, { width: cols[0].w - 12 });
    doc.text(String(r.hsn_sac || '998314'), cols[1].x + 6, y + 7, { width: cols[1].w - 12 });
    doc.text(String(r.quantity ?? 1), cols[2].x, y + 7, { width: cols[2].w, align: 'right' });
    doc.text(money(r.taxable_paise), cols[3].x, y + 7, { width: cols[3].w - 6, align: 'right' });
    y += 24;
    doc.moveTo(left, y).lineTo(right, y).strokeColor(LINE).lineWidth(0.5).stroke();
  }

  // ── Totals ───────────────────────────────────────────────────────────────
  y += 12;
  const boxX = left + width - 240;
  const totalRow = (label, value, bold) => {
    doc
      .fillColor(bold ? INK : MUTED)
      .font(bold ? 'Helvetica-Bold' : 'Helvetica')
      .fontSize(bold ? 12 : 10)
      .text(label, boxX, y, { width: 130 });
    doc
      .fillColor(bold ? INDIGO : INK)
      .font('Helvetica-Bold')
      .fontSize(bold ? 12 : 10)
      .text(value, boxX + 110, y, { width: 130, align: 'right' });
    y += bold ? 22 : 17;
  };
  totalRow('Taxable value', money(invoice.taxable_paise));
  if (invoice.intra_state) {
    totalRow('CGST @ 9%', money(invoice.cgst_paise));
    totalRow('SGST @ 9%', money(invoice.sgst_paise));
  } else {
    totalRow('IGST @ 18%', money(invoice.igst_paise));
  }
  doc.moveTo(boxX, y + 2).lineTo(right, y + 2).strokeColor(LINE).lineWidth(1).stroke();
  y += 8;
  totalRow('Total', money(invoice.total_paise), true);

  // ── Footer ─────────────────────────────────────────────────────────────────
  const fy = doc.page.height - doc.page.margins.bottom - 40;
  doc.moveTo(left, fy).lineTo(right, fy).strokeColor(LINE).lineWidth(0.5).stroke();
  doc
    .fillColor(MUTED)
    .font('Helvetica')
    .fontSize(8)
    .text(
      'This is a computer-generated invoice and does not require a signature.' +
        (invoice.razorpay_payment_id ? `   Payment ref: ${invoice.razorpay_payment_id}` : ''),
      left,
      fy + 8,
      { width, align: 'center' }
    );
}

function _party(doc, x, y, w, heading, { name, lines }) {
  doc.rect(x, y, w, 84).fillAndStroke(WASH, LINE);
  doc.fillColor(MUTED).font('Helvetica-Bold').fontSize(8).text(heading.toUpperCase(), x + 10, y + 8, { width: w - 20 });
  doc.fillColor(INK).font('Helvetica-Bold').fontSize(11).text(name, x + 10, y + 22, { width: w - 20 });
  doc.fillColor(MUTED).font('Helvetica').fontSize(9);
  let ly = y + 40;
  for (const l of (lines || []).filter(Boolean)) {
    doc.text(l, x + 10, ly, { width: w - 20 });
    ly += 12;
  }
}

module.exports = { renderInvoicePdf };
