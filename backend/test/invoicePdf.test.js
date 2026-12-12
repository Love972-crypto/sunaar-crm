// ============================================================================
// Invoice PDF rendering (Day 34) — verifies a real, valid PDF buffer is produced
// for both intra-state (CGST+SGST) and inter-state (IGST) invoices.
// ============================================================================
const { test } = require('node:test');
const assert = require('node:assert/strict');

const { renderInvoicePdf } = require('../src/services/invoicePdf');

const seller = {
  legal_name: 'Anvatrix Technologies Pvt Ltd',
  gstin: '29ABCDE1234F1Z5',
  state_code: '29',
  address: 'Bengaluru, Karnataka',
  pan: 'ABCDE1234F',
};

function invoice(extra) {
  return {
    invoice_number: 'ANVTRX-2026-000001',
    issued_at: new Date('2025-06-04T10:00:00Z'),
    taxable_paise: 67712,
    cgst_paise: 6094,
    sgst_paise: 6094,
    igst_paise: 0,
    gst_paise: 12188,
    total_paise: 79900,
    place_of_supply: '29',
    intra_state: true,
    hsn_sac: '998314',
    buyer_legal_name: 'Acme Realty LLP',
    buyer_gstin: '29ZZZZZ9999Z1Z1',
    buyer_state_code: '29',
    plan_code: 'starter',
    razorpay_payment_id: 'pay_TEST123',
    ...extra,
  };
}

async function assertValidPdf(buf) {
  assert.ok(Buffer.isBuffer(buf), 'returns a Buffer');
  assert.ok(buf.length > 800, `non-trivial size (${buf.length} bytes)`);
  assert.equal(buf.subarray(0, 5).toString('latin1'), '%PDF-', 'PDF magic header');
  assert.ok(buf.subarray(-1024).toString('latin1').includes('%%EOF'), 'PDF EOF marker');
}

test('renders a valid intra-state (CGST+SGST) invoice PDF', async () => {
  const buf = await renderInvoicePdf({ invoice: invoice(), seller, buyer: null, lineItems: [] });
  await assertValidPdf(buf);
});

test('renders a valid inter-state (IGST) invoice PDF', async () => {
  const buf = await renderInvoicePdf({
    invoice: invoice({
      cgst_paise: 0,
      sgst_paise: 0,
      igst_paise: 12188,
      place_of_supply: '27',
      intra_state: false,
      buyer_state_code: '27',
    }),
    seller,
    buyer: null,
    lineItems: [],
  });
  await assertValidPdf(buf);
});

test('renders for a B2C unregistered buyer (no GSTIN) without throwing', async () => {
  const buf = await renderInvoicePdf({
    invoice: invoice({ buyer_legal_name: null, buyer_gstin: null }),
    seller,
    buyer: null,
    lineItems: [],
  });
  await assertValidPdf(buf);
});
