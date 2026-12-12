'use strict';
// ============================================================================
// WhatsApp Cloud API connect settings route (GET/PUT/DELETE /v1/settings/whatsapp).
// Live Neon, zzwacon- prefix, FK-safe teardown. SELF-SKIPS until the owner runs
// migrate-wa-cloud-api-creds.sql (the wa_cloud_* columns).
// ============================================================================

process.env.DB_ENCRYPTION_KEY =
  process.env.DB_ENCRYPTION_KEY ||
  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
process.env.META_APP_ID = process.env.META_APP_ID || '1020276163723511';
process.env.META_APP_SECRET = process.env.META_APP_SECRET || 'zz-meta-app-secret-embedded-123456';
process.env.WA_EMBEDDED_SIGNUP_CONFIG_ID =
  process.env.WA_EMBEDDED_SIGNUP_CONFIG_ID || '1717802672672363';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const {
  clearPendingEmbeddedSignupVerifier,
  registerPendingEmbeddedSignupVerifier,
} = require('../src/services/whatsapp');

const PREFIX = 'zzwacon-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const WA_BODY = {
  phone_number_id: '1216764868177908',
  waba_id: '1032338329803020',
  access_token: 'EAAtest-permanent-token-xyz',
  webhook_verify_token: '***REDACTED***',
  app_secret: 'zz-cloud-meta-app-secret-123456',
};
const SKIP = 'wa_cloud_* columns not migrated - run: node db/run-sql.js migrate-wa-cloud-api-creds.sql';

const ids = { tenant: null, admin: null, user: null };
const tok = {};
let server;
let BASE;
let ready = false;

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
    try {
      json = JSON.parse(text);
    } catch {
      json = text;
    }
  }
  return { status: res.status, json };
}

