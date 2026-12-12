'use strict';
// Day 186 — white-label (Enterprise-gated brand color + concierge custom-domain flow) + the plan gate
// + dynamic-CORS active-domain resolver. Live Neon (subscription_plans seed present). Pure validator
// checks always run; the integration seeds an enterprise tenant + a free tenant to prove the gate.
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const whiteLabel = require('../src/services/whiteLabel');
const wlRoutes = require('../src/routes/whiteLabel');

const PREFIX = 'zzwl-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
let server; let BASE;
const ids = { entTenant: null, entAdmin: null, freeTenant: null, freeAdmin: null };

async function api(method, path, { token, body, headers } = {}) {
  const h = { 'content-type': 'application/json', ...(headers || {}) };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await res.text();
  let json = null; if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}
async function mkTenantWithPlan(slug, planCode) {
  const tid = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, slug, `${slug}@zzwl.invalid`]
  )).rows[0].id;
  if (planCode !== 'free') {
    const pid = (await adminPool.query(`SELECT id FROM anvatrix.subscription_plans WHERE code = $1`, [planCode])).rows[0].id;
    await adminPool.query(`INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status) VALUES ($1,$2,'active')`, [tid, pid]);
  }
  const uid = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,'admin',$2,$3,$4,$5,TRUE,TRUE) RETURNING id`,
    [tid, `${slug}-a`, ('9' + RUN + slug.slice(-2)).slice(0, 12), `${slug}-a@zzwl.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({ id: uid, tenant_id: tid, role: 'admin', name: 'A', email: `${slug}-a@zzwl.invalid`, token_version: 1 });
  return { tid, token };
}
async function sweep() {
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  const like = [`${PREFIX}%`];
  // FK order: children before tenants (users.tenant_id / refresh_tokens block a tenant delete).
  await adminPool.query(`DELETE FROM anvatrix.refresh_tokens WHERE ${inZz}`, like).catch(() => {});
  await adminPool.query(`DELETE FROM anvatrix.tenant_subscriptions WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  await sweep();
  const ent = await mkTenantWithPlan(`${PREFIX}${RUN}ent`, 'enterprise');
  ids.entTenant = ent.tid; ids.entAdmin = ent.token;
  const free = await mkTenantWithPlan(`${PREFIX}${RUN}free`, 'free');
  ids.freeTenant = free.tid; ids.freeAdmin = free.token;
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});
after(async () => { try { await sweep(); } finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); } });

describe('white-label validators (pure)', () => {
  const { HOSTNAME, RESERVED } = wlRoutes.__const;
  it('HOSTNAME accepts real hosts, rejects junk', () => {
    assert.ok(HOSTNAME.test('crm.acme.com'));
    assert.ok(HOSTNAME.test('portal.my-firm.co.in'));
    assert.ok(!HOSTNAME.test('not a domain'));
    assert.ok(!HOSTNAME.test('http://x.com'));
  });
  it('RESERVED blocks our own domains', () => {
    assert.ok(RESERVED.test('crm.anvatrix.org'));
    assert.ok(RESERVED.test('anvatrix.com'));
    assert.ok(!RESERVED.test('crm.acme.com'));
  });
});

describe('white-label plan gate + domain flow', () => {
  it('a FREE tenant admin can READ but write is 403 plan_upgrade_required', async () => {
    const get = await api('GET', '/v1/white-label', { token: ids.freeAdmin });
    assert.equal(get.status, 200);
    assert.equal(get.json.entitled, false);
    const put = await api('PUT', '/v1/white-label/brand', { token: ids.freeAdmin, body: { brand_color: '#123456' } });
    assert.equal(put.status, 403);
    assert.equal(put.json.error, 'plan_upgrade_required');
  });

  it('an ENTERPRISE tenant sets a brand color', async () => {
    const put = await api('PUT', '/v1/white-label/brand', { token: ids.entAdmin, body: { brand_color: '#7C5CFF' } });
    assert.equal(put.status, 200, JSON.stringify(put.json));
    assert.equal(put.json.brand_color, '#7C5CFF');
    // tenantContext COMMITs on the response 'finish' event — poll the adminPool read so it never
    // races that deferred commit (the house pattern for verifying a req.db write out-of-band).
    let cfg;
    for (let i = 0; i < 40; i += 1) {
      cfg = await whiteLabel.getConfig(ids.entTenant);
      if (cfg.brand_color === '#7C5CFF') break;
      await new Promise((r) => setTimeout(r, 25));
    }
    assert.equal(cfg.brand_color, '#7C5CFF');
    // bad color → 400
    const bad = await api('PUT', '/v1/white-label/brand', { token: ids.entAdmin, body: { brand_color: 'blue' } });
    assert.equal(bad.status, 400);
  });

  it('domain register mints a TXT challenge; reserved + taken are rejected', async () => {
    const reg = await api('POST', '/v1/white-label/domain', { token: ids.entAdmin, body: { custom_domain: `crm.${RUN}acme.com` } });
    assert.equal(reg.status, 200, JSON.stringify(reg.json));
    assert.equal(reg.json.domain_status, 'pending');
    assert.match(reg.json.dns_challenge.value, /^anvatrix-verify=/);
    assert.equal(reg.json.dns_challenge.host, `_anvatrix-challenge.crm.${RUN}acme.com`);

    const reserved = await api('POST', '/v1/white-label/domain', { token: ids.entAdmin, body: { custom_domain: 'crm.anvatrix.org' } });
    assert.equal(reserved.status, 400);
    assert.equal(reserved.json.error, 'reserved_domain');

    // another enterprise tenant can't claim the same domain
    const ent2 = await mkTenantWithPlan(`${PREFIX}${RUN}e2`, 'enterprise');
    const taken = await api('POST', '/v1/white-label/domain', { token: ent2.token, body: { custom_domain: `crm.${RUN}acme.com` } });
    assert.equal(taken.status, 409);
    assert.equal(taken.json.error, 'domain_taken');
  });

  it('verify with no TXT record → 422 (honest, does not activate)', async () => {
    // the domain from the prior test is still 'pending'; a nonexistent challenge host → 422
    const v = await api('POST', '/v1/white-label/domain/verify', { token: ids.entAdmin });
    assert.equal(v.status, 422);
    assert.ok(['txt_record_not_found', 'txt_record_mismatch'].includes(v.json.error));
    const cfg = await whiteLabel.getConfig(ids.entTenant);
    assert.equal(cfg.domain_status, 'pending', 'still pending — never auto-activated');
  });

  it('dynamic CORS: an active custom domain resolves, an unknown origin does not', async () => {
    // directly flip one tenant active (what the platform activate route does) + refresh the cache
    await adminPool.query(
      `UPDATE anvatrix.tenants SET settings = jsonb_set(COALESCE(settings,'{}'::jsonb), '{white_label,domain_status}', '"active"') WHERE id = $1`,
      [ids.entTenant]
    );
    whiteLabel.invalidate();
    assert.equal(await whiteLabel.isActiveCustomOrigin(`https://crm.${RUN}acme.com`), true);
    assert.equal(await whiteLabel.isActiveCustomOrigin('https://evil.example.com'), false);
    assert.equal(await whiteLabel.isActiveCustomOrigin(null), false);
  });
});
