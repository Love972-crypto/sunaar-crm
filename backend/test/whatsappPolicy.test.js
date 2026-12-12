'use strict';
// ============================================================================
// §7.6 Day 74 — WhatsApp pre-send compliance gate + the gated send endpoint. Live Neon,
// zz74test- prefix, FK-safe teardown. The gate decision tests run as soon as customer_communications
// exists (Day 71). The ONE audit-row test additionally self-skips until the comm_status 'blocked'
// value exists (run migrate-comms-blocked-status.sql). global fetch is mocked ONLY for the 360Dialog
// send URL; the test's own app HTTP calls pass through to real fetch.
// ============================================================================

process.env.DB_ENCRYPTION_KEY =
  process.env.DB_ENCRYPTION_KEY ||
  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

const { describe, it, before, after, beforeEach, mock } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool, withTenant } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { encrypt } = require('../src/services/encrypt');
const bsp = require('../src/services/bspClient');
const { canSendWhatsApp } = require('../src/services/whatsappPolicy');

const PREFIX = 'zz74test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const WA_KEY = 'd360-key-zz74';
const SKIP = 'customer_communications not migrated — run migrate-comms-tables.sql';
const SKIP_BLOCKED = "comm_status 'blocked' not migrated — run migrate-comms-blocked-status.sql";

const ids = { tenant: null, tenant2: null, admin: null, user: null, t2admin: null };
const cust = {};
const tok = {};
let server;
let BASE;
let ready = false;
let blockedReady = false;
let templatesReady = false;
let richTemplatesReady = false; // header_type/buttons columns (components migration) for the rich-send tests
let last360Body = null; // the last payload the 360Dialog mock received (asserted by template tests)

const realFetch = global.fetch.bind(global);
let send360Fail = false;
function installFetchMock() {
  mock.method(global, 'fetch', async (url, opts) => {
    // Day 92: sends now go to Meta Cloud (graph.facebook.com). Match it (the legacy 360dialog
    // host is kept in the match only for safety — no code targets it anymore).
    if (String(url).includes('graph.facebook.com') || String(url).includes('waba-v2.360dialog.io')) {
      try { last360Body = opts && opts.body ? JSON.parse(opts.body) : null; } catch { last360Body = null; }
      return send360Fail
        ? new Response(JSON.stringify({ error: { message: 'bad' } }), { status: 400 })
        : new Response(JSON.stringify({ messages: [{ id: 'wamid.zz74' }] }), { status: 200 });
    }
    return realFetch(url, opts);
  });
}

