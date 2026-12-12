'use strict';
// ============================================================================
// GST engine for Anvatrix SaaS invoices (apptask Day 34 · Finalblueprint §7.15).
//
//   • SaaS supply → HSN/SAC 998314, GST 18%.
//   • Place of supply: seller state == buyer state → CGST 9% + SGST 9% (intra);
//     different states → IGST 18% (inter). A buyer with no state (B2C, no address)
//     defaults to the seller's state (intra) per the location-of-supplier rule.
//   • Invoice number: ANVTRX-<FYendYear>-NNNNNN, sequential per Indian FY
//     (Apr 1 → Mar 31, IST), six-digit zero-padded.
//
// All money is integer PAISE. The split is computed so the parts ALWAYS sum back
// to the whole exactly (no floating-point drift, no lost/created paise).
// ============================================================================

const GST_RATE = 0.18; // 18% on SaaS
const HSN_SAC = '998314'; // Software publishing / on-line software supply

// Minutes east of UTC for IST — the Indian financial year flips at Apr 1 *IST*,
// so a charge near the Mar-31/Apr-1 midnight must be bucketed by IST wall-clock.
const IST_OFFSET_MIN = 5 * 60 + 30;

/** First two digits of a GST state code or a full 15-char GSTIN. Null if absent. */
function stateCodeOf(codeOrGstin) {
  if (codeOrGstin == null) return null;
  const m = String(codeOrGstin).trim().match(/^(\d{2})/);
  return m ? m[1] : null;
}

/** Split a total tax amount into CGST/SGST (intra) or IGST (inter), exact to the paise. */
function _splitTax(gstPaise, intraState) {
  if (intraState) {
    const cgst = Math.floor(gstPaise / 2);
    return { cgstPaise: cgst, sgstPaise: gstPaise - cgst, igstPaise: 0 }; // odd paise → SGST
  }
  return { cgstPaise: 0, sgstPaise: 0, igstPaise: gstPaise };
}

function _placeOfSupply(sellerStateCode, buyerStateCode) {
  const seller = stateCodeOf(sellerStateCode);
  const buyer = stateCodeOf(buyerStateCode);
  // No buyer state → place of supply is the seller's state → treat as intra-state.
  const intraState = buyer == null ? true : seller === buyer;
  return { seller, buyer, intraState, placeOfSupply: buyer || seller || null };
}

/**
 * GST on a TAXABLE base (tax added on top): total = amount + 18%.
 * @returns {{taxablePaise,gstPaise,cgstPaise,sgstPaise,igstPaise,totalPaise,
 *            intraState,placeOfSupply,hsnSac,ratePercent}}
 */
function computeGst({ amountPaise, sellerStateCode, buyerStateCode }) {
  const taxable = Math.round(Number(amountPaise) || 0);
  if (taxable < 0) throw new Error('amountPaise must be >= 0');
  const pos = _placeOfSupply(sellerStateCode, buyerStateCode);
  const gst = Math.round(taxable * GST_RATE);
  const split = _splitTax(gst, pos.intraState);
  return {
    taxablePaise: taxable,
    gstPaise: gst,
    ...split,
    totalPaise: taxable + gst,
    intraState: pos.intraState,
    placeOfSupply: pos.placeOfSupply,
    sellerStateCode: pos.seller,
    buyerStateCode: pos.buyer,
    hsnSac: HSN_SAC,
    ratePercent: 18,
  };
}

/**
 * GST extracted from a TAX-INCLUSIVE total (the amount actually charged, e.g. by
 * Razorpay). taxable = round(total / 1.18); gst = total − taxable — so the parts
 * always sum back to the exact charged total (no off-by-one on reconciliation).
 */
function computeGstInclusive({ totalPaise, sellerStateCode, buyerStateCode }) {
  const total = Math.round(Number(totalPaise) || 0);
  if (total < 0) throw new Error('totalPaise must be >= 0');
  const pos = _placeOfSupply(sellerStateCode, buyerStateCode);
  const taxable = Math.round(total / (1 + GST_RATE));
  const gst = total - taxable;
  const split = _splitTax(gst, pos.intraState);
  return {
    taxablePaise: taxable,
    gstPaise: gst,
    ...split,
    totalPaise: total,
    intraState: pos.intraState,
    placeOfSupply: pos.placeOfSupply,
    sellerStateCode: pos.seller,
    buyerStateCode: pos.buyer,
    hsnSac: HSN_SAC,
    ratePercent: 18,
  };
}

/** The Indian-FY END year for a moment (Apr 1 IST → next FY). FY 2025-26 → 2026. */
function fyEndYearFor(when = new Date()) {
  const d = when instanceof Date ? when : new Date(when);
  const ist = new Date(d.getTime() + IST_OFFSET_MIN * 60000);
  const y = ist.getUTCFullYear();
  const m = ist.getUTCMonth(); // 0=Jan … 3=Apr
  return m >= 3 ? y + 1 : y;
}

/** ANVTRX-<fyEndYear>-NNNNNN (6-digit zero-padded). */
function formatInvoiceNumber(fyEndYear, seq) {
  return `ANVTRX-${fyEndYear}-${String(seq).padStart(6, '0')}`;
}

module.exports = {
  GST_RATE,
  HSN_SAC,
  stateCodeOf,
  computeGst,
  computeGstInclusive,
  fyEndYearFor,
  formatInvoiceNumber,
};