async function sweep() {
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  const like = [`${PREFIX}%`];
  try {
    await adminPool.query(`DELETE FROM anvatrix.tenant_comms_config WHERE ${inZz}`, like);
  } catch {
    // pre-migration
  }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const tbl = (await adminPool.query("SELECT to_regclass('anvatrix.tenant_comms_config') AS t")).rows[0].t != null;
  const col = tbl && (await adminPool.query(
    `SELECT EXISTS(SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'tenant_comms_config'
         AND column_name = 'wa_cloud_access_token_enc') AS ok`,
  )).rows[0].ok === true;
  const webhookCols = tbl && (await adminPool.query(
    `SELECT COUNT(*)::int AS n FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'tenant_comms_config'
         AND column_name = ANY($1::text[])`,
    [['wa_cloud_webhook_verify_token_enc', 'wa_cloud_app_secret_enc']],
  )).rows[0].n === 2;
  ready = tbl && col && webhookCols;
  if (!ready) return;

  await sweep();
  ids.tenant = (await adminPool.query(
    'INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id',
    [SLUG, 'ZZ WA Connect', `${SLUG}@zzwacon.invalid`],
  )).rows[0].id;
  const mkUser = async (role) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1, $2, $3, $4, $5, 'x', TRUE) RETURNING id`,
    [
      ids.tenant,
      role,
      `zzwacon ${role}`,
      `9550${Math.floor(Math.random() * 1e6)}`,
      `${SLUG}-${role}@zzwacon.invalid`,
    ],
  )).rows[0].id;
  ids.admin = await mkUser('admin');
  ids.user = await mkUser('user');
  const mint = (id, role) =>
    signAccessToken({
      id,
      tenant_id: ids.tenant,
      branch_id: null,
      role,
      name: role,
      email: `${role}@x`,
      token_version: 1,
    });
  tok.admin = mint(ids.admin, 'admin');
  tok.user = mint(ids.user, 'user');

  await new Promise((resolve) => {
    server = app.listen(0, resolve);
  });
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

describe('WhatsApp connect settings route', () => {
  it('requires auth (401 without a token)', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/settings/whatsapp')).status, 401);
  });

  it('is admin-only (a plain user -> 403)', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/settings/whatsapp', { token: tok.user })).status, 403);
  });

  it('GET returns a not-connected zero-state for a fresh tenant', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/settings/whatsapp', { token: tok.admin });
    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(res.json.whatsapp.connected, false);
    assert.equal(res.json.whatsapp.access_token_set, false);
    assert.equal(res.json.whatsapp.embedded_signup_configured, true);
    assert.equal(res.json.whatsapp.embedded_signup_app_id, process.env.META_APP_ID);
    assert.equal(res.json.whatsapp.embedded_signup_config_id, process.env.WA_EMBEDDED_SIGNUP_CONFIG_ID);
  });

  it('PUT connects (encrypted), echoes the IDs, and NEVER returns the token', async (t) => {
    if (!ready) return t.skip(SKIP);
    const body = WA_BODY;
    const res = await api('PUT', '/v1/settings/whatsapp', { token: tok.admin, body });
    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(res.json.whatsapp.connected, true);
    assert.equal(res.json.whatsapp.phone_number_id, body.phone_number_id);
    assert.equal(res.json.whatsapp.waba_id, body.waba_id);
    assert.equal(res.json.whatsapp.access_token_set, true);
    assert.equal(res.json.whatsapp.webhook_configured, true);
    assert.equal(res.json.whatsapp.webhook_verify_token_set, true);
    assert.equal(res.json.whatsapp.app_secret_set, true);
    assert.match(res.json.whatsapp.webhook_url, /\/v1\/webhooks\/whatsapp\/cloud\//);
    assert.ok(!JSON.stringify(res.json).includes(body.access_token), 'token must never be returned');
    assert.ok(!JSON.stringify(res.json).includes(body.webhook_verify_token), 'verify token must never be returned');
    assert.ok(!JSON.stringify(res.json).includes(body.app_secret), 'app secret must never be returned');
    const enc = (await adminPool.query(
      'SELECT wa_cloud_access_token_enc AS e, wa_active_bsp AS bsp FROM anvatrix.tenant_comms_config WHERE tenant_id = $1',
      [ids.tenant],
    )).rows[0];
    assert.equal(enc.bsp, 'cloud_api');
    assert.ok(enc.e && !enc.e.includes(body.access_token), 'token is encrypted at rest, not plaintext');
  });

  it('PUT rejects a too-short token -> 400 invalid_body', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('PUT', '/v1/settings/whatsapp', {
      token: tok.admin,
      body: {
        phone_number_id: '12345',
        waba_id: '67890',
        access_token: 'short',
        webhook_verify_token: 'verify-token',
        app_secret: 'meta-app-secret-123',
      },
    });
    assert.equal(res.status, 400);
    assert.equal(res.json.error, 'invalid_body');
  });

  it('Embedded Signup complete exchanges, subscribes, registers, and stores without leaking secrets', async (t) => {
    if (!ready) return t.skip(SKIP);
    const oldFetch = global.fetch;
    const calls = [];
    global.fetch = async (url, opts = {}) => {
      const href = String(url);
      if (href.startsWith(BASE)) return oldFetch(url, opts);
      calls.push({ url: href, opts });
      if (href.includes('/oauth/access_token')) {
        return new Response(JSON.stringify({
          access_token: 'EAAembedded-business-token-xyz-1234567890',
          token_type: 'bearer',
        }), { status: 200, headers: { 'content-type': 'application/json' } });
      }
      if (href.includes(`/${WA_BODY.waba_id}/subscribed_apps`)) {
        return new Response(JSON.stringify({ success: true }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (href.includes(`/${WA_BODY.phone_number_id}/register`)) {
        return new Response(JSON.stringify({ success: true }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      }
      return new Response(JSON.stringify({ error: { message: 'unexpected url' } }), {
        status: 500,
        headers: { 'content-type': 'application/json' },
      });
    };
    try {
      const res = await api('POST', '/v1/settings/whatsapp/embedded-signup/complete', {
        token: tok.admin,
        body: {
          code: 'AQembedded-code-from-meta-that-is-long-enough',
          phone_number_id: WA_BODY.phone_number_id,
          waba_id: WA_BODY.waba_id,
          business_id: '123456789012345',
          redirect_uri: 'https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html',
        },
      });
      assert.equal(res.status, 200, JSON.stringify(res.json));
      assert.equal(res.json.whatsapp.connected, true);
      assert.equal(res.json.whatsapp.phone_number_id, WA_BODY.phone_number_id);
      assert.equal(res.json.whatsapp.waba_id, WA_BODY.waba_id);
      assert.equal(res.json.whatsapp.access_token_set, true);
      assert.equal(res.json.whatsapp.webhook_configured, true);
      assert.equal(res.json.embedded_signup.subscribed, true);
      assert.equal(res.json.embedded_signup.webhook_overridden, true);
      assert.equal(res.json.embedded_signup.registered, true);
      const bodyText = JSON.stringify(res.json);
      assert.ok(!bodyText.includes('EAAembedded-business-token'), 'business token must never be returned');
      assert.ok(!bodyText.includes(process.env.META_APP_SECRET), 'Meta app secret must never be returned');

      const exchange = calls.find((c) => c.url.includes('/oauth/access_token'));
      assert.ok(exchange, 'code exchange call was made');
      assert.ok(
        exchange.url.includes(encodeURIComponent('https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html')),
        'manual OAuth redirect URI is included in the code exchange',
      );

      const override = calls.find((c) => c.opts && c.opts.body && String(c.opts.body).includes('override_callback_uri'));
      assert.ok(override, 'webhook override call was made');
      const overrideBody = JSON.parse(override.opts.body);
      assert.match(overrideBody.override_callback_uri, /\/v1\/webhooks\/whatsapp\/cloud\//);
      assert.ok(overrideBody.verify_token && overrideBody.verify_token.length >= 24);

      const register = calls.find((c) => c.url.includes(`/${WA_BODY.phone_number_id}/register`));
      assert.ok(register, 'phone registration call was made');
      const registerBody = JSON.parse(register.opts.body);
      assert.equal(registerBody.messaging_product, 'whatsapp');
      assert.match(registerBody.pin, /^\d{6}$/);
    } finally {
      global.fetch = oldFetch;
    }
  });

  it('DELETE disconnects (clears creds, connected -> false)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('DELETE', '/v1/settings/whatsapp', { token: tok.admin });
    assert.equal(res.status, 200, JSON.stringify(res.json));
    assert.equal(res.json.whatsapp.connected, false);
    assert.equal(res.json.whatsapp.access_token_set, false);
    assert.equal(res.json.whatsapp.webhook_configured, false);
  });

  it('verifies the Embedded Signup callback before readiness is persisted', async (t) => {
    if (!ready) return t.skip(SKIP);
    const verifyToken = 'pending-embedded-signup-verifier';
    registerPendingEmbeddedSignupVerifier(ids.tenant, verifyToken);
    const query = new URLSearchParams({
      'hub.mode': 'subscribe',
      'hub.verify_token': verifyToken,
      'hub.challenge': 'embedded-signup-challenge',
    });
    try {
      const res = await api(
        'GET',
        `/v1/webhooks/whatsapp/cloud/${ids.tenant}?${query}`,
      );
      assert.equal(res.status, 200, JSON.stringify(res.json));
      assert.equal(res.json, 'embedded-signup-challenge');
    } finally {
      clearPendingEmbeddedSignupVerifier(ids.tenant, verifyToken);
    }
  });

  it('reports the failed Meta stage without writing readiness credentials', async (t) => {
    if (!ready) return t.skip(SKIP);
    const oldFetch = global.fetch;
    global.fetch = async (url, opts = {}) => {
      const href = String(url);
      if (href.startsWith(BASE)) return oldFetch(url, opts);
      if (href.includes('/oauth/access_token')) {
        return new Response(JSON.stringify({
          access_token: 'EAAembedded-business-token-failure-test',
          token_type: 'bearer',
        }), { status: 200, headers: { 'content-type': 'application/json' } });
      }
      if (href.includes(`/${WA_BODY.waba_id}/subscribed_apps`)) {
        return new Response(JSON.stringify({
          error: { message: 'test upstream rejection', code: 200 },
        }), { status: 400, headers: { 'content-type': 'application/json' } });
      }
      return new Response(JSON.stringify({ error: { message: 'unexpected url' } }), {
        status: 500,
        headers: { 'content-type': 'application/json' },
      });
    };

    try {
      const res = await api('POST', '/v1/settings/whatsapp/embedded-signup/complete', {
        token: tok.admin,
        body: {
          code: 'AQembedded-code-for-stage-failure-test',
          phone_number_id: WA_BODY.phone_number_id,
          waba_id: WA_BODY.waba_id,
          redirect_uri: 'https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html',
        },
      });
      assert.equal(res.status, 502, JSON.stringify(res.json));
      assert.equal(res.json.error, 'embedded_signup_setup_failed');
      assert.equal(res.json.stage, 'waba_subscription');
      assert.match(res.json.detail, /subscribe this business account/i);
      assert.ok(res.json.error_id, 'safe correlation id is returned');

      const row = (await adminPool.query(
        `SELECT wa_cloud_access_token_enc AS token,
                wa_cloud_webhook_verify_token_enc AS verify,
                wa_cloud_app_secret_enc AS secret
           FROM anvatrix.tenant_comms_config WHERE tenant_id = $1`,
        [ids.tenant],
      )).rows[0];
      assert.ok(
        !row || (row.token == null && row.verify == null && row.secret == null),
        'no readiness credential is written on an upstream failure',
      );

      const current = await api('GET', '/v1/settings/whatsapp', { token: tok.admin });
      assert.equal(current.status, 200);
      assert.equal(current.json.whatsapp.connected, false);
      assert.equal(current.json.whatsapp.webhook_configured, false);
    } finally {
      global.fetch = oldFetch;
    }
  });
  // ── Owner ask 22-Aug-2026: connect a client's EXISTING Cloud API number ─────────────────
  function jsonResponse(body, status = 200) {
    return new Response(JSON.stringify(body), {
      status,
      headers: { 'content-type': 'application/json' },
    });
  }

  const CLIENT_APP = { id: '777000111222', name: 'ZZ Client Meta App' };
  const PHONE_NODE = {
    id: WA_BODY.phone_number_id,
    display_phone_number: '+91 98765 43210',
    verified_name: 'ZZ Cloud Shop',
    quality_rating: 'GREEN',
    status: 'CONNECTED',
    code_verification_status: 'VERIFIED',
    name_status: 'APPROVED',
    platform_type: 'CLOUD_API',
  };

  // Meta reads for a healthy own-Cloud-API number; `callback` = the CRM tenant webhook URL.
  function healthyMetaFetch(oldFetch, callback, { calls = [] } = {}) {
    return async (url, opts = {}) => {
      const href = String(url);
      if (href.startsWith(BASE)) return oldFetch(url, opts);
      calls.push({ url: href, opts });
      if (href.includes(`/${WA_BODY.phone_number_id}?`)) return jsonResponse(PHONE_NODE);
      if (href.includes('/app?')) return jsonResponse(CLIENT_APP);
      if (href.includes(`/${WA_BODY.waba_id}/subscribed_apps`)) {
        if ((opts.method || 'GET').toUpperCase() === 'POST') return jsonResponse({ success: true });
        return jsonResponse({
          data: [{
            whatsapp_business_api_data: { id: CLIENT_APP.id, name: CLIENT_APP.name },
            override_callback_uri: callback,
          }],
        });
      }
      if (href.includes(`/${WA_BODY.waba_id}/phone_numbers`)) {
        return jsonResponse({ data: [{ id: WA_BODY.phone_number_id }] });
      }
      return jsonResponse({ error: { message: 'unexpected url' } }, 500);
    };
  }

  async function tenantWebhookUrl() {
    const res = await api('GET', '/v1/settings/whatsapp', { token: tok.admin });
    return res.json.whatsapp.webhook_url;
  }

  it('POST /verify dry-runs an own-Cloud-API number and persists nothing', async (t) => {
    if (!ready) return t.skip(SKIP);
    await api('DELETE', '/v1/settings/whatsapp', { token: tok.admin });
    const callback = await tenantWebhookUrl();
    const oldFetch = global.fetch;
    global.fetch = healthyMetaFetch(oldFetch, callback);
    try {
      const res = await api('POST', '/v1/settings/whatsapp/verify', {
        token: tok.admin,
        body: {
          phone_number_id: WA_BODY.phone_number_id,
          waba_id: WA_BODY.waba_id,
          access_token: WA_BODY.access_token,
        },
      });
      assert.equal(res.status, 200, JSON.stringify(res.json));
      assert.equal(res.json.verified, true);
      assert.equal(res.json.phone.display_phone_number, '+91 98765 43210');
      assert.equal(res.json.phone.verified_name, 'ZZ Cloud Shop');
      assert.equal(res.json.phone.status, 'CONNECTED');
      assert.deepEqual(res.json.app, CLIENT_APP);
      assert.equal(res.json.waba_phone_match, true);
      assert.equal(res.json.webhook.app_subscribed, true);
      assert.equal(res.json.webhook.points_to_crm, true);
      assert.ok(!JSON.stringify(res.json).includes(WA_BODY.access_token), 'token must never be returned');
      const after = await api('GET', '/v1/settings/whatsapp', { token: tok.admin });
      assert.equal(after.json.whatsapp.connected, false, 'verify must not persist anything');
    } finally {
      global.fetch = oldFetch;
    }
  });

  it('POST /verify reports a Meta rejection with the token redacted', async (t) => {
    if (!ready) return t.skip(SKIP);
    const oldFetch = global.fetch;
    global.fetch = async (url, opts = {}) => {
      const href = String(url);
      if (href.startsWith(BASE)) return oldFetch(url, opts);
      return jsonResponse({
        error: { message: `Malformed access token ${WA_BODY.access_token}`, code: 190, type: 'OAuthException' },
      }, 400);
    };
    try {
      const res = await api('POST', '/v1/settings/whatsapp/verify', {
        token: tok.admin,
        body: {
          phone_number_id: WA_BODY.phone_number_id,
          waba_id: WA_BODY.waba_id,
          access_token: WA_BODY.access_token,
        },
      });
      assert.equal(res.status, 400, JSON.stringify(res.json));
      assert.equal(res.json.error, 'cloud_api_verify_failed');
      assert.equal(res.json.meta_code, 190);
      assert.match(res.json.detail, /\[redacted\]/);
      assert.ok(!JSON.stringify(res.json).includes(WA_BODY.access_token), 'token must never be echoed');
    } finally {
      global.fetch = oldFetch;
    }
  });

  it('PUT own-Cloud-API auto-subscribes the client app and records the webhook state', async (t) => {
    if (!ready) return t.skip(SKIP);
    const callback = await tenantWebhookUrl();
    const calls = [];
    const oldFetch = global.fetch;
    global.fetch = healthyMetaFetch(oldFetch, callback, { calls });
    try {
      const res = await api('PUT', '/v1/settings/whatsapp', { token: tok.admin, body: WA_BODY });
      assert.equal(res.status, 200, JSON.stringify(res.json));
      assert.equal(res.json.whatsapp.connected, true);
      assert.equal(res.json.whatsapp.connect_mode, 'own_cloud_api');
      assert.equal(res.json.whatsapp.registration_state, 'registered');
      assert.equal(res.json.whatsapp.webhook_state, 'overridden');
      assert.deepEqual(
        { attempted: true, subscribed: true, overridden: true, error: null },
        res.json.webhook_setup,
      );
      const override = calls.find((c) => c.opts && c.opts.body && String(c.opts.body).includes('override_callback_uri'));
      assert.ok(override, 'webhook override was requested with the client token');
      const overrideBody = JSON.parse(override.opts.body);
      assert.equal(overrideBody.override_callback_uri, callback);
      assert.equal(overrideBody.verify_token, WA_BODY.webhook_verify_token);
      assert.equal(override.opts.headers.Authorization, `Bearer ${WA_BODY.access_token}`);
      assert.ok(!JSON.stringify(res.json).includes(WA_BODY.access_token), 'token must never be returned');
      assert.ok(!JSON.stringify(res.json).includes(WA_BODY.webhook_verify_token), 'verify token must never be returned');
    } finally {
      global.fetch = oldFetch;
    }
  });

  it('PUT with auto_webhook:false never calls Meta and leaves the webhook manual', async (t) => {
    if (!ready) return t.skip(SKIP);
    const oldFetch = global.fetch;
    let metaCalls = 0;
    global.fetch = async (url, opts = {}) => {
      const href = String(url);
      if (href.startsWith(BASE)) return oldFetch(url, opts);
      metaCalls += 1;
      return jsonResponse({ success: true });
    };
    try {
      const res = await api('PUT', '/v1/settings/whatsapp', {
        token: tok.admin,
        body: { ...WA_BODY, auto_webhook: false },
      });
      assert.equal(res.status, 200, JSON.stringify(res.json));
      assert.equal(metaCalls, 0);
      assert.equal(res.json.webhook_setup.attempted, false);
      assert.equal(res.json.whatsapp.webhook_state, null);
      assert.equal(res.json.whatsapp.connect_mode, 'own_cloud_api');
    } finally {
      global.fetch = oldFetch;
    }
  });

  it('Embedded Signup keeps the connection when Meta rejects a fresh PIN, then /register finishes it', async (t) => {
    if (!ready) return t.skip(SKIP);
    await api('DELETE', '/v1/settings/whatsapp', { token: tok.admin });
    const oldFetch = global.fetch;
    const registerBodies = [];
    global.fetch = async (url, opts = {}) => {
      const href = String(url);
      if (href.startsWith(BASE)) return oldFetch(url, opts);
      if (href.includes('/oauth/access_token')) {
        return jsonResponse({ access_token: 'EAAembedded-existing-number-token-1234567890', token_type: 'bearer' });
      }
      if (href.includes(`/${WA_BODY.waba_id}/subscribed_apps`)) return jsonResponse({ success: true });
      // The number already lives on Cloud API with its own PIN: not yet CONNECTED for us,
      // and a random PIN is rejected until the real one is supplied.
      if (href.includes(`/${WA_BODY.phone_number_id}?`)) return jsonResponse({ ...PHONE_NODE, status: 'PENDING' });
      if (href.includes(`/${WA_BODY.phone_number_id}/register`)) {
        const body = JSON.parse(opts.body);
        registerBodies.push(body);
        if (body.pin === '246810') return jsonResponse({ success: true });
        return jsonResponse({ error: { message: 'Two step verification PIN mismatch', code: 100 } }, 400);
      }
      return jsonResponse({ error: { message: 'unexpected url' } }, 500);
    };
    try {
      const complete = await api('POST', '/v1/settings/whatsapp/embedded-signup/complete', {
        token: tok.admin,
        body: {
          code: 'AQembedded-code-existing-number-long-enough',
          phone_number_id: WA_BODY.phone_number_id,
          waba_id: WA_BODY.waba_id,
          redirect_uri: 'https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html',
        },
      });
      assert.equal(complete.status, 200, JSON.stringify(complete.json));
      assert.equal(complete.json.whatsapp.connected, true, 'connection is kept despite the PIN rejection');
      assert.equal(complete.json.embedded_signup.registered, false);
      assert.equal(complete.json.embedded_signup.pin_required, true);
      assert.match(complete.json.embedded_signup.registration_error, /PIN mismatch/);
      assert.equal(complete.json.whatsapp.pin_required, true);
      assert.equal(complete.json.whatsapp.registration_state, 'pin_required');
      assert.equal(complete.json.whatsapp.connect_mode, 'embedded_signup');
      assert.ok(!JSON.stringify(complete.json).includes('EAAembedded-existing-number-token'));

      const wrong = await api('POST', '/v1/settings/whatsapp/register', { token: tok.admin, body: { pin: '111111' } });
      assert.equal(wrong.status, 400, JSON.stringify(wrong.json));
      assert.equal(wrong.json.error, 'phone_registration_failed');

      const right = await api('POST', '/v1/settings/whatsapp/register', { token: tok.admin, body: { pin: '246810' } });
      assert.equal(right.status, 200, JSON.stringify(right.json));
      assert.equal(right.json.registered, true);
      assert.equal(right.json.whatsapp.pin_required, false);
      assert.equal(right.json.whatsapp.registration_state, 'registered');
      assert.deepEqual(registerBodies.map((b) => b.pin).slice(-2), ['111111', '246810']);
    } finally {
      global.fetch = oldFetch;
    }
  });

  it('GET /health reads live number facts for the connected tenant', async (t) => {
    if (!ready) return t.skip(SKIP);
    const callback = await tenantWebhookUrl();
    const oldFetch = global.fetch;
    global.fetch = healthyMetaFetch(oldFetch, callback);
    try {
      const res = await api('GET', '/v1/settings/whatsapp/health', { token: tok.admin });
      assert.equal(res.status, 200, JSON.stringify(res.json));
      assert.equal(res.json.ok, true);
      assert.equal(res.json.phone.status, 'CONNECTED');
      assert.equal(res.json.phone.quality_rating, 'GREEN');
      assert.equal(res.json.webhook.points_to_crm, true);
      assert.ok(res.json.checked_at);
    } finally {
      global.fetch = oldFetch;
    }
  });

  it('GET /health reports an unreachable Meta without throwing', async (t) => {
    if (!ready) return t.skip(SKIP);
    const oldFetch = global.fetch;
    global.fetch = async (url, opts = {}) => {
      const href = String(url);
      if (href.startsWith(BASE)) return oldFetch(url, opts);
      return jsonResponse({ error: { message: 'Error validating access token', code: 190 } }, 401);
    };
    try {
      const res = await api('GET', '/v1/settings/whatsapp/health', { token: tok.admin });
      assert.equal(res.status, 200, JSON.stringify(res.json));
      assert.equal(res.json.ok, false);
      assert.equal(res.json.error, 'cloud_api_unreachable');
      assert.equal(res.json.meta_code, 190);
    } finally {
      global.fetch = oldFetch;
    }
  });

});
