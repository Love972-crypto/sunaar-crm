'use strict';
// ============================================================================
// §7.6 — WhatsApp inbound + delivery/read webhook (Meta Cloud API). Live Neon, zz71test-
// prefix, FK-safe teardown. SELF-SKIPS until migrate-comms-tables.sql + migrate:rls + the
// Cloud-creds migration have run. Drives the PUBLIC route POST /v1/webhooks/whatsapp/cloud/:tenantId
// with a REAL X-Hub-Signature-256 HMAC over the raw body (Day 92: the 360Dialog route was removed).
// ============================================================================

// Set the encryption key BEFORE requiring the app (config reads env at module load), so the
// stored webhook secret encrypts/decrypts. A fixed 32-byte test key (64 hex chars).
process.env.DB_ENCRYPTION_KEY =
  process.env.DB_ENCRYPTION_KEY ||
  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { encrypt } = require('../src/services/encrypt');

const PREFIX = 'zz71test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const CLOUD_VERIFY_TOKEN = 'zz71-cloud-verify-token';
const CLOUD_APP_SECRET = 'zz71-cloud-app-secret-123456';
const KNOWN_PHONE = '+919876543271';
const SKIP = 'comms tables not migrated — run migrate-comms-tables.sql + migrate:rls';

const ids = { tenant: null, customer: null };
let server;
let BASE;
let ready = false;
let cloudReady = false;

const sign = (bodyStr, secret) => crypto.createHmac('sha256', secret).update(bodyStr).digest('hex');

// Day 92: Meta Cloud API is the only webhook route now (the 360Dialog route was removed). POST
// the raw JSON + an X-Hub-Signature-256 header (so the server's req.rawBody === bodyStr). All the
// inbound/status assertions below are route-agnostic (they check DB state after applyWhatsApp...).
async function postWebhook(tenantId, payload, { secret = CLOUD_APP_SECRET, badSig = false } = {}) {
  const body = JSON.stringify(payload);
  const sig = badSig ? 'sha256=deadbeefdeadbeef' : `sha256=${sign(body, secret)}`;
  const res = await fetch(`${BASE}/v1/webhooks/whatsapp/cloud/${tenantId}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'X-Hub-Signature-256': sig },
    body,
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function getCloudVerify(tenantId, { token = CLOUD_VERIFY_TOKEN, challenge = 'challenge-123' } = {}) {
  const qs = new URLSearchParams({
    'hub.mode': 'subscribe',
    'hub.verify_token': token,
    'hub.challenge': challenge,
  });
  const res = await fetch(`${BASE}/v1/webhooks/whatsapp/cloud/${tenantId}?${qs.toString()}`);
  const text = await res.text();
  return { status: res.status, text };
}

async function postCloudWebhook(tenantId, payload, { secret = CLOUD_APP_SECRET, badSig = false } = {}) {
  const body = JSON.stringify(payload);
  const sig = badSig ? 'sha256=deadbeefdeadbeef' : `sha256=${sign(body, secret)}`;
  const res = await fetch(`${BASE}/v1/webhooks/whatsapp/cloud/${tenantId}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'X-Hub-Signature-256': sig },
    body,
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

// req.db / withTenant COMMIT before responding, but poll defensively for the cross-tenant read.
async function eventually(fn, { tries = 40, gapMs = 25 } = {}) {
  for (let i = 0; i < tries; i += 1) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v != null) return v;
    await new Promise((r) => setTimeout(r, gapMs)); // eslint-disable-line no-await-in-loop
  }
  return null;
}

const rowByExternal = (extId) =>
  adminPool
    .query(
      `SELECT customer_id, channel, direction, status, content
         FROM anvatrix.customer_communications WHERE tenant_id = $1 AND external_id = $2`,
      [ids.tenant, extId],
    )
    .then((r) => r.rows[0] || null);

