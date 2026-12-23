// LOCAL DEV ONLY — a pretend showroom ERP, so the ERP link and CRM-Lite calling can be seen
// working without touching the real ERP.
//
//   python local.py node ../local-dev/seed-erp-demo.js
//
// Writes ONLY to the local dummy database (sunaar_dev on 127.0.0.1) and refuses to run against
// anything else. Safe to run again: it rebuilds everything it made.
//
// What it makes:
//   1. The four ERP schemas the link reads (payments / crm / kitty / core) INSIDE the local
//      database, shaped like the real ones, filled with invented customers and bills.
//   2. Dummy CRM leads ("ERP Demo …") with phone calls, one for each rule of the bill matcher.
//   3. Three dummy CRM-Lite people with calling duties, and the designation "CRM-Lite".
//   4. Runs the link once, so the screens have something to show straight away.
//
// The story (each line is one rule):
//   Anita   spoke 5 days ago, bought 3 days ago          → bill goes to Riya (1 bill)
//   Balraj  spoke, two bills this month = 17 lakh        → Riya, counts as 2 bills
//   Chetan  only a missed dial, bought                   → NOT credited: no conversation
//   Divya   spoke, but bought 8 months ago too           → NOT credited: old customer
//   Ekta    spoke, first bought last month, again now    → NOT credited: later month
//   Farah   bought yesterday, is nobody's lead           → no lead (still gets a thank-you call)
//   Gagan   spoke, bought, returned everything           → not a sale
//   Harsh   paid an advance only                         → not a sale
//   Indu    spoke, bought for 52 lakh yesterday          → Simran, counts as 4 bills
//   Jeevan  bought first, was called afterwards          → NOT credited: no conversation before
//   Kirti   the showroom's own number is on the bill     → nobody can be matched

const path = require('node:path');

const backend = path.resolve(__dirname, '..', 'backend');
const { Client } = require(path.join(backend, 'node_modules', 'pg'));

if (process.env.PGHOST !== '127.0.0.1' || process.env.PGDATABASE !== 'sunaar_dev') {
  throw new Error('refusing to seed: not the local sunaar_dev database');
}

const TZ = 'Asia/Kolkata';
const SHOP_PHONE = '9876500000'; // the "showroom's own number" typed on many customers

// [key, name, mobile, CRM user email | null, calls [[daysAgo, seconds]], bills [[daysAgo, amount, opts]], ERP extras]
const STORY = [
  ['A', 'Anita Sethi', '9711100001', 'crm1@sunaar.test', [[5, 120]], [[3, 85000]], {}],
  ['B', 'Balraj Sidhu', '9711100002', 'crm1@sunaar.test', [[6, 200]], [[4, 900000], [2, 800000]], {}],
  ['C', 'Chetan Nagpal', '9711100003', 'crm2@sunaar.test', [[4, 0]], [[2, 120000]], {}],
  ['D', 'Divya Kohli', '9711100004', 'crm2@sunaar.test', [[4, 95]], [[2, 64000]], { oldPurchaseDaysAgo: 240 }],
  ['E', 'Ekta Bajwa', '9711100005', 'crm3@sunaar.test', [[45, 150]], [[1, 73000]], { oldPurchaseDaysAgo: 34 }],
  ['F', 'Farah Khan', '9711100006', null, [], [[1, 45000]], {}],
  ['G', 'Gagan Arora', '9711100007', 'crm1@sunaar.test', [[3, 80]], [[2, 60000, { returned: true }]], {}],
  ['H', 'Harsh Vohra', '9711100008', 'crm2@sunaar.test', [[3, 60]], [[1, 25000, { advance: true }]], {}],
  ['I', 'Indu Grewal', '9711100009', 'crm3@sunaar.test', [[7, 300]], [[1, 5200000]], {}],
  ['J', 'Jeevan Rai', '9711100010', 'crm1@sunaar.test', [[0, 140]], [[2, 91000]], {}],
  ['K', 'Kirti Walia', SHOP_PHONE, null, [], [[1, 30000]], {}],
];