async function api(method, path, { token, body, headers: extra } = {}) {
  const headers = { ...(extra || {}) };
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await realFetch(`${BASE}${path}`, {
    method, headers, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json, headers: res.headers };
}
const send = (custId, body, token = tok.admin) =>
  api('POST', `/v1/customers/${custId}/messages`, { token, body });

// Poll until truthy. The route writes the comms row on req.db, which COMMITs on the response
// 'finish' event — that can land after fetch() resolves, so read-after-send must poll (not read once).
async function eventually(fn, tries = 100, gap = 30) {
  for (let i = 0; i < tries; i += 1) {
    const v = await fn();
    if (v) return v;
    await new Promise((r) => setTimeout(r, gap));
  }
  return null;
}

async function setSettings(tenantId, obj) {
  await adminPool.query('UPDATE anvatrix.tenants SET settings = settings || $2::jsonb WHERE id = $1',
    [tenantId, JSON.stringify(obj)]);
}

async function mkCustomer(tenantId, { promo = false, txn = true, dnc = false, marketingAt = null, agent = null } = {}) {
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.customers
       (tenant_id, name, phone_e164, consent_whatsapp_promo, consent_whatsapp_txn, do_not_contact, assigned_agent_id)
     VALUES ($1, 'ZZ74 Cust', $2, $3, $4, $5, $6) RETURNING id`,
    [tenantId, `+9199${Math.floor(Math.random() * 1e8)}`, promo, txn, dnc, agent],
  )).rows[0].id;
  if (marketingAt) {
    await adminPool.query(
      `UPDATE anvatrix.customers
          SET consent_status = jsonb_set(consent_status, '{marketing,at}', to_jsonb($2::text))
        WHERE id = $1`,
      [id, marketingAt],
    );
  }
  return id;
}

async function sweep() {
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  const like = [`${PREFIX}%`];
  for (const tbl of ['customer_communications', 'whatsapp_templates', 'customers', 'tenant_comms_config']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inZz}`, like); } catch { /* pre-migration */ }
  }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const reg = (await adminPool.query("SELECT to_regclass('anvatrix.customer_communications') AS t")).rows[0];
  ready = reg.t != null;
  if (!ready) return;
  blockedReady = (await adminPool.query(
    "SELECT EXISTS(SELECT 1 FROM pg_enum WHERE enumlabel = 'blocked' AND enumtypid = 'anvatrix.comm_status'::regtype) AS ok",
  )).rows[0].ok === true;

  await sweep();
  const mkTenant = async (slug, name) => (await adminPool.query(
    'INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id',
    [slug, name, `${slug}@zz74test.invalid`],
  )).rows[0].id;
  ids.tenant = await mkTenant(SLUG, 'ZZ74 Gate');
  ids.tenant2 = await mkTenant(`${SLUG}-2`, 'ZZ74 NoCfg');

  const mkUser = async (tenantId, role) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1,$2,$3,$4,$5,'x',TRUE) RETURNING id`,
    [tenantId, role, `zz74 ${role}`, `9530${Math.floor(Math.random() * 1e6)}`,
      `${SLUG}-${role}-${Math.random().toString(36).slice(2, 5)}@zz74test.invalid`],
  )).rows[0].id;
  ids.admin = await mkUser(ids.tenant, 'admin');
  ids.user = await mkUser(ids.tenant, 'user'); // Day 79: NOW a sender role, but 'own' scope
  ids.agent = await mkUser(ids.tenant, 'user'); // in SENDER_ROLES, but 'own' scope (Day 76 IDOR guard)
  ids.t2admin = await mkUser(ids.tenant2, 'admin');
  const mint = (id, tenantId, role) =>
    signAccessToken({ id, tenant_id: tenantId, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1 });
  tok.admin = mint(ids.admin, ids.tenant, 'admin');
  tok.user = mint(ids.user, ids.tenant, 'user');
  tok.agent = mint(ids.agent, ids.tenant, 'user');
  tok.t2admin = mint(ids.t2admin, ids.tenant2, 'admin');

  // tenant1 is configured for Meta Cloud (the only provider now); tenant2 has NO comms config
  // (→ 409). Both never-quiet by default.
  await adminPool.query(
    `INSERT INTO anvatrix.tenant_comms_config
       (tenant_id, wa_cloud_access_token_enc, wa_cloud_phone_number_id, wa_cloud_waba_id, wa_active_bsp)
     VALUES ($1, $2, $3, $4, 'cloud_api')`,
    [ids.tenant, encrypt(WA_KEY), '1234567890', '9876543210'],
  );
  const far2 = (await adminPool.query(
    "SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata') + interval '1 hour', 'HH24:MI') AS t",
  )).rows[0].t;
  await setSettings(ids.tenant2, { wa_quiet_start: far2, wa_quiet_end: far2 });

  cust.dnc = await mkCustomer(ids.tenant, { promo: true, dnc: true });
  cust.optout = await mkCustomer(ids.tenant, { promo: false }); // promo default false
  cust.ok = await mkCustomer(ids.tenant, { promo: true });
  cust.userOwned = await mkCustomer(ids.tenant, { promo: true, agent: ids.user }); // Day 79: assigned to the 'user' salesperson
  cust.expired = await mkCustomer(ids.tenant, { promo: true, marketingAt: new Date(Date.now() - 10 * 86400000).toISOString() });
  cust.freq = await mkCustomer(ids.tenant, { promo: true });
  cust.allowed = await mkCustomer(ids.tenant, { promo: true });
  cust.fresh = await mkCustomer(ids.tenant, { promo: true }); // NO inbound seeded → 24h window CLOSED
  cust.t2 = await mkCustomer(ids.tenant2, { txn: true });
  // Open cust.t2's window so the 409-not-configured test reaches the BSP-config check (not the
  // window gate). tenant2's comms aren't cleared in beforeEach (which only touches tenant1).
  await adminPool.query(
    `INSERT INTO anvatrix.customer_communications
       (tenant_id, customer_id, channel, direction, status, content)
     VALUES ($1, $2, 'whatsapp', 'inbound', 'received', 'hi')`,
    [ids.tenant2, cust.t2],
  );

  // Day 76: seed an APPROVED zero-variable template + a PENDING one for the template-send tests.
  templatesReady = (await adminPool.query("SELECT to_regclass('anvatrix.whatsapp_templates') AS t")).rows[0].t != null;
  if (templatesReady) {
    await adminPool.query(
      `INSERT INTO anvatrix.whatsapp_templates (tenant_id, name, language, category, body, status)
       VALUES ($1, 'order_update', 'en', 'UTILITY', 'Your order is ready.', 'approved'),
              ($1, 'promo_offer', 'en', 'MARKETING', 'Big sale today!', 'pending'),
              ($1, 'order_var', 'en', 'UTILITY', 'Hi {{1}}, your order is ready.', 'approved')`,
      [ids.tenant],
    );
    // Owner ask 22-Aug-2026: named variables, a LOCATION header and a dynamic-link button.
    richTemplatesReady = (await adminPool.query(
      "SELECT COUNT(*)::int AS n FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = ANY($1::text[])",
      [['header_type', 'buttons', 'parameter_format']],
    )).rows[0].n === 3;
    if (richTemplatesReady) {
      await adminPool.query(
        `INSERT INTO anvatrix.whatsapp_templates (tenant_id, name, language, category, body, status, header_type, buttons, parameter_format)
         VALUES ($1, 'named_hi', 'en', 'UTILITY', 'Hi {{first_name}}, order {{order_id}} is ready.', 'approved', NULL, '[]'::jsonb, 'NAMED'),
                ($1, 'visit_loc', 'en', 'UTILITY', 'Visit us, {{1}}.', 'approved', 'LOCATION', '[]'::jsonb, 'POSITIONAL'),
                ($1, 'dyn_link', 'en', 'UTILITY', 'Track your parcel.', 'approved', NULL,
                 '[{"type":"URL","text":"Track","url":"https://x.io/t/{{1}}"}]'::jsonb, 'POSITIONAL')`,
        [ids.tenant],
      );
    }
  }

  installFetchMock();
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

beforeEach(async () => {
  if (!ready) return;
  send360Fail = false;
  last360Body = null;
  bsp._reset();
  // Deterministic NON-quiet default: a 1-minute window 1h ahead (in IST, the gate's default tz) is
  // never "now" → the allowed/txn tests can't flake on the wall clock. Quiet tests override below.
  const far = (await adminPool.query(
    "SELECT to_char((now() AT TIME ZONE 'Asia/Kolkata') + interval '1 hour', 'HH24:MI') AS t",
  )).rows[0].t;
  await setSettings(ids.tenant, {
    wa_quiet_start: far, wa_quiet_end: far, wa_freq_cap_per_day: '3', wa_consent_ttl_days: '0',
  });
  await adminPool.query('DELETE FROM anvatrix.customer_communications WHERE tenant_id = $1', [ids.tenant]).catch(() => {});
  // Open the 24h service window (a recent inbound) for the customers used in free-form-send tests —
  // a free-form send is only allowed within 24h of the customer's last inbound (Day-75 window gate).
  for (const cid of [cust.ok, cust.userOwned, cust.freq, cust.allowed, cust.optout]) {
    // eslint-disable-next-line no-await-in-loop
    await adminPool.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content)
       VALUES ($1, $2, 'whatsapp', 'inbound', 'received', 'hi')`,
      [ids.tenant, cid],
    );
  }
});

