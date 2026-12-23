// ============================================================================
// ERP link + CRM-Lite calling (23-Dec-2026) — integration tests.
// ============================================================================
// The REAL Express app and database (RLS roles active), with a PRETEND ERP: runOnce() is given a
// `source` object that returns invented bills / customers / kitty accounts, so nothing outside
// this database is ever contacted.
//
// Locks the owner's rules end to end:
//   • a showroom bill lands on the CRM person who SPOKE to that number before it — by itself;
//   • no conversation, an old customer, a later month, a return, an advance → not credited, and
//     the admin list says which;
//   • running it again changes nothing (no second entry, no second notification);
//   • a full return takes the bill off; a part return changes its value;
//   • an admin can put a bill on / take it off by hand, and the automatic rules then leave it alone;
//   • staff can no longer type a purchase in once the link is on; admin still can;
//   • CRM-Lite: thank-you / birthday / kitty calls are listed once, shared equally, seen only by
//     the person they are given to, and "called" comes from the phone's own call log;
//   • another company sees none of it.
//
// SELF-SKIPS until db/migrate-erp-link.sql has run. Only `zzerp-` rows are created.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { config } = require('../src/config');
const { signAccessToken } = require('../src/middleware/auth');
const sweeper = require('../src/jobs/erpSyncSweeper');

const PREFIX = 'zzerp-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SKIP = 'ERP link not migrated yet — run: npm run migrate:all';
const CODE = `ZE${RUN}`.toUpperCase().slice(0, 12);

const ids = {};
const tokens = {};
let server;
let BASE;
let ready = false;
let TODAY;
let YESTERDAY;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json, text, headers: res.headers };
}

const mint = (id, tenantId, role) => signAccessToken({
  id, tenant_id: tenantId, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1,
});

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.calling_tasks WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.calling_duties WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like); // cascades conversions
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like); // cascades the erp_* mirror
}

// tenantContext COMMITs on the response 'finish' event — wait for a write to be visible.
async function settled(read, want) {
  for (let i = 0; i < 60; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    if (JSON.stringify(await read()) === JSON.stringify(want)) return;
    // eslint-disable-next-line no-await-in-loop
    await new Promise((r) => setTimeout(r, 25));
  }
}

// ── the pretend ERP ───────────────────────────────────────────────────────────
// March 2026 is the month the rules start in this test, so every date below is fixed.
const M = (n) => `97${RUN.replace(/[^0-9]/g, '').padEnd(4, '7').slice(0, 4)}${String(n).padStart(4, '0')}`;
const erp = { bills: [], customers: [], kitty: [] };
const source = {
  fetchBills: async (since) => erp.bills.filter((b) => b.bill_date >= since).map((b) => ({ ...b })),
  fetchCustomers: async () => erp.customers.map((c) => ({ ...c })),
  fetchKittyAccounts: async () => erp.kitty.map((k) => ({ ...k })),
};
let custNo = 0;
function erpCustomer(name, mobile, extra = {}) {
  custNo += 1;
  const c = {
    erp_customer_key: `11/${9000 + custNo}`, branch_code: CODE, cust_id: String(9000 + custNo), name,
    mobile10: mobile, birthday: null, anniversary: null, first_purchase_date: null, do_not_contact: false, ...extra,
  };
  erp.customers.push(c);
  return c;
}
let billNo = 0;
function erpBill(customer, date, amount, extra = {}) {
  billNo += 1;
  const b = {
    erp_bill_key: `2026/11/${RUN}-${billNo}`, branch_code: CODE, invoice_no: `${RUN}-${billNo}`, bill_date: date,
    erp_customer_key: customer ? customer.erp_customer_key : null, customer_name: customer ? customer.name : 'Walk-in',
    mobile10: customer ? customer.mobile10 : null, net_amount: String(amount), is_sale: true, is_fully_returned: false, ...extra,
  };
  erp.bills.push(b);
  return b;
}
// The story's bills are in March 2026, far outside the usual "last few days" window, so every
// run here re-reads from the start day.
const run = (masters = true) => sweeper.runOnce({
  masters, source, tenantId: ids.tenantA, push: false, billsSince: '2026-03-01',
});

const billRow = async (b) => (await adminPool.query(
  `SELECT match_status, matched_customer_id, matched_agent_id, conversion_id, locked_by, lock_reason
     FROM anvatrix.erp_bills WHERE tenant_id = $1 AND erp_bill_key = $2`, [ids.tenantA, b.erp_bill_key])).rows[0];
const conversions = async (leadId, { all = false } = {}) => (await adminPool.query(
  `SELECT id, source, erp_bill_key, purchase_amount::float8 AS amount, to_char(bill_date, 'YYYY-MM-DD') AS bill_date,
          agent_id, store_customer_id, customer_mobile, branch_id, voided_at IS NOT NULL AS voided, void_reason
     FROM anvatrix.lead_conversions WHERE tenant_id = $1 AND customer_id = $2 ${all ? '' : 'AND voided_at IS NULL'}
    ORDER BY created_at, id`, [ids.tenantA, leadId])).rows;
const leadRow = async (leadId) => (await adminPool.query(
  `SELECT lifecycle_stage, deal_value::float8 AS deal_value FROM anvatrix.customers WHERE id = $1`, [leadId])).rows[0];

const S = {}; // the story's customers, bills and leads