// A 360Dialog / WhatsApp Cloud API inbound text payload.
function inboundText({ from, messageId, text = 'hi there', name = null }) {
  return {
    object: 'whatsapp_business_account',
    entry: [
      {
        changes: [
          {
            field: 'messages',
            value: {
              messaging_product: 'whatsapp',
              ...(name ? { contacts: [{ wa_id: from, profile: { name } }] } : {}),
              messages: [
                { from, id: messageId, type: 'text', text: { body: text }, timestamp: '1700000000' },
              ],
            },
          },
        ],
      },
    ],
  };
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.customer_communications WHERE ${inZz}`, like); } catch { /* pre-migration */ }
  try { await adminPool.query(`DELETE FROM anvatrix.tenant_comms_config WHERE ${inZz}`, like); } catch { /* pre-migration */ }
  try { await adminPool.query(`DELETE FROM anvatrix.customer_sources WHERE ${inZz}`, like); } catch { /* none */ }
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const reg = (await adminPool.query(
    `SELECT to_regclass('anvatrix.customer_communications') AS cc,
            to_regclass('anvatrix.tenant_comms_config')   AS cfg`,
  )).rows[0];
  ready = reg.cc != null && reg.cfg != null;
  if (!ready) return;
  cloudReady = (await adminPool.query(
    `SELECT COUNT(*)::int AS n FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'tenant_comms_config'
         AND column_name = ANY($1::text[])`,
    [['wa_cloud_webhook_verify_token_enc', 'wa_cloud_app_secret_enc']],
  )).rows[0].n === 2;

  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ71 WhatsApp', `${SLUG}@zz71test.invalid`],
  )).rows[0].id;
  ids.customer = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164) VALUES ($1, 'Known Cust', $2) RETURNING id`,
    [ids.tenant, KNOWN_PHONE],
  )).rows[0].id;
  // Day 92: seed Meta Cloud creds (the only provider now). Gated on cloudReady — and the whole
  // suite requires it (below), since every test drives the Cloud webhook route.
  if (cloudReady) {
    await adminPool.query(
      `INSERT INTO anvatrix.tenant_comms_config
         (tenant_id, wa_cloud_webhook_verify_token_enc, wa_cloud_app_secret_enc, wa_active_bsp)
       VALUES ($1, $2, $3, 'cloud_api')
       ON CONFLICT (tenant_id) DO UPDATE SET
         wa_cloud_webhook_verify_token_enc = EXCLUDED.wa_cloud_webhook_verify_token_enc,
         wa_cloud_app_secret_enc           = EXCLUDED.wa_cloud_app_secret_enc,
         wa_active_bsp                     = 'cloud_api'`,
      [ids.tenant, encrypt(CLOUD_VERIFY_TOKEN), encrypt(CLOUD_APP_SECRET)],
    );
  }
  // The Cloud webhook columns are now REQUIRED (Cloud is the only route) → skip the whole suite
  // until migrate-wa-cloud-api-creds.sql has run, exactly as the base tables already gate it.
  ready = ready && cloudReady;

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('§7.6 Day 71 — WhatsApp inbound webhook', () => {
  it('valid signature → inbound text logged + matched to an existing customer by phone', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.known`;
    const res = await postWebhook(ids.tenant, inboundText({ from: '919876543271', messageId: mid }));
    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(res.json.logged, 1);
    const row = await eventually(rowByExternal.bind(null, mid));
    assert.ok(row, 'a communication row was logged');
    assert.equal(row.channel, 'whatsapp');
    assert.equal(row.direction, 'inbound');
    assert.equal(row.status, 'received');
    assert.equal(row.content, 'hi there');
    assert.equal(row.customer_id, ids.customer, 'matched to the existing customer by phone_e164');
  });

  it('valid signature + unknown number → auto-creates a lead (source whatsapp_inbound, comms linked)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.unknown`;
    const res = await postWebhook(ids.tenant, inboundText({ from: '919000000099', messageId: mid, text: 'new lead', name: 'Ravi Sharma' }));
    assert.equal(res.status, 200);
    assert.equal(res.json.logged, 1);
    const row = await eventually(rowByExternal.bind(null, mid));
    assert.ok(row);
    assert.equal(row.content, 'new lead');
    assert.ok(row.customer_id, 'a lead was auto-created + linked to the comms row');
    const lead = (await adminPool.query(
      'SELECT name, lifecycle_stage, consent_source, consent_whatsapp_txn FROM anvatrix.customers WHERE id = $1',
      [row.customer_id],
    )).rows[0];
    assert.equal(lead.name, 'Ravi Sharma'); // from the WA profile name
    assert.equal(lead.lifecycle_stage, 'lead');
    assert.equal(lead.consent_source, 'whatsapp_inbound');
    assert.equal(lead.consent_whatsapp_txn, true); // implied 24h service-window consent
    const src = (await adminPool.query(
      'SELECT source, is_first_touch, is_last_touch FROM anvatrix.customer_sources WHERE tenant_id = $1 AND customer_id = $2',
      [ids.tenant, row.customer_id],
    )).rows[0];
    assert.equal(src.source, 'whatsapp_inbound');
    assert.equal(src.is_first_touch, true);
  });

  it('unknown number with no profile name → lead named "WA +<last4>"', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.noname`;
    await postWebhook(ids.tenant, inboundText({ from: '919000000088', messageId: mid, text: 'hi' }));
    const row = await eventually(rowByExternal.bind(null, mid));
    assert.ok(row && row.customer_id);
    const lead = (await adminPool.query('SELECT name FROM anvatrix.customers WHERE id = $1', [row.customer_id])).rows[0];
    assert.match(lead.name, /^WA \+/);
  });

  it('Day 79 (T2): inbound from a SOFT-DELETED customer\'s phone → a NEW lead is created, the deleted row is NOT revived', async (t) => {
    if (!ready) return t.skip(SKIP);
    const phone = '+919555000079';
    const from = '919555000079';
    // Seed a soft-deleted customer on this phone. The inbound lookup filters `deleted_at IS NULL`,
    // and the auto-create upsert's conflict target is the PARTIAL unique index (also `deleted_at IS
    // NULL`) — so the soft-deleted row is invisible to both: a brand-new ACTIVE lead is created and
    // the old row stays deleted. (Locks the behavior the Day-79 review flagged as "confirm intended".)
    const deletedId = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, deleted_at)
       VALUES ($1, 'Old Deleted', $2, now()) RETURNING id`,
      [ids.tenant, phone],
    )).rows[0].id;

    const mid = `wamid.zz71.${RUN}.softdel`;
    const res = await postWebhook(ids.tenant, inboundText({ from, messageId: mid, text: 'i am back', name: 'Returning Cust' }));
    assert.equal(res.status, 200, JSON.stringify(res.json));

    const row = await eventually(rowByExternal.bind(null, mid));
    assert.ok(row && row.customer_id, 'the inbound was logged + linked to a customer');
    assert.notEqual(row.customer_id, deletedId, 'the soft-deleted customer was NOT revived/matched');

    const newCust = (await adminPool.query(
      'SELECT deleted_at FROM anvatrix.customers WHERE id = $1', [row.customer_id],
    )).rows[0];
    assert.equal(newCust.deleted_at, null, 'the linked lead is a NEW active row, not the soft-deleted one');

    const oldCust = (await adminPool.query(
      'SELECT deleted_at FROM anvatrix.customers WHERE id = $1', [deletedId],
    )).rows[0];
    assert.ok(oldCust.deleted_at != null, 'the original soft-deleted row remains soft-deleted');
  });

  it('invalid signature → 401 invalid_signature', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await postWebhook(
      ids.tenant,
      inboundText({ from: '919876543271', messageId: `wamid.zz71.${RUN}.bad` }),
      { badSig: true },
    );
    assert.equal(res.status, 401);
    assert.equal(res.json.error, 'invalid_signature');
  });

  it('non-UUID tenant id → 400 (before any DB lookup)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await postWebhook('not-a-uuid', inboundText({ from: '919876543271', messageId: 'x' }));
    assert.equal(res.status, 400);
  });

  it('unknown tenant (valid UUID, no config) → 404 not_configured', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await postWebhook('00000000-0000-4000-8000-000000000071', inboundText({ from: '919876543271', messageId: 'x' }));
    assert.equal(res.status, 404);
    assert.equal(res.json.error, 'not_configured');
  });

  it('duplicate provider message id → logged once (dedup on a webhook retry)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.dup`;
    const payload = inboundText({ from: '919876543271', messageId: mid, text: 'dup test' });
    const first = await postWebhook(ids.tenant, payload);
    assert.equal(first.json.logged, 1);
    const second = await postWebhook(ids.tenant, payload);
    assert.equal(second.status, 200);
    assert.equal(second.json.logged, 0, 'the retry was deduped');
    const count = await eventually(async () => {
      const r = await adminPool.query(
        'SELECT count(*)::int AS n FROM anvatrix.customer_communications WHERE tenant_id = $1 AND external_id = $2',
        [ids.tenant, mid],
      );
      return r.rows[0].n > 0 ? r.rows[0].n : null; // poll until ≥1 row, then assert the exact count
    });
    assert.equal(count, 1, 'exactly one row despite two deliveries');
  });

  it('status-only payload for an UNKNOWN wamid → 200 logged 0, status_updates 0', async (t) => {
    if (!ready) return t.skip(SKIP);
    const payload = {
      object: 'whatsapp_business_account',
      entry: [{ changes: [{ field: 'messages', value: { statuses: [{ id: 'wamid.s.unmatched', status: 'delivered' }] } }] }],
    };
    const res = await postWebhook(ids.tenant, payload);
    assert.equal(res.status, 200);
    assert.equal(res.json.logged, 0);
    assert.equal(res.json.status_updates, 0, 'no logged outbound row → nothing to advance');
  });

  it('Meta Cloud GET challenge returns the raw hub.challenge', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!cloudReady) return t.skip('Cloud webhook columns not migrated');
    const res = await getCloudVerify(ids.tenant, { challenge: 'meta-ok-71' });
    assert.equal(res.status, 200);
    assert.equal(res.text, 'meta-ok-71');
  });

  it('Meta Cloud signed POST logs inbound text using the same receive spine', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!cloudReady) return t.skip('Cloud webhook columns not migrated');
    const mid = `wamid.zz71.${RUN}.cloud`;
    const res = await postCloudWebhook(ids.tenant, inboundText({ from: '919876543271', messageId: mid, text: 'meta direct' }));
    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(res.json.logged, 1);
    const row = await eventually(rowByExternal.bind(null, mid));
    assert.ok(row, 'a communication row was logged through the Meta route');
    assert.equal(row.customer_id, ids.customer);
    assert.equal(row.content, 'meta direct');
  });

  it('Meta Cloud bad signature -> 401 invalid_signature', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!cloudReady) return t.skip('Cloud webhook columns not migrated');
    const res = await postCloudWebhook(
      ids.tenant,
      inboundText({ from: '919876543271', messageId: `wamid.zz71.${RUN}.cloudbad` }),
      { badSig: true },
    );
    assert.equal(res.status, 401);
    assert.equal(res.json.error, 'invalid_signature');
  });
});

