// ============================================================================
// Conversion Details of a Won lead (20-Dec-2026) — integration tests.
// ============================================================================
// GET/POST /v1/customers/:id/conversions against the REAL Express app and database (RLS roles
// active). Locks the old site's form rules and the things the incentive work will lean on:
//   • only a Won lead takes a conversion; only someone who can see the lead may read or add one;
//   • Customer ID + 10-digit mobile + showroom are always required;
//   • Kitty needs its lines + enrolment date, Purchase its invoices + a bill date that is not
//     in the future, Both needs both — and a type never carries the other type's fields;
//   • the totals are the server's own sum; the lead's deal_value is the sum of its conversions;
//   • a second "Record another purchase" adds, never replaces;
//   • another company can never see or write them.
//
// SELF-SKIPS until db/migrate-lead-conversions.sql has run. Only `zzlc-` rows are created.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { typeProblems, sumAmount } = require('../src/routes/leadConversions')._test;

const PREFIX = 'zzlc-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'lead_conversions not migrated yet — run: npm run migrate:all';

const ids = {};
const tokens = {};
let server;
let BASE;
let ready = false;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mintToken(id, tenantId, role) {
  return signAccessToken({
    id, tenant_id: tenantId, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1,
  });
}

// tenantContext COMMITs on the response 'finish' event — poll until the write is visible.
async function until(read, want) {
  let got;
  for (let i = 0; i < 40; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    got = await read();
    if (JSON.stringify(got) === JSON.stringify(want)) return got;
    // eslint-disable-next-line no-await-in-loop
    await new Promise((r) => setTimeout(r, 25));
  }
  return got;
}

const dealValue = async (customerId) => Number((await adminPool.query(
  `SELECT deal_value FROM anvatrix.customers WHERE id = $1`, [customerId])).rows[0].deal_value);

const countRows = async (customerId) => (await adminPool.query(
  `SELECT count(*)::int AS n FROM anvatrix.lead_conversions WHERE customer_id = $1`, [customerId])).rows[0].n;

const TODAY = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata' }).format(new Date());
const TOMORROW = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata' })
  .format(new Date(Date.now() + 36 * 3600 * 1000));

const purchase = (over = {}) => ({
  conversion_type: 'purchase',
  store_customer_id: 'CUST-1001',
  customer_mobile: '9811100055',
  branch_id: ids.showroom,
  invoices: [{ number: 'INV-101', amount: 42000 }],
  bill_date: TODAY,
  ...over,
});

