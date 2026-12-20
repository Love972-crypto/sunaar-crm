// LOCAL DEV ONLY — dummy staff + dummy leads for previewing changes on this PC.
//
//   python local.py node ../local-dev/seed-demo.js
//
// Talks ONLY to the local API (127.0.0.1) and the local dummy database
// (sunaar_dev on 127.0.0.1). It refuses to run against anything else. Safe to
// run again: existing demo users / leads are kept, not duplicated.
//
// Staff are created through the product's own POST /auth/signup (so every
// app rule applies), then given one shared local test password and marked
// verified so they can sign in without an email round-trip. The password is
// written to the gitignored "Local CRM login.txt" — never printed.

const path = require('node:path');
const fs = require('node:fs');
const crypto = require('node:crypto');

const backend = path.resolve(__dirname, '..', 'backend');
const { Client } = require(path.join(backend, 'node_modules', 'pg'));
const bcrypt = require(path.join(backend, 'node_modules', 'bcryptjs'));

const API = 'http://127.0.0.1:' + (process.env.PORT || '43127');
const LOGIN_FILE = path.join(__dirname, 'Local CRM login.txt');

function assertLocal() {
  if (process.env.PGHOST !== '127.0.0.1' || process.env.PGDATABASE !== 'sunaar_dev') {
    throw new Error('refusing to seed: not the local sunaar_dev database');
  }
}