const EXTRA_BUYERS = ['Lalit Suri', 'Meera Dutt', 'Naveen Bhalla', 'Ojasvi Rana', 'Parul Ghai', 'Qasim Ali'];
const BIRTHDAYS = ['Ritu Anand', 'Sahil Mann', 'Tanvi Oberoi', 'Uday Chopra', 'Veena Sood'];
const ANNIVERSARIES = ['Wasim & Zara', 'Yash & Aditi', 'Zoya & Kabir'];
// [name, scheme, total, paid, draw number, group status, maturity type]
const KITTY = [
  ['Aarti Bedi', 'YGS 8', 8, 3, 3, 'Active', 'OPEN'], // nothing pending
  ['Bhavesh Jain', 'YGS 8', 8, 2, 3, 'Active', 'OPEN'], // 1 pending
  ['Chhavi Luthra', 'YGS 8', 8, 4, 5, 'Active', 'OPEN'], // 1
  ['Dev Malhotra', 'YGS 12', 12, 6, 7, 'Active', 'OPEN'], // 1
  ['Eshani Puri', 'YGS 8', 8, 1, 2, 'Active', 'OPEN'], // 1
  ['Firoz Mirza', 'YGS 8', 8, 5, 6, 'Active', 'OPEN'], // 1
  ['Gitika Saini', 'YGS 8', 8, 2, 4, 'Active', 'OPEN'], // 2
  ['Hemant Tuli', 'YGS 12', 12, 4, 7, 'Active', 'OPEN'], // 3
  ['Isha Wadhwa', 'YGS 8', 8, 3, 5, 'Active', 'OPEN'], // 2
  ['Jatin Yadav', 'YGS 8', 8, 1, 4, 'Active', 'OPEN'], // 3
  ['Komal Zutshi', 'YGS 8', 8, 6, 8, 'NotActive', 'CLOSE'], // closed → never listed
  ['Lakshay Ahuja', 'YGS 8', 8, 2, 5, 'Active', 'PREMATURED'], // prematured → never listed
];
const LITE = [
  { name: 'Lata CRM-Lite', email: 'lite1@sunaar.test', mobile: '9000000221', emp_code: 'D-LITE-1', duties: ['thank_you', 'celebration'] },
  { name: 'Mohan CRM-Lite', email: 'lite2@sunaar.test', mobile: '9000000222', emp_code: 'D-LITE-2', duties: ['celebration', 'kitty'] },
  { name: 'Nisha CRM-Lite', email: 'lite3@sunaar.test', mobile: '9000000223', emp_code: 'D-LITE-3', duties: ['kitty'] },
];

const ERP_DDL = `
  DROP SCHEMA IF EXISTS payments CASCADE; DROP SCHEMA IF EXISTS crm CASCADE;
  DROP SCHEMA IF EXISTS kitty CASCADE;    DROP SCHEMA IF EXISTS core CASCADE;
  CREATE SCHEMA payments; CREATE SCHEMA crm; CREATE SCHEMA kitty; CREATE SCHEMA core;
  CREATE TABLE core.branches (id int PRIMARY KEY, code text, name text, is_active boolean DEFAULT true);
  CREATE TABLE crm.customers (
    id bigserial PRIMARY KEY, branch_id int, cust_id text, unique_customer_id text UNIQUE,
    branch_code_snapshot text, name text, mobile text, birthday date, anniversary date,
    corrected_birthday date, corrected_anniversary date, contact_restriction text DEFAULT 'unknown');
  CREATE TABLE payments.v_bill_net (
    unique_bill_id text PRIMARY KEY, fy_year int, branch_code text, _branch_id int, invoice_no text,
    first_date date, last_date date, customer_name text, linked_unique_customer_id text,
    sales_net_value numeric(18,2), is_fully_returned boolean DEFAULT false,
    sale_first_date date, sale_last_date date);
  CREATE TABLE kitty.scheme_customer_accounts (
    source_record_key text PRIMARY KEY, branch_code text, customer_id text, customer_name text,
    mobile_number text, scheme_type text, scheme_account_no text, installment_amount numeric(18,2),
    total_installments int, paid_installments int, draw_no int, draw_date date, group_status text,
    maturity_type text, account_close_date date, last_payment_date date, pending_installments int,
    is_actionable boolean, seen_now boolean DEFAULT true);
`;