before(async () => {
  ready = (await adminPool.query(`SELECT to_regclass('anvatrix.erp_bills') AS t`)).rows[0].t != null;
  if (!ready) return;
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  await sweep();
  const d = (await adminPool.query(
    `SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata')::date, 'YYYY-MM-DD') AS today,
            to_char((now() AT TIME ZONE 'Asia/Kolkata')::date - 1, 'YYYY-MM-DD') AS yesterday`)).rows[0];
  TODAY = d.today;
  YESTERDAY = d.yesterday;

  const rules = {
    slabs: [{ from: 0, rate: 50 }, { from: 25, rate: 75 }],
    big_bill_tiers: [{ amount: 1500000, bills: 2 }, { amount: 2500000, bills: 3 }, { amount: 5000000, bills: 4 }],
    split_window_days: 2, month_rule_from: '2026-03', call_rule: { enabled: true, max_days: 0 }, min_bill_amount: 0,
  };
  const mkTenant = async (label, settings) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry, settings) VALUES ($1,$2,$3,$4,$5::jsonb) RETURNING id`,
    [`${PREFIX}${RUN}-${label}`, `ZZERP ${label}`, `${PREFIX}${RUN}-${label}@zzerp.invalid`, 'real_estate', JSON.stringify(settings)],
  )).rows[0].id;
  ids.tenantA = await mkTenant('a', { timezone: 'Asia/Kolkata', incentive_rules: rules });
  ids.tenantB = await mkTenant('b', {});

  let n = 0;
  const mkUser = async (tenant, role, label) => {
    n += 1;
    return (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, emp_code)
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id`,
      [tenant, role, `ZZERP ${label}`, `94${String(Date.now() % 1e6).padStart(6, '0')}${String(n).padStart(2, '0')}`,
       `${PREFIX}${RUN}-${label}@zzerp.invalid`, 'x_not_a_real_password_hash', `ZE-${label}`],
    )).rows[0].id;
  };
  for (const [label, role] of [['owner', 'super_admin'], ['admin', 'admin'], ['manager', 'manager'], ['riya', 'user'],
    ['karan', 'user'], ['lata', 'user'], ['mohan', 'user'], ['nisha', 'user']]) {
    // eslint-disable-next-line no-await-in-loop
    ids[label] = await mkUser(ids.tenantA, role, label);
    tokens[label] = mint(ids[label], ids.tenantA, role);
  }
  ids.ownerB = await mkUser(ids.tenantB, 'super_admin', 'ownerb');
  tokens.ownerB = mint(ids.ownerB, ids.tenantB, 'super_admin');
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, `ZZERP Showroom ${RUN}`, CODE])).rows[0].id;

  let leadNo = 0;
  // A lead on `mobile`, held by `agent`, with connected / unconnected calls on the given days.
  const mkLead = async (label, mobile, agent, calls = []) => {
    leadNo += 1;
    const id = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, assigned_agent_id, lifecycle_stage, created_at)
       VALUES ($1,$2,$3,$4,'opportunity', timestamptz '2026-01-05 10:00+05:30') RETURNING id`,
      [ids.tenantA, `ZZERP Lead ${label}`, `+91${mobile}`, agent])).rows[0].id;
    let c = 0;
    for (const [day, seconds, byWhom] of calls) {
      c += 1;
      // eslint-disable-next-line no-await-in-loop
      await adminPool.query(
        `INSERT INTO anvatrix.call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                         raw_number, phone_e164, call_type, occurred_at, duration_seconds)
         VALUES ($1,$2,$3,'zzerp',$4,$5,$5,'outgoing', ($6 || ' 11:00+05:30')::timestamptz, $7)`,
        [ids.tenantA, byWhom || agent, id, `zzerp-${RUN}-${leadNo}-${c}`, `+91${mobile}`, day, seconds]);
    }
    return id;
  };

  // ── the story (all bills in March 2026, the first month of the rules) ──
  S.anita = erpCustomer('Anita', M(1));
  S.anitaBill = erpBill(S.anita, '2026-03-12', 85000);
  S.anitaLead = await mkLead('anita', M(1), ids.riya, [['2026-03-10', 120]]);

  S.balraj = erpCustomer('Balraj', M(2));
  S.balraj1 = erpBill(S.balraj, '2026-03-05', 900000);
  S.balraj2 = erpBill(S.balraj, '2026-03-27', 800000);
  S.balrajLead = await mkLead('balraj', M(2), ids.riya, [['2026-03-01', 200]]);

  S.chetan = erpCustomer('Chetan', M(3));
  S.chetanBill = erpBill(S.chetan, '2026-03-14', 120000);
  S.chetanLead = await mkLead('chetan', M(3), ids.karan, [['2026-03-10', 0]]); // dialled, nobody picked up

  S.divya = erpCustomer('Divya', M(4), { first_purchase_date: '2025-07-01' });
  S.divyaBill = erpBill(S.divya, '2026-03-15', 64000);
  S.divyaLead = await mkLead('divya', M(4), ids.karan, [['2026-03-11', 95]]);

  S.ekta = erpCustomer('Ekta', M(5), { first_purchase_date: '2026-02-20' });
  S.ektaBill = erpBill(S.ekta, '2026-03-16', 73000);
  S.ektaLead = await mkLead('ekta', M(5), ids.karan, [['2026-02-10', 150]]);

  S.farah = erpCustomer('Farah', M(6));
  S.farahBill = erpBill(S.farah, '2026-03-17', 45000); // nobody's lead

  S.gagan = erpCustomer('Gagan', M(7));
  S.gaganBill = erpBill(S.gagan, '2026-03-18', 0, { is_fully_returned: true });
  S.gaganLead = await mkLead('gagan', M(7), ids.riya, [['2026-03-16', 80]]);

  S.harsh = erpCustomer('Harsh', M(8));
  S.harshBill = erpBill(S.harsh, '2026-03-19', 25000, { is_sale: false }); // an advance
  S.harshLead = await mkLead('harsh', M(8), ids.karan, [['2026-03-17', 60]]);

  S.indu = erpCustomer('Indu', M(9));
  S.induBill = erpBill(S.indu, '2026-03-20', 5200000);
  S.induLead = await mkLead('indu', M(9), ids.karan, [['2026-03-13', 300]]);

  S.jeevan = erpCustomer('Jeevan', M(10));
  S.jeevanBill = erpBill(S.jeevan, '2026-03-21', 91000);
  S.jeevanLead = await mkLead('jeevan', M(10), ids.riya, [['2026-03-25', 140]]); // called AFTER the bill

  // The showroom's own number on six walk-ins: a bill on it can be nobody's.
  const SHOP = M(99);
  for (let i = 0; i < 6; i += 1) erpCustomer(`Walk-in ${i}`, SHOP);
  S.kirtiBill = erpBill(erp.customers[erp.customers.length - 1], '2026-03-22', 30000);
  S.shopLead = await mkLead('shop', SHOP, ids.riya, [['2026-03-01', 50]]);

  // Somebody ELSE spoke to Lalit — the lead's own person did not.
  S.lalit = erpCustomer('Lalit', M(11));
  S.lalitBill = erpBill(S.lalit, '2026-03-23', 55000);
  S.lalitLead = await mkLead('lalit', M(11), ids.riya, [['2026-03-20', 100, ids.karan]]);

  S.feb = erpBill(erpCustomer('Before start', M(12)), '2026-02-25', 40000); // before the rules start

  // ── CRM-Lite: yesterday's buyers, today's birthdays, kitty ──
  S.buyer1 = erpCustomer('Buyer One', M(21));
  erpBill(S.buyer1, YESTERDAY, 30000);
  erpBill(S.buyer1, YESTERDAY, 20000); // two bills, ONE thank-you call
  S.buyer2 = erpCustomer('Buyer Two', M(22));
  erpBill(S.buyer2, YESTERDAY, 15000);
  S.buyer3 = erpCustomer('Buyer Three', M(23));
  erpBill(S.buyer3, YESTERDAY, 9000);
  S.buyer4 = erpCustomer('Buyer Four', M(24));
  erpBill(S.buyer4, YESTERDAY, 7000);
  erpBill(erpCustomer('Returned Buyer', M(25)), YESTERDAY, 0, { is_fully_returned: true }); // no thank-you
  erpBill(erpCustomer('Today Buyer', M(26)), TODAY, 5000); // thanked tomorrow, not today

  const md = TODAY.slice(5);
  erpCustomer('Birthday One', M(31), { birthday: `1990-${md}` });
  erpCustomer('Birthday Two', M(32), { birthday: `1985-${md}` });
  erpCustomer('Birthday Twin', M(32), { birthday: `2015-${md}` }); // same household number: ONE call
  erpCustomer('Birthday DNC', M(33), { birthday: `1970-${md}`, do_not_contact: true }); // asked not to be rung
  erpCustomer('Other Day', M(34), { birthday: '1990-01-01' === `1990-${md}` ? '1990-06-15' : '1990-01-01' });
  erpCustomer('Anniversary One', M(35), { anniversary: `2010-${md}` });

  const kitty = (nn, mobile, pending, extra = {}) => erp.kitty.push({
    account_key: `${RUN}-k${nn}`, branch_code: CODE, cust_id: String(7000 + nn), customer_name: `Kitty ${nn}`, mobile10: mobile,
    scheme_type: 'YGS 8', scheme_account_no: `A-${nn}`, installment_amount: '3000', total_installments: 8,
    paid_installments: 2, pending_installments: pending, draw_date: null, last_payment_date: null, ...extra,
  });
  kitty(1, M(41), 1);
  kitty(2, M(42), 3);
  kitty(3, M(43), 2);
  kitty(4, M(44), 0); // nothing pending → no call
  kitty(5, M(41), 2, { scheme_type: 'YGS 12' }); // second account, same customer: still one call
  kitty(6, M(45), 1);

  for (const [user, kinds] of [['lata', ['thank_you', 'celebration']], ['mohan', ['thank_you', 'kitty']], ['nisha', ['kitty']]]) {
    for (const kind of kinds) {
      // eslint-disable-next-line no-await-in-loop
      await adminPool.query(`INSERT INTO anvatrix.calling_duties (tenant_id, user_id, kind) VALUES ($1,$2,$3)`,
        [ids.tenantA, ids[user], kind]);
    }
  }

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await new Promise((r) => setTimeout(r, 300));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('the link puts showroom bills on the right account, by itself', () => {
  let first;
  it('one run reads the pretend ERP and decides every bill', async (t) => {
    if (!ready) return t.skip(SKIP);
    first = await run();
    assert.equal(first.customers, erp.customers.length);
    assert.equal(first.bills, erp.bills.length - 1, 'the February bill is before the start day: not even copied');
    assert.equal(await billRow(S.feb), undefined);
    assert.equal(first.credited, 4, 'Anita, Balraj ×2, Indu');
  });

  it('spoke before the bill, new customer → credited to the person who holds the lead', async (t) => {
    if (!ready) return t.skip(SKIP);
    const b = await billRow(S.anitaBill);
    assert.deepEqual([b.match_status, b.matched_customer_id, b.matched_agent_id], ['credited', S.anitaLead, ids.riya]);
    const [c] = await conversions(S.anitaLead);
    assert.deepEqual([c.source, c.erp_bill_key, c.amount, c.bill_date, c.agent_id, c.customer_mobile, c.branch_id],
      ['erp', S.anitaBill.erp_bill_key, 85000, '2026-03-12', ids.riya, M(1), ids.branch]);
    assert.equal(c.store_customer_id, S.anita.cust_id, "the showroom's own Customer ID, from the ERP");
    assert.deepEqual(await leadRow(S.anitaLead), { lifecycle_stage: 'won', deal_value: 85000 }, 'the lead becomes Won by itself');
  });

  it('two bills in the first month are both credited → 17 lakh → counts as 2 bills', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.deepEqual((await conversions(S.balrajLead)).map((c) => c.amount), [900000, 800000]);
    assert.equal((await leadRow(S.balrajLead)).deal_value, 1700000);
    const r = await api('GET', '/v1/incentives?month=2026-03', { token: tokens.owner });
    assert.equal(r.status, 200);
    const riya = r.json.agents.find((a) => a.agent_id === ids.riya);
    // Anita 1 + Balraj 2 = 3 bills.
    assert.deepEqual([riya.customers, riya.bills, riya.big_bills], [2, 3, 1]);
    const karan = r.json.agents.find((a) => a.agent_id === ids.karan);
    assert.deepEqual([karan.customers, karan.bills], [1, 4], 'Indu at 52 lakh counts as 4');
  });

  it('every bill that is NOT credited says why', async (t) => {
    if (!ready) return t.skip(SKIP);
    const st = async (b) => (await billRow(b)).match_status;
    assert.equal(await st(S.chetanBill), 'no_call', 'a dial nobody answered is not a conversation');
    assert.equal(await st(S.divyaBill), 'old_customer');
    assert.equal(await st(S.ektaBill), 'later_month');
    assert.equal(await st(S.farahBill), 'no_lead');
    assert.equal(await st(S.gaganBill), 'not_a_sale');
    assert.equal(await st(S.harshBill), 'not_a_sale');
    assert.equal(await st(S.jeevanBill), 'no_call', 'called only after the bill');
    assert.equal(await st(S.kirtiBill), 'no_customer', "the showroom's own number identifies nobody");
    assert.equal(await st(S.lalitBill), 'no_call', "somebody else's call does not count for the lead's owner");
    for (const lead of [S.chetanLead, S.divyaLead, S.ektaLead, S.gaganLead, S.harshLead, S.jeevanLead, S.shopLead, S.lalitLead]) {
      // eslint-disable-next-line no-await-in-loop
      assert.equal((await conversions(lead)).length, 0);
      // eslint-disable-next-line no-await-in-loop
      assert.equal((await leadRow(lead)).lifecycle_stage, 'opportunity', 'an uncredited bill does not move the lead');
    }
  });

  it('the person is told once per bill', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { rows } = await adminPool.query(
      `SELECT user_id, count(*)::int AS n FROM anvatrix.notifications
        WHERE tenant_id = $1 AND event_type = 'incentive.bill_credited' GROUP BY 1`, [ids.tenantA]);
    assert.deepEqual(Object.fromEntries(rows.map((r) => [r.user_id, r.n])), { [ids.riya]: 3, [ids.karan]: 1 });
  });

  it('running it again changes nothing', async (t) => {
    if (!ready) return t.skip(SKIP);
    const again = await run();
    assert.deepEqual([again.credited, again.removed], [0, 0]);
    assert.equal((await conversions(S.anitaLead, { all: true })).length, 1);
    assert.equal((await conversions(S.balrajLead, { all: true })).length, 2);
    const n = (await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.notifications WHERE tenant_id = $1 AND event_type = 'incentive.bill_credited'`,
      [ids.tenantA])).rows[0].n;
    assert.equal(n, 4);
  });

  it('a call log that arrives late (phone synced afterwards) gets the bill credited on the next run', async (t) => {
    if (!ready) return t.skip(SKIP);
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                       raw_number, phone_e164, call_type, occurred_at, duration_seconds)
       VALUES ($1,$2,NULL,'zzerp',$3,$4,$4,'incoming', timestamptz '2026-03-13 18:00+05:30', 75)`,
      [ids.tenantA, ids.karan, `zzerp-${RUN}-late`, `+91${M(3)}`]);
    const r = await run(false);
    assert.equal(r.credited, 1);
    assert.equal((await billRow(S.chetanBill)).match_status, 'credited');
    assert.equal((await conversions(S.chetanLead))[0].agent_id, ids.karan);
  });

  it('a part return changes the value; a full return takes the bill off', async (t) => {
    if (!ready) return t.skip(SKIP);
    S.anitaBill.net_amount = '60000';
    S.induBill.net_amount = '0';
    S.induBill.is_fully_returned = true;
    const r = await run();
    assert.equal(r.removed, 1);
    assert.equal((await conversions(S.anitaLead))[0].amount, 60000);
    assert.equal((await leadRow(S.anitaLead)).deal_value, 60000);
    assert.equal((await billRow(S.induBill)).match_status, 'not_a_sale');
    assert.equal((await conversions(S.induLead)).length, 0);
    const all = await conversions(S.induLead, { all: true });
    assert.deepEqual([all.length, all[0].voided], [1, true], 'kept as history, not deleted');
    assert.equal((await leadRow(S.induLead)).deal_value, 0);
    const inc = await api('GET', '/v1/incentives?month=2026-03', { token: tokens.owner });
    const karan = inc.json.agents.find((a) => a.agent_id === ids.karan);
    assert.equal(karan.bills, 1, 'only Chetan now: a returned bill pays nothing');
  });

  it('a bill already typed in by hand is not added a second time', async (t) => {
    if (!ready) return t.skip(SKIP);
    const cust = erpCustomer('Typed', M(13));
    const bill = erpBill(cust, '2026-03-24', 33000);
    const lead = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, assigned_agent_id, lifecycle_stage, won_at)
       VALUES ($1,'ZZERP Lead typed',$2,$3,'won', now()) RETURNING id`, [ids.tenantA, `+91${M(13)}`, ids.riya])).rows[0].id;
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                       raw_number, phone_e164, call_type, occurred_at, duration_seconds)
       VALUES ($1,$2,$3,'zzerp',$4,$5,$5,'outgoing', timestamptz '2026-03-20 11:00+05:30', 90)`,
      [ids.tenantA, ids.riya, lead, `zzerp-${RUN}-typed`, `+91${M(13)}`]);
    await adminPool.query(
      `INSERT INTO anvatrix.lead_conversions (tenant_id, customer_id, branch_id, showroom_name, conversion_type,
         store_customer_id, customer_mobile, invoices, purchase_amount, bill_date, agent_id, recorded_by)
       VALUES ($1,$2,$3,'ZZERP Showroom','purchase',$4,$5,$6::jsonb,33000,'2026-03-24',$7,$7)`,
      [ids.tenantA, lead, ids.branch, cust.cust_id, M(13), JSON.stringify([{ number: ` ${bill.invoice_no.toLowerCase()} `, amount: 33000 }]), ids.riya]);
    await run(false);
    const rows = await conversions(lead, { all: true });
    assert.equal(rows.length, 1, 'still the one typed entry');
    const b = await billRow(bill);
    assert.deepEqual([b.match_status, b.conversion_id], ['credited', rows[0].id]);
  });
});

describe('the admin list and the hand decisions', () => {
  it('owner/admin see every bill with its reason; nobody else does', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/erp/bills?from=2026-03-01&to=2026-03-31', { token: tokens.admin });
    assert.equal(r.status, 200);
    const by = Object.fromEntries(r.json.counts.map((c) => [c.status, c.bills]));
    assert.deepEqual([by.credited, by.no_call, by.old_customer, by.later_month, by.no_lead, by.not_a_sale, by.no_customer],
      [5, 2, 1, 1, 1, 3, 1]);
    const anita = r.json.data.find((x) => x.erp_bill_key === S.anitaBill.erp_bill_key);
    assert.deepEqual([anita.status, anita.lead_name, anita.agent_name, anita.net_amount, anita.locked],
      ['credited', 'ZZERP Lead anita', 'ZZERP riya', 60000, false]);
    assert.equal(r.json.credit_from, '2026-03-01');
    for (const who of ['manager', 'riya', 'lata']) {
      // eslint-disable-next-line no-await-in-loop
      assert.equal((await api('GET', '/v1/erp/bills', { token: tokens[who] })).status, 403, who);
    }
    assert.equal((await api('GET', '/v1/erp/bills', {})).status, 401);
  });

  it('filters: one status, a search by bill number / name / mobile', async (t) => {
    if (!ready) return t.skip(SKIP);
    const q = (s) => api('GET', `/v1/erp/bills?from=2026-03-01&to=2026-03-31&${s}`, { token: tokens.owner });
    assert.deepEqual((await q('status=old_customer')).json.data.map((x) => x.customer_name), ['Divya']);
    assert.deepEqual((await q(`q=${S.farahBill.invoice_no}`)).json.data.map((x) => x.customer_name), ['Farah']);
    assert.deepEqual((await q(`q=${M(5)}`)).json.data.map((x) => x.customer_name), ['Ekta']);
    assert.equal((await q('status=nonsense')).status, 400);
    assert.equal((await api('GET', '/v1/erp/bills?from=2026-03-31&to=2026-03-01', { token: tokens.owner })).status, 400);
  });

  it('another company sees none of it', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/erp/bills?from=2026-01-01&to=2026-12-31', { token: tokens.ownerB });
    assert.equal(r.status, 200);
    assert.deepEqual([r.json.data.length, r.json.counts.length], [0, 0]);
    const credit = await api('POST', '/v1/erp/bills/credit', {
      token: tokens.ownerB, body: { erp_bill_key: S.jeevanBill.erp_bill_key, customer_id: S.jeevanLead, reason: 'cross tenant' },
    });
    assert.equal(credit.status, 404);
  });

  it('an admin puts a bill on by hand (with a reason) — and the automatic rules then leave it alone', async (t) => {
    if (!ready) return t.skip(SKIP);
    const body = { erp_bill_key: S.jeevanBill.erp_bill_key, customer_id: S.jeevanLead, reason: 'Spoke on WhatsApp call' };
    assert.equal((await api('POST', '/v1/erp/bills/credit', { token: tokens.riya, body })).status, 403);
    assert.equal((await api('POST', '/v1/erp/bills/credit', { token: tokens.admin, body: { ...body, reason: 'x' } })).status, 400, 'a reason is required');
    const r = await api('POST', '/v1/erp/bills/credit', { token: tokens.admin, body });
    assert.equal(r.status, 200);
    assert.deepEqual([r.json.bill.status, r.json.bill.agent_name, r.json.bill.locked, r.json.bill.lock_reason],
      ['credited', 'ZZERP riya', true, 'Spoke on WhatsApp call']);
    await settled(async () => (await conversions(S.jeevanLead)).length, 1);
    assert.equal((await leadRow(S.jeevanLead)).lifecycle_stage, 'won');
    await run(false);
    assert.equal((await billRow(S.jeevanBill)).match_status, 'credited', 'the rules said no_call; the admin said yes');
    const audit = (await adminPool.query(
      `SELECT event_type, actor_user_id, payload->>'reason' AS reason FROM anvatrix.domain_events
        WHERE tenant_id = $1 AND event_type LIKE 'erp_bill.%' ORDER BY created_at`, [ids.tenantA])).rows;
    assert.deepEqual(audit, [{ event_type: 'erp_bill.credited', actor_user_id: ids.admin, reason: 'Spoke on WhatsApp call' }]);
  });

  it('…can give it to a different person', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/erp/bills/credit', {
      token: tokens.owner,
      body: { erp_bill_key: S.jeevanBill.erp_bill_key, customer_id: S.jeevanLead, agent_id: ids.karan, reason: 'Karan closed it' },
    });
    assert.equal(r.status, 200);
    assert.equal(r.json.bill.agent_name, 'ZZERP karan');
    await settled(async () => (await conversions(S.jeevanLead)).map((c) => c.agent_id), [ids.karan]);
    assert.equal((await conversions(S.jeevanLead, { all: true })).length, 2, "Riya's entry is cancelled, not deleted");
    const bad = await api('POST', '/v1/erp/bills/credit', {
      token: tokens.owner,
      body: { erp_bill_key: S.jeevanBill.erp_bill_key, customer_id: S.jeevanLead, agent_id: ids.ownerB, reason: 'other company' },
    });
    assert.equal(bad.status, 400);
  });

  it('…cannot credit something that is not a sale', async (t) => {
    if (!ready) return t.skip(SKIP);
    for (const b of [S.harshBill, S.gaganBill]) {
      // eslint-disable-next-line no-await-in-loop
      const r = await api('POST', '/v1/erp/bills/credit', {
        token: tokens.owner, body: { erp_bill_key: b.erp_bill_key, customer_id: S.harshLead, reason: 'trying anyway' },
      });
      assert.deepEqual([r.status, r.json.error], [409, 'not_a_sale']);
    }
  });

  it('…takes a bill off, and it is not put back by the next run', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', '/v1/erp/bills/remove', {
      token: tokens.admin, body: { erp_bill_key: S.balraj2.erp_bill_key, reason: 'Exchange, not a new sale' },
    });
    assert.equal(r.status, 200);
    assert.deepEqual([r.json.bill.status, r.json.bill.locked], ['removed', true]);
    await settled(async () => (await conversions(S.balrajLead)).map((c) => c.amount), [900000]);
    assert.equal((await leadRow(S.balrajLead)).deal_value, 900000);
    await run(false);
    assert.equal((await billRow(S.balraj2)).match_status, 'removed');
    assert.equal((await conversions(S.balrajLead)).length, 1);
  });

  it('…hands it back to the automatic rules', async (t) => {
    if (!ready) return t.skip(SKIP);
    const back = await api('POST', '/v1/erp/bills/auto', { token: tokens.admin, body: { erp_bill_key: S.balraj2.erp_bill_key } });
    assert.equal(back.status, 200);
    assert.deepEqual([back.json.bill.status, back.json.bill.locked], ['credited', false]);
    await settled(async () => (await conversions(S.balrajLead)).length, 2);
    assert.equal((await api('POST', '/v1/erp/bills/auto', { token: tokens.admin, body: { erp_bill_key: 'nope' } })).status, 404);
  });

  it('status: not connected here (no ERP login in the test), last run is shown', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/erp/status', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.connected, false);
    assert.equal(r.json.credit_from, '2026-03-01');
    assert.equal(r.json.bills_from, '2026-03-01');
    assert.ok(r.json.bills_synced_at && r.json.masters_synced_at);
    assert.equal(r.json.calling_built_for, TODAY);
    assert.equal(r.json.last_error, null);
    assert.equal((await api('GET', '/v1/erp/status', { token: tokens.riya })).status, 403);
    assert.deepEqual([(await api('POST', '/v1/erp/sync', { token: tokens.admin, body: {} })).status], [409], 'nothing to sync from');
  });
});

describe('typing a bill in by hand once the link is on', () => {
  const body = () => ({
    conversion_type: 'purchase', store_customer_id: '777', customer_mobile: '9220595959', branch_id: ids.branch,
    invoices: [{ number: `HAND-${RUN}`, amount: 12000 }], bill_date: '2026-03-28',
  });
  let saved;
  before(() => { saved = { ...config.erp }; });
  after(() => { Object.assign(config.erp, saved); });

  it('link off → staff can still type a purchase in (nothing changes for anybody else)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const g = await api('GET', `/v1/customers/${S.anitaLead}/conversions`, { token: tokens.riya });
    assert.deepEqual([g.json.purchases_from_erp, g.json.purchase_closed_from, g.json.can_cancel], [false, null, false]);
    assert.equal(g.json.data[0].source, 'erp');
  });

  it('link on → staff cannot type a purchase dated from the start day; an older bill and a kitty still can', async (t) => {
    if (!ready) return t.skip(SKIP);
    config.erp.databaseUrl = 'postgresql://unused.invalid/none';
    config.erp.tenantId = ids.tenantA;
    const g = await api('GET', `/v1/customers/${S.anitaLead}/conversions`, { token: tokens.riya });
    assert.deepEqual([g.json.purchases_from_erp, g.json.purchase_closed_from], [true, '2026-03-01']);
    const no = await api('POST', `/v1/customers/${S.anitaLead}/conversions`, { token: tokens.riya, body: body() });
    assert.deepEqual([no.status, no.json.error, no.json.closed_from], [403, 'purchase_comes_from_erp', '2026-03-01']);
    const both = await api('POST', `/v1/customers/${S.anitaLead}/conversions`, {
      token: tokens.riya,
      body: { ...body(), conversion_type: 'both', kitty_entries: [{ group_no: 'G', account_no: 'A', amount: 5000 }], kitty_enrolment_date: '2026-03-28' },
    });
    assert.equal(both.status, 403, '"Both" carries a purchase too');
    const older = await api('POST', `/v1/customers/${S.anitaLead}/conversions`, {
      token: tokens.riya, body: { ...body(), bill_date: '2026-02-27', invoices: [{ number: `OLD-${RUN}`, amount: 4000 }] },
    });
    assert.equal(older.status, 201, 'a bill from before the start day is still typed in');
    const kitty = await api('POST', `/v1/customers/${S.anitaLead}/conversions`, {
      token: tokens.riya,
      body: {
        conversion_type: 'kitty', store_customer_id: '777', customer_mobile: '9220595959', branch_id: ids.branch,
        kitty_entries: [{ group_no: 'G', account_no: 'A', amount: 5000 }], kitty_enrolment_date: '2026-03-28',
      },
    });
    assert.equal(kitty.status, 201, 'the link does not carry kitty enrolments');
  });

  it('link on → owner/admin can still add one, and cancel a typed one with a reason', async (t) => {
    if (!ready) return t.skip(SKIP);
    const g = await api('GET', `/v1/customers/${S.anitaLead}/conversions`, { token: tokens.admin });
    assert.deepEqual([g.json.purchases_from_erp, g.json.purchase_closed_from, g.json.can_cancel], [true, null, true]);
    const add = await api('POST', `/v1/customers/${S.anitaLead}/conversions`, { token: tokens.admin, body: body() });
    assert.equal(add.status, 201);
    const id = add.json.conversion.id;
    await settled(async () => (await leadRow(S.anitaLead)).deal_value, 60000 + 4000 + 5000 + 12000);
    const path = `/v1/customers/${S.anitaLead}/conversions/${id}/cancel`;
    assert.equal((await api('POST', path, { token: tokens.riya, body: { reason: 'not mine' } })).status, 403);
    assert.equal((await api('POST', path, { token: tokens.admin, body: {} })).status, 400);
    assert.equal((await api('POST', path, { token: tokens.admin, body: { reason: 'Entered twice' } })).status, 200);
    await settled(async () => (await leadRow(S.anitaLead)).deal_value, 60000 + 4000 + 5000);
    assert.equal((await api('POST', path, { token: tokens.admin, body: { reason: 'again' } })).status, 404, 'already cancelled');
    const list = await api('GET', `/v1/customers/${S.anitaLead}/conversions`, { token: tokens.admin });
    assert.ok(!list.json.data.some((c) => c.id === id), 'a cancelled entry leaves the list');
    // An ERP bill is taken off on the ERP bills screen, so that it is not simply put back.
    const erpConv = (await conversions(S.anitaLead)).find((c) => c.source === 'erp');
    const viaLead = await api('POST', `/v1/customers/${S.anitaLead}/conversions/${erpConv.id}/cancel`, {
      token: tokens.admin, body: { reason: 'wrong place' },
    });
    assert.deepEqual([viaLead.status, viaLead.json.error], [409, 'remove_on_erp_bills']);
  });
});

describe('CRM-Lite calling', () => {
  const tasks = async (where = '', params = []) => (await adminPool.query(
    `SELECT id, kind, mobile10, assigned_to_user_id, status, outcome, detail, to_char(due_date, 'YYYY-MM-DD') AS due_date
       FROM anvatrix.calling_tasks WHERE tenant_id = $1 ${where} ORDER BY kind, mobile10`, [ids.tenantA, ...params])).rows;

  it('thank you: one call per customer who bought yesterday — not for a return, not for today\'s buyer', async (t) => {
    if (!ready) return t.skip(SKIP);
    const ty = await tasks(`AND kind = 'thank_you' AND due_date = $2::date`, [TODAY]);
    assert.deepEqual(ty.map((x) => x.mobile10), [M(21), M(22), M(23), M(24)]);
    assert.equal(Number(ty[0].detail.amount), 50000, 'two bills, one call, both amounts');
    assert.equal(ty[0].detail.bills.length, 2);
  });

  it('birthday / anniversary: today\'s only, one call per household number, never a do-not-contact', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.deepEqual((await tasks(`AND kind = 'birthday'`)).map((x) => x.mobile10), [M(31), M(32)]);
    assert.deepEqual((await tasks(`AND kind = 'anniversary'`)).map((x) => x.mobile10), [M(35)]);
    const twin = (await tasks(`AND kind = 'birthday' AND mobile10 = $2`, [M(32)]))[0];
    assert.deepEqual([...twin.detail.names].sort(), ['Birthday Twin', 'Birthday Two']);
  });

  it('kitty: every customer with an instalment pending — one call each, the most pending first', async (t) => {
    if (!ready) return t.skip(SKIP);
    const k = await tasks(`AND kind = 'kitty'`);
    assert.deepEqual(k.map((x) => x.mobile10), [M(41), M(42), M(43), M(45)]);
    const two = k.find((x) => x.mobile10 === M(41));
    assert.deepEqual([two.detail.pending, two.detail.accounts.length, Number(two.detail.amount)], [2, 2, 1 * 3000 + 2 * 3000]);
  });

  it('calls are shared equally among the people who hold that duty', async (t) => {
    if (!ready) return t.skip(SKIP);
    const count = async (kinds) => {
      const { rows } = await adminPool.query(
        `SELECT assigned_to_user_id AS u, count(*)::int AS n FROM anvatrix.calling_tasks
          WHERE tenant_id = $1 AND kind = ANY($2::text[]) AND due_date = $3::date GROUP BY 1`, [ids.tenantA, kinds, TODAY]);
      return Object.fromEntries(rows.map((r) => [r.u, r.n]));
    };
    assert.deepEqual(await count(['thank_you']), { [ids.lata]: 2, [ids.mohan]: 2 });
    assert.deepEqual(await count(['birthday', 'anniversary']), { [ids.lata]: 3 });
    assert.deepEqual(await count(['kitty']), { [ids.mohan]: 2, [ids.nisha]: 2 });
  });

  it('building again makes no second call', async (t) => {
    if (!ready) return t.skip(SKIP);
    const before2 = (await tasks()).length;
    const r = await run();
    assert.deepEqual([r.calling.thank_you, r.calling.celebrations, r.calling.kitty], [0, 0, 0]);
    assert.equal((await tasks()).length, before2);
  });

  it('a person sees only the calls given to them; an admin sees everybody\'s', async (t) => {
    if (!ready) return t.skip(SKIP);
    const lata = await api('GET', '/v1/calling/tasks?duty=thank_you', { token: tokens.lata });
    assert.equal(lata.status, 200);
    assert.deepEqual([lata.json.scope, lata.json.data.length, lata.json.counts.total], ['mine', 2, 2]);
    assert.ok(lata.json.data.every((x) => x.assigned_to_user_id === ids.lata));
    assert.deepEqual(Object.keys(lata.json.data[0].detail).sort(), ['amount', 'bill_date', 'bills']);
    const admin = await api('GET', '/v1/calling/tasks?duty=thank_you', { token: tokens.admin });
    assert.deepEqual([admin.json.scope, admin.json.data.length], ['all', 4]);
    const one = await api('GET', `/v1/calling/tasks?duty=thank_you&user_id=${ids.mohan}`, { token: tokens.admin });
    assert.equal(one.json.data.length, 2);
    // A CRM-Lite person asking for somebody else's list still gets only their own.
    const sneaky = await api('GET', `/v1/calling/tasks?duty=thank_you&user_id=${ids.mohan}`, { token: tokens.lata });
    assert.ok(sneaky.json.data.every((x) => x.assigned_to_user_id === ids.lata));
    assert.equal((await api('GET', '/v1/calling/tasks?duty=kitty', { token: tokens.lata })).json.data.length, 0, 'not her duty');
    assert.equal((await api('GET', '/v1/calling/tasks?duty=nonsense', { token: tokens.lata })).status, 400);
    assert.equal((await api('GET', '/v1/calling/tasks?duty=thank_you', { token: tokens.ownerB })).json.data.length, 0);
  });

  it('"called" comes from the phone\'s own call log; the result is the caller\'s to record', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mine = (await api('GET', '/v1/calling/tasks?duty=thank_you', { token: tokens.lata })).json.data;
    const [a, b] = mine;
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                       raw_number, phone_e164, call_type, occurred_at, duration_seconds)
       VALUES ($1,$2,NULL,'zzerp',$3,$4,$4,'outgoing', now() - interval '1 minute', 48)`,
      [ids.tenantA, ids.lata, `zzerp-${RUN}-ty`, `+91${a.mobile}`]);
    const after1 = (await api('GET', '/v1/calling/tasks?duty=thank_you', { token: tokens.lata })).json;
    const seen = after1.data.find((x) => x.id === a.id);
    assert.deepEqual([seen.calls, seen.connected_calls, seen.talk_seconds, seen.status], [1, 1, 48, 'pending']);
    assert.deepEqual([after1.counts.called, after1.counts.spoke, after1.counts.pending], [1, 1, 1]);
    assert.equal(after1.data[after1.data.length - 1].id, a.id, 'a call already made drops below the ones still to make');

    const done = await api('PATCH', `/v1/calling/tasks/${b.id}`, { token: tokens.lata, body: { outcome: 'no_answer', note: 'Rang twice' } });
    assert.equal(done.status, 200);
    assert.deepEqual([done.json.task.status, done.json.task.outcome, done.json.task.note], ['done', 'no_answer', 'Rang twice']);
    assert.equal((await api('PATCH', `/v1/calling/tasks/${b.id}`, { token: tokens.lata, body: { outcome: 'made_up' } })).status, 400);
    // Somebody else's call does not exist for her.
    const theirs = (await api('GET', `/v1/calling/tasks?duty=thank_you&user_id=${ids.mohan}`, { token: tokens.admin })).json.data[0];
    assert.equal((await api('PATCH', `/v1/calling/tasks/${theirs.id}`, { token: tokens.lata, body: { outcome: 'spoke' } })).status, 404);
    assert.equal((await api('PATCH', `/v1/calling/tasks/${theirs.id}`, { token: tokens.admin, body: { outcome: 'spoke' } })).status, 200);
  });

  it('my summary: what is left today, per duty', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/calling/summary', { token: tokens.lata });
    assert.equal(r.status, 200);
    assert.deepEqual([r.json.scope, r.json.my_duties.sort()], ['mine', ['celebration', 'thank_you']]);
    const by = Object.fromEntries(r.json.duties.map((d) => [d.duty, [d.total, d.pending, d.called]]));
    assert.deepEqual(by, { thank_you: [2, 0, 2], celebration: [3, 3, 0], kitty: [0, 0, 0] });
  });

  it('an admin moves calls to somebody else', async (t) => {
    if (!ready) return t.skip(SKIP);
    const bd = (await api('GET', '/v1/calling/tasks?duty=celebration', { token: tokens.admin })).json.data;
    const move = { task_ids: [bd[0].id], user_id: ids.nisha };
    assert.equal((await api('POST', '/v1/calling/tasks/assign', { token: tokens.lata, body: move })).status, 403);
    assert.equal((await api('POST', '/v1/calling/tasks/assign', { token: tokens.admin, body: { ...move, user_id: ids.ownerB } })).status, 400);
    const r = await api('POST', '/v1/calling/tasks/assign', { token: tokens.admin, body: move });
    assert.deepEqual([r.status, r.json.moved], [200, 1]);
    await settled(async () => (await tasks(`AND id = $2`, [bd[0].id]))[0].assigned_to_user_id, ids.nisha);
    assert.equal((await api('GET', '/v1/calling/tasks?duty=celebration', { token: tokens.nisha })).json.data.length, 1);
  });

  it('changing who does what: a duty taken away sends those calls to the others; a new holder is topped up', async (t) => {
    if (!ready) return t.skip(SKIP);
    const list = await api('GET', '/v1/calling/duties', { token: tokens.admin });
    assert.equal(list.status, 200);
    const row = (id) => list.json.data.find((u) => u.id === id);
    assert.deepEqual(row(ids.mohan).duties, ['kitty', 'thank_you']);
    assert.ok(!list.json.data.some((u) => u.id === ids.owner), 'the owner is not on the calling roster');
    assert.equal((await api('GET', '/v1/calling/duties', { token: tokens.lata })).status, 403);

    // Nisha stops kitty calling: her two go to Mohan, the only holder left.
    const off = await api('PUT', `/v1/calling/duties/${ids.nisha}`, { token: tokens.admin, body: { duties: [] } });
    assert.deepEqual([off.status, off.json.duties], [200, []]);
    await settled(async () => (await tasks(`AND kind = 'kitty' AND status = 'pending' AND assigned_to_user_id <> $2`, [ids.mohan])).length, 0);
    assert.equal((await tasks(`AND kind = 'kitty' AND assigned_to_user_id = $2`, [ids.mohan])).length, 4);
    // …and the birthday call moved to her by hand went back to Lata (Nisha has no duty now).
    assert.equal((await tasks(`AND kind IN ('birthday','anniversary') AND assigned_to_user_id = $2`, [ids.lata])).length, 3);

    assert.equal((await api('PUT', `/v1/calling/duties/${ids.nisha}`, { token: tokens.admin, body: { duties: ['dancing'] } })).status, 400);
    assert.equal((await api('PUT', `/v1/calling/duties/${ids.ownerB}`, { token: tokens.admin, body: { duties: ['kitty'] } })).status, 404);
    assert.equal((await api('PUT', `/v1/calling/duties/${ids.nisha}`, { token: tokens.lata, body: { duties: ['kitty'] } })).status, 403);
  });

  it('a kitty customer who paid drops off the list; next pull', async (t) => {
    if (!ready) return t.skip(SKIP);
    erp.kitty.find((k) => k.account_key === `${RUN}-k3`).pending_installments = 0; // paid up
    erp.kitty = erp.kitty.filter((k) => k.account_key !== `${RUN}-k6`); // closed in the ERP
    await run();
    const k = await tasks(`AND kind = 'kitty'`);
    const by = Object.fromEntries(k.map((x) => [x.mobile10, [x.status, x.outcome]]));
    assert.deepEqual(by[M(43)], ['closed', 'paid']);
    assert.deepEqual(by[M(45)], ['closed', 'paid']);
    assert.deepEqual(by[M(42)], ['pending', null]);
    const list = await api('GET', '/v1/calling/tasks?duty=kitty', { token: tokens.mohan });
    assert.deepEqual(list.json.data.map((x) => x.mobile), [M(42), M(41)], 'three pending before two pending');
  });

  it('the report: listed, called, spoke — per kind and per person', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/calling/report', { token: tokens.admin });
    assert.equal(r.status, 200);
    const kind = (k) => r.json.kinds.find((x) => x.kind === k);
    const ty = kind('thank_you');
    // Lata: one call seen in her call log (spoke), one marked "no answer". Mohan: one marked spoke by the admin.
    assert.deepEqual([ty.listed, ty.called, ty.spoke, ty.pending, ty.amount], [4, 3, 2, 1, 50000 + 15000 + 9000 + 7000]);
    const lata = ty.people.find((p) => p.user_id === ids.lata);
    assert.deepEqual([lata.listed, lata.called, lata.spoke, lata.talk_seconds], [2, 2, 1, 48]);
    assert.deepEqual([kind('birthday').listed, kind('anniversary').listed, kind('kitty').listed], [2, 1, 2]);
    assert.equal((await api('GET', '/v1/calling/report', { token: tokens.manager })).status, 403);
    assert.equal((await api('GET', '/v1/calling/report?from=2026-12-31&to=2026-01-01', { token: tokens.admin })).status, 400);
    assert.deepEqual((await api('GET', '/v1/calling/report', { token: tokens.ownerB })).json.kinds.map((k) => k.listed), [0, 0, 0, 0]);
  });

  it('the report downloads as a CSV, one line per call', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/calling/report.csv', { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.match(r.headers.get('content-type'), /text\/csv/);
    assert.match(r.headers.get('content-disposition'), /attachment; filename="calling-report-\d{4}-\d{2}-\d{2}-to-\d{4}-\d{2}-\d{2}\.csv"/);
    const lines = r.text.replace(/^\uFEFF/, '').trim().split('\n');
    assert.equal(lines[0], '"Date","Calling type","Customer","Mobile","Showroom","Reason","Given to","Calls made","Calls connected","Talk time (seconds)","Result","Note"');
    assert.equal(lines.length - 1, 4 + 2 + 1 + 2);
    assert.ok(lines.some((l) => l.includes('"Thank you"') && l.includes('"No answer"') && l.includes('"Rang twice"')));
    assert.equal((await api('GET', '/v1/calling/report.csv', { token: tokens.lata })).status, 403);
  });
});