async function api(method, route, { token, body } = {}) {
  const res = await fetch(API + route, {
    method,
    headers: {
      'content-type': 'application/json',
      ...(token ? { authorization: 'Bearer ' + token } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  let json = null;
  try { json = await res.json(); } catch { /* empty body */ }
  return { status: res.status, json };
}

function staffPassword() {
  const text = fs.existsSync(LOGIN_FILE) ? fs.readFileSync(LOGIN_FILE, 'utf8') : '';
  const found = /^Staff password: (\S+)$/m.exec(text);
  if (found) return found[1];
  const pw = 'st_' + crypto.randomBytes(18).toString('base64url');
  fs.appendFileSync(LOGIN_FILE, [
    '',
    'Dummy staff (all share one local password):',
    '  admin@sunaar.test    (Admin)',
    '  manager@sunaar.test  (Manager)',
    '  crm1@sunaar.test, crm2@sunaar.test, crm3@sunaar.test  (CRM users)',
    'Staff password: ' + pw,
    '',
  ].join('\n'), 'utf8');
  return pw;
}

const STAFF = [
  { name: 'Asha Admin', email: 'admin@sunaar.test', mobile: '9000000201', role: 'admin', emp_code: 'D-ADM-1' },
  { name: 'Manoj Manager', email: 'manager@sunaar.test', mobile: '9000000202', role: 'manager', emp_code: 'D-MGR-1' },
  { name: 'Riya CRM', email: 'crm1@sunaar.test', mobile: '9000000211', role: 'user', emp_code: 'D-CRM-1' },
  { name: 'Karan CRM', email: 'crm2@sunaar.test', mobile: '9000000212', role: 'user', emp_code: 'D-CRM-2' },
  { name: 'Simran CRM', email: 'crm3@sunaar.test', mobile: '9000000213', role: 'user', emp_code: 'D-CRM-3' },
];

// [name, phone, source, assigned-to email or null]
const LEADS = [
  ['Gurpreet Kaur', '9811100001', 'website', 'crm1@sunaar.test'],
  ['Harjit Singh', '9811100002', 'website', 'crm1@sunaar.test'],
  ['Neha Sharma', '9811100003', 'facebook', 'crm1@sunaar.test'],
  ['Rohit Verma', '9811100004', 'manual', 'crm1@sunaar.test'],
  ['Pooja Bansal', '9811100005', 'whatsapp', 'crm2@sunaar.test'],
  ['Amit Gupta', '9811100006', 'manual', 'crm2@sunaar.test'],
  ['Sunita Rani', '9811100007', 'website', null],
  ['Vikram Sandhu', '9811100008', 'facebook', null],
  ['Meenu Arora', '9811100009', 'manual', null],
  ['Jaspreet Gill', '9811100010', 'website', null],
];

(async () => {
  assertLocal();
  const login = await api('POST', '/auth/login', {
    body: { email: process.env.BOOTSTRAP_EMAIL, password: process.env.BOOTSTRAP_PASSWORD },
  });
  if (login.status !== 200) throw new Error('operator login failed: ' + login.status);
  const token = login.json.access_token;
  const tenantId = login.json.user.tenant_id;

  const db = new Client();
  await db.connect();
  try {
    // ── local plan: the fresh dummy workspace starts on Free (3 users). Attach the
    //    Growth plan in the LOCAL database only, so a small demo team fits. ──────────
    const sub = await db.query(
      'SELECT 1 FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1', [tenantId]);
    if (!sub.rows.length) {
      await db.query(
        `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status, seats, current_period_end)
         SELECT $1, id, 'active', 50, now() + interval '10 years'
           FROM anvatrix.subscription_plans WHERE code = 'growth'`, [tenantId]);
      // The running API caches a workspace's plan for 90s — let that lapse.
      await new Promise((resolve) => setTimeout(resolve, 95000));
    }

    // ── one dummy branch (managers must belong to a branch) ────────────────────
    let branch = (await db.query(
      "SELECT id FROM anvatrix.branches WHERE tenant_id = $1 AND code = 'DEMO-1'", [tenantId])).rows[0];
    if (!branch) {
      const b = await api('POST', '/v1/branches', {
        token, body: { name: 'Demo Showroom', code: 'DEMO-1', city: 'Ludhiana', state: 'Punjab' },
      });
      if (b.status !== 200 && b.status !== 201) {
        throw new Error('branch → ' + b.status + ' ' + JSON.stringify(b.json));
      }
      branch = (await db.query(
        "SELECT id FROM anvatrix.branches WHERE tenant_id = $1 AND code = 'DEMO-1'", [tenantId])).rows[0];
    }

    // ── staff ────────────────────────────────────────────────────────────────
    let createdUsers = 0;
    for (const s of STAFF) {
      const have = await db.query(
        'SELECT id FROM anvatrix.users WHERE tenant_id = $1 AND lower(email) = $2', [tenantId, s.email]);
      if (have.rows.length) continue;
      const r = await api('POST', '/auth/signup', {
        token, body: { ...s, partner_type: 'employee', is_crm_user: true, branch_id: branch.id },
      });
      if (r.status !== 200 && r.status !== 201) {
        throw new Error('signup ' + s.email + ' → ' + r.status + ' ' + JSON.stringify(r.json));
      }
      createdUsers += 1;
    }
    const hash = await bcrypt.hash(staffPassword(), 10);
    await db.query(
      `UPDATE anvatrix.users SET password_hash = $1, is_email_verified = TRUE
        WHERE tenant_id = $2 AND lower(email) = ANY($3)`,
      [hash, tenantId, STAFF.map((s) => s.email)]);
    const ids = Object.fromEntries((await db.query(
      'SELECT lower(email) AS email, id FROM anvatrix.users WHERE tenant_id = $1', [tenantId],
    )).rows.map((r) => [r.email, r.id]));

    // ── leads ────────────────────────────────────────────────────────────────
    let createdLeads = 0;
    for (const [name, phone, source, owner] of LEADS) {
      const have = await db.query(
        'SELECT 1 FROM anvatrix.customers WHERE tenant_id = $1 AND name = $2 AND deleted_at IS NULL',
        [tenantId, name]);
      if (have.rows.length) continue;
      const body = { name, phone, source: { source } };
      if (owner) body.assigned_agent_id = ids[owner];
      const r = await api('POST', '/v1/customers', { token, body });
      if (r.status !== 200 && r.status !== 201) {
        throw new Error('lead ' + name + ' → ' + r.status + ' ' + JSON.stringify(r.json));
      }
      createdLeads += 1;
    }
    const totals = await db.query(
      `SELECT (SELECT count(*) FROM anvatrix.users WHERE tenant_id = $1) AS users,
              (SELECT count(*) FROM anvatrix.customers WHERE tenant_id = $1 AND deleted_at IS NULL) AS leads`,
      [tenantId]);
    console.log(`demo data ready: +${createdUsers} users, +${createdLeads} leads ` +
      `(now ${totals.rows[0].users} users, ${totals.rows[0].leads} leads)`);
  } finally {
    await db.end();
  }
})().catch((e) => { console.error(String(e.message || e)); process.exit(1); });
