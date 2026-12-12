// ============================================================================
// GST engine (Day 34) — pure-function unit tests. No DB, never flakes.
// Verifies the EOD goal: "correct GST split" + sequential FY invoice numbers.
// ============================================================================
const { test } = require('node:test');
const assert = require('node:assert/strict');

const {
  HSN_SAC,
  stateCodeOf,
  computeGst,
  computeGstInclusive,
  fyEndYearFor,
  formatInvoiceNumber,
} = require('../src/services/gst');

test('stateCodeOf reads the 2-digit code from a code or a full GSTIN', () => {
  assert.equal(stateCodeOf('27'), '27');
  assert.equal(stateCodeOf('27ABCDE1234F1Z5'), '27'); // Maharashtra GSTIN
  assert.equal(stateCodeOf('29AAAAA0000A1Z5'), '29'); // Karnataka
  assert.equal(stateCodeOf(null), null);
  assert.equal(stateCodeOf(''), null);
});

test('intra-state → CGST + SGST, no IGST; parts sum to the tax exactly', () => {
  const r = computeGst({ amountPaise: 79900, sellerStateCode: '29', buyerStateCode: '29' });
  assert.equal(r.intraState, true);
  assert.equal(r.igstPaise, 0);
  assert.equal(r.gstPaise, 14382); // round(79900 * 0.18)
  assert.equal(r.cgstPaise + r.sgstPaise, r.gstPaise);
  assert.equal(r.cgstPaise, 7191);
  assert.equal(r.sgstPaise, 7191);
  assert.equal(r.totalPaise, 79900 + 14382);
  assert.equal(r.hsnSac, HSN_SAC);
  assert.equal(r.ratePercent, 18);
  assert.equal(r.placeOfSupply, '29');
});

test('odd tax paise pushes the extra paise to SGST (never lost)', () => {
  const r = computeGst({ amountPaise: 50, sellerStateCode: '07', buyerStateCode: '07' });
  assert.equal(r.gstPaise, 9); // round(50 * 0.18) = 9 (odd)
  assert.equal(r.cgstPaise, 4);
  assert.equal(r.sgstPaise, 5);
  assert.equal(r.cgstPaise + r.sgstPaise, r.gstPaise);
});

test('inter-state → IGST only, no CGST/SGST', () => {
  const r = computeGst({ amountPaise: 79900, sellerStateCode: '29', buyerStateCode: '27' });
  assert.equal(r.intraState, false);
  assert.equal(r.cgstPaise, 0);
  assert.equal(r.sgstPaise, 0);
  assert.equal(r.igstPaise, r.gstPaise);
  assert.equal(r.igstPaise, 14382);
  assert.equal(r.placeOfSupply, '27'); // buyer's state
});

test('no buyer state (B2C, no address) → defaults to intra-state (seller)', () => {
  const r = computeGst({ amountPaise: 100000, sellerStateCode: '29', buyerStateCode: null });
  assert.equal(r.intraState, true);
  assert.equal(r.igstPaise, 0);
  assert.equal(r.placeOfSupply, '29');
});

test('tax-inclusive total is preserved exactly (taxable + gst === charged total)', () => {
  for (const total of [79900, 99900, 149900, 1, 118, 1234567]) {
    const r = computeGstInclusive({ totalPaise: total, sellerStateCode: '29', buyerStateCode: '29' });
    assert.equal(r.totalPaise, total, `total ${total} preserved`);
    assert.equal(r.taxablePaise + r.gstPaise, total, `parts sum to ${total}`);
    assert.equal(r.cgstPaise + r.sgstPaise + r.igstPaise, r.gstPaise, 'split sums to gst');
  }
});

test('inclusive inter-state splits into IGST and still preserves the total', () => {
  const r = computeGstInclusive({ totalPaise: 94282, sellerStateCode: '29', buyerStateCode: '27' });
  assert.equal(r.totalPaise, 94282);
  assert.equal(r.taxablePaise + r.igstPaise, 94282);
  assert.equal(r.cgstPaise, 0);
  assert.equal(r.sgstPaise, 0);
});

test('zero amount yields zero tax (Free plan → no charge)', () => {
  const r = computeGst({ amountPaise: 0, sellerStateCode: '29', buyerStateCode: '29' });
  assert.equal(r.gstPaise, 0);
  assert.equal(r.totalPaise, 0);
});

test('negative amount is rejected', () => {
  assert.throws(() => computeGst({ amountPaise: -1, sellerStateCode: '29' }));
});

test('fyEndYearFor buckets by the Indian FY (Apr 1 IST flip)', () => {
  // April 2025 (IST) → FY 2025-26 → end year 2026.
  assert.equal(fyEndYearFor(new Date('2025-04-01T06:00:00Z')), 2026); // IST 11:30 Apr 1
  // March 2026 (IST) → still FY 2025-26 → 2026.
  assert.equal(fyEndYearFor(new Date('2026-03-31T12:00:00Z')), 2026);
  // April 2026 (IST) → FY 2026-27 → 2027.
  assert.equal(fyEndYearFor(new Date('2026-04-15T00:00:00Z')), 2027);
});

test('fyEndYearFor respects IST across the UTC midnight boundary', () => {
  // 2025-03-31T20:00Z == 2025-04-01T01:30 IST → next FY (2026).
  assert.equal(fyEndYearFor(new Date('2025-03-31T20:00:00Z')), 2026);
  // 2025-03-31T17:00Z == 2025-03-31T22:30 IST → still FY ending 2025.
  assert.equal(fyEndYearFor(new Date('2025-03-31T17:00:00Z')), 2025);
});

test('formatInvoiceNumber pads to 6 digits in the ANVTRX-YYYY-NNNNNN format', () => {
  assert.equal(formatInvoiceNumber(2026, 1), 'ANVTRX-2026-000001');
  assert.equal(formatInvoiceNumber(2026, 123), 'ANVTRX-2026-000123');
  assert.equal(formatInvoiceNumber(2027, 999999), 'ANVTRX-2027-999999');
});