describe('before the start month (how the link behaves on the day it is switched on)', () => {
  it('bills are copied and thank-you calls are made, but nothing is put on anybody\'s account yet', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Company B: the new rules start far in the future.
    await adminPool.query(
      `UPDATE anvatrix.tenants SET settings = $2::jsonb WHERE id = $1`,
      [ids.tenantB, JSON.stringify({ incentive_rules: {
        slabs: [{ from: 0, rate: 50 }], big_bill_tiers: [], split_window_days: 2, month_rule_from: '2099-01',
      } })]);
    const mobile = M(77);
    const lead = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, assigned_agent_id, lifecycle_stage)
       VALUES ($1,'ZZERP Lead early',$2,$3,'opportunity') RETURNING id`, [ids.tenantB, `+91${mobile}`, ids.ownerB])).rows[0].id;
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                       raw_number, phone_e164, call_type, occurred_at, duration_seconds)
       VALUES ($1,$2,$3,'zzerp',$4,$5,$5,'outgoing', now() - interval '5 days', 90)`,
      [ids.tenantB, ids.ownerB, lead, `zzerp-${RUN}-early`, `+91${mobile}`]);
    const bill = {
      erp_bill_key: `2026/11/${RUN}-early`, branch_code: CODE, invoice_no: `${RUN}-early`, bill_date: YESTERDAY,
      erp_customer_key: '11/7701', customer_name: 'Early', mobile10: mobile, net_amount: '50000', is_sale: true, is_fully_returned: false,
    };
    const src = {
      fetchBills: async (since) => (bill.bill_date >= since ? [{ ...bill }] : []),
      fetchCustomers: async () => [{ erp_customer_key: '11/7701', branch_code: CODE, cust_id: '7701', name: 'Early', mobile10: mobile,
        birthday: null, anniversary: null, first_purchase_date: YESTERDAY, do_not_contact: false }],
      fetchKittyAccounts: async () => [],
    };
    const r = await sweeper.runOnce({ masters: true, source: src, tenantId: ids.tenantB, push: false });
    assert.deepEqual([r.bills, r.credited, r.calling.thank_you], [1, 0, 1]);
    const row = (await adminPool.query(
      `SELECT match_status, conversion_id FROM anvatrix.erp_bills WHERE tenant_id = $1`, [ids.tenantB])).rows[0];
    assert.deepEqual(row, { match_status: 'before_start', conversion_id: null });
    assert.equal((await adminPool.query(`SELECT lifecycle_stage FROM anvatrix.customers WHERE id = $1`, [lead])).rows[0].lifecycle_stage, 'opportunity');
    const status = await api('GET', '/v1/erp/status', { token: tokens.ownerB });
    assert.equal(status.json.credit_from, '2099-01-01');
    // The admin moves the start month back to this month → the same bill is credited on the next run.
    await adminPool.query(
      `UPDATE anvatrix.tenants SET settings = jsonb_set(settings, '{incentive_rules,month_rule_from}', to_jsonb($2::text)) WHERE id = $1`,
      [ids.tenantB, YESTERDAY.slice(0, 7)]);
    const r2 = await sweeper.runOnce({ masters: false, source: src, tenantId: ids.tenantB, push: false });
    assert.equal(r2.credited, 1);
  });
});
