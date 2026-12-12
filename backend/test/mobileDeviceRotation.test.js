// ============================================================================
// Mobile device-credential ANCHOR-KEEP rotation — /enroll → /renew → /health.
// ============================================================================
// The reliability property under test: a /renew response lost in flight (server
// rotated, device never stored the new secret) must NEVER strand the install.
// Semantics: previous_credential_hash is an ANCHOR — the last secret the device
// provably held. It is accepted beyond its grace window for as long as the
// current secret has never been seen on an authenticated call
// (credential_first_used_at IS NULL). Presenting the CURRENT secret advances
// the anchor; presenting the PREVIOUS one mints again but keeps the anchor.
//
// Runs against the LIVE Neon DB, safe by construction: only touches rows under
// the `zzmdr-` prefix (disjoint from every other suite), FK-safe teardown,
// every assertion tenant-scoped. SELF-SKIPS until mobile_device_credentials
// (including credential_first_used_at) is migrated — run `npm run migrate:all`.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzmdr-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const INSTALL = `zzmdr-install-${RUN}`;

const ids = { tenant: null, agent: null };
let server;
let BASE;
let ready = false;
let tok;

async function api(method, path, { token, body } = {}) {
  const headers = {};
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) {
    try { json = JSON.parse(text); } catch { json = text; }
  }
  return { status: res.status, json };
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.mobile_pipeline_health WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.mobile_device_credentials WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const table = (await adminPool.query(
    "SELECT to_regclass('anvatrix.mobile_device_credentials') AS t"
  )).rows[0].t != null;
  const column = table && (await adminPool.query(
    `SELECT 1 FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='mobile_device_credentials'
        AND column_name='credential_first_used_at'`
  )).rows.length === 1;
  ready = table && column;
  if (!ready) return;
  await sweep();

  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1, 'ZZMDR Rotation', $2) RETURNING id`,
    [SLUG, `${SLUG}@zzmdr.invalid`]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZMDR Agent', '9930000001', $2, $3, TRUE) RETURNING id`,
    [ids.tenant, `agent@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  tok = signAccessToken({
    id: ids.agent,
    tenant_id: ids.tenant,
    branch_id: null,
    role: 'user',
    name: 'ZZMDR Agent',
    email: `agent@${SLUG}.invalid`,
    token_version: 1,
  });

  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

async function credentialRow() {
  return (await adminPool.query(
    `SELECT credential_first_used_at, previous_valid_until
       FROM anvatrix.mobile_device_credentials
      WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3`,
    [ids.tenant, ids.agent, INSTALL]
  )).rows[0] || null;
}

async function renew(credential) {
  return api('POST', '/v1/mobile/devices/renew', {
    body: { device_credential: credential, requested_purposes: ['call_sync'] },
  });
}

// Credentials the "device" observed at each step. The scenario comments track
// which secret the server considers current vs anchored.
const seen = {};

describe('anchor-keep device-credential rotation', () => {
  const SKIP = 'mobile_device_credentials (with credential_first_used_at) not migrated - run: npm run migrate:all';

  it('enrolls an install and rotates on a confirmed /renew', async (t) => {
    if (!ready) return t.skip(SKIP);
    const enrolled = await api('POST', '/v1/mobile/devices/enroll', {
      token: tok,
      body: {
        device_install_id: INSTALL,
        capabilities: ['call_metadata', 'recording_upload'],
      },
    });
    assert.equal(enrolled.status, 201);
    seen.d0 = enrolled.json.device_credential;
    assert.equal(typeof seen.d0, 'string');
    assert.equal(typeof enrolled.json.purpose_tokens.call_sync, 'string');

    // Device presents its CURRENT secret → normal rotation, anchor := D0.
    const renewed = await renew(seen.d0);
    assert.equal(renewed.status, 200);
    seen.d1 = renewed.json.device_credential;
    assert.notEqual(seen.d1, seen.d0);
    assert.equal(typeof renewed.json.purpose_tokens.call_sync, 'string');
    const row = await credentialRow();
    assert.equal(row.credential_first_used_at, null, 'fresh mint starts unconfirmed');
  });

  it('never strands the install on lost /renew responses — even beyond the grace window', async (t) => {
    if (!ready) return t.skip(SKIP);
    // The D1 response was "lost": the device still holds D0. D1 is unconfirmed,
    // so the anchor (D0) must authenticate — mint again, anchor unchanged.
    const lostOnce = await renew(seen.d0);
    assert.equal(lostOnce.status, 200);
    seen.d2 = lostOnce.json.device_credential;
    assert.notEqual(seen.d2, seen.d0);

    // Push the grace window into the past: while the current secret stays
    // unconfirmed the anchor must STILL authenticate (time-unbounded).
    await adminPool.query(
      `UPDATE anvatrix.mobile_device_credentials
          SET previous_valid_until = now() - interval '1 minute'
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3`,
      [ids.tenant, ids.agent, INSTALL]
    );
    const lostTwice = await renew(seen.d0);
    assert.equal(lostTwice.status, 200, 'anchor accepted beyond grace while current is unconfirmed');
    seen.d3 = lostTwice.json.device_credential;

    // Delivery finally succeeds: device presents D3 (current) → anchor := D3.
    const confirmed = await renew(seen.d3);
    assert.equal(confirmed.status, 200);
    seen.d4 = confirmed.json.device_credential;

    // The original anchor D0 is now two generations stale → rejected.
    const stale = await renew(seen.d0);
    assert.equal(stale.status, 401);
  });

  it('first authenticated use confirms the secret and re-bounds the anchor by grace', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Server state: current = D4 (unconfirmed), anchor = D3. A health post with
    // D4 stamps credential_first_used_at.
    const health = await api('POST', '/v1/mobile/devices/health', {
      body: {
        device_credential: seen.d4,
        health: [{ pipeline: 'call_metadata', status_code: 'healthy' }],
      },
    });
    assert.equal(health.status, 200);
    const row = await credentialRow();
    assert.notEqual(row.credential_first_used_at, null, 'first use stamped');

    // Confirmed current + expired window → the anchor no longer authenticates.
    await adminPool.query(
      `UPDATE anvatrix.mobile_device_credentials
          SET previous_valid_until = now() - interval '1 minute'
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3`,
      [ids.tenant, ids.agent, INSTALL]
    );
    const anchored = await renew(seen.d3);
    assert.equal(anchored.status, 401, 'confirmed rotation bounds the anchor by the grace window');

    // The confirmed current secret keeps working.
    const current = await renew(seen.d4);
    assert.equal(current.status, 200);
    seen.d5 = current.json.device_credential;
  });

  it('re-enrollment blocks anchor renewals until the enrolled secret is confirmed', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Fresh foreground enrollment: the pre-enroll secret (d5) becomes the anchor but must
    // NOT be redeemable via anchor renewal — a stale background renewal (or a thief holding
    // an old secret) can never orphan a fresh login's credential.
    const reEnrolled = await api('POST', '/v1/mobile/devices/enroll', {
      token: tok,
      body: {
        device_install_id: INSTALL,
        capabilities: ['call_metadata', 'recording_upload'],
      },
    });
    assert.equal(reEnrolled.status, 201);
    const enrolledCredential = reEnrolled.json.device_credential;

    const staleAnchor = await renew(seen.d5);
    assert.equal(staleAnchor.status, 401, 'anchor renewals are blocked right after enroll');

    // The enrolled secret itself renews fine (current-match), which resets the streak…
    const confirmed = await renew(enrolledCredential);
    assert.equal(confirmed.status, 200);
    // …after which a lost-response retry with the now-anchored enrolled secret works again.
    const lostAfterConfirm = await renew(enrolledCredential);
    assert.equal(lostAfterConfirm.status, 200, 'anchor path re-opens after confirmation');
  });
});