after(async () => {
  try {
    mock.restoreAll();
    if (server) await new Promise((r) => server.close(r));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('§7.6 Day 74 — WhatsApp pre-send compliance gate', () => {
  it('do_not_contact → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.dnc, { messageType: 'promo', text: 'hi' });
    assert.equal(res.status, 422, JSON.stringify(res.json));
    assert.equal(res.json.reason, 'do_not_contact');
  });

  it('no promo consent → 422 opted_out', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.optout, { messageType: 'promo', text: 'hi' });
    assert.equal(res.status, 422);
    assert.equal(res.json.reason, 'opted_out');
  });

  it('consent expired → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setSettings(ids.tenant, { wa_consent_ttl_days: '1' });
    const res = await send(cust.expired, { messageType: 'promo', text: 'hi' });
    assert.equal(res.status, 422);
    assert.equal(res.json.reason, 'consent_expired');
  });

  it('quiet hours → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setSettings(ids.tenant, { wa_quiet_start: '00:00', wa_quiet_end: '23:59' }); // all day
    const res = await send(cust.ok, { messageType: 'promo', text: 'hi' });
    assert.equal(res.status, 422);
    assert.equal(res.json.reason, 'quiet_hours');
  });

  it('frequency cap → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setSettings(ids.tenant, { wa_freq_cap_per_day: '1' });
    await adminPool.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content)
       VALUES ($1, $2, 'whatsapp', 'outbound', 'sent', 'prior')`,
      [ids.tenant, cust.freq],
    );
    const res = await send(cust.freq, { messageType: 'promo', text: 'hi' });
    assert.equal(res.status, 422);
    assert.equal(res.json.reason, 'frequency_cap');
  });

  it('all checks pass → 201 sent + a sent row logged', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.allowed, { messageType: 'promo', text: 'Hello!' });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.message.status, 'sent');
    assert.equal(res.json.message.external_id, 'wamid.zz74');
    const row = await eventually(async () => (await adminPool.query(
      `SELECT status FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND direction = 'outbound' AND status = 'sent'
        ORDER BY created_at DESC LIMIT 1`,
      [ids.tenant, cust.allowed],
    )).rows[0] || null);
    assert.ok(row, 'a sent row should be logged (polled for the txn commit)');
    assert.equal(row.status, 'sent');
  });

  it('transactional bypasses a promo opt-out (txn consent default TRUE) → 201', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.optout, { messageType: 'transactional', text: 'Your OTP is 1234' });
    assert.equal(res.status, 201, JSON.stringify(res.json));
  });

  // The product decision: ALL checks apply to TRANSACTIONAL too (not just promo). These lock that in.
  it('transactional is NOT exempt — blocked by quiet hours → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setSettings(ids.tenant, { wa_quiet_start: '00:00', wa_quiet_end: '23:59' }); // all day
    const res = await send(cust.ok, { messageType: 'transactional', text: 'OTP 9999' });
    assert.equal(res.status, 422, JSON.stringify(res.json));
    assert.equal(res.json.reason, 'quiet_hours');
  });

  it('transactional is NOT exempt — blocked by frequency cap → 422', async (t) => {
    if (!ready) return t.skip(SKIP);
    await setSettings(ids.tenant, { wa_freq_cap_per_day: '1' });
    await adminPool.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content)
       VALUES ($1, $2, 'whatsapp', 'outbound', 'sent', 'prior')`,
      [ids.tenant, cust.freq],
    );
    const res = await send(cust.freq, { messageType: 'transactional', text: 'Reminder' });
    assert.equal(res.status, 422, JSON.stringify(res.json));
    assert.equal(res.json.reason, 'frequency_cap');
  });

  // Day 79: 'user' (the default salesperson) is NOW a sender role. The per-customer guard is scope,
  // not role — so a 'user' sending to a customer they are NOT assigned is 404 (own-scope invisible),
  // and a 'user' sending to their OWN assigned customer goes through (201).
  it("sender role (user) NOT assigned the customer → 404 (own-scope)", async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.ok, { messageType: 'promo', text: 'hi' }, tok.user);
    assert.equal(res.status, 404, JSON.stringify(res.json));
  });

  it('sender role (user) sending to their OWN assigned customer → 201', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.userOwned, { messageType: 'promo', text: 'hi' }, tok.user);
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.message.status, 'sent');
  });

  it('tenant without a BSP key → 409 whatsapp_not_configured', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.t2, { messageType: 'transactional', text: 'hi' }, tok.t2admin);
    assert.equal(res.status, 409, JSON.stringify(res.json));
    assert.equal(res.json.error, 'whatsapp_not_configured');
  });

  it('invalid body → 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.ok, { messageType: 'bogus', text: '' });
    assert.equal(res.status, 400);
  });

  // ── Day 75: the 24h service window ──────────────────────────────────────────
  it('free-form text outside the 24h window → 422 whatsapp_window_expired', async (t) => {
    if (!ready) return t.skip(SKIP);
    // cust.fresh has NO inbound → window closed; a non-template send is blocked.
    const res = await send(cust.fresh, { messageType: 'transactional', text: 'hello' });
    assert.equal(res.status, 422, JSON.stringify(res.json));
    assert.equal(res.json.reason, 'whatsapp_window_expired');
  });

  it('a template send bypasses the closed window (gate)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await withTenant({ tenantId: ids.tenant }, (c) =>
      canSendWhatsApp(c, {
        tenantId: ids.tenant, customerId: cust.fresh, messageType: 'transactional', templateName: 'order_update',
      }));
    assert.equal(res.allowed, true, JSON.stringify(res));
  });

  it('GET /v1/customers/:id surfaces the open whatsapp_window', async (t) => {
    if (!ready) return t.skip(SKIP);
    // cust.ok has a recent inbound seeded in beforeEach → window open.
    const res = await api('GET', `/v1/customers/${cust.ok}`, { token: tok.admin });
    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(res.json.whatsapp_window.open, true);
    assert.ok(res.json.whatsapp_window.minutes_remaining > 0);
  });

  it('a blocked send writes an auditable blocked row', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!blockedReady) return t.skip(SKIP_BLOCKED);
    await send(cust.optout, { messageType: 'promo', text: 'blocked one' });
    const row = await eventually(async () => (await adminPool.query(
      `SELECT status, metadata FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND status = 'blocked'
        ORDER BY created_at DESC LIMIT 1`,
      [ids.tenant, cust.optout],
    )).rows[0] || null);
    assert.ok(row, 'a blocked row should be logged (polled for the txn commit)');
    assert.equal(row.metadata.reason, 'opted_out');
  });
});

