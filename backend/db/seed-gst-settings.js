// ============================================================================
// Seed the PLATFORM seller's gst_settings row (apptask Day 34 · §7.15).
// This is Anvatrix's OWN GST profile — the company that ISSUES GST invoices to
// tenants. The invoice generator (src/services/invoices.js → platformGst) reads
// the single `scope = 'platform'` row for the seller GSTIN + state code (the
// place-of-supply CGST/SGST vs IGST split needs it). Until this row exists,
// createInvoice() loud-fails ("gst_settings platform (seller) row missing").
//
// Run:  GST_SELLER_GSTIN=… GST_SELLER_LEGAL_NAME=… GST_SELLER_STATE_CODE=… npm run seed:gst
//   (optional: GST_SELLER_PAN=…, GST_SELLER_ADDRESS=…, GST_SELLER_EMAIL=… [default admin@anvatrix.org])
//
// ENV-DRIVEN — NEVER hardcode the GSTIN (it's the founder's real registration;
// he sets these at deploy). Owner's hand: connects as the owner role (writes DB),
// reads nothing secret. IDEMPOTENT: ON CONFLICT DO UPDATE on the single-platform-row
// partial unique index, so re-running just refreshes the values (no duplicate row).
//
// Prereq: db/migrate-gst-invoice-tables.sql must have been run (creates the table
// + the ux_gst_settings_platform partial unique index this upsert conflicts on).
// ============================================================================

require('dotenv').config();
const { makeOwnerPool } = require('../src/db');

// 15-char India GSTIN: 2-digit state + 5 letters + 4 digits + 1 letter + 1 alnum + 'Z' + 1 alnum.
const GSTIN_RE = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z]{1}[A-Z0-9]{1}Z[A-Z0-9]{1}$/;

function maskGstin(g) {
  if (!g) return '(none)';
  return g.length <= 4 ? g : `${'*'.repeat(g.length - 4)}${g.slice(-4)}`;
}

async function main() {
  const env = process.env;
  const legalName = (env.GST_SELLER_LEGAL_NAME || '').trim();
  const stateCode = (env.GST_SELLER_STATE_CODE || '').trim();
  const gstin = (env.GST_SELLER_GSTIN || '').trim().toUpperCase();
  // Optional extras (the table has these columns — fill when known, else leave NULL).
  const pan = (env.GST_SELLER_PAN || '').trim().toUpperCase() || null;
  const address = (env.GST_SELLER_ADDRESS || '').trim() || null;
  // Seller contact email printed on the invoice. Env-driven (the Day-70 "env-driven, not
  // hardcoded" decision); defaults to the founder's ONLY live mailbox — billing@ does NOT
  // exist, admin@ is the real inbox.
  const email = (env.GST_SELLER_EMAIL || '').trim() || 'admin@anvatrix.org';

  // Required — refuse to write a partial/placeholder seller row.
  if (!legalName || !stateCode || !gstin) {
    console.error(
      'Set GST_SELLER_LEGAL_NAME, GST_SELLER_STATE_CODE, GST_SELLER_GSTIN before running'
    );
    process.exit(1);
  }

  // Validate state_code: exactly 2 digits (GST state code, e.g. 29 = Karnataka). Hard-fail
  // — a non-2-digit code would break the place-of-supply split, and the column is NOT NULL.
  if (!/^[0-9]{2}$/.test(stateCode)) {
    console.error(`GST_SELLER_STATE_CODE must be a 2-digit string (got "${stateCode}")`);
    process.exit(1);
  }

  // Validate GSTIN shape — WARN (don't hard-fail) so an edge/legitimate format can still seed.
  if (!GSTIN_RE.test(gstin)) {
    console.warn(
      `WARNING: GST_SELLER_GSTIN "${gstin}" does not match the 15-char GSTIN format ` +
        '(^NN AAAAA NNNN A AZ Z A$) — seeding anyway; double-check it.'
    );
  } else if (gstin.slice(0, 2) !== stateCode) {
    // The first 2 GSTIN digits ARE the state code — flag a mismatch but don't block.
    console.warn(
      `WARNING: GSTIN state prefix "${gstin.slice(0, 2)}" != GST_SELLER_STATE_CODE "${stateCode}".`
    );
  }

  // DDL/bootstrap connects as the owner role on demand (the long-running server never
  // holds owner creds). gst_settings is RLS-free (system/admin managed).
  const pool = makeOwnerPool();
  try {
    // The single platform (seller) row is guarded by the partial unique index
    // ux_gst_settings_platform ON gst_settings((true)) WHERE scope='platform'.
    // Conflict on that exact index so a re-run UPDATES the one row in place.
    const { rows } = await pool.query(
      `INSERT INTO anvatrix.gst_settings
         (scope, tenant_id, legal_name, trade_name, gstin, state_code, address, pan, email)
       VALUES ('platform', NULL, $1, 'Anvatrix', $2, $3, $4, $5, $6)
       ON CONFLICT ((true)) WHERE scope = 'platform'
       DO UPDATE SET legal_name = EXCLUDED.legal_name,
                     gstin      = EXCLUDED.gstin,
                     state_code = EXCLUDED.state_code,
                     address    = COALESCE(EXCLUDED.address, anvatrix.gst_settings.address),
                     pan        = COALESCE(EXCLUDED.pan, anvatrix.gst_settings.pan),
                     email      = EXCLUDED.email,
                     updated_at = now()
       RETURNING id, legal_name, gstin, state_code, (xmax = 0) AS inserted`,
      // 🔴 Order MUST match the $1..$6 column positions in VALUES above:
      //   $1 legal_name, $2 gstin, $3 state_code, $4 address, $5 pan, $6 email.
      // gstin BEFORE state_code — these were previously SWAPPED, which stored the 2-digit
      // state code into the gstin column and the 15-char GSTIN into state_code → a legally
      // invalid invoice + a broken CGST/SGST place-of-supply split.
      [legalName, gstin, stateCode, address, pan, email]
    );
    const r = rows[0];
    console.log(
      `seed:gst ${r.inserted ? 'created' : 'updated'} platform seller — ` +
        `legal_name="${r.legal_name}", state_code=${r.state_code}, GSTIN ${maskGstin(r.gstin)}`
    );
  } catch (e) {
    console.error('seed:gst failed:', e.message);
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
}

main().catch((e) => {
  console.error('seed:gst failed:', e.message);
  process.exit(1);
});