const post = (lead, body, token = tokens.agent1) =>
  api('POST', `/v1/customers/${lead}/conversions`, { token, body });

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like); // cascades conversions
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  ready = (await adminPool.query(`SELECT to_regclass('anvatrix.lead_conversions') AS t`)).rows[0].t != null;
  if (!ready) return;
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  await sweep();

  const mkTenant = async (label) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry) VALUES ($1,$2,$3,$4) RETURNING id`,
    [`${PREFIX}${RUN}-${label}`, `ZZLC ${label}`, `${PREFIX}${RUN}-${label}@zzlc.invalid`, 'real_estate'],
  )).rows[0].id;
  ids.tenantA = await mkTenant('a');
  ids.tenantB = await mkTenant('b');

  let n = 0;
  const mkUser = async (tenant, role, label) => {
    n += 1;
    return (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
       VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
      [tenant, role, `ZZLC ${label}`, `94${String(Date.now() % 1e6).padStart(6, '0')}${String(n).padStart(2, '0')}`,
       `${PREFIX}${RUN}-${label}@zzlc.invalid`, FAKE_HASH],
    )).rows[0].id;
  };
  ids.admin = await mkUser(ids.tenantA, 'super_admin', 'admin');
  ids.agent1 = await mkUser(ids.tenantA, 'user', 'agent1');
  ids.agent2 = await mkUser(ids.tenantA, 'user', 'agent2');
  ids.agentB = await mkUser(ids.tenantB, 'user', 'agentb');

  const mkBranch = async (tenant, name, code, active = true) => (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, is_active) VALUES ($1,$2,$3,$4) RETURNING id`,
    [tenant, name, code, active])).rows[0].id;
  ids.showroom = await mkBranch(ids.tenantA, `ZZLC Model Town ${RUN}`, `MT-${RUN}`.toUpperCase());
  ids.showroom2 = await mkBranch(ids.tenantA, `ZZLC Civil Lines ${RUN}`, `CL-${RUN}`.toUpperCase());
  ids.closed = await mkBranch(ids.tenantA, `ZZLC Closed ${RUN}`, `X-${RUN}`.toUpperCase(), false);
  ids.showroomB = await mkBranch(ids.tenantB, `ZZLC B ${RUN}`, `B-${RUN}`.toUpperCase());

  const mkLead = async (tenant, name, agent, stage) => (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, assigned_agent_id, lifecycle_stage, won_at)
     VALUES ($1,$2,$3,$4, CASE WHEN $4 = 'won' THEN now() END) RETURNING id`,
    [tenant, name, agent, stage])).rows[0].id;
  ids.won = await mkLead(ids.tenantA, 'Won Lead', ids.agent1, 'won');
  ids.won2 = await mkLead(ids.tenantA, 'Second Won Lead', ids.agent1, 'won');
  ids.open = await mkLead(ids.tenantA, 'Still A Lead', ids.agent1, 'lead');
  ids.wonB = await mkLead(ids.tenantB, 'B Won Lead', ids.agentB, 'won');

  tokens.admin = mintToken(ids.admin, ids.tenantA, 'super_admin');
  tokens.agent1 = mintToken(ids.agent1, ids.tenantA, 'user');
  tokens.agent2 = mintToken(ids.agent2, ids.tenantA, 'user');
  tokens.agentB = mintToken(ids.agentB, ids.tenantB, 'user');

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await new Promise((r) => setTimeout(r, 300)); // let the last response's COMMIT land
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('GET /v1/customers/:id/conversions', () => {
  it('a Won lead: empty history, the active showrooms, and the form may open', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', `/v1/customers/${ids.won}/conversions`, { token: tokens.agent1 });
    assert.equal(r.status, 200);
    assert.deepEqual(r.json.data, []);
    assert.equal(r.json.available, true);
    assert.equal(r.json.can_record, true);
    assert.equal(r.json.lifecycle_stage, 'won');
    // Active branches of THIS company only, by name: the closed one and company B's are absent.
    assert.deepEqual(r.json.showrooms.map((s) => s.id), [ids.showroom2, ids.showroom]);
    assert.equal(r.json.showrooms[1].code, `MT-${RUN}`.toUpperCase());
  });

  it('a lead that is not Won: readable, but the form may not open', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', `/v1/customers/${ids.open}/conversions`, { token: tokens.agent1 });
    assert.equal(r.status, 200);
    assert.equal(r.json.can_record, false);
  });

  it('is a 404 for an agent who cannot see the lead, and needs a login', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', `/v1/customers/${ids.won}/conversions`, { token: tokens.agent2 })).status, 404);
    assert.equal((await api('GET', `/v1/customers/${ids.won}/conversions`)).status, 401);
    assert.equal((await api('GET', `/v1/customers/not-a-uuid/conversions`, { token: tokens.agent1 })).status, 400);
  });
});

describe('POST /v1/customers/:id/conversions', () => {
  it('records a Purchase: server-summed total, showroom snapshot, who and for whom', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await post(ids.won, purchase({
      invoices: [{ number: 'INV-101', amount: 42000.1 }, { number: 'INV-102', amount: 8000.2 }],
      bill_url: 'https://bills.example.com/inv-101.pdf',
    }));
    assert.equal(r.status, 201);
    const c = r.json.conversion;
    assert.equal(c.conversion_type, 'purchase');
    assert.equal(c.purchase_amount, 50000.3); // not 50000.299999…
    assert.equal(c.kitty_amount, 0);
    assert.equal(c.total_amount, 50000.3);
    assert.equal(c.bill_date, TODAY);
    assert.equal(c.kitty_enrolment_date, null);
    assert.deepEqual(c.kitty_entries, []);
    assert.equal(c.invoices.length, 2);
    assert.equal(c.store_customer_id, 'CUST-1001');
    assert.equal(c.customer_mobile, '9811100055');
    assert.equal(c.branch_id, ids.showroom);
    assert.equal(c.showroom_code, `MT-${RUN}`.toUpperCase());
    assert.equal(c.showroom_name, `ZZLC Model Town ${RUN}`);
    assert.equal(c.bill_url, 'https://bills.example.com/inv-101.pdf');
    assert.equal(c.agent_id, ids.agent1);
    assert.equal(c.recorded_by, ids.agent1);
    assert.equal(c.recorded_by_name, 'ZZLC agent1');
    assert.equal(await until(() => dealValue(ids.won), 50000.3), 50000.3);
  });

  it('"Record another purchase" adds a second one (Both) and the deal value is their sum', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await post(ids.won, {
      conversion_type: 'both',
      store_customer_id: 'CUST-1001',
      customer_mobile: '9811100055',
      branch_id: ids.showroom2,
      kitty_entries: [
        { group_no: 'G-12', account_no: 'A-7781', amount: 5000 },
        { group_no: 'G-12', account_no: 'A-7782', amount: 2500.5 },
      ],
      kitty_enrolment_date: '2026-11-30',
      invoices: [{ number: 'INV-200', amount: 10000 }],
      bill_date: '2026-12-01',
    }, tokens.admin); // admin tier may record on anyone's lead
    assert.equal(r.status, 201);
    const c = r.json.conversion;
    assert.equal(c.kitty_amount, 7500.5);
    assert.equal(c.purchase_amount, 10000);
    assert.equal(c.total_amount, 17500.5);
    assert.equal(c.kitty_enrolment_date, '2026-11-30');
    assert.equal(c.bill_date, '2026-12-01');
    assert.equal(c.agent_id, ids.agent1, 'credited to the lead owner, not to whoever typed it');
    assert.equal(c.recorded_by, ids.admin);
    assert.equal(await until(() => dealValue(ids.won), 67500.8), 67500.8);

    const list = await api('GET', `/v1/customers/${ids.won}/conversions`, { token: tokens.agent1 });
    assert.deepEqual(list.json.data.map((x) => x.conversion_type), ['purchase', 'both']); // oldest first
  });

  it('records a Kitty on its own (no invoice, no bill date)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await post(ids.won2, {
      conversion_type: 'kitty',
      store_customer_id: 'CUST-2002',
      customer_mobile: '9811100066',
      branch_id: ids.showroom,
      kitty_entries: [{ group_no: 'G-3', account_no: 'A-1', amount: 3000 }],
      kitty_enrolment_date: TODAY,
    });
    assert.equal(r.status, 201);
    assert.equal(r.json.conversion.kitty_amount, 3000);
    assert.equal(r.json.conversion.purchase_amount, 0);
    assert.equal(r.json.conversion.bill_date, null);
    assert.equal(await until(() => dealValue(ids.won2), 3000), 3000);
  });

  it('refuses a lead that is not Won', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await post(ids.open, purchase());
    assert.equal(r.status, 409);
    assert.equal(r.json.error, 'lead_not_won');
    assert.equal(await countRows(ids.open), 0);
  });

  it('refuses someone who cannot see the lead, another company, and no login', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await post(ids.won, purchase(), tokens.agent2)).status, 404);
    assert.equal((await post(ids.won, purchase({ branch_id: ids.showroomB }), tokens.agentB)).status, 404);
    assert.equal((await api('POST', `/v1/customers/${ids.won}/conversions`, { body: purchase() })).status, 401);
    // Company B's own lead with company A's showroom → not a showroom of theirs.
    const cross = await post(ids.wonB, purchase(), tokens.agentB);
    assert.equal(cross.status, 400);
    assert.equal(cross.json.error, 'invalid_showroom');
    assert.equal(await countRows(ids.wonB), 0);
  });

  it('refuses a closed showroom', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await post(ids.won2, purchase({ branch_id: ids.closed }));
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_showroom');
  });

  it('refuses a bill dated after today', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await post(ids.won2, purchase({ bill_date: TOMORROW }));
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'bill_date_in_future');
  });

  it('refuses the form\'s missing / wrong fields, and saves nothing', async (t) => {
    if (!ready) return t.skip(SKIP);
    const startCount = await countRows(ids.won2);
    const bad = async (body, field) => {
      const r = await post(ids.won2, body);
      assert.equal(r.status, 400, JSON.stringify(body));
      assert.equal(r.json.error, 'invalid_body');
      if (field) assert.ok(r.json.details.fieldErrors[field], `expected a ${field} error`);
    };
    await bad(purchase({ customer_mobile: '981110005' }), 'customer_mobile'); // 9 digits
    await bad(purchase({ customer_mobile: '+919811100055' }), 'customer_mobile');
    await bad(purchase({ store_customer_id: '   ' }), 'store_customer_id');
    await bad(purchase({ branch_id: 'model-town' }), 'branch_id');
    await bad(purchase({ invoices: [] }), 'invoices'); // Purchase needs an invoice
    await bad(purchase({ bill_date: null }), 'bill_date'); // …and a bill date
    await bad(purchase({ bill_date: '2026-02-31' }), 'bill_date'); // not a real day
    await bad(purchase({ invoices: [{ number: 'INV-1', amount: 0 }] }), 'invoices');
    await bad(purchase({ invoices: [{ number: 'INV-1', amount: -5 }] }), 'invoices');
    await bad(purchase({ invoices: [{ number: 'INV-1', amount: 10 }, { number: 'inv-1', amount: 20 }] }), 'invoices');
    await bad(purchase({ kitty_entries: [{ group_no: 'G', account_no: 'A', amount: 1 }] }), 'kitty_entries');
    await bad(purchase({ bill_url: 'not a link' }), 'bill_url');
    await bad(purchase({ bill_url: 'javascript:alert(1)' }), 'bill_url');
    await bad(purchase({ conversion_type: 'gift' }), 'conversion_type');
    await bad({ ...purchase(), purchase_amount: 999999 }); // a client-sent total is not accepted
    await bad({ // Kitty without its lines / date
      conversion_type: 'kitty', store_customer_id: 'C', customer_mobile: '9811100066', branch_id: ids.showroom,
    }, 'kitty_entries');
    await bad({ // Kitty must not carry invoices
      conversion_type: 'kitty', store_customer_id: 'C', customer_mobile: '9811100066', branch_id: ids.showroom,
      kitty_entries: [{ group_no: 'G', account_no: 'A', amount: 1 }], kitty_enrolment_date: TODAY,
      invoices: [{ number: 'INV-9', amount: 1 }], bill_date: TODAY,
    }, 'invoices');
    assert.equal(await countRows(ids.won2), startCount);
  });
});

describe('conversion form rules (unit)', () => {
  it('Both needs both halves', () => {
    const p = typeProblems({ conversion_type: 'both', kitty_entries: [], invoices: [] });
    assert.deepEqual(Object.keys(p).sort(), ['bill_date', 'invoices', 'kitty_enrolment_date', 'kitty_entries']);
  });

  it('sums money without float drift', () => {
    assert.equal(sumAmount([{ amount: 0.1 }, { amount: 0.2 }]), 0.3);
    assert.equal(sumAmount([]), 0);
  });
});

describe('tenant isolation in the database', () => {
  it('the tenant role cannot read another company\'s conversions', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { withTenant } = require('../src/db');
    const seen = await withTenant({ tenantId: ids.tenantB, userId: ids.agentB, role: 'user' },
      async (c) => (await c.query(`SELECT count(*)::int AS n FROM anvatrix.lead_conversions`)).rows[0].n);
    assert.equal(seen, 0, 'company B must see none of company A\'s rows');
    const own = await withTenant({ tenantId: ids.tenantA, userId: ids.agent1, role: 'user' },
      async (c) => (await c.query(`SELECT count(*)::int AS n FROM anvatrix.lead_conversions`)).rows[0].n);
    assert.ok(own >= 3);
  });
});