describe('§7.6 Day 76 — template-send wiring', () => {
  it('an approved template bypasses the closed window → 201, payload type=template, metadata logged', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!templatesReady) return t.skip('whatsapp_templates not migrated — run migrate-whatsapp-templates.sql');
    // cust.fresh has NO inbound → a free-form send would 422; an approved template must still go through.
    const res = await send(cust.fresh, { messageType: 'transactional', templateName: 'order_update', language: 'en' });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.message.template_name, 'order_update');
    assert.ok(last360Body, 'the BSP received a payload');
    assert.equal(last360Body.type, 'template', 'sent as a template, NOT free-form text');
    assert.equal(last360Body.template.name, 'order_update');
    assert.equal(last360Body.template.language.code, 'en');
    const row = await eventually(async () => (await adminPool.query(
      `SELECT metadata FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND direction = 'outbound' AND status = 'sent'
        ORDER BY created_at DESC LIMIT 1`,
      [ids.tenant, cust.fresh],
    )).rows[0] || null);
    assert.ok(row, 'a sent row was logged');
    assert.equal(row.metadata.template_name, 'order_update');
  });

  it('a non-approved (pending) template → 422 template_not_approved (never sent)', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!templatesReady) return t.skip('whatsapp_templates not migrated');
    const res = await send(cust.fresh, { messageType: 'transactional', templateName: 'promo_offer', language: 'en' });
    assert.equal(res.status, 422, JSON.stringify(res.json));
    assert.equal(res.json.error, 'template_not_approved');
  });

  it('an unknown template → 404 template_not_found', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!templatesReady) return t.skip('whatsapp_templates not migrated');
    const res = await send(cust.fresh, { messageType: 'transactional', templateName: 'does_not_exist', language: 'en' });
    assert.equal(res.status, 404, JSON.stringify(res.json));
    assert.equal(res.json.error, 'template_not_found');
  });

  it('neither text nor template → 400 invalid_body', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await send(cust.ok, { messageType: 'transactional' });
    assert.equal(res.status, 400);
  });
});

