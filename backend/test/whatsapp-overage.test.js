// ============================================================================
// Day 77 — WhatsApp cost tracking + month-end overage (live Neon, zz77test- prefix, FK-safe
// teardown). SELF-SKIPS until the Day-77 migrations are run:
//   node db/run-sql.js migrate-messaging-rate-cards.sql
//   node db/run-sql.js migrate-communication-costs.sql   + npm run migrate:rls
//   node db/run-sql.js migrate-wa-overage-invoice.sql
// Seeds via adminPool; drives overage via runOverage({billingMonth}) directly (the date-
// injectable seam — the wall-clock gate lives in the sweeper's tick(), which a test can't move).
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');

const { adminPool } = require('../src/db');
const { getRate, isNewConversation, recordCost, runOverage } = require('../src/services/messagingCosts');
const { createInvoice } = require('../src/services/invoices');

const PREFIX = 'zz77test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const SKIP = 'Day-77 tables not migrated — run migrate-messaging-rate-cards / -communication-costs (+migrate:rls) / -wa-overage-invoice';

let ready = false;
let seededPlatformGst = false;
let seq = 0;
const ids = { over: null, under: null, none: null, paid: null };

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const t of ['invoice_line_items', 'billing_invoices', 'communication_costs', 'tenant_subscriptions', 'users', 'branches']) {
    // eslint-disable-next-line no-await-in-loop
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch { /* absent pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkTenant() {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings)
     VALUES ($1,$2,$3,'{}'::jsonb) RETURNING id`,
    [`${SLUG}-${(seq += 1)}`, 'ZZ77 Overage', `${SLUG}@zz77.invalid`]
  )).rows[0].id;
}

async function mkSub(tenantId, planCode = 'starter', status = 'active') {
  const plan = (await adminPool.query('SELECT id FROM anvatrix.subscription_plans WHERE code = $1', [planCode])).rows[0];
  await adminPool.query(
    `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status, billing_cycle, seats)
     VALUES ($1,$2,$3,'monthly',1)`,
    [tenantId, plan.id, status]
  );
}

// Bulk-seed N billable message cost rows (is_new_conversation=true, cost>0) for a month.
async function seedCosts(tenantId, billingMonth, { category = 'marketing', n = 1, costEach = 0.7846 } = {}) {
  await adminPool.query(
    `INSERT INTO anvatrix.communication_costs
       (tenant_id, customer_id, comm_id, comm_created_at, channel, category, provider,
        is_new_conversation, rate_inr, cost_inr, billing_month)
     SELECT $1, gen_random_uuid(), gen_random_uuid(), now(), 'whatsapp', $2, '360dialog',
            TRUE, $3, $3, $4::date
       FROM generate_series(1, $5::int)`,
    [tenantId, category, costEach, billingMonth, n]
  );
}

const overageInvoiceOf = (tenantId, billingMonth) => adminPool.query(
  `SELECT * FROM anvatrix.billing_invoices
    WHERE tenant_id = $1 AND billing_month = $2 AND invoice_type = 'whatsapp_overage'`,
  [tenantId, billingMonth]
).then((r) => r.rows);

before(async () => {
  const reg = (await adminPool.query(
    `SELECT to_regclass('anvatrix.communication_costs') AS cc,
            to_regclass('anvatrix.messaging_rate_cards') AS rc,
            to_regclass('anvatrix.billing_invoices') AS bi`
  )).rows[0];
  ready = !!(reg.cc && reg.rc && reg.bi);
  if (ready) {
    const col = await adminPool.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_schema='anvatrix' AND table_name='billing_invoices' AND column_name='invoice_type'`
    );
    ready = col.rows.length > 0;
  }
  if (!ready) return;

  await sweep();
  // createInvoice loud-fails without the single platform (seller) gst_settings row — seed a
  // throwaway one ONLY if the DB has none (never clobber a real seeded profile).
  const has = await adminPool.query(`SELECT 1 FROM anvatrix.gst_settings WHERE scope = 'platform' LIMIT 1`);
  if (!has.rows.length) {
    await adminPool.query(
      `INSERT INTO anvatrix.gst_settings (scope, legal_name, trade_name, gstin, state_code, email)
       VALUES ('platform', 'ZZ77 Test Seller', 'Anvatrix', '29ABCDE1234F1Z5', '29', 'billing@zz77test.invalid')`
    );
    seededPlatformGst = true;
  }

  ids.over = await mkTenant(); await mkSub(ids.over);   // starter (500 included) + 600 billable → overage
  ids.under = await mkTenant(); await mkSub(ids.under); // starter + 100 billable → no overage
  ids.none = await mkTenant();                          // NO subscription → no-allowance
  ids.paid = await mkTenant(); await mkSub(ids.paid);   // for the createInvoice back-compat test
});

after(async () => {
  try {
    if (ready) {
      await sweep();
      if (seededPlatformGst) {
        await adminPool.query(`DELETE FROM anvatrix.gst_settings WHERE scope='platform' AND legal_name='ZZ77 Test Seller'`);
      }
    }
  } finally {
    await adminPool.end();
  }
});

describe('Day77 — rate card + cost recording', () => {
  it('getRate returns the seeded Apr-2025 Meta India rate; service is free', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal(await getRate(adminPool, 'marketing'), 0.7846);
    assert.equal(await getRate(adminPool, 'utility'), 0.115);
    assert.equal(await getRate(adminPool, 'authentication'), 0.1955);
    assert.equal(await getRate(adminPool, 'service'), 0); // short-circuits, never queries
  });

  it('recordCost bills once per 24h conversation; an in-window repeat is free; service stays free', async (t) => {
    if (!ready) return t.skip(SKIP);
    const cust = randomUUID();
    const client = await adminPool.connect();
    try {
      await client.query('BEGIN');
      // Two marketing sends to the SAME customer inside the 24h window.
      await recordCost(client, { tenantId: ids.over, customerId: cust, commId: randomUUID(), commCreatedAt: new Date(), category: 'marketing', provider: '360dialog' });
      await recordCost(client, { tenantId: ids.over, customerId: cust, commId: randomUUID(), commCreatedAt: new Date(), category: 'marketing', provider: '360dialog' });
      const rows = (await client.query(
        `SELECT is_new_conversation, cost_inr FROM anvatrix.communication_costs
          WHERE tenant_id=$1 AND customer_id=$2 ORDER BY created_at, id`, [ids.over, cust]
      )).rows;
      assert.equal(rows.length, 2, 'two cost rows written');
      // Per Meta's per-24h-CONVERSATION model: only the first message opens (and is billed for)
      // the conversation; the second within the window extends it for free.
      const billed = rows.filter((r) => Number(r.cost_inr) > 0);
      assert.equal(billed.length, 1, 'only the conversation-opening message is billable');
      assert.equal(billed[0].is_new_conversation, true);
      assert.equal(Number(billed[0].cost_inr), 0.7846);
      const free = rows.filter((r) => Number(r.cost_inr) === 0);
      assert.equal(free.length, 1, 'the in-window repeat is free (no second charge)');
      assert.equal(free[0].is_new_conversation, false);
    } finally {
      await client.query('ROLLBACK').catch(() => {});
      client.release();
    }
  });

  it('isNewConversation: false when a recent billable same-category row exists, true otherwise', async (t) => {
    if (!ready) return t.skip(SKIP);
    const cust = randomUUID();
    await seedCostsForCustomer(ids.over, cust, 'marketing');
    assert.equal(await isNewConversation(adminPool, ids.over, cust, 'marketing'), false, 'recent billable → extends');
    assert.equal(await isNewConversation(adminPool, ids.over, randomUUID(), 'marketing'), true, 'no prior → opens');
    // cleanup this probe row
    await adminPool.query('DELETE FROM anvatrix.communication_costs WHERE tenant_id=$1 AND customer_id=$2', [ids.over, cust]);
  });
});

// A single billable row for a specific customer (24h-probe fixture).
async function seedCostsForCustomer(tenantId, customerId, category) {
  await adminPool.query(
    `INSERT INTO anvatrix.communication_costs
       (tenant_id, customer_id, comm_id, comm_created_at, channel, category, provider,
        is_new_conversation, rate_inr, cost_inr, billing_month)
     VALUES ($1,$2,gen_random_uuid(),now(),'whatsapp',$3,'360dialog',TRUE,0.7846,0.7846,
             date_trunc('month',(now() AT TIME ZONE 'Asia/Kolkata'))::date)`,
    [tenantId, customerId, category]
  );
}

describe('Day77 — month-end overage → PENDING invoice', () => {
  const MONTH = '2026-05-01';

  it('creates ONE pending whatsapp_overage invoice with GST on top + null paid_at/razorpay', async (t) => {
    if (!ready) return t.skip(SKIP);
    await seedCosts(ids.over, MONTH, { category: 'marketing', n: 600, costEach: 0.7846 }); // 600 billable, 500 included
    const out = await runOverage({ tenantId: ids.over, billingMonth: MONTH, when: new Date('2026-06-01T06:30:00Z') });
    assert.equal(out, 'invoiced');

    const inv = await overageInvoiceOf(ids.over, MONTH);
    assert.equal(inv.length, 1, 'exactly one overage invoice');
    const i = inv[0];
    assert.equal(i.status, 'pending', 'PENDING — never auto-charged');
    assert.equal(i.paid_at, null, 'no paid_at on a pending invoice');
    assert.equal(i.razorpay_payment_id, null, 'no payment reference (collection deferred)');
    // overage = 100 conversations; avg cost = 0.7846; overage ₹ = 78.46 → 7846 paise NET; +18% GST → 9258.
    assert.equal(i.taxable_paise, 7846, 'net overage = round(avg × 100) paise');
    assert.equal(i.total_paise, 7846 + Math.round(7846 * 0.18), 'GST added ON TOP (taxInclusive=false)');
    const li = (await adminPool.query('SELECT description FROM anvatrix.invoice_line_items WHERE invoice_id=$1', [i.id])).rows;
    assert.match(li[0].description, /100 messages/, 'line item names the overage count');
  });

  it('is idempotent — a second run for the same month does NOT create a second invoice', async (t) => {
    if (!ready) return t.skip(SKIP);
    const out = await runOverage({ tenantId: ids.over, billingMonth: MONTH, when: new Date('2026-06-01T07:00:00Z') });
    assert.equal(out, 'already-ran');
    assert.equal((await overageInvoiceOf(ids.over, MONTH)).length, 1, 'still exactly one');
  });

  it('no overage when usage is within the allowance', async (t) => {
    if (!ready) return t.skip(SKIP);
    await seedCosts(ids.under, MONTH, { category: 'marketing', n: 100, costEach: 0.7846 }); // < 500 included
    const out = await runOverage({ tenantId: ids.under, billingMonth: MONTH, when: new Date('2026-06-01T06:30:00Z') });
    assert.equal(out, 'no-overage');
    assert.equal((await overageInvoiceOf(ids.under, MONTH)).length, 0, 'no invoice');
  });

  it('no-allowance for a tenant without an active metered subscription', async (t) => {
    if (!ready) return t.skip(SKIP);
    await seedCosts(ids.none, MONTH, { category: 'marketing', n: 999 });
    const out = await runOverage({ tenantId: ids.none, billingMonth: MONTH, when: new Date('2026-06-01T06:30:00Z') });
    assert.equal(out, 'no-allowance');
    assert.equal((await overageInvoiceOf(ids.none, MONTH)).length, 0);
  });

  it('cross-tenant safety: invoicing tenant OVER does not invoice tenant UNDER', async (t) => {
    if (!ready) return t.skip(SKIP);
    // OVER was invoiced above; UNDER must still have zero overage invoices for the month.
    assert.equal((await overageInvoiceOf(ids.under, MONTH)).length, 0);
  });
});

describe('Day77 — createInvoice back-compat (regression)', () => {
  it('default path still produces a PAID subscription invoice (paid_at set, invoice_type NULL)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const client = await adminPool.connect();
    try {
      await client.query('BEGIN');
      const { invoice } = await createInvoice(client, { tenantId: ids.paid, totalPaise: 11800, taxInclusive: true });
      assert.equal(invoice.status, 'paid', 'existing subscription path unchanged');
      assert.ok(invoice.paid_at, 'paid_at is set for a paid invoice');
      assert.equal(invoice.invoice_type, null, 'subscription invoice has NULL invoice_type');
      assert.equal(invoice.quantity === undefined ? 1 : invoice.quantity, 1, 'header total = 11800 (tax-inclusive)');
      assert.equal(invoice.total_paise, 11800);
    } finally {
      await client.query('ROLLBACK').catch(() => {});
      client.release();
    }
  });

  it('pending path sets status=pending with NULL paid_at', async (t) => {
    if (!ready) return t.skip(SKIP);
    const client = await adminPool.connect();
    try {
      await client.query('BEGIN');
      const { invoice } = await createInvoice(client, {
        tenantId: ids.paid, totalPaise: 5000, taxInclusive: false,
        status: 'pending', invoiceType: 'whatsapp_overage', billingMonth: '2026-04-01',
      });
      assert.equal(invoice.status, 'pending');
      assert.equal(invoice.paid_at, null, 'pending invoice has NULL paid_at');
      assert.equal(invoice.invoice_type, 'whatsapp_overage');
      assert.equal(invoice.total_paise, 5000 + Math.round(5000 * 0.18), 'GST added on top');
    } finally {
      await client.query('ROLLBACK').catch(() => {});
      client.release();
    }
  });
});