(async () => {
  const db = new Client();
  await db.connect();
  try {
    await db.query('BEGIN');
    const day = (n) => `((now() AT TIME ZONE '${TZ}')::date - ${Number(n)})`;
    // "n days ago, but never before the first of this month" — keeps a bill in THIS month even
    // when the script is run in the first days of a month.
    const thisMonth = (n) => `GREATEST(${day(n)}, date_trunc('month', now() AT TIME ZONE '${TZ}')::date)`;

    const crm = (await db.query(
      `SELECT id, tenant_id, email, name, password_hash, branch_id FROM anvatrix.users
        WHERE email = ANY($1::text[])`,
      [['crm1@sunaar.test', 'crm2@sunaar.test', 'crm3@sunaar.test']]
    )).rows;
    if (crm.length !== 3) throw new Error('run seed-demo.js first: the three dummy CRM users are missing');
    const tenantId = crm[0].tenant_id;
    const byEmail = Object.fromEntries(crm.map((u) => [u.email, u]));

    // ── 1. the pretend ERP ─────────────────────────────────────────────────────
    await db.query(ERP_DDL);
    await db.query(`INSERT INTO core.branches (id, code, name) VALUES (11, 'CHK', 'Chowk Showroom'), (12, 'MMK', 'Mall Road Showroom')`);
    let custNo = 5000;
    const erpCustomer = async (name, mobile, { branch = 11, birthday = null, anniversary = null, corrected = null, dnc = false } = {}) => {
      custNo += 1;
      const key = `${branch}/${custNo}`;
      await db.query(
        `INSERT INTO crm.customers (branch_id, cust_id, unique_customer_id, branch_code_snapshot, name, mobile,
                                    birthday, anniversary, corrected_birthday, contact_restriction)
         VALUES ($1, $2, $3, $4, $5, $6, ${birthday || 'NULL'}, ${anniversary || 'NULL'}, ${corrected || 'NULL'}, $7)`,
        [branch, String(custNo), key, branch === 11 ? 'CHK' : 'MMK', name, mobile, dnc ? 'do_not_contact' : 'unknown']
      );
      return key;
    };
    let billNo = 800;
    const erpBill = async (custKey, name, dateSql, amount, { returned = false, advance = false, branch = 11 } = {}) => {
      billNo += 1;
      await db.query(
        `INSERT INTO payments.v_bill_net (unique_bill_id, fy_year, branch_code, _branch_id, invoice_no, first_date, last_date,
                                          customer_name, linked_unique_customer_id, sales_net_value, is_fully_returned,
                                          sale_first_date, sale_last_date)
         SELECT '2026/' || $1 || '/' || $2, 2026, $3, $1::int, $2, d, d, $4, $5, $6, $7,
                CASE WHEN $8 THEN NULL ELSE d END, CASE WHEN $8 THEN NULL ELSE d END
           FROM (SELECT ${dateSql} AS d) x`,
        [String(branch), String(billNo), branch === 11 ? 'CHK' : 'MMK', name, custKey,
         returned ? 0 : amount, returned, advance]
      );
    };

    const storyKeys = {};
    for (const [key, name, mobile, , , bills, extra] of STORY) {
      // eslint-disable-next-line no-await-in-loop
      const custKey = await erpCustomer(name, mobile);
      storyKeys[key] = custKey;
      if (extra.oldPurchaseDaysAgo) {
        // eslint-disable-next-line no-await-in-loop
        await erpBill(custKey, name, day(extra.oldPurchaseDaysAgo), 38000);
      }
      for (const [ago, amount, opts] of bills) {
        // eslint-disable-next-line no-await-in-loop
        await erpBill(custKey, name, thisMonth(ago), amount, opts || {});
      }
    }
    // The showroom's own number sits on a pile of walk-in customers.
    for (let i = 0; i < 6; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      await erpCustomer(`Walk-in customer ${i + 1}`, SHOP_PHONE);
    }
    let m = 0;
    for (const name of EXTRA_BUYERS) {
      m += 1;
      // eslint-disable-next-line no-await-in-loop
      const k = await erpCustomer(name, `97222000${String(m).padStart(2, '0')}`, { branch: m % 2 ? 11 : 12 });
      // eslint-disable-next-line no-await-in-loop
      await erpBill(k, name, day(1), 18000 + m * 7500, { branch: m % 2 ? 11 : 12 });
    }
    const todayMd = `make_date(1988, EXTRACT(MONTH FROM ${day(0)})::int, EXTRACT(DAY FROM ${day(0)})::int)`;
    m = 0;
    for (const name of BIRTHDAYS) {
      m += 1;
      // The third one has a WRONG birthday in the billing software, put right in the ERP.
      const opts = m === 3
        ? { birthday: `(${todayMd} - 40)`, corrected: todayMd }
        : { birthday: todayMd, dnc: m === 5 }; // the fifth asked not to be called
      // eslint-disable-next-line no-await-in-loop
      await erpCustomer(name, `97333000${String(m).padStart(2, '0')}`, opts);
    }
    m = 0;
    for (const name of ANNIVERSARIES) {
      m += 1;
      // eslint-disable-next-line no-await-in-loop
      await erpCustomer(name, `97444000${String(m).padStart(2, '0')}`, { anniversary: todayMd });
    }
    m = 0;
    for (const [name, scheme, total, paid, draw, group, maturity] of KITTY) {
      m += 1;
      const mobile = `97555000${String(m).padStart(2, '0')}`;
      const pending = Math.max(Math.min(draw, total) - paid, 0);
      const actionable = group === 'Active' && maturity === 'OPEN';
      // eslint-disable-next-line no-await-in-loop
      await db.query(
        `INSERT INTO kitty.scheme_customer_accounts
           (source_record_key, branch_code, customer_id, customer_name, mobile_number, scheme_type, scheme_account_no,
            installment_amount, total_installments, paid_installments, draw_no, draw_date, group_status, maturity_type,
            last_payment_date, pending_installments, is_actionable)
         VALUES ($1, 'CHK', $2, $3, $4, $5, $6, $7, $8, $9, $10, ${day(8)}, $11, $12, ${day(30 * Math.max(pending, 1))}, $13, $14)`,
        [`demo-kitty-${m}`, String(7000 + m), name, mobile, scheme, `${scheme.replace(' ', '')}-${100 + m}`,
         scheme === 'YGS 12' ? 5000 : 3000, total, paid, draw, group, maturity, pending, actionable]
      );
    }
    // One customer holds a second account, also pending: still ONE call.
    await db.query(
      `INSERT INTO kitty.scheme_customer_accounts
         (source_record_key, branch_code, customer_id, customer_name, mobile_number, scheme_type, scheme_account_no,
          installment_amount, total_installments, paid_installments, draw_no, draw_date, group_status, maturity_type,
          last_payment_date, pending_installments, is_actionable)
       VALUES ('demo-kitty-2b', 'CHK', '7002', 'Bhavesh Jain', '9755500002', 'YGS 12', 'YGS12-202', 5000, 12, 5, 6,
               ${day(8)}, 'Active', 'OPEN', ${day(40)}, 1, TRUE)`
    );
    await db.query(`GRANT USAGE ON SCHEMA payments, crm, kitty, core TO anvatrix_app, anvatrix_platform_app`);
    for (const s of ['payments', 'crm', 'kitty', 'core']) {
      // eslint-disable-next-line no-await-in-loop
      await db.query(`GRANT SELECT ON ALL TABLES IN SCHEMA ${s} TO anvatrix_app, anvatrix_platform_app`);
    }

    // ── 2. the CRM side: leads + calls ─────────────────────────────────────────
    await db.query('SET LOCAL search_path = anvatrix, public');
    await db.query(`DELETE FROM calling_tasks WHERE tenant_id = $1`, [tenantId]);
    await db.query(`DELETE FROM calling_duties WHERE tenant_id = $1`, [tenantId]);
    await db.query(`DELETE FROM erp_bills WHERE tenant_id = $1`, [tenantId]);
    await db.query(`DELETE FROM erp_customers WHERE tenant_id = $1`, [tenantId]);
    await db.query(`DELETE FROM erp_kitty_accounts WHERE tenant_id = $1`, [tenantId]);
    await db.query(`DELETE FROM erp_sync_state WHERE tenant_id = $1`, [tenantId]);
    await db.query(`DELETE FROM call_logs WHERE tenant_id = $1 AND device_install_id = 'erp-demo'`, [tenantId]);
    await db.query(`DELETE FROM notifications WHERE tenant_id = $1 AND event_type = 'incentive.bill_credited'`, [tenantId]);
    await db.query(`DELETE FROM customers WHERE tenant_id = $1 AND name LIKE 'ERP Demo %'`, [tenantId]);

    const stamp = (d, hh) =>
      `LEAST(now() - interval '2 minutes', ((${day(d)})::timestamp + interval '${Number(hh)} hours') AT TIME ZONE '${TZ}')`;
    let callNo = 0;
    for (const [, name, mobile, email, calls] of STORY) {
      if (!email) continue;
      const agent = byEmail[email];
      const phone = `+91${mobile}`;
      const earliest = Math.max(...calls.map((c) => c[0]), 1) + 2;
      // eslint-disable-next-line no-await-in-loop
      const { rows } = await db.query(
        `INSERT INTO customers (tenant_id, name, phone_e164, lifecycle_stage, assigned_agent_id, created_at, updated_at)
         VALUES ($1, $2, $3, 'opportunity', $4, ${stamp(earliest, 10)}, now()) RETURNING id`,
        [tenantId, `ERP Demo ${name}`, phone, agent.id]
      );
      for (const [ago, seconds] of calls) {
        callNo += 1;
        // eslint-disable-next-line no-await-in-loop
        await db.query(
          `INSERT INTO call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                  raw_number, phone_e164, call_type, occurred_at, duration_seconds)
           VALUES ($1, $2, $3, 'erp-demo', $4, $5, $5, 'outgoing', ${stamp(ago, 11)}, $6)`,
          [tenantId, agent.id, rows[0].id, `erpdemo-${String(callNo).padStart(4, '0')}`, phone, seconds]
        );
      }
    }

    // ── 3. CRM-Lite people, their designation and duties ───────────────────────
    let dept = (await db.query(`SELECT id FROM departments WHERE tenant_id = $1 ORDER BY created_at LIMIT 1`, [tenantId])).rows[0];
    if (!dept) {
      dept = (await db.query(
        `INSERT INTO departments (tenant_id, branch_id, name) VALUES ($1, $2, 'CRM') RETURNING id`,
        [tenantId, crm[0].branch_id])).rows[0];
    }
    let desig = (await db.query(
      `SELECT id FROM designations WHERE tenant_id = $1 AND name = 'CRM-Lite'`, [tenantId])).rows[0];
    if (!desig) {
      desig = (await db.query(
        `INSERT INTO designations (tenant_id, department_id, name) VALUES ($1, $2, 'CRM-Lite') RETURNING id`,
        [tenantId, dept.id])).rows[0];
    }
    const lite = {};
    for (const p of LITE) {
      // eslint-disable-next-line no-await-in-loop
      let u = (await db.query(`SELECT id FROM users WHERE tenant_id = $1 AND lower(email) = $2`, [tenantId, p.email])).rows[0];
      if (!u) {
        // Same shared local staff password as the other dummy staff (the hash is copied, never read).
        // eslint-disable-next-line no-await-in-loop
        u = (await db.query(
          `INSERT INTO users (tenant_id, branch_id, department_id, designation_id, role, name, mobile, email,
                              password_hash, emp_code, partner_type, is_crm_user, is_email_verified, is_active)
           VALUES ($1, $2, $3, $4, 'user', $5, $6, $7, $8, $9, 'employee', TRUE, TRUE, TRUE) RETURNING id`,
          [tenantId, crm[0].branch_id, dept.id, desig.id, p.name, p.mobile, p.email, crm[0].password_hash, p.emp_code])).rows[0];
      } else {
        // eslint-disable-next-line no-await-in-loop
        await db.query(`UPDATE users SET designation_id = $2, department_id = $3, is_active = TRUE WHERE id = $1`,
          [u.id, desig.id, dept.id]);
      }
      lite[p.email] = u.id;
      for (const kind of p.duties) {
        // eslint-disable-next-line no-await-in-loop
        await db.query(`INSERT INTO calling_duties (tenant_id, user_id, kind) VALUES ($1, $2, $3)`, [tenantId, u.id, kind]);
      }
    }
    // Lata already rang two of yesterday's buyers this morning: one picked up, one did not.
    for (const [mobile, seconds] of [['9711100006', 65], ['9722200001', 0]]) {
      callNo += 1;
      // eslint-disable-next-line no-await-in-loop
      await db.query(
        `INSERT INTO call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                raw_number, phone_e164, call_type, occurred_at, duration_seconds)
         VALUES ($1, $2, NULL, 'erp-demo', $3, $4, $4, 'outgoing', now() - interval '20 minutes', $5)`,
        [tenantId, lite['lite1@sunaar.test'], `erpdemo-${String(callNo).padStart(4, '0')}`, `+91${mobile}`, seconds]
      );
    }

    // The new rules start THIS month on the local machine, so the link has bills to work on.
    await db.query(
      `UPDATE tenants
          SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{incentive_rules}',
                COALESCE(settings->'incentive_rules', $2::jsonb)
                || jsonb_build_object('month_rule_from', to_char(now() AT TIME ZONE '${TZ}', 'YYYY-MM')), true)
        WHERE id = $1`,
      [tenantId, JSON.stringify({
        slabs: [{ from: 0, rate: 50 }, { from: 25, rate: 75 }, { from: 50, rate: 100 }, { from: 100, rate: 125 }],
        big_bill_tiers: [{ amount: 1500000, bills: 2 }, { amount: 2500000, bills: 3 }, { amount: 5000000, bills: 4 }],
        split_window_days: 2,
        call_rule: { enabled: true, max_days: 0 },
        min_bill_amount: 0,
      })]
    );
    await db.query('COMMIT');
    console.log('pretend ERP ready: customers, bills, kitty accounts; CRM leads + calls; 3 CRM-Lite people');

    // ── 4. run the link once ───────────────────────────────────────────────────
    process.env.ERP_DATABASE_URL = process.env.DATABASE_URL;
    process.env.ERP_TENANT_ID = tenantId;
    // eslint-disable-next-line global-require, import/no-dynamic-require
    const sweeper = require(path.join(backend, 'src', 'jobs', 'erpSyncSweeper'));
    const counts = await sweeper.runOnce({ masters: true, push: false });
    console.log('link ran:', JSON.stringify(counts));
    await sweeper.stop();
    // eslint-disable-next-line global-require, import/no-dynamic-require
    const { pool, adminPool } = require(path.join(backend, 'src', 'db'));
    await Promise.all([pool.end().catch(() => {}), adminPool.end().catch(() => {})]);
  } catch (e) {
    await db.query('ROLLBACK').catch(() => {});
    console.error('ERP demo seed FAILED:', e.message);
    process.exitCode = 1;
  } finally {
    await db.end();
  }
})();
