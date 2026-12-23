// ============================================================================
// ERP source — the ONLY place that talks to the showroom ERP (23-Dec-2026, owner request).
// ============================================================================
// The showroom ERP keeps its own PostgreSQL, refreshed from the billing software every ten
// minutes. This module READS three things from it and nothing else:
//
//   bills      payments.v_bill_net       one row per bill, returns already taken off
//   customers  crm.customers             mobile, birthday, anniversary (+ first purchase date)
//   kitty      kitty.scheme_customer_accounts   gold-scheme accounts and their pending instalments
//
// It never writes. Every statement runs inside BEGIN TRANSACTION READ ONLY on a connection that
// was opened with default_transaction_read_only=on, so even a mistake here cannot change the ERP.
// Give it a read-only login anyway.
//
// Off unless ERP_DATABASE_URL and ERP_TENANT_ID are both set (config.erp).
// ============================================================================

const { Pool } = require('pg');

const { config } = require('../config');

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

let pool = null;

function isConfigured() {
  return config.erp.databaseUrl !== '' && UUID_RE.test(config.erp.tenantId);
}

function getPool() {
  if (!isConfigured()) throw new Error('erp_not_configured');
  if (!pool) {
    pool = new Pool({
      connectionString: config.erp.databaseUrl,
      ssl: config.erp.ssl ? { rejectUnauthorized: false } : false,
      max: 2,
      idleTimeoutMillis: 30000,
      connectionTimeoutMillis: 15000,
      application_name: 'anvatrix-crm-readonly',
      options: '-c default_transaction_read_only=on -c statement_timeout=120000',
    });
    // An idle connection dropping (ERP restart) must not crash the CRM.
    pool.on('error', () => {});
  }
  return pool;
}

async function read(sql, params = []) {
  const client = await getPool().connect();
  try {
    await client.query('BEGIN TRANSACTION READ ONLY');
    const { rows } = await client.query(sql, params);
    return rows;
  } finally {
    try {
      await client.query('ROLLBACK');
    } catch {
      /* the connection is being thrown away anyway */
    }
    client.release();
  }
}

// The last ten digits of a phone as the ERP stores it, or null when there are not ten.
function mobile10(raw) {
  const digits = String(raw == null ? '' : raw).replace(/\D/g, '');
  return digits.length >= 10 ? digits.slice(-10) : null;
}

// Every bill dated on or after `since` ('YYYY-MM-DD'). A bill with sale lines carries the date of
// its sale; an advance / booking has none and is marked is_sale = false (it is a payment, not a
// purchase — the ERP's own rule).
async function fetchBills(since) {
  const rows = await read(
    `SELECT b.unique_bill_id AS erp_bill_key,
            b.branch_code,
            b.invoice_no,
            to_char(COALESCE(b.sale_first_date, b.first_date), 'YYYY-MM-DD') AS bill_date,
            b.linked_unique_customer_id AS erp_customer_key,
            COALESCE(NULLIF(c.name, ''), b.customer_name) AS customer_name,
            c.mobile,
            COALESCE(b.sales_net_value, 0)::text AS net_amount,
            (b.sale_first_date IS NOT NULL) AS is_sale,
            COALESCE(b.is_fully_returned, FALSE) AS is_fully_returned
       FROM payments.v_bill_net b
       LEFT JOIN crm.customers c ON c.unique_customer_id = b.linked_unique_customer_id
      WHERE COALESCE(b.sale_first_date, b.first_date) >= $1::date
      ORDER BY 4, 1`,
    [since]
  );
  return rows.map((r) => ({ ...r, mobile10: mobile10(r.mobile), mobile: undefined }));
}

// The whole customer master, each with the date of their first REAL purchase in all the history
// the ERP holds (a bill with sale lines, value above zero, not fully returned).
async function fetchCustomers() {
  const rows = await read(
    `SELECT c.unique_customer_id AS erp_customer_key,
            c.branch_code_snapshot AS branch_code,
            c.cust_id,
            c.name,
            c.mobile,
            to_char(COALESCE(c.corrected_birthday, c.birthday), 'YYYY-MM-DD') AS birthday,
            to_char(COALESCE(c.corrected_anniversary, c.anniversary), 'YYYY-MM-DD') AS anniversary,
            to_char(fp.first_date, 'YYYY-MM-DD') AS first_purchase_date,
            (c.contact_restriction = 'do_not_contact') AS do_not_contact
       FROM crm.customers c
       LEFT JOIN (SELECT b.linked_unique_customer_id AS k, min(b.sale_first_date) AS first_date
                    FROM payments.v_bill_net b
                   WHERE b.sale_first_date IS NOT NULL
                     AND b.sales_net_value > 0
                     AND NOT COALESCE(b.is_fully_returned, FALSE)
                   GROUP BY 1) fp ON fp.k = c.unique_customer_id
      WHERE c.unique_customer_id IS NOT NULL`
  );
  return rows.map((r) => ({ ...r, mobile10: mobile10(r.mobile), mobile: undefined }));
}

// Scheme accounts that are running: group active, maturity open, not closed — the same rule the
// ERP's own RSO calling screen uses (is_actionable), with its own pending-instalment count.
async function fetchKittyAccounts() {
  const rows = await read(
    `SELECT k.source_record_key AS account_key,
            k.branch_code,
            k.customer_id AS cust_id,
            k.customer_name,
            k.mobile_number AS mobile,
            k.scheme_type,
            k.scheme_account_no,
            k.installment_amount::text AS installment_amount,
            k.total_installments,
            k.paid_installments,
            GREATEST(COALESCE(k.pending_installments, 0), 0) AS pending_installments,
            to_char(k.draw_date, 'YYYY-MM-DD') AS draw_date,
            to_char(k.last_payment_date, 'YYYY-MM-DD') AS last_payment_date
       FROM kitty.scheme_customer_accounts k
      WHERE k.seen_now AND k.is_actionable`
  );
  return rows.map((r) => ({ ...r, mobile10: mobile10(r.mobile), mobile: undefined }));
}

async function ping() {
  const rows = await read('SELECT 1 AS ok');
  return rows.length === 1;
}

async function close() {
  const p = pool;
  pool = null;
  if (p) await p.end();
}

module.exports = {
  isConfigured, fetchBills, fetchCustomers, fetchKittyAccounts, ping, close,
  _test: { mobile10 },
};