// ── Day 76 — delivery/read status receipts advance the matching OUTBOUND row ──────────────────
function statusReceipt({ messageId, status, timestamp = '1700000100' }) {
  return {
    object: 'whatsapp_business_account',
    entry: [
      { changes: [{ field: 'messages', value: {
        messaging_product: 'whatsapp',
        statuses: [{ id: messageId, status, timestamp, recipient_id: '919876543271' }],
      } }] },
    ],
  };
}

async function insertOutbound(extId, status = 'sent') {
  await adminPool.query(
    `INSERT INTO anvatrix.customer_communications
       (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
     VALUES ($1, $2, 'whatsapp', 'outbound', $3, 'outbound test', $4, '{}'::jsonb)`,
    [ids.tenant, ids.customer, status, extId],
  );
}

const outStatus = (extId) =>
  adminPool
    .query(
      `SELECT status, metadata FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND external_id = $2 AND direction = 'outbound'`,
      [ids.tenant, extId],
    )
    .then((r) => r.rows[0] || null);

describe('§7.6 Day 76 — delivery/read status receipts (monotonic, direction-guarded)', () => {
  it('advances an outbound row sent → delivered → read, recording metadata.status_at', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.recv1`;
    await insertOutbound(mid, 'sent');

    let res = await postWebhook(ids.tenant, statusReceipt({ messageId: mid, status: 'delivered' }));
    assert.equal(res.status, 200);
    assert.equal(res.json.status_updates, 1);
    let row = await outStatus(mid);
    assert.equal(row.status, 'delivered');
    assert.ok(row.metadata && row.metadata.status_at, 'status_at merged into metadata');

    res = await postWebhook(ids.tenant, statusReceipt({ messageId: mid, status: 'read' }));
    assert.equal(res.json.status_updates, 1);
    assert.equal((await outStatus(mid)).status, 'read');
  });

  it('out-of-order: a delivered receipt AFTER read does NOT regress (stays read)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.recv2`;
    await insertOutbound(mid, 'read');
    const res = await postWebhook(ids.tenant, statusReceipt({ messageId: mid, status: 'delivered' }));
    assert.equal(res.status, 200);
    assert.equal(res.json.status_updates, 0, 'no row advanced');
    assert.equal((await outStatus(mid)).status, 'read');
  });

  it('a late failed receipt does NOT overwrite a confirmed read', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.recv3`;
    await insertOutbound(mid, 'read');
    const res = await postWebhook(ids.tenant, statusReceipt({ messageId: mid, status: 'failed' }));
    assert.equal(res.json.status_updates, 0);
    assert.equal((await outStatus(mid)).status, 'read');
  });

  it('a failed receipt DOES land on a not-yet-delivered (sent) row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.recv4`;
    await insertOutbound(mid, 'sent');
    const res = await postWebhook(ids.tenant, statusReceipt({ messageId: mid, status: 'failed' }));
    assert.equal(res.json.status_updates, 1);
    assert.equal((await outStatus(mid)).status, 'failed');
  });

  it('direction guard: a receipt never touches an INBOUND row sharing the wamid', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.in-guard`;
    await adminPool.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
       VALUES ($1, $2, 'whatsapp', 'inbound', 'received', 'inbound', $3, '{}'::jsonb)`,
      [ids.tenant, ids.customer, mid],
    );
    const res = await postWebhook(ids.tenant, statusReceipt({ messageId: mid, status: 'read' }));
    assert.equal(res.json.status_updates, 0, 'inbound rows are not advanced by receipts');
    const st = await adminPool.query(
      `SELECT status FROM anvatrix.customer_communications WHERE tenant_id = $1 AND external_id = $2 AND direction = 'inbound'`,
      [ids.tenant, mid],
    );
    assert.equal(st.rows[0].status, 'received', 'inbound status unchanged');
  });

  it('mixed batch: an inbound message AND a status receipt in one POST both apply', async (t) => {
    if (!ready) return t.skip(SKIP);
    const outMid = `wamid.zz71.${RUN}.recv5`;
    await insertOutbound(outMid, 'sent');
    const inMid = `wamid.zz71.${RUN}.mix-in`;
    const payload = {
      object: 'whatsapp_business_account',
      entry: [{ changes: [{ field: 'messages', value: {
        messaging_product: 'whatsapp',
        messages: [{ from: '919876543271', id: inMid, type: 'text', text: { body: 'mixed' }, timestamp: '1700000200' }],
        statuses: [{ id: outMid, status: 'delivered', timestamp: '1700000200' }],
      } }] }],
    };
    const res = await postWebhook(ids.tenant, payload);
    assert.equal(res.status, 200);
    assert.equal(res.json.logged, 1, 'the inbound message was logged');
    assert.equal(res.json.status_updates, 1, 'the receipt advanced the outbound row');
    assert.equal((await outStatus(outMid)).status, 'delivered');
  });

  it('T1: a far-future-dated row lands in the DEFAULT partition (no named month needed)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.future`;
    await adminPool.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content, external_id, created_at, metadata)
       VALUES ($1, $2, 'whatsapp', 'outbound', 'sent', 'future', $3, TIMESTAMPTZ '2099-06-01', '{}'::jsonb)`,
      [ids.tenant, ids.customer, mid],
    );
    const { rows } = await adminPool.query(
      `SELECT tableoid::regclass::text AS part FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND external_id = $2`,
      [ids.tenant, mid],
    );
    assert.match(rows[0].part, /customer_communications_default$/, 'the DEFAULT partition catches an un-monthed insert');
  });

  it('a late failed receipt does NOT overwrite a confirmed delivered (pins the failed rank to 2)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mid = `wamid.zz71.${RUN}.recv6`;
    await insertOutbound(mid, 'delivered');
    const res = await postWebhook(ids.tenant, statusReceipt({ messageId: mid, status: 'failed' }));
    assert.equal(res.status, 200);
    assert.equal(res.json.status_updates, 0, 'failed must not advance a delivered row');
    assert.equal((await outStatus(mid)).status, 'delivered');
  });
});