describe('§7.6 Day 76 — conversation thread GET (scope-gated, projected)', () => {
  it('admin → 200 with the thread, the 24h window, and NO raw metadata (PII)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // cust.ok has a recent inbound (beforeEach) → window open. Seed one outbound row to read back.
    await adminPool.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
       VALUES ($1, $2, 'whatsapp', 'outbound', 'sent', 'hello out', 'wamid.zz74.thread', $3::jsonb)`,
      [ids.tenant, cust.ok, JSON.stringify({ from: '919999999999', timestamp: '1700000000' })],
    );
    const res = await api('GET', `/v1/customers/${cust.ok}/messages`, { token: tok.admin });
    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(res.json.whatsapp_window.open, true);
    assert.ok(Array.isArray(res.json.messages) && res.json.messages.length >= 1);
    const m = res.json.messages.find((x) => x.external_id === 'wamid.zz74.thread');
    assert.ok(m, 'the seeded outbound row is in the thread');
    assert.equal(m.content, 'hello out');
    assert.equal(m.provider_ts, '1700000000', 'metadata.timestamp is projected as provider_ts');
    assert.equal(m.metadata, undefined, 'raw metadata JSONB is NOT returned');
    assert.equal(m.from, undefined, 'the sender phone (metadata.from) is NOT leaked');
  });

  it('an "own"-scope user not assigned the customer → 404 (no cross-agent thread read)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // tok.user is role 'user' → applyScope 'own'; cust.ok.assigned_agent_id is NULL → not visible.
    const res = await api('GET', `/v1/customers/${cust.ok}/messages`, { token: tok.user });
    assert.equal(res.status, 404, JSON.stringify(res.json));
  });

  it('non-UUID id → 400', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/customers/not-a-uuid/messages', { token: tok.admin });
    assert.equal(res.status, 400);
  });
});

describe('§7.6 Day 76 — bug-hunt regression guards', () => {
  it('idempotency: a replayed Idempotency-Key replays the result — NO duplicate WhatsApp send', async (t) => {
    if (!ready) return t.skip(SKIP);
    const KEY = `zz74-idem-${RUN}`;
    const body = { messageType: 'transactional', text: 'idem once' };
    const r1 = await api('POST', `/v1/customers/${cust.allowed}/messages`, { token: tok.admin, body, headers: { 'Idempotency-Key': KEY } });
    assert.equal(r1.status, 201, JSON.stringify(r1.json));
    // Wait for the first request's txn to COMMIT — the idempotency 'completed' row lands with the 'sent' row.
    await eventually(async () => (await adminPool.query(
      "SELECT 1 FROM anvatrix.customer_communications WHERE tenant_id=$1 AND customer_id=$2 AND direction='outbound' AND status='sent' LIMIT 1",
      [ids.tenant, cust.allowed],
    )).rows[0] || null);
    const r2 = await api('POST', `/v1/customers/${cust.allowed}/messages`, { token: tok.admin, body, headers: { 'Idempotency-Key': KEY } });
    assert.equal(r2.status, 201, JSON.stringify(r2.json));
    assert.equal(r2.headers.get('idempotent-replayed'), 'true', 'the second send replayed, not re-sent');
    const n = (await adminPool.query(
      "SELECT count(*)::int AS n FROM anvatrix.customer_communications WHERE tenant_id=$1 AND customer_id=$2 AND direction='outbound' AND status='sent'",
      [ids.tenant, cust.allowed],
    )).rows[0].n;
    assert.equal(n, 1, 'exactly one outbound send despite two requests with the same key');
  });

  it('IDOR: a sender-role "own"-scope user cannot message a customer outside their scope → 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    // tok.agent is role user → in SENDER_ROLES but 'own' scope; cust.ok.assigned_agent_id is
    // NULL → outside that scope, so the scope-gated existence probe 404s before any send.
    const res = await send(cust.ok, { messageType: 'transactional', text: 'hi' }, tok.agent);
    assert.equal(res.status, 404, JSON.stringify(res.json));
    assert.equal(res.json.error, 'customer_not_found');
    const n = (await adminPool.query(
      "SELECT count(*)::int AS n FROM anvatrix.customer_communications WHERE tenant_id=$1 AND customer_id=$2 AND direction='outbound'",
      [ids.tenant, cust.ok],
    )).rows[0].n;
    assert.equal(n, 0, 'the scope-blocked agent send wrote no outbound row');
  });

  it('thread GET keyset pagination: page 1 (has_more + cursor pair) → page 2 (disjoint, terminal)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // THREAD_PAGE = 5 under the test suite. cust.fresh has no beforeEach inbound → exactly these 7 rows.
    for (let i = 0; i < 7; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      await adminPool.query(
        `INSERT INTO anvatrix.customer_communications
           (tenant_id, customer_id, channel, direction, status, content, external_id, created_at)
         VALUES ($1, $2, 'whatsapp', 'outbound', 'sent', $3, $4, now() - ($5)::interval)`,
        [ids.tenant, cust.fresh, `pg${i}`, `wamid.zz74.pg.${i}`, `${7 - i} seconds`],
      );
    }
    const p1 = await api('GET', `/v1/customers/${cust.fresh}/messages`, { token: tok.admin });
    assert.equal(p1.status, 200, JSON.stringify(p1.json));
    assert.equal(p1.json.messages.length, 5, 'page 1 = THREAD_PAGE');
    assert.equal(p1.json.has_more, true);
    const c = p1.json.next_cursor;
    assert.ok(c && c.before && c.before_id, 'next_cursor carries the (before, before_id) pair');
    const p2 = await api(
      'GET',
      `/v1/customers/${cust.fresh}/messages?before=${encodeURIComponent(c.before)}&before_id=${c.before_id}`,
      { token: tok.admin },
    );
    assert.equal(p2.status, 200, JSON.stringify(p2.json));
    assert.equal(p2.json.messages.length, 2, 'page 2 = the remaining 2');
    assert.equal(p2.json.has_more, false);
    assert.equal(p2.json.next_cursor, null);
    const seen = new Set(p1.json.messages.map((m) => m.id));
    for (const m of p2.json.messages) assert.ok(!seen.has(m.id), 'pages are disjoint (no repeated row)');
  });

  it('template with {{n}} + matching params → 201, the param lands in components', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!templatesReady) return t.skip('whatsapp_templates not migrated');
    const res = await send(cust.fresh, { messageType: 'transactional', templateName: 'order_var', language: 'en', params: ['Sam'] });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.deepEqual(last360Body.template.components, [
      { type: 'body', parameters: [{ type: 'text', text: 'Sam' }] },
    ]);
  });

  it('named-variable template + namedParams → 201, parameter_name lands in the body params', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!richTemplatesReady) return t.skip('template components/parameter_format not migrated');
    const res = await send(cust.fresh, {
      messageType: 'transactional', templateName: 'named_hi', language: 'en',
      namedParams: { first_name: 'Sam', order_id: 'ORD-7' },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.deepEqual(last360Body.template.components, [
      { type: 'body', parameters: [
        { type: 'text', text: 'Sam', parameter_name: 'first_name' },
        { type: 'text', text: 'ORD-7', parameter_name: 'order_id' },
      ] },
    ]);
    const row = await eventually(async () => (await adminPool.query(
      "SELECT content FROM anvatrix.customer_communications WHERE tenant_id = $1 AND customer_id = $2 AND direction = 'outbound' ORDER BY created_at DESC LIMIT 1",
      [ids.tenant, cust.fresh],
    )).rows[0]);
    assert.equal(row.content, 'Hi Sam, order ORD-7 is ready.');
  });

  it('named-variable template with one value missing → 422 template_params_mismatch (never sent)', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!richTemplatesReady) return t.skip('template components/parameter_format not migrated');
    const res = await send(cust.fresh, {
      messageType: 'transactional', templateName: 'named_hi', language: 'en', namedParams: { first_name: 'Sam' },
    });
    assert.equal(res.status, 422, JSON.stringify(res.json));
    assert.equal(res.json.error, 'template_params_mismatch');
    assert.match(res.json.detail, /order_id/);
    assert.equal(last360Body, null);
  });

  it('LOCATION-header template needs coordinates → 422 without, 201 with a location header param', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!richTemplatesReady) return t.skip('template components/parameter_format not migrated');
    const missing = await send(cust.fresh, { messageType: 'transactional', templateName: 'visit_loc', language: 'en', params: ['Sam'] });
    assert.equal(missing.status, 422, JSON.stringify(missing.json));
    assert.equal(missing.json.error, 'header_location_required');
    assert.equal(last360Body, null);
    const res = await send(cust.fresh, {
      messageType: 'transactional', templateName: 'visit_loc', language: 'en', params: ['Sam'],
      headerLocation: { latitude: 26.9124, longitude: 75.7873, name: 'Anvatrix HQ', address: 'Jaipur' },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.deepEqual(last360Body.template.components[0], {
      type: 'header',
      parameters: [{ type: 'location', location: { latitude: '26.9124', longitude: '75.7873', name: 'Anvatrix HQ', address: 'Jaipur' } }],
    });
    assert.deepEqual(last360Body.template.components[1], { type: 'body', parameters: [{ type: 'text', text: 'Sam' }] });
  });

  it('dynamic-link button template needs the URL value → 422 without, 201 with a url button param', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!richTemplatesReady) return t.skip('template components/parameter_format not migrated');
    const missing = await send(cust.fresh, { messageType: 'transactional', templateName: 'dyn_link', language: 'en' });
    assert.equal(missing.status, 422, JSON.stringify(missing.json));
    assert.equal(missing.json.error, 'template_params_mismatch');
    assert.match(missing.json.detail, /button_0/);
    const res = await send(cust.fresh, { messageType: 'transactional', templateName: 'dyn_link', language: 'en', buttonParams: ['ORD-7'] });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.deepEqual(last360Body.template.components, [
      { type: 'button', sub_type: 'url', index: '0', parameters: [{ type: 'text', text: 'ORD-7' }] },
    ]);
  });

  it('per-send media override must be an own-tenant upload → 400 invalid_media_url', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!templatesReady) return t.skip('whatsapp_templates not migrated');
    const res = await send(cust.fresh, {
      messageType: 'transactional', templateName: 'order_update', language: 'en',
      headerMediaUrl: 'https://evil.example/cross-tenant.jpg',
    });
    assert.equal(res.status, 400, JSON.stringify(res.json));
    assert.equal(res.json.error, 'invalid_media_url');
    assert.equal(last360Body, null);
  });

  it('template with {{n}} + missing params → 422 template_params_mismatch (never sent)', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!templatesReady) return t.skip('whatsapp_templates not migrated');
    const res = await send(cust.fresh, { messageType: 'transactional', templateName: 'order_var', language: 'en' });
    assert.equal(res.status, 422, JSON.stringify(res.json));
    assert.equal(res.json.error, 'template_params_mismatch');
  });
});
