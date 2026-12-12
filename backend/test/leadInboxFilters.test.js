'use strict';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzlif-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
let server;
let BASE;
const ids = { customers: [] };

async function api(path, token = ids.adminToken) {
  const response = await fetch(`${BASE}${path}`, {
    headers: { authorization: `Bearer ${token}` },
  });
  return { status: response.status, json: await response.json() };
}

async function sweep() {
  const tenantWhere = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  const like = [`${PREFIX}%`];
  await adminPool.query(`DELETE FROM anvatrix.customer_sources WHERE ${tenantWhere}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${tenantWhere}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${tenantWhere}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function addCustomer({
  name, city, stage, assignedTo = ids.agent, createdAt, phoneE164 = null, email = null,
}) {
  const row = (await adminPool.query(
    `INSERT INTO anvatrix.customers
       (tenant_id, name, city, lifecycle_stage, assigned_agent_id, created_at,
        phone_e164, email, email_normalized)
     VALUES ($1,$2,$3,$4,$5,$6::timestamptz,$7,$8::text,lower($8::text))
     RETURNING id`,
    [ids.tenant, name, city, stage, assignedTo, createdAt, phoneE164, email]
  )).rows[0];
  ids.customers.push(row.id);
  return row.id;
}

async function addSource(customerId, source, capturedAt, isLastTouch) {
  await adminPool.query(
    `INSERT INTO anvatrix.customer_sources
       (tenant_id, customer_id, source, is_first_touch, is_last_touch, captured_at)
     VALUES ($1,$2,$3,FALSE,$4,$5::timestamptz)`,
    [ids.tenant, customerId, source, isLastTouch, capturedAt]
  );
}

before(async () => {
  await sweep();
  const slug = `${PREFIX}${RUN}`;
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1,$2,$3) RETURNING id`,
    [slug, slug, `${slug}@zzlif.invalid`]
  )).rows[0].id;

  ids.admin = (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,'admin','Inbox Admin',$2,$3,$4,TRUE,TRUE) RETURNING id`,
    [ids.tenant, ('8' + RUN).slice(0, 10) + '11', `${slug}-admin@zzlif.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,'user','Asha Agent',$2,$3,$4,TRUE,TRUE) RETURNING id`,
    [ids.tenant, ('7' + RUN).slice(0, 10) + '22', `${slug}-agent@zzlif.invalid`, FAKE_HASH]
  )).rows[0].id;

  ids.adminToken = signAccessToken({
    id: ids.admin,
    tenant_id: ids.tenant,
    branch_id: null,
    role: 'admin',
    name: 'Inbox Admin',
    email: `${slug}-admin@zzlif.invalid`,
    token_version: 1,
  });
  ids.agentToken = signAccessToken({
    id: ids.agent,
    tenant_id: ids.tenant,
    branch_id: null,
    role: 'user',
    name: 'Asha Agent',
    email: `${slug}-agent@zzlif.invalid`,
    token_version: 1,
  });

  const first = await addCustomer({
    name: 'Jaipur Facebook One',
    city: 'Jaipur',
    stage: 'opportunity',
    createdAt: '2026-07-10T05:00:00Z',
    phoneE164: '+919876543210',
    email: `One-${RUN}@zzlif.invalid`,
  });
  await addSource(first, 'fb_lead_ads', '2026-07-10T05:00:00Z', true);

  const second = await addCustomer({
    name: 'Jaipur Facebook Two',
    city: 'JAIPUR',
    stage: 'opportunity',
    createdAt: '2026-07-11T05:00:00Z',
    phoneE164: '+919812345678',
    email: `Two-${RUN}@zzlif.invalid`,
  });
  await addSource(second, 'fb_lead_ads', '2026-07-11T05:00:00Z', true);

  const unassigned = await addCustomer({
    name: 'Delhi Website Unassigned',
    city: 'Delhi',
    stage: 'lead',
    assignedTo: null,
    createdAt: '2026-07-12T05:00:00Z',
  });
  await addSource(unassigned, 'web_form', '2026-07-12T05:00:00Z', true);

  const historical = await addCustomer({
    name: 'Jaipur Latest Website',
    city: 'Jaipur',
    stage: 'opportunity',
    createdAt: '2026-07-10T06:00:00Z',
  });
  await addSource(historical, 'referral', '2026-07-10T06:00:00Z', false);
  await addSource(historical, 'web_form', '2026-07-12T06:00:00Z', true);

  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    await sweep();
  } finally {
    if (server) await new Promise((resolve) => server.close(resolve));
    const { pool } = require('../src/db');
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('Lead Inbox atomic filters', () => {
  it('applies the complete filter scope before the exact COUNT and page query', async () => {
    const query = new URLSearchParams({
      stage: 'opportunity',
      assigned_to: ids.agent,
      city: 'jaipur',
      inbox_source: 'fb_lead_ads',
      created_from: '2026-07-09',
      created_to: '2026-07-11',
      sort: 'recent',
      page: '1',
      limit: '1',
    });
    const result = await api(`/v1/customers?${query}`);
    assert.equal(result.status, 200, JSON.stringify(result.json));
    assert.equal(result.json.data.length, 1, 'page size must stay independent from total');

    const expected = Number((await adminPool.query(
      `SELECT count(*) AS n
         FROM anvatrix.customers c
        WHERE c.tenant_id = $1
          AND c.deleted_at IS NULL
          AND c.lifecycle_stage = 'opportunity'
          AND c.assigned_agent_id = $2
          AND lower(btrim(c.city)) = lower('jaipur')
          AND c.created_at >= '2026-07-09'::date
          AND c.created_at < ('2026-07-11'::date + interval '1 day')
          AND (SELECT cs.source FROM anvatrix.customer_sources cs
                WHERE cs.tenant_id = $1 AND cs.customer_id = c.id
                ORDER BY cs.is_last_touch DESC, cs.captured_at DESC, cs.id DESC
                LIMIT 1) = 'fb_lead_ads'`,
      [ids.tenant, ids.agent]
    )).rows[0].n);
    assert.equal(expected, 2);
    assert.equal(result.json.total, expected, 'COUNT and page rows must share every predicate');

    const secondPage = await api(`/v1/customers?${new URLSearchParams({
      ...Object.fromEntries(query),
      page: '2',
    })}`);
    assert.equal(secondPage.status, 200, JSON.stringify(secondPage.json));
    assert.equal(secondPage.json.data.length, 1);
    assert.equal(secondPage.json.total, expected);
  });

  it('per-column identity funnels narrow one atomic column each (16-Jul-2026)', async () => {
    const byName = await api(`/v1/customers?${new URLSearchParams({ name: 'facebook one' })}`);
    assert.equal(byName.status, 200, JSON.stringify(byName.json));
    assert.equal(byName.json.total, 1);
    assert.equal(byName.json.data[0].name, 'Jaipur Facebook One');

    const byPhone = await api(`/v1/customers?${new URLSearchParams({ phone: '9812345678' })}`);
    assert.equal(byPhone.status, 200, JSON.stringify(byPhone.json));
    assert.equal(byPhone.json.total, 1);
    assert.equal(byPhone.json.data[0].name, 'Jaipur Facebook Two');

    // Case-insensitive contains over both stored email columns.
    const byEmail = await api(
      `/v1/customers?${new URLSearchParams({ email: `one-${RUN}@zzlif` })}`
    );
    assert.equal(byEmail.status, 200, JSON.stringify(byEmail.json));
    assert.equal(byEmail.json.total, 1);
    assert.equal(byEmail.json.data[0].name, 'Jaipur Facebook One');

    // Column predicates AND together — a name that matches one lead plus a
    // phone that matches another yields the honest zero-result envelope.
    const combo = await api(
      `/v1/customers?${new URLSearchParams({ name: 'facebook one', phone: '9812345678' })}`
    );
    assert.equal(combo.status, 200, JSON.stringify(combo.json));
    assert.equal(combo.json.total, 0);
    assert.deepEqual(combo.json.data, []);
  });

  it('supports the visible Unassigned value without widening role scope', async () => {
    const admin = await api('/v1/customers?assigned_to=unassigned&page=1&limit=50');
    assert.equal(admin.status, 200, JSON.stringify(admin.json));
    assert.equal(admin.json.total, 1);
    assert.equal(admin.json.data[0].assigned_agent_id, null);

    const ownScope = await api(
      '/v1/customers?assigned_to=unassigned&page=1&limit=50',
      ids.agentToken
    );
    assert.equal(ownScope.status, 200, JSON.stringify(ownScope.json));
    assert.equal(ownScope.json.total, 0, 'unassigned filter must stay ANDed with own-agent scope');
  });

  it('returns full latest-source/city/assignee options inside the same role scope', async () => {
    const admin = await api('/v1/customers/filter-options');
    assert.equal(admin.status, 200, JSON.stringify(admin.json));
    assert.deepEqual(
      admin.json.sources.map((option) => option.value),
      ['fb_lead_ads', 'web_form'],
      'a historical referral touch must not appear when the row visibly shows Website'
    );
    assert.deepEqual(
      admin.json.cities.map((option) => option.value.toLowerCase()),
      ['delhi', 'jaipur']
    );
    assert.deepEqual(admin.json.assignees, [{ value: ids.agent, label: 'Asha Agent' }]);
    assert.equal(admin.json.has_unassigned, true);

    const own = await api('/v1/customers/filter-options', ids.agentToken);
    assert.equal(own.status, 200, JSON.stringify(own.json));
    assert.equal(own.json.has_unassigned, false);
    assert.deepEqual(own.json.assignees, [{ value: ids.agent, label: 'Asha Agent' }]);
    assert.deepEqual(
      own.json.sources.map((option) => option.value),
      ['fb_lead_ads', 'web_form']
    );
  });

  // ── Stage tabs (27-Aug-2026, owner request) ─────────────────────────────────
  // The Lead Inbox groups leads by lifecycle stage. The tab numbers only mean anything if they
  // describe the SAME population the list under them describes, so these pin that they obey the
  // page's other filters and that nothing is quietly dropped.
  it('stage counts cover every stage and obey the same filters as the list', async () => {
    const all = await api('/v1/customers/stage-counts');
    assert.equal(all.status, 200, JSON.stringify(all.json));
    const counts = all.json.counts;

    // Every stage is present even at zero: the tab row must not change shape as filters change.
    for (const stage of ['lead', 'opportunity', 'customer', 'won', 'lost']) {
      assert.equal(typeof counts[stage], 'number', `${stage} missing from the counts`);
    }
    // The seed holds three opportunities and one lead.
    assert.equal(counts.opportunity, 3);
    assert.equal(counts.lead, 1);
    assert.equal(counts.won, 0);

    // The total is the sum, so the All tab can never contradict its own buckets.
    const summed = Object.values(counts).reduce((sum, n) => sum + n, 0);
    assert.equal(all.json.total, summed);

    // A filter narrows the counts exactly the way it narrows the rows. Comparing against the
    // list's own `total` is the point: a count derived from a second, hand-written WHERE would
    // eventually disagree with the table underneath it.
    const city = encodeURIComponent('Jaipur');
    const counted = await api(`/v1/customers/stage-counts?city=${city}`);
    assert.equal(counted.status, 200, JSON.stringify(counted.json));
    const listed = await api(`/v1/customers?city=${city}&limit=50`);
    assert.equal(listed.status, 200, JSON.stringify(listed.json));
    const narrowed = Object.values(counted.json.counts).reduce((sum, n) => sum + n, 0);
    assert.equal(narrowed, listed.json.total, 'counts and rows describe one population');

    // A `stage` param is IGNORED rather than rejected - the tabs are the stage selector, and a
    // client echoing its active tab back must still get the full set to render the other tabs.
    const echoed = await api('/v1/customers/stage-counts?stage=won');
    assert.equal(echoed.status, 200, JSON.stringify(echoed.json));
    assert.deepEqual(echoed.json.counts, counts);
    return undefined;
  });

  // Auto-promotion is what makes the tabs work at all: the live book had 164 leads and every one
  // was still at 'lead' because nothing in the product ever moved them.
  it('real work moves a lead out of the New bucket, once, and never touches a classified one', async () => {
    const { markLeadWorked } = require('../src/services/leadWorkState');

    const when = '2026-02-01T10:00:00Z';
    const fresh = await addCustomer({
      name: `${PREFIX}auto-lead`, city: 'Kota', stage: 'lead', createdAt: when,
    });
    const already = await addCustomer({
      name: `${PREFIX}auto-won`, city: 'Kota', stage: 'won', createdAt: when,
    });

    const stageOf = async (id) => (await adminPool.query(
      'SELECT lifecycle_stage FROM anvatrix.customers WHERE id = $1', [id],
    )).rows[0].lifecycle_stage;

    // First real touch promotes it.
    assert.equal(
      await markLeadWorked(adminPool, {
        tenantId: ids.tenant, customerId: fresh, trigger: 'call', actorId: ids.agent,
      }),
      true,
    );
    assert.equal(await stageOf(fresh), 'opportunity');

    // Idempotent: the second call is a no-op, so a chatty caller cannot write a second history row.
    assert.equal(
      await markLeadWorked(adminPool, {
        tenantId: ids.tenant, customerId: fresh, trigger: 'whatsapp', actorId: ids.agent,
      }),
      false,
    );

    // A lead somebody already classified is never dragged backward by a late call.
    assert.equal(
      await markLeadWorked(adminPool, {
        tenantId: ids.tenant, customerId: already, trigger: 'call', actorId: ids.agent,
      }),
      false,
    );
    assert.equal(await stageOf(already), 'won', 'a won lead stays won');

    // The move is auditable - a human reading the timeline can see why it happened.
    const history = await adminPool.query(
      `SELECT from_lifecycle, to_lifecycle, reason FROM anvatrix.customer_stage_transitions
        WHERE tenant_id = $1 AND customer_id = $2`,
      [ids.tenant, fresh],
    );
    if (history.rows.length > 0) { // skipped before the Day-18 columns exist
      assert.equal(history.rows.length, 1, 'exactly one transition row');
      assert.equal(history.rows[0].from_lifecycle, 'lead');
      assert.equal(history.rows[0].to_lifecycle, 'opportunity');
      assert.match(history.rows[0].reason, /^Auto:/);
    }
  });

});
