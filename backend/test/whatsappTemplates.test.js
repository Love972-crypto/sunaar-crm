'use strict';
// ============================================================================
// §7.6 / Phase 2 Day 73 — WhatsApp template management. Live Neon, zz73test- prefix, FK-safe
// teardown. SELF-SKIPS until migrate-whatsapp-templates.sql + migrate:rls have run. Exercises the
// admin API (submit/list) + the template-STATUS webhook. global fetch is mocked ONLY for the
// 360Dialog template-submit call — the test's own HTTP calls to the app pass through to real fetch.
// ============================================================================

process.env.DB_ENCRYPTION_KEY =
  process.env.DB_ENCRYPTION_KEY ||
  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

const { describe, it, before, after, beforeEach, mock } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { encrypt } = require('../src/services/encrypt');
const { invalidateTenantCommsConfig } = require('../src/services/whatsapp');
const {
  buildComponents,
  normalizeTemplateCategory,
  normalizeTemplatePhoneNumber,
  normalizeTemplateQuality,
  normalizeTemplateStatus,
} = require('../src/services/whatsappTemplates');
const {
  templateVariables, detectParameterFormat, buildSendComponents, templateSendRequirements,
} = require('../src/services/whatsappTemplates');
const r2 = require('../src/services/r2');

const PREFIX = 'zz73test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const WA_SECRET = 'zz73-wa-webhook-secret';
const SKIP = 'whatsapp_templates not migrated — run migrate-whatsapp-templates.sql + migrate:rls';
const COMP_SKIP = 'template components not migrated — run migrate-whatsapp-template-components.sql';

const ids = { tenant: null, admin: null, manager: null, user: null };
const tok = {};
let server;
let BASE;
let ready = false;
let compReady = false; // the Day-74 component columns (header/footer/buttons)
let cloudReady = false;
let paramReady = false; // migrate-whatsapp-template-parameter-format.sql (NAMED + LOCATION)
const PARAM_SKIP = 'parameter_format not migrated — run migrate-whatsapp-template-parameter-format.sql';

// 360Dialog submit mock control. The test's own app calls pass through to the REAL fetch.
const realFetch = global.fetch.bind(global);
let submit360Fail = false;
// Owner ask 22-Aug-2026: the media-sample upload (Resumable Upload API) + payload capture.
let lastMetaTemplateBody = null;
let uploadSessionFail = false;
const uploadCalls = [];
const MEDIA_URL = 'https://media.zz73.test/tenant/zz/template_media/workspace/sample.jpg';
function installFetchMock() {
  mock.method(global, 'fetch', async (url, opts) => {
    const u = String(url);
    if (u === MEDIA_URL) {
      return new Response(Buffer.from('fake-jpeg-bytes-0123456789'), { status: 200, headers: { 'content-type': 'image/jpeg' } });
    }
    if (u.includes('graph.facebook.com') && u.endsWith('/app?fields=id')) {
      return new Response(JSON.stringify({ id: '1020276163723511' }), { status: 200 });
    }
    if (u.includes('graph.facebook.com') && u.includes('/1020276163723511/uploads?')) {
      uploadCalls.push({ kind: 'session', url: u, headers: opts && opts.headers });
      return uploadSessionFail
        ? new Response(JSON.stringify({ error: { message: 'Invalid file type', code: 100 } }), { status: 400 })
        : new Response(JSON.stringify({ id: 'upload:ZZ73SESSION' }), { status: 200 });
    }
    if (u.includes('graph.facebook.com') && u.includes('/upload:ZZ73SESSION')) {
      uploadCalls.push({ kind: 'bytes', url: u, headers: opts && opts.headers, size: opts && opts.body ? opts.body.length : 0 });
      return new Response(JSON.stringify({ h: '4:ZZ73HANDLE' }), { status: 200 });
    }
    if (u.includes('waba-v2.360dialog.io')) {
      return submit360Fail
        ? new Response(JSON.stringify({ error: { message: 'invalid template' } }), { status: 400 })
        : new Response(JSON.stringify({ id: '111222333444', status: 'submitted' }), { status: 200 });
    }
    if (String(url).includes('graph.facebook.com') && String(url).includes('/message_templates')) {
      if (opts && String(opts.method || 'GET').toUpperCase() === 'GET') {
        return new Response(JSON.stringify({
          data: [{
            id: 'cloud_tpl_sync',
            name: 'cloud_sync_me',
            language: 'en_US',
            status: 'APPROVED',
            category: 'MARKETING',
            quality_score: { score: 'GREEN' },
          }],
        }), { status: 200 });
      }
      const body = opts && opts.body ? JSON.parse(opts.body) : {};
      lastMetaTemplateBody = body;
      return submit360Fail
        ? new Response(JSON.stringify({ error: { message: 'invalid template' } }), { status: 400 })
        : new Response(JSON.stringify({ id: 'cloud_tpl_123', status: 'PENDING', echo_name: body.name }), { status: 200 });
    }
    return realFetch(url, opts);
  });
}

async function api(method, path, { token, body } = {}) {
  const headers = {};
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await realFetch(`${BASE}${path}`, {
    method, headers, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

const sign = (bodyStr, secret) => crypto.createHmac('sha256', secret).update(bodyStr).digest('hex');
async function postWebhook(payload) {
  const body = JSON.stringify(payload);
  const res = await realFetch(`${BASE}/v1/webhooks/whatsapp/cloud/${ids.tenant}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'X-Hub-Signature-256': `sha256=${sign(body, WA_SECRET)}` },
    body,
  });
  const text = await res.text();
  return { status: res.status, json: text ? JSON.parse(text) : null };
}

const tplByName = (name, lang) =>
  adminPool
    .query('SELECT * FROM anvatrix.whatsapp_templates WHERE tenant_id = $1 AND name = $2 AND language = $3', [ids.tenant, name, lang])
    .then((r) => r.rows[0] || null);

const statusEvent = (name, event, extra = {}) => ({
  object: 'whatsapp_business_account',
  entry: [{ changes: [{ field: 'message_template_status_update', value: { message_template_name: name, message_template_language: 'en', event, ...extra } }] }],
});
const qualityEvent = (name, score) => ({
  object: 'whatsapp_business_account',
  entry: [{ changes: [{ field: 'message_template_quality_update', value: { message_template_name: name, message_template_language: 'en', new_quality_score: score } }] }],
});
const categoryEvent = (name, category) => ({
  object: 'whatsapp_business_account',
  entry: [{
    changes: [{
      field: 'template_category_update',
      value: {
        message_template_id: 'cat_tpl_123',
        message_template_name: name,
        message_template_language: 'en',
        previous_category: 'UTILITY',
        correct_category: category,
      },
    }],
  }],
});

async function seedTemplate(name) {
  await adminPool.query(
    `INSERT INTO anvatrix.whatsapp_templates (tenant_id, name, language, category, body, status)
     VALUES ($1, $2, 'en', 'UTILITY', 'Hi {{1}}', 'pending') ON CONFLICT (tenant_id, name, language) DO NOTHING`,
    [ids.tenant, name],
  );
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const tbl of ['whatsapp_templates', 'tenant_comms_config']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inZz}`, like); } catch { /* pre-migration */ }
  }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const reg = (await adminPool.query(
    `SELECT to_regclass('anvatrix.whatsapp_templates') AS t, to_regclass('anvatrix.tenant_comms_config') AS c`,
  )).rows[0];
  ready = reg.t != null && reg.c != null;
  if (!ready) return;
  compReady = (await adminPool.query(
    "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'buttons') AS r",
  )).rows[0].r === true;
  paramReady = (await adminPool.query(
    "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'parameter_format') AS r",
  )).rows[0].r === true;
  cloudReady = (await adminPool.query(
    `SELECT COUNT(*)::int AS n FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = 'tenant_comms_config'
         AND column_name = ANY($1::text[])`,
    [['wa_cloud_access_token_enc', 'wa_cloud_waba_id']],
  )).rows[0].n === 2;

  await sweep();
  ids.tenant = (await adminPool.query(
    'INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id',
    [SLUG, 'ZZ73 Templates', `${SLUG}@zz73test.invalid`],
  )).rows[0].id;
  const mkUser = async (role) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified)
     VALUES ($1, $2, $3, $4, $5, 'x', TRUE) RETURNING id`,
    [ids.tenant, role, `zz73 ${role}`, `9520${Math.floor(Math.random() * 1e6)}`, `${PREFIX}${RUN}-${role}@zz73test.invalid`],
  )).rows[0].id;
  ids.admin = await mkUser('admin');
  ids.manager = await mkUser('manager');
  ids.user = await mkUser('user');
  const mint = (id, role) => signAccessToken({ id, tenant_id: ids.tenant, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1 });
  tok.admin = mint(ids.admin, 'admin');
  tok.manager = mint(ids.manager, 'manager');
  tok.user = mint(ids.user, 'user');
  // Day 92: Meta Cloud is the only provider — seed Cloud creds (incl. the app secret used to sign
  // the webhook) + activeBsp. Gated on cloudReady; the whole suite requires it (below).
  if (cloudReady) {
    await adminPool.query(
      `INSERT INTO anvatrix.tenant_comms_config
         (tenant_id, wa_cloud_access_token_enc, wa_cloud_waba_id, wa_cloud_phone_number_id,
          wa_cloud_app_secret_enc, wa_active_bsp)
       VALUES ($1, $2, $3, $4, $5, 'cloud_api')`,
      [ids.tenant, encrypt('EAAtest-cloud-token'), '1032338329803020', '1234567890', encrypt(WA_SECRET)],
    );
  }
  // Cloud columns are REQUIRED now (Cloud is the only provider) → skip the suite until migrated.
  ready = ready && cloudReady;

  installFetchMock();
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

beforeEach(() => {
  submit360Fail = false;
  uploadSessionFail = false;
  lastMetaTemplateBody = null;
  uploadCalls.length = 0;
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

describe('§7.6 Day 73 — WhatsApp templates', () => {
  it('normalizes phone CTA numbers before sending to Meta', () => {
    assert.equal(normalizeTemplatePhoneNumber('+91 93584-02382'), '919358402382');
    assert.equal(normalizeTemplateCategory('marketing'), 'MARKETING');
    assert.equal(normalizeTemplateStatus('APPROVED'), 'approved');
    assert.equal(normalizeTemplateQuality({ score: 'GREEN' }), 'HIGH');
    const components = buildComponents({
      body: 'Call us if you need help.',
      buttons: [{ type: 'PHONE_NUMBER', text: 'Call', phone_number: '+91 93584-02382' }],
    });
    const buttonComponent = components.find((c) => c.type === 'BUTTONS');
    assert.equal(buttonComponent.buttons[0].phone_number, '919358402382');
  });

  it('admin submits a template → 201, stored pending with the Meta id', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: { name: 'order_ready', language: 'en', category: 'UTILITY', body: 'Hi {{1}}, order {{2}} is ready.' },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.template.status, 'pending');
    assert.equal(res.json.template.meta_template_id, 'cloud_tpl_123');
    assert.equal(res.json.template.category, 'UTILITY');
  });

  it('GET lists the tenant templates', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/whatsapp/templates', { token: tok.admin });
    assert.equal(res.status, 200);
    assert.ok(res.json.templates.some((x) => x.name === 'order_ready'));
  });

  it('admin management list stays forbidden to a normal sender', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/whatsapp/templates', { token: tok.user });
    assert.equal(res.status, 403, JSON.stringify(res.json));
  });

  it('approved sender catalogue is minimal and readable by admin, manager, and user', async (t) => {
    if (!ready) return t.skip(SKIP);
    const approvedName = `reader_approved_${RUN}`;
    const pendingName = `reader_pending_${RUN}`;
    await adminPool.query(
      `INSERT INTO anvatrix.whatsapp_templates
         (tenant_id, name, language, category, body, status)
       VALUES ($1, $2, 'en', 'UTILITY', 'Approved sender body', 'approved'),
              ($1, $3, 'en', 'MARKETING', 'Pending management body', 'pending')
       ON CONFLICT (tenant_id, name, language) DO UPDATE
         SET body = EXCLUDED.body, status = EXCLUDED.status`,
      [ids.tenant, approvedName, pendingName],
    );

    for (const [role, token] of Object.entries({ admin: tok.admin, manager: tok.manager, user: tok.user })) {
      // eslint-disable-next-line no-await-in-loop
      const res = await api('GET', '/v1/whatsapp/templates/approved', { token });
      assert.equal(res.status, 200, `${role}: ${JSON.stringify(res.json)}`);
      const approved = res.json.templates.find((x) => x.name === approvedName);
      assert.ok(approved, `${role} did not receive the approved template`);
      assert.equal(approved.status, 'approved');
      assert.ok(!res.json.templates.some((x) => x.name === pendingName), `${role} received a pending template`);
      for (const privateField of [
        'meta_template_id', 'quality_rating', 'rejection_reason', 'submitted_via',
        'created_at', 'updated_at',
      ]) {
        assert.equal(approved[privateField], undefined, `${role} response leaked ${privateField}`);
      }
    }
  });

  it('duplicate (name, language) → 409 template_exists', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: { name: 'order_ready', language: 'en', category: 'UTILITY', body: 'dup' },
    });
    assert.equal(res.status, 409);
    assert.equal(res.json.error, 'template_exists');
  });

  it('invalid name (not snake_case) → 400 invalid_body', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: { name: 'Bad Name!', language: 'en', category: 'UTILITY', body: 'x' },
    });
    assert.equal(res.status, 400);
    assert.equal(res.json.error, 'invalid_body');
  });

  it('non-admin → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.user,
      body: { name: 'blocked', language: 'en', category: 'UTILITY', body: 'x' },
    });
    assert.equal(res.status, 403);
  });

  it('360Dialog rejects the submit → 502, nothing stored', async (t) => {
    if (!ready) return t.skip(SKIP);
    submit360Fail = true;
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: { name: 'will_fail', language: 'en', category: 'MARKETING', body: 'x' },
    });
    assert.equal(res.status, 502);
    assert.match(res.json.detail, /invalid template/);
    assert.equal(await tplByName('will_fail', 'en'), null, 'not persisted when the BSP rejects');
  });

  it('status webhook APPROVED → template flips to approved', async (t) => {
    if (!ready) return t.skip(SKIP);
    await seedTemplate('approve_me');
    const res = await postWebhook(statusEvent('approve_me', 'APPROVED', { reason: 'NONE' }));
    assert.equal(res.status, 200);
    assert.equal(res.json.templates, 1);
    assert.equal((await tplByName('approve_me', 'en')).status, 'approved');
  });

  it('status webhook REJECTED → rejected + reason stored', async (t) => {
    if (!ready) return t.skip(SKIP);
    await seedTemplate('reject_me');
    await postWebhook(statusEvent('reject_me', 'REJECTED', { reason: 'PROMOTIONAL' }));
    const row = await tplByName('reject_me', 'en');
    assert.equal(row.status, 'rejected');
    assert.equal(row.rejection_reason, 'PROMOTIONAL');
  });

  it('quality webhook → quality_rating mapped (GREEN→HIGH)', async (t) => {
    if (!ready) return t.skip(SKIP);
    await seedTemplate('quality_me');
    await postWebhook(qualityEvent('quality_me', 'GREEN'));
    assert.equal((await tplByName('quality_me', 'en')).quality_rating, 'HIGH');
  });

  it('category webhook UTILITY→MARKETING updates the stored template category', async (t) => {
    if (!ready) return t.skip(SKIP);
    await seedTemplate('recat_me');
    const res = await postWebhook(categoryEvent('recat_me', 'MARKETING'));
    assert.equal(res.status, 200);
    assert.equal(res.json.templates, 1);
    const row = await tplByName('recat_me', 'en');
    assert.equal(row.category, 'MARKETING');
    assert.equal(row.meta_template_id, 'cat_tpl_123');
  });

  // ---- Day 74: components (header / footer / buttons) ----------------------
  it('submit with header + footer + buttons → 201, components stored', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: {
        name: 'full_combo', language: 'en', category: 'MARKETING',
        headerText: 'Order update', body: 'Hi {{1}}, your order is on the way.',
        footerText: 'Reply STOP to opt out',
        buttons: [
          { type: 'QUICK_REPLY', text: 'Track order' },
          { type: 'URL', text: 'Visit', url: 'https://example.com/track' },
        ],
      },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    const row = res.json.template; // the RETURNING response — avoids the commit-on-finish read race
    assert.equal(row.header_type, 'TEXT');
    assert.equal(row.header_text, 'Order update');
    assert.equal(row.footer_text, 'Reply STOP to opt out');
    const btns = typeof row.buttons === 'string' ? JSON.parse(row.buttons) : row.buttons;
    assert.equal(btns.length, 2);
    assert.equal(btns[0].type, 'QUICK_REPLY');
    assert.equal(btns[1].url, 'https://example.com/track');
  });

  it('invalid URL button (bad url) → 400 invalid_body', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: {
        name: 'bad_btn', language: 'en', category: 'MARKETING', body: 'x',
        buttons: [{ type: 'URL', text: 'Go', url: 'not-a-url' }],
      },
    });
    assert.equal(res.status, 400);
    assert.equal(res.json.error, 'invalid_body');
  });

  it('AUTHENTICATION + copy-code button → 201 (category re-enabled)', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: {
        name: 'auth_otp', language: 'en', category: 'AUTHENTICATION',
        body: '{{1}} is your verification code.',
        buttons: [{ type: 'COPY_CODE' }],
      },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    const row = res.json.template; // the RETURNING response — avoids the commit-on-finish read race
    assert.equal(row.category, 'AUTHENTICATION');
    const btns = typeof row.buttons === 'string' ? JSON.parse(row.buttons) : row.buttons;
    assert.equal(btns[0].type, 'COPY_CODE');
  });

  it('Cloud API tenant submits template through Meta Graph and stores submitted_via=cloud_api', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!cloudReady) return t.skip('Cloud API columns not migrated');
    await adminPool.query(
      `UPDATE anvatrix.tenant_comms_config
          SET wa_active_bsp = 'cloud_api',
              wa_cloud_access_token_enc = $2,
              wa_cloud_waba_id = $3
        WHERE tenant_id = $1`,
      [ids.tenant, encrypt('EAAtest-cloud-template-token'), '1032338329803020'],
    );
    invalidateTenantCommsConfig(ids.tenant);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: { name: 'cloud_direct', language: 'en', category: 'UTILITY', body: 'Cloud hello {{1}}.' },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.template.meta_template_id, 'cloud_tpl_123');
    assert.equal(res.json.template.submitted_via, 'cloud_api');
  });

  // ---- Owner ask 22-Aug-2026: named variables, LOCATION header, media sample, dynamic links ----

  it('unit: variables parse positional and named; mixed formats are rejected', () => {
    assert.deepEqual(templateVariables('Hi {{2}} and {{1}} and {{1}}'), ['1', '2']);
    assert.deepEqual(templateVariables('Hi {{first_name}}, order {{order_id}} {{first_name}}'), ['first_name', 'order_id']);
    assert.equal(detectParameterFormat(['Hi {{first_name}}']), 'NAMED');
    assert.equal(detectParameterFormat(['Hi {{1}}']), 'POSITIONAL');
    assert.equal(detectParameterFormat(['plain']), null);
    assert.throws(() => detectParameterFormat(['{{1}} {{name}}']), (e) => e.code === 'template_variable_format_mixed');
    assert.throws(() => detectParameterFormat(['{{FirstName}}']), (e) => e.code === 'template_variable_name_invalid');
  });

  it('unit: buildComponents emits named examples, header variable, LOCATION header and URL example', () => {
    const named = buildComponents({
      body: 'Hi {{first_name}}, your {{order_id}} is ready.',
      headerText: 'Hello {{first_name}}', headerType: 'TEXT',
      buttons: [{ type: 'URL', text: 'Track', url: 'https://x.io/t/{{1}}' }],
    }, { first_name: 'first_name', order_id: '__manual__' });
    assert.deepEqual(named[0], {
      type: 'HEADER', format: 'TEXT', text: 'Hello {{first_name}}',
      example: { header_text_named_params: [{ param_name: 'first_name', example: 'Ravi' }] },
    });
    assert.deepEqual(named[1].example, {
      body_text_named_params: [
        { param_name: 'first_name', example: 'Ravi' },
        { param_name: 'order_id', example: 'ORD-10421' },
      ],
    });
    assert.deepEqual(named[2].buttons[0], { type: 'URL', text: 'Track', url: 'https://x.io/t/{{1}}', example: ['https://x.io/t/sample'] });

    const location = buildComponents({ body: 'We are here {{1}}', headerType: 'LOCATION' }, {});
    assert.deepEqual(location[0], { type: 'HEADER', format: 'LOCATION' });
    assert.deepEqual(location[1].example, { body_text: [['Sample 1']] });

    const media = buildComponents({ body: 'Look', headerType: 'VIDEO', headerMediaUrl: 'https://r2/x.mp4', headerHandle: '4:h' }, {});
    assert.deepEqual(media[0], { type: 'HEADER', format: 'VIDEO', example: { header_handle: ['4:h'] } });
  });

  it('unit: buildSendComponents covers location header, named body, dynamic URL and copy-code buttons', () => {
    const template = {
      body: 'Hi {{first_name}}, code {{code}}', header_type: 'LOCATION',
      buttons: [{ type: 'URL', text: 'Open', url: 'https://a.io/{{1}}' }, { type: 'COPY_CODE' }],
    };
    const components = buildSendComponents(template, {
      bodyParams: { first_name: 'Ravi', code: '4821' },
      headerLocation: { latitude: 19.076, longitude: 72.8777, name: 'Office', address: 'Mumbai' },
      buttonParams: ['abc123', '4821'],
    });
    assert.deepEqual(components[0], {
      type: 'header', parameters: [{ type: 'location', location: { latitude: '19.076', longitude: '72.8777', name: 'Office', address: 'Mumbai' } }],
    });
    assert.deepEqual(components[1].parameters, [
      { type: 'text', text: 'Ravi', parameter_name: 'first_name' },
      { type: 'text', text: '4821', parameter_name: 'code' },
    ]);
    assert.deepEqual(components[2], { type: 'button', sub_type: 'url', index: '0', parameters: [{ type: 'text', text: 'abc123' }] });
    // Authentication OTP button: Meta's send shape is sub_type url + the code as text (≤15 chars).
    assert.deepEqual(components[3], { type: 'button', sub_type: 'url', index: '1', parameters: [{ type: 'text', text: '4821' }] });
    assert.throws(() => buildSendComponents(template, {
      bodyParams: { first_name: 'Ravi', code: '1' },
      headerLocation: { latitude: 19.076, longitude: 72.8777, name: 'Office', address: 'Mumbai' },
      buttonParams: ['abc123', '1234567890123456'],
    }), (e) => e.code === 'template_value_invalid' && /button_1/.test(e.detail));
    // A location pin without name/address is incomplete for Meta.
    assert.throws(() => buildSendComponents(template, {
      bodyParams: { first_name: 'Ravi', code: '1' },
      headerLocation: { latitude: 19.076, longitude: 72.8777 },
      buttonParams: ['abc123', '4821'],
    }), (e) => e.code === 'header_location_required');
    // A positional header {{1}} binds under its own key, separate from body {{1}}.
    const headerOwn = buildComponents({
      body: 'Hi {{1}}', headerText: 'Order {{1}} update', headerType: 'TEXT',
    }, { header: 'city', '1': 'name' });
    assert.deepEqual(headerOwn[0].example, { header_text: ['Mumbai'] });
    assert.deepEqual(headerOwn[1].example, { body_text: [['Ravi Kumar']] });
    assert.throws(() => buildSendComponents(template, { bodyParams: { first_name: 'Ravi', code: '1' }, buttonParams: ['x', 'y'] }),
      (e) => e.code === 'header_location_required');
    assert.throws(() => buildSendComponents({ body: 'Hi {{name}}' }, { bodyParams: {} }),
      (e) => e.code === 'missing_template_value' && e.detail === 'name');
    const reqs = templateSendRequirements(template);
    assert.equal(reqs.parameterFormat, 'NAMED');
    assert.equal(reqs.headerLocation, true);
    assert.deepEqual(reqs.bodyKeys, ['first_name', 'code']);
    assert.equal(reqs.buttonInputs.length, 2);
  });

  it('named-variable template → 201, parameter_format NAMED stored and sent to Meta', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    if (!paramReady) return t.skip(PARAM_SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: {
        name: 'named_vars', language: 'en', category: 'UTILITY',
        headerText: 'Hi {{first_name}}',
        body: 'Your order {{order_id}} is ready, {{first_name}}.',
        variableMap: { first_name: 'first_name', order_id: '__manual__' },
      },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.template.parameter_format, 'NAMED');
    assert.equal(res.json.template.header_text, 'Hi {{first_name}}');
    assert.equal(lastMetaTemplateBody.parameter_format, 'NAMED');
    const header = lastMetaTemplateBody.components.find((c) => c.type === 'HEADER');
    assert.deepEqual(header.example, { header_text_named_params: [{ param_name: 'first_name', example: 'Ravi' }] });
    const body = lastMetaTemplateBody.components.find((c) => c.type === 'BODY');
    assert.deepEqual(body.example.body_text_named_params.map((p) => p.param_name), ['order_id', 'first_name']);
  });

  it('mixed {{1}} + {{name}} → 400 template_variable_format_mixed (never submitted)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: { name: 'mixed_vars', language: 'en', category: 'UTILITY', body: 'Hi {{1}} {{name}}' },
    });
    assert.equal(res.status, 400, JSON.stringify(res.json));
    assert.equal(res.json.error, 'template_variable_format_mixed');
    assert.equal(lastMetaTemplateBody, null);
  });

  it('LOCATION header → 201 with a LOCATION header component and no media URL', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    if (!paramReady) return t.skip(PARAM_SKIP);
    const res = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: { name: 'visit_us', language: 'en', category: 'UTILITY', headerType: 'LOCATION', body: 'Here is our store, {{1}}.' },
    });
    assert.equal(res.status, 201, JSON.stringify(res.json));
    assert.equal(res.json.template.header_type, 'LOCATION');
    assert.equal(res.json.template.parameter_format, 'POSITIONAL');
    assert.deepEqual(lastMetaTemplateBody.components[0], { type: 'HEADER', format: 'LOCATION' });
  });

  it('media header → sample uploaded through the Resumable Upload API, handle sent to Meta', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    const own = mock.method(r2, 'isOwnTenantPublicUrl', () => true);
    try {
      const res = await api('POST', '/v1/whatsapp/templates', {
        token: tok.admin,
        body: { name: 'img_header', language: 'en', category: 'MARKETING', headerType: 'IMAGE', headerMediaUrl: MEDIA_URL, body: 'New arrivals!' },
      });
      assert.equal(res.status, 201, JSON.stringify(res.json));
      assert.equal(res.json.template.header_type, 'IMAGE');
      assert.equal(res.json.template.header_media_url, MEDIA_URL);
      assert.deepEqual(lastMetaTemplateBody.components[0], { type: 'HEADER', format: 'IMAGE', example: { header_handle: ['4:ZZ73HANDLE'] } });
      assert.equal(uploadCalls.length, 2);
      assert.match(uploadCalls[0].url, /file_length=26&file_type=image%2Fjpeg&file_name=sample\.jpg/);
      // The tenant token is whichever the earlier Cloud-API tests left in place — only the scheme matters here.
      assert.match(uploadCalls[0].headers.authorization, /^Bearer EAAtest-cloud/);
      assert.match(uploadCalls[1].headers.authorization, /^OAuth EAAtest-cloud/);
      assert.equal(uploadCalls[1].headers.file_offset, '0');
      assert.equal(uploadCalls[1].size, 26);
    } finally {
      own.mock.restore();
    }
  });

  it('media header upload rejected by Meta → 422 template_media_upload_failed, nothing stored', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    uploadSessionFail = true;
    const own = mock.method(r2, 'isOwnTenantPublicUrl', () => true);
    try {
      const res = await api('POST', '/v1/whatsapp/templates', {
        token: tok.admin,
        body: { name: 'img_fail', language: 'en', category: 'MARKETING', headerType: 'IMAGE', headerMediaUrl: MEDIA_URL, body: 'New arrivals!' },
      });
      assert.equal(res.status, 422, JSON.stringify(res.json));
      assert.equal(res.json.error, 'template_media_upload_failed');
      assert.equal(res.json.code, 'media_handle_upload_failed');
      assert.match(res.json.detail, /Invalid file type/);
      assert.equal(lastMetaTemplateBody, null);
      assert.equal(await tplByName('img_fail', 'en'), null);
    } finally {
      own.mock.restore();
    }
  });

  it('dynamic URL button must end in {{1}} → 400; valid one → 201 with a sample URL', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    const bad = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: {
        name: 'dyn_bad', language: 'en', category: 'UTILITY', body: 'Track it',
        buttons: [{ type: 'URL', text: 'Track', url: 'https://x.io/{{1}}/status' }],
      },
    });
    assert.equal(bad.status, 400, JSON.stringify(bad.json));
    assert.equal(bad.json.error, 'url_button_variable_position');
    const good = await api('POST', '/v1/whatsapp/templates', {
      token: tok.admin,
      body: {
        name: 'dyn_ok', language: 'en', category: 'UTILITY', body: 'Track it',
        buttons: [{ type: 'URL', text: 'Track', url: 'https://x.io/track/{{1}}', url_example: 'https://x.io/track/ORD1' }],
      },
    });
    assert.equal(good.status, 201, JSON.stringify(good.json));
    const buttons = lastMetaTemplateBody.components.find((c) => c.type === 'BUTTONS').buttons;
    assert.deepEqual(buttons[0], { type: 'URL', text: 'Track', url: 'https://x.io/track/{{1}}', example: ['https://x.io/track/ORD1'] });
  });

  it('sender catalogue carries header kind, buttons and parameter format for the fill UI', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!compReady) return t.skip(COMP_SKIP);
    if (!paramReady) return t.skip(PARAM_SKIP);
    await adminPool.query(
      `UPDATE anvatrix.whatsapp_templates SET status = 'approved' WHERE tenant_id = $1 AND name IN ('named_vars', 'visit_us')`,
      [ids.tenant],
    );
    const res = await api('GET', '/v1/whatsapp/templates/approved', { token: tok.user });
    assert.equal(res.status, 200, JSON.stringify(res.json));
    const named = res.json.templates.find((x) => x.name === 'named_vars');
    assert.ok(named, 'approved named template listed');
    assert.equal(named.parameter_format, 'NAMED');
    assert.equal(named.header_type, 'TEXT');
    assert.equal(named.header_text, 'Hi {{first_name}}');
    const loc = res.json.templates.find((x) => x.name === 'visit_us');
    assert.equal(loc.header_type, 'LOCATION');
    assert.equal('meta_template_id' in named, false, 'management metadata stays hidden');
  });

  it('GET sync=1 pulls Cloud API template status into the local list', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!cloudReady) return t.skip('Cloud API columns not migrated');
    await seedTemplate('cloud_sync_me');
    await adminPool.query(
      `UPDATE anvatrix.tenant_comms_config
          SET wa_active_bsp = 'cloud_api',
              wa_cloud_access_token_enc = $2,
              wa_cloud_waba_id = $3
        WHERE tenant_id = $1`,
      [ids.tenant, encrypt('EAAtest-cloud-template-token'), '1032338329803020'],
    );
    invalidateTenantCommsConfig(ids.tenant);
    const res = await api('GET', '/v1/whatsapp/templates?sync=1', { token: tok.admin });
    assert.equal(res.status, 200, JSON.stringify(res.json));
    const row = res.json.templates.find((x) => x.name === 'cloud_sync_me');
    assert.ok(row);
    assert.equal(row.status, 'approved');
    assert.equal(row.category, 'MARKETING');
    assert.equal(row.quality_rating, 'HIGH');
  });
});
