'use strict';
// ============================================================================
// Day 94 (§7.7) — call-recording UI endpoints on the customer detail page:
//   GET    /v1/calls?customer_id=        (per-customer list, three-tier scoped)
//   GET    /v1/calls/:id/recording/url   (presigned playback/download, 900s TTL)
//   GET/POST /v1/calls/:id/notes         (quick agent notes)
//   PATCH  /v1/calls/:id/flag            ("mark important")
//
// Verifies: own/admin/branch visibility, the within-tenant cross-agent leak guard, the
// status='active'-only playability + differentiated status passthrough, PII omission,
// the 900s presign TTL, and the migration-gated flag/notes (503 before the owner-hand
// migration; full behaviour after). Mirrors calls.test.js' harness + skip discipline.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { __test: callsRouteTest } = require('../src/routes/calls');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const r2 = require('../src/services/r2');

const PREFIX = 'zz94call-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {
  tenant: null, branch: null,
  agentA: null, agentB: null, agentC: null, admin: null, manager: null,
  c1: null, c2: null, c3: null,
  l1: null, l2: null, l3: null, l4: null, l5: null,
  // Day 95 — a second tenant + an in-window matched call, for dashboard RLS-isolation tests.
  t2: null, admin2: null, lT2: null,
};
let server, BASE;
let ready = false;       // call_logs + call_recordings migrated
let coachingReady = false; // Day-94 flag + call_notes migrated

async function api(method, path, { token, body } = {}) {
  const headers = {};
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await fetch(`${BASE}${path}`, {
    method, headers, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function eventually(fn, { tries = 40, delayMs = 50 } = {}) {
  let last = null;
  for (let i = 0; i < tries; i += 1) {
    last = await fn();
    if (last) return last;
    await new Promise((r) => setTimeout(r, delayMs));
  }
  return last;
}

function mint(id, { role = 'user', branchId = null, tenantId = ids.tenant } = {}) {
  return signAccessToken({
    id, tenant_id: tenantId, branch_id: branchId, role,
    name: role, email: `${role}@${SLUG}.invalid`, token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  // 'notifications' FIRST — Day-99 coaching feedback writes rows here that reference the
  // tenant/users, so they must be cleared before the tenant/user deletes below (else FK error).
  for (const t of ['notifications', 'file_access_log', 'call_notes', 'call_recordings', 'call_logs', 'customers', 'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inZz}`, like); } catch {}
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function insUser(role, mobile, branchId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user, branch_id)
     VALUES ($1, $2, $3, $4, $5, $6, TRUE, $7) RETURNING id`,
    [ids.tenant, role, `ZZ94 ${role}`, mobile, `${role}-${mobile}@${SLUG}.invalid`, FAKE_HASH, branchId]
  )).rows[0].id;
}

async function insCustomer(name, agentId, branchId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, lifecycle_stage, assigned_agent_id, branch_id, created_by)
     VALUES ($1, $2, NULL, 'lead', $3, $4, $3) RETURNING id`,
    [ids.tenant, name, agentId, branchId]
  )).rows[0].id;
}

let _dc = 0;
async function insCall(agentId, customerId, { type = 'outgoing', dur = 60, when } = {}) {
  _dc += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.call_logs
       (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
        raw_number, phone_e164, call_type, occurred_at, duration_seconds)
     VALUES ($1, $2, $3, 'dev-zz94', $4, '+91 99000 0' || lpad($5::text,4,'0'),
             '+9199000' || lpad($5::text,5,'0'), $6, $7, $8)
     RETURNING id`,
    [ids.tenant, agentId, customerId, `dc_${RUN}_${_dc}`, _dc, type,
     when || new Date(Date.UTC(2026, 5, 18, 4, _dc)), dur]
  )).rows[0].id;
}

async function insRecording(callId, agentId, customerId, status) {
  await adminPool.query(
    `INSERT INTO anvatrix.call_recordings
       (tenant_id, call_log_id, agent_user_id, customer_id, storage_key, file_name,
        content_type, size_bytes, duration_ms, status, updated_at)
     VALUES ($1, $2, $3, $4, $5, 'rec.mp3', 'audio/mpeg', 4096, 120000, $6, now())`,
    [ids.tenant, callId, agentId, customerId, `tenants/${ids.tenant}/recordings/${callId}.mp3`, status]
  );
  await adminPool.query(`UPDATE anvatrix.call_logs SET recording_id = (SELECT id FROM anvatrix.call_recordings WHERE call_log_id=$1) WHERE id=$1`, [callId]);
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.call_logs') AS t")).rows[0].t != null
    && (await adminPool.query("SELECT to_regclass('anvatrix.call_recordings') AS t")).rows[0].t != null;
  if (!ready) return;
  coachingReady = (await adminPool.query(
    `SELECT to_regclass('anvatrix.call_notes') AS notes,
            EXISTS(SELECT 1 FROM information_schema.columns
                    WHERE table_schema='anvatrix' AND table_name='call_logs' AND column_name='is_important') AS flag`
  )).rows[0].notes != null;
  if (coachingReady) {
    coachingReady = (await adminPool.query(
      `SELECT EXISTS(SELECT 1 FROM information_schema.columns
          WHERE table_schema='anvatrix' AND table_name='call_logs' AND column_name='is_important') AS f`
    )).rows[0].f === true;
  }

  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,'ZZ94 Calls',$2) RETURNING id`,
    [SLUG, `${SLUG}@zztest.invalid`]
  )).rows[0].id;
  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,'ZZ94 Branch','ZZ94') RETURNING id`,
    [ids.tenant]
  )).rows[0].id;

  ids.agentA = await insUser('user', '9494000001', null);
  ids.agentB = await insUser('user', '9494000002', null);
  ids.agentC = await insUser('user', '9494000003', ids.branch);
  ids.admin = await insUser('admin', '9494000004', null);
  ids.manager = await insUser('manager', '9494000005', ids.branch);
  // Employee identity — stable employee codes so the coaching-queue / call-report identity
  // fields (agent_emp_code) can be asserted. Unique per tenant (users_tenant_emp_code_key).
  await adminPool.query(`UPDATE anvatrix.users SET emp_code = 'ZZ94-A1' WHERE id = $1`, [ids.agentA]);
  await adminPool.query(`UPDATE anvatrix.users SET emp_code = 'ZZ94-C1' WHERE id = $1`, [ids.agentC]);

  ids.c1 = await insCustomer('Cust One', ids.agentA, null);       // agentA's customer
  ids.c2 = await insCustomer('Cust Two', ids.agentC, ids.branch); // branch customer (agentC)
  ids.c3 = await insCustomer('Cust Three', ids.agentA, null);     // pagination

  // C1: agentA active-recording call, agentB call (leak guard), agentA pending-recording, agentA missed
  ids.l1 = await insCall(ids.agentA, ids.c1, { type: 'outgoing', dur: 120 });
  ids.l2 = await insCall(ids.agentB, ids.c1, { type: 'incoming', dur: 45 });
  ids.l3 = await insCall(ids.agentA, ids.c1, { type: 'outgoing', dur: 30 });
  ids.l4 = await insCall(ids.agentA, ids.c1, { type: 'missed', dur: 0 });
  await insRecording(ids.l1, ids.agentA, ids.c1, 'active');
  await insRecording(ids.l3, ids.agentA, ids.c1, 'pending');
  // C2: agentC call (branch tier)
  ids.l5 = await insCall(ids.agentC, ids.c2, { type: 'outgoing', dur: 80 });
  // C3: 6 agentA calls for keyset pagination (test page size is 5)
  for (let i = 0; i < 6; i += 1) await insCall(ids.agentA, ids.c3, { dur: 10 + i });

  // Day 95 — a fresh in-window matched call for t1 so the recording dashboards have data that
  // is guaranteed inside the 30-day window regardless of the machine clock.
  const c1recent = await insCustomer('ZZ94 Recent', ids.agentA, null);
  const l1recent = await insCall(ids.agentA, c1recent, { type: 'outgoing', dur: 90, when: new Date() });
  await insRecording(l1recent, ids.agentA, c1recent, 'active');

  // Day 95 — a SECOND tenant with EXACTLY one eligible call + one active recording. Its
  // dashboards must show 1/1 and never include t1's rows (RLS-isolation proof).
  ids.t2 = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,'ZZ94 Calls T2',$2) RETURNING id`,
    [`${SLUG}-t2`, `${SLUG}-t2@zztest.invalid`]
  )).rows[0].id;
  ids.admin2 = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1,'admin','ZZ94 admin2','9494000099',$2,$3,TRUE) RETURNING id`,
    [ids.t2, `admin2@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  const cT2 = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164, lifecycle_stage, assigned_agent_id, created_by)
     VALUES ($1,'T2 Cust', NULL, 'lead', $2, $2) RETURNING id`,
    [ids.t2, ids.admin2]
  )).rows[0].id;
  ids.lT2 = (await adminPool.query(
    `INSERT INTO anvatrix.call_logs
       (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
        call_type, occurred_at, duration_seconds)
     VALUES ($1,$2,$3,'dev-zz94-t2','dc_t2_1','outgoing', now(), 60) RETURNING id`,
    [ids.t2, ids.admin2, cT2]
  )).rows[0].id;
  await adminPool.query(
    `INSERT INTO anvatrix.call_recordings
       (tenant_id, call_log_id, agent_user_id, customer_id, storage_key, content_type, size_bytes, duration_ms, status, updated_at)
     VALUES ($1,$2,$3,$4,$5,'audio/mpeg',2048,60000,'active', now())`,
    [ids.t2, ids.lT2, ids.admin2, cT2, `tenants/${ids.t2}/recordings/${ids.lT2}.mp3`]
  );
  await adminPool.query(
    `UPDATE anvatrix.call_logs SET recording_id = (SELECT id FROM anvatrix.call_recordings WHERE call_log_id=$1) WHERE id=$1`,
    [ids.lT2]
  );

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

describe('Day94 calls list — visibility + leak guard', () => {
  it('agent sees ONLY their own calls to the customer (no cross-agent leak)', async (t) => {
    if (!ready) return t.skip('call_logs/call_recordings not migrated');
    const r = await api('GET', `/v1/calls?customer_id=${ids.c1}`, { token: mint(ids.agentA) });
    assert.equal(r.status, 200);
    const callIds = r.json.calls.map((c) => c.id);
    assert.ok(callIds.includes(ids.l1), 'own active-recording call present');
    assert.ok(callIds.includes(ids.l3) && callIds.includes(ids.l4), 'own pending + missed present');
    assert.ok(!callIds.includes(ids.l2), 'agentB call must NOT leak to agentA');
  });

  it('admin sees every agent’s calls to the customer', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', `/v1/calls?customer_id=${ids.c1}`, { token: mint(ids.admin, { role: 'admin' }) });
    assert.equal(r.status, 200);
    const callIds = r.json.calls.map((c) => c.id);
    assert.ok(callIds.includes(ids.l1) && callIds.includes(ids.l2), 'admin sees both agents’ calls');
  });

  it('another agent cannot probe a customer outside their scope (404)', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', `/v1/calls?customer_id=${ids.c1}`, { token: mint(ids.agentB) });
    assert.equal(r.status, 404);
  });

  it('manager sees calls by agents in their branch', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', `/v1/calls?customer_id=${ids.c2}`,
      { token: mint(ids.manager, { role: 'manager', branchId: ids.branch }) });
    assert.equal(r.status, 200);
    const row = r.json.calls.find((c) => c.id === ids.l5);
    assert.ok(row, 'manager sees branch agent’s call');
    assert.equal(row.agent_name, 'ZZ94 user');
    assert.equal(row.agent_emp_code, 'ZZ94-C1');
    assert.equal(row.agent_branch_name, 'ZZ94 Branch');
  });

  it('invalid customer_id → 400', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', '/v1/calls?customer_id=not-a-uuid', { token: mint(ids.agentA) });
    assert.equal(r.status, 400);
  });
});

describe('Day94 calls list — recording status + PII', () => {
  it('surfaces differentiated recording status and never leaks PII', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', `/v1/calls?customer_id=${ids.c1}`, { token: mint(ids.agentA) });
    assert.equal(r.status, 200);
    const byId = Object.fromEntries(r.json.calls.map((c) => [c.id, c]));
    assert.equal(byId[ids.l1].recording.status, 'active', 'active recording surfaced');
    assert.equal(byId[ids.l3].recording.status, 'pending', 'pending status passed through (not hidden)');
    assert.equal(byId[ids.l4].recording, null, 'missed call has no recording');

    const leaked = ['raw_number', 'phone_e164', 'storage_key', 'device_install_id', 'device_call_id'];
    for (const c of r.json.calls) {
      for (const k of leaked) assert.ok(!(k in c), `list row must not expose ${k}`);
    }
  });

  it('keyset pagination pages through with a stable cursor', async (t) => {
    if (!ready) return t.skip('not migrated');
    const p1 = await api('GET', `/v1/calls?customer_id=${ids.c3}`, { token: mint(ids.agentA) });
    assert.equal(p1.status, 200);
    assert.equal(p1.json.calls.length, 5, 'test page size is 5');
    assert.equal(p1.json.has_more, true);
    assert.ok(p1.json.next_cursor && p1.json.next_cursor.before && p1.json.next_cursor.before_id);
    const cur = p1.json.next_cursor;
    const p2 = await api('GET',
      `/v1/calls?customer_id=${ids.c3}&before=${encodeURIComponent(cur.before)}&before_id=${cur.before_id}`,
      { token: mint(ids.agentA) });
    assert.equal(p2.status, 200);
    assert.equal(p2.json.calls.length, 1, 'second page has the remaining call');
    assert.equal(p2.json.has_more, false);
  });

  it('rejects malformed, incomplete, or unknown customer-list cursor inputs', async (t) => {
    if (!ready) return t.skip('not migrated');
    const base = `/v1/calls?customer_id=${ids.c1}`;
    const validBefore = encodeURIComponent(new Date().toISOString());
    const paths = [
      `${base}&before=not-a-date&before_id=${ids.l1}`,
      `${base}&before=${validBefore}`,
      `${base}&before_id=${ids.l1}`,
      `${base}&unknown_filter=1`,
    ];
    for (const path of paths) {
      const r = await api('GET', path, { token: mint(ids.agentA) });
      assert.equal(r.status, 400, `${path} must be rejected before reaching PostgreSQL`);
      assert.equal(r.json.error, 'invalid_query');
    }
  });
});

describe('Day94 recording presigned URL', () => {
  it('mints a 900s URL for an active recording (or 503 if storage unconfigured)', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', `/v1/calls/${ids.l1}/recording/url`, { token: mint(ids.agentA) });
    if (r.status === 503) {
      assert.equal(r.json.error, 'storage_not_configured');
      return t.skip('R2 not configured in this env — TTL assertion skipped');
    }
    assert.equal(r.status, 200);
    assert.equal(r.json.expires_in_seconds, 900, 'TTL must be 15 min, never the 3600s default');
    assert.ok(typeof r.json.url === 'string' && r.json.url.length > 0);
    assert.ok(!('storage_key' in r.json), 'never expose the raw storage key');
  });

  it('404s for a call whose recording is not active (pending)', async (t) => {
    if (!ready) return t.skip('not migrated');
    if (!r2.isConfigured()) return t.skip('R2 not configured');
    const r = await api('GET', `/v1/calls/${ids.l3}/recording/url`, { token: mint(ids.agentA) });
    assert.equal(r.status, 404);
  });

  it('404s for an agent who cannot see the call', async (t) => {
    if (!ready) return t.skip('not migrated');
    if (!r2.isConfigured()) return t.skip('R2 not configured');
    const r = await api('GET', `/v1/calls/${ids.l1}/recording/url`, { token: mint(ids.agentB) });
    assert.equal(r.status, 404);
  });

  it('preserves foreground admin coaching playback access', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', `/v1/calls/${ids.l1}/recording/url`, {
      token: mint(ids.admin, { role: 'admin' }),
    });
    if (r.status === 503) {
      assert.equal(r.json.error, 'storage_not_configured');
      return t.skip('R2 not configured in this env');
    }
    assert.equal(r.status, 200, 'admin review may play an employee recording');
    assert.equal(r.json.expires_in_seconds, 900);
  });
});

describe('Day94 flag + notes (migration-gated)', () => {
  it('flag: 503 before migration; persists + nulls after', async (t) => {
    if (!ready) return t.skip('not migrated');
    if (!coachingReady) {
      const r = await api('PATCH', `/v1/calls/${ids.l1}/flag`, { token: mint(ids.agentA), body: { is_important: true } });
      assert.equal(r.status, 503);
      assert.equal(r.json.error, 'not_migrated');
      return;
    }
    const on = await api('PATCH', `/v1/calls/${ids.l1}/flag`, { token: mint(ids.agentA), body: { is_important: true } });
    assert.equal(on.status, 200);
    assert.equal(on.json.is_important, true);
    const flagged = await eventually(async () => {
      const q = await adminPool.query('SELECT is_important, flagged_by, flagged_at FROM anvatrix.call_logs WHERE id=$1', [ids.l1]);
      return q.rows[0].is_important === true ? q.rows[0] : null;
    });
    assert.equal(flagged.flagged_by, ids.agentA);
    assert.ok(flagged.flagged_at != null);

    const off = await api('PATCH', `/v1/calls/${ids.l1}/flag`, { token: mint(ids.agentA), body: { is_important: false } });
    assert.equal(off.status, 200);
    const cleared = await eventually(async () => {
      const q = await adminPool.query('SELECT is_important, flagged_by, flagged_at FROM anvatrix.call_logs WHERE id=$1', [ids.l1]);
      return q.rows[0].is_important === false ? q.rows[0] : null;
    });
    assert.equal(cleared.flagged_by, null);
    assert.equal(cleared.flagged_at, null);
  });

  it('notes: 503 before migration; create + list + reject empty/oversize after', async (t) => {
    if (!ready) return t.skip('not migrated');
    if (!coachingReady) {
      const r = await api('POST', `/v1/calls/${ids.l1}/notes`, { token: mint(ids.agentA), body: { body: 'hi there' } });
      assert.equal(r.status, 503);
      return;
    }
    const created = await api('POST', `/v1/calls/${ids.l1}/notes`, { token: mint(ids.agentA), body: { body: '  Callback after 6pm  ' } });
    assert.equal(created.status, 201);
    assert.equal(created.json.note.body, 'Callback after 6pm', 'trimmed before persist');

    const empty = await api('POST', `/v1/calls/${ids.l1}/notes`, { token: mint(ids.agentA), body: { body: '   ' } });
    assert.equal(empty.status, 400, 'whitespace-only rejected');

    const oversize = await api('POST', `/v1/calls/${ids.l1}/notes`, { token: mint(ids.agentA), body: { body: 'x'.repeat(2001) } });
    assert.equal(oversize.status, 400, 'over 2000 chars rejected');

    const list = await api('GET', `/v1/calls/${ids.l1}/notes`, { token: mint(ids.agentA) });
    assert.equal(list.status, 200);
    assert.ok(list.json.notes.some((n) => n.body === 'Callback after 6pm'));
  });
});

describe('Day95 reliability dashboards — recording-stats + storage-summary', () => {
  it('recording-stats: match rate, RLS isolation between tenants, structure', async (t) => {
    if (!ready) return t.skip('not migrated');
    // t2 was seeded with EXACTLY one eligible call + one active recording. If RLS leaked, t2
    // would also see t1's ~10 eligible calls — so eligible===1 proves cross-tenant isolation.
    const t2 = await api('GET', '/v1/calls/recording-stats',
      { token: mint(ids.admin2, { role: 'admin', tenantId: ids.t2 }) });
    assert.equal(t2.status, 200);
    assert.equal(t2.json.summary.eligible, 1, 't2 sees ONLY its own eligible call (no leak)');
    assert.equal(t2.json.summary.matched, 1, 't2 active recording counted as matched');
    assert.ok(Array.isArray(t2.json.branches), 'per-branch breakdown present');
    assert.ok(t2.json.pipeline && typeof t2.json.pipeline.active === 'number', 'pipeline health present');
    assert.equal(t2.json.window_days, 30);

    // t1 admin has its own fresh in-window matched call; numerator never uses recording_id, so
    // the pending recording on l3 must NOT inflate the matched count.
    const t1 = await api('GET', '/v1/calls/recording-stats', { token: mint(ids.admin, { role: 'admin' }) });
    assert.equal(t1.status, 200);
    assert.ok(t1.json.summary.matched >= 1, 't1 sees its own matched call');
    assert.ok(t1.json.summary.eligible >= t1.json.summary.matched, 'matched never exceeds eligible');
  });

  it('recording-stats: 403 for a non-privileged user', async (t) => {
    if (!ready) return t.skip('not migrated');
    const r = await api('GET', '/v1/calls/recording-stats', { token: mint(ids.agentA) }); // role 'user'
    assert.equal(r.status, 403);
  });

  it('storage-summary: tenant self-view totals + RLS isolation', async (t) => {
    if (!ready) return t.skip('not migrated');
    // t2 has exactly one active recording at 2048 bytes — isolation proof again.
    const t2 = await api('GET', '/v1/calls/storage-summary',
      { token: mint(ids.admin2, { role: 'admin', tenantId: ids.t2 }) });
    assert.equal(t2.status, 200);
    assert.equal(t2.json.recording_count, 1, 't2 sees only its own active recording');
    assert.equal(t2.json.total_bytes, 2048, 't2 total = its single recording size (no leak)');
    assert.equal(typeof t2.json.r2_configured, 'boolean');

    const t1 = await api('GET', '/v1/calls/storage-summary', { token: mint(ids.admin, { role: 'admin' }) });
    assert.equal(t1.status, 200);
    assert.ok(t1.json.recording_count >= 1, 't1 sees its own active recordings');
    assert.ok(t1.json.total_bytes >= 0);
  });

  it('storage-summary: 403 for manager and user (admin-only)', async (t) => {
    if (!ready) return t.skip('not migrated');
    const mgr = await api('GET', '/v1/calls/storage-summary',
      { token: mint(ids.manager, { role: 'manager', branchId: ids.branch }) });
    assert.equal(mgr.status, 403, 'storage is super_admin/admin only');
    const usr = await api('GET', '/v1/calls/storage-summary', { token: mint(ids.agentA) });
    assert.equal(usr.status, 403);
  });
});

// ── Day 99 — manager coaching workflow ──────────────────────────────────────
describe('Day99 coaching workflow', () => {
  const mgrTok = () => mint(ids.manager, { role: 'manager', branchId: ids.branch });

  async function flagDirect(callId, byUserId) {
    await adminPool.query(
      `UPDATE anvatrix.call_logs SET is_important = TRUE, flagged_by = $2, flagged_at = now() WHERE id = $1`,
      [callId, byUserId]
    );
  }
  async function noteTypeOf(callId) {
    const { rows } = await adminPool.query(
      `SELECT note_type FROM anvatrix.call_notes WHERE call_log_id = $1 ORDER BY created_at DESC LIMIT 1`,
      [callId]
    );
    return rows[0] ? rows[0].note_type : null;
  }
  async function coachingNotifCount(userId) {
    const { rows } = await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.notifications
        WHERE tenant_id = $1 AND user_id = $2 AND event_type = 'call.coaching_feedback'`,
      [ids.tenant, userId]
    );
    return rows[0].n;
  }

  it('flag clear-protection: an agent cannot clear a manager-set flag, but an admin can', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const callId = await insCall(ids.agentC, ids.c2); // a branch call the manager can see
    const set = await api('PATCH', `/v1/calls/${callId}/flag`, { token: mgrTok(), body: { is_important: true } });
    assert.equal(set.status, 200, 'manager flags it');
    const agentClear = await api('PATCH', `/v1/calls/${callId}/flag`,
      { token: mint(ids.agentC), body: { is_important: false } });
    assert.equal(agentClear.status, 403, 'agent cannot clear a manager flag');
    assert.equal(agentClear.json.error, 'flag_protected');
    const adminClear = await api('PATCH', `/v1/calls/${callId}/flag`,
      { token: mint(ids.admin, { role: 'admin' }), body: { is_important: false } });
    assert.equal(adminClear.status, 200, 'admin can always clear');
  });

  it('flag: an agent CAN set and clear their OWN flag (no regression)', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const callId = await insCall(ids.agentA, ids.c1);
    const set = await api('PATCH', `/v1/calls/${callId}/flag`, { token: mint(ids.agentA), body: { is_important: true } });
    assert.equal(set.status, 200);
    const clr = await api('PATCH', `/v1/calls/${callId}/flag`, { token: mint(ids.agentA), body: { is_important: false } });
    assert.equal(clr.status, 200, 'an agent clearing their own (no-feedback) flag is allowed');
  });

  it('manager-feedback route is role-gated: a plain agent gets 403', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const res = await api('POST', `/v1/calls/${ids.l1}/coaching-feedback`,
      { token: mint(ids.agentA), body: { body: 'great job' } });
    assert.equal(res.status, 403, 'agents cannot reach the manager-feedback route');
  });

  it('manager feedback on a branch agent’s call stores manager_feedback AND notifies the agent', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const callId = await insCall(ids.agentC, ids.c2);
    const res = await api('POST', `/v1/calls/${callId}/coaching-feedback`,
      { token: mgrTok(), body: { body: 'Slow down at the close.' } });
    assert.equal(res.status, 201);
    assert.equal(res.json.note.note_type, 'manager_feedback', 'server-derived note_type, not client-trusted');
    const notif = await eventually(async () => (await coachingNotifCount(ids.agentC)) >= 1 ? true : null);
    assert.ok(notif, 'the call’s agent got a durable coaching notification');
  });

  it('a reviewer writing on their OWN call yields agent_note and NO self-notification', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const callId = await insCall(ids.admin, ids.c1); // the reviewer (admin) is the call's agent
    const res = await api('POST', `/v1/calls/${callId}/coaching-feedback`,
      { token: mint(ids.admin, { role: 'admin' }), body: { body: 'note to self' } });
    assert.equal(res.status, 201);
    await eventually(async () => (await noteTypeOf(callId)) ? true : null);
    assert.equal(await noteTypeOf(callId), 'agent_note', 'self-review is an agent_note, not fabricated feedback');
    assert.equal(await coachingNotifCount(ids.admin), 0, 'no self-notification');
  });

  it('an agent cannot forge manager feedback by passing note_type (route is role-gated anyway)', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    // The agent CAN post a normal note; even if they smuggle note_type, /notes hard-codes agent_note.
    const res = await api('POST', `/v1/calls/${ids.l1}/notes`,
      { token: mint(ids.agentA), body: { body: 'mine', note_type: 'manager_feedback' } });
    // .strict() schema rejects the unknown field outright (400) — never stores manager_feedback.
    assert.equal(res.status, 400, 'the strict notes schema rejects a smuggled note_type');
  });

  it('coaching-queue: 403 for a plain agent, lists only flagged calls for an admin', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const denied = await api('GET', '/v1/calls/coaching-queue', { token: mint(ids.agentA) });
    assert.equal(denied.status, 403, 'agents cannot see the coaching queue');

    const flagged = await insCall(ids.agentA, ids.c1);
    const unflagged = await insCall(ids.agentA, ids.c1);
    await flagDirect(flagged, ids.admin);
    const res = await api('GET', '/v1/calls/coaching-queue', { token: mint(ids.admin, { role: 'admin' }) });
    assert.equal(res.status, 200);
    const idsInQueue = res.json.calls.map((c) => c.id);
    assert.ok(idsInQueue.includes(flagged), 'the flagged call is in the queue');
    assert.ok(!idsInQueue.includes(unflagged), 'an un-flagged call is NOT in the queue');
    // PII guard — never leak phone/device fields in the queue payload.
    const sample = res.json.calls.find((c) => c.id === flagged);
    assert.ok(!('phone_e164' in sample) && !('raw_number' in sample), 'no phone PII in the queue');
    // Employee identity — the queue row carries the agent's stable code + branch (additive).
    assert.equal(sample.agent_emp_code, 'ZZ94-A1', 'queue row carries agent_emp_code');
    assert.equal(sample.agent_branch_name, null, 'branchless agent → null branch name (never dropped)');
  });

  it('coaching-queue filters: agent_id / branch_id / from-to narrow additively (and 400 on garbage)', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    // Two fresh flagged calls: one by the BRANCH agent (agentC) dated now, one by the branchless
    // agentA pinned to January 2026 — so each filter has exactly one expected survivor.
    const branchNow = await insCall(ids.agentC, ids.c2, { when: new Date() });
    const janCall = await insCall(ids.agentA, ids.c1, { when: new Date(Date.UTC(2026, 0, 5, 6, 0)) });
    await flagDirect(branchNow, ids.admin);
    await flagDirect(janCall, ids.admin);
    const adminTok = mint(ids.admin, { role: 'admin' });

    // agent_id narrows to that agent's flagged calls only.
    const byAgent = await api('GET', `/v1/calls/coaching-queue?agent_id=${ids.agentC}`, { token: adminTok });
    assert.equal(byAgent.status, 200);
    const agentIds = byAgent.json.calls.map((c) => c.id);
    assert.ok(agentIds.includes(branchNow), 'agentC filter keeps agentC’s flagged call');
    assert.ok(!agentIds.includes(janCall), 'agentC filter drops agentA’s flagged call');

    // branch_id narrows to agents of that branch; the row carries the branch identity fields.
    const byBranch = await api('GET', `/v1/calls/coaching-queue?branch_id=${ids.branch}`, { token: adminTok });
    assert.equal(byBranch.status, 200);
    const branchIds = byBranch.json.calls.map((c) => c.id);
    assert.ok(branchIds.includes(branchNow), 'branch filter keeps the branch agent’s call');
    assert.ok(!branchIds.includes(janCall), 'branch filter drops the branchless agent’s call');
    const row = byBranch.json.calls.find((c) => c.id === branchNow);
    assert.equal(row.agent_emp_code, 'ZZ94-C1');
    assert.equal(row.agent_branch_name, 'ZZ94 Branch');

    // from/to (inclusive IST days) keeps ONLY the January call.
    const byDate = await api('GET', '/v1/calls/coaching-queue?from=2026-01-01&to=2026-01-31', { token: adminTok });
    assert.equal(byDate.status, 200);
    const dateIds = byDate.json.calls.map((c) => c.id);
    assert.ok(dateIds.includes(janCall), 'window keeps the in-window call');
    assert.ok(!dateIds.includes(branchNow), 'window drops the out-of-window call');

    // A malformed filter value is a clean 400 (zod), never a 500 / silent ignore.
    const bad = await api('GET', '/v1/calls/coaching-queue?branch_id=not-a-uuid', { token: adminTok });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.error, 'invalid_query');

    // A manager combining a crafted OTHER-tenant-ish branch_id can only NARROW their forced
    // scope — the branchless agentA's call stays invisible regardless.
    const mgr = await api('GET', `/v1/calls/coaching-queue?branch_id=${ids.branch}`, { token: mgrTok() });
    assert.equal(mgr.status, 200);
    assert.ok(!mgr.json.calls.map((c) => c.id).includes(janCall), 'manager still can’t see outside their branch');
  });

  it('coaching-queue exact page mode returns an honest total and searches visible identity fields', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const created = [];
    for (let i = 0; i < 3; i += 1) {
      const id = await insCall(ids.agentC, ids.c2, { dur: 70 + i });
      created.push(id);
      await flagDirect(id, ids.admin);
    }
    t.after(async () => {
      await adminPool.query('DELETE FROM anvatrix.call_logs WHERE id = ANY($1::uuid[])', [created]);
    });

    const expected = Number((await adminPool.query(
      `SELECT count(*) AS n
         FROM anvatrix.call_logs cl
         JOIN anvatrix.users ag ON ag.id = cl.agent_user_id
        WHERE cl.tenant_id = $1 AND cl.is_important = TRUE AND ag.emp_code = 'ZZ94-C1'`,
      [ids.tenant]
    )).rows[0].n);
    assert.ok(expected >= 3, 'the exact-mode fixture has multiple matching rows');

    const token = mint(ids.admin, { role: 'admin' });
    const p1 = await api(
      'GET',
      '/v1/calls/coaching-queue?q=ZZ94-C1&page=1&limit=2',
      { token }
    );
    assert.equal(p1.status, 200);
    assert.equal(p1.json.total, expected);
    assert.equal(p1.json.page, 1);
    assert.equal(p1.json.limit, 2);
    assert.equal(p1.json.calls.length, 2);
    assert.equal(p1.json.has_more, expected > 2);
    assert.ok(p1.json.calls.every((c) => c.agent_emp_code === 'ZZ94-C1'));
    assert.ok(!('next_cursor' in p1.json), 'offset mode must not expose a misleading keyset cursor');

    const p2 = await api(
      'GET',
      '/v1/calls/coaching-queue?q=ZZ94-C1&page=2&limit=2',
      { token }
    );
    assert.equal(p2.status, 200);
    assert.equal(p2.json.total, expected, 'the same filter has one stable exact total');
    assert.ok(
      p2.json.calls.every((c) => !p1.json.calls.some((first) => first.id === c.id)),
      'page two must not repeat page one rows'
    );

    const none = await api(
      'GET',
      '/v1/calls/coaching-queue?q=definitely-no-such-coaching-row&page=1&limit=2',
      { token }
    );
    assert.equal(none.status, 200);
    assert.equal(none.json.total, 0);
    assert.deepEqual(none.json.calls, []);

    const legacy = await api(
      'GET',
      '/v1/calls/coaching-queue?q=ZZ94-C1&limit=1',
      { token }
    );
    assert.equal(legacy.status, 200);
    assert.ok(!('total' in legacy.json), 'no page parameter preserves the cursor response');
    assert.equal(legacy.json.calls.length, 1);
    assert.equal(legacy.json.has_more, expected > 1);
    assert.ok(legacy.json.next_cursor, 'cursor mode still returns its continuation token');
  });

  it('coaching call-type, flagger and feedback filters share exact-count and cursor scope', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const marker = `Coaching Filter ${RUN}`;
    const customer = await insCustomer(marker, ids.agentC, ids.branch);
    const awaiting = await insCall(ids.agentC, customer, { type: 'outgoing', dur: 95 });
    const reviewed = await insCall(ids.agentC, customer, { type: 'incoming', dur: 125 });
    await flagDirect(awaiting, ids.admin);
    await flagDirect(reviewed, ids.manager);
    await adminPool.query(
      `INSERT INTO anvatrix.call_notes
         (tenant_id, call_log_id, author_user_id, note_type, body)
       VALUES ($1, $2, $3, 'manager_feedback', 'Reviewed')`,
      [ids.tenant, reviewed, ids.manager]
    );
    t.after(async () => {
      await adminPool.query(
        'DELETE FROM anvatrix.call_logs WHERE id = ANY($1::uuid[])',
        [[awaiting, reviewed]]
      );
      await adminPool.query('DELETE FROM anvatrix.customers WHERE id = $1', [customer]);
    });

    const expectedAwaiting = Number((await adminPool.query(
      `SELECT count(*) AS n
         FROM anvatrix.call_logs cl
        WHERE cl.tenant_id = $1
          AND cl.id = $2
          AND cl.is_important = TRUE
          AND cl.call_type = 'outgoing'
          AND cl.flagged_by = $3
          AND NOT EXISTS (
            SELECT 1 FROM anvatrix.call_notes n
             WHERE n.tenant_id = cl.tenant_id
               AND n.call_log_id = cl.id
               AND n.note_type = 'manager_feedback'
          )`,
      [ids.tenant, awaiting, ids.admin]
    )).rows[0].n);
    assert.equal(expectedAwaiting, 1, 'fixture has one awaiting-feedback call');

    const token = mint(ids.admin, { role: 'admin' });
    const search = encodeURIComponent(marker);
    const awaitingQuery =
      `q=${search}&call_type=outgoing&flagged_by_id=${ids.admin}` +
      '&feedback_state=awaiting_feedback';
    const exact = await api(
      'GET',
      `/v1/calls/coaching-queue?${awaitingQuery}&page=1&limit=50`,
      { token }
    );
    assert.equal(exact.status, 200);
    assert.equal(exact.json.total, expectedAwaiting);
    assert.deepEqual(exact.json.calls.map((call) => call.id), [awaiting]);

    const cursor = await api(
      'GET',
      `/v1/calls/coaching-queue?${awaitingQuery}&limit=1`,
      { token }
    );
    assert.equal(cursor.status, 200);
    assert.ok(!('total' in cursor.json), 'cursor mode keeps its keyset response contract');
    assert.deepEqual(cursor.json.calls.map((call) => call.id), [awaiting]);

    const reviewedExact = await api(
      'GET',
      `/v1/calls/coaching-queue?q=${search}&call_type=incoming` +
        `&flagged_by_id=${ids.manager}&feedback_state=has_feedback&page=1&limit=50`,
      { token }
    );
    assert.equal(reviewedExact.status, 200);
    assert.equal(reviewedExact.json.total, 1);
    assert.deepEqual(reviewedExact.json.calls.map((call) => call.id), [reviewed]);

    const options = await api('GET', '/v1/calls/coaching-queue/filter-options', { token });
    assert.equal(options.status, 200);
    assert.ok(options.json.branches.some((item) => item.id === ids.branch));
    assert.ok(options.json.agents.some((item) => item.id === ids.agentC));
    assert.ok(options.json.flaggers.some((item) => item.id === ids.admin));
    assert.ok(options.json.flaggers.some((item) => item.id === ids.manager));
  });

  it('coaching-queue is branch-scoped: a manager sees only their branch’s flagged calls', async (t) => {
    if (!coachingReady) return t.skip('coaching not migrated');
    const branchCall = await insCall(ids.agentC, ids.c2); // agentC is in the manager's branch
    const otherCall = await insCall(ids.agentA, ids.c1); // agentA is branchless → outside the manager
    await flagDirect(branchCall, ids.manager);
    await flagDirect(otherCall, ids.admin);
    const res = await api('GET', '/v1/calls/coaching-queue', { token: mgrTok() });
    assert.equal(res.status, 200);
    const idsInQueue = res.json.calls.map((c) => c.id);
    assert.ok(idsInQueue.includes(branchCall), 'manager sees their branch call');
    assert.ok(!idsInQueue.includes(otherCall), 'manager does NOT see a non-branch agent’s flagged call');
  });
});

// ── Employee identity — employee identity on the Call report (additive fields) ────────────
describe('Call report carries agent_emp_code + agent_branch_name', () => {
  it('maps recording filters safely when the recordings table is ready or absent', () => {
    const readyClause = callsRouteTest.callReportRecordingStateClause('ready', true);
    const noneClause = callsRouteTest.callReportRecordingStateClause('none', true);
    assert.match(readyClause, /EXISTS[\s\S]+call_recordings[\s\S]+status = 'active'/);
    assert.match(noneClause, /NOT EXISTS[\s\S]+call_recordings[\s\S]+status = 'active'/);

    assert.equal(
      callsRouteTest.callReportRecordingStateClause('ready', false),
      'FALSE',
      'without the migration no call may be reported as recording-ready'
    );
    assert.equal(
      callsRouteTest.callReportRecordingStateClause('none', false),
      '',
      'without the migration every scoped call truthfully belongs to the none bucket'
    );
  });

  it('/v1/calls/report rows carry the agent’s code + branch (null-safe for branchless)', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const res = await api('GET', '/v1/calls/report', { token: mint(ids.admin, { role: 'admin' }) });
    assert.equal(res.status, 200);
    assert.ok(res.json.calls.length > 0, 'fixtures put calls in scope');
    for (const c of res.json.calls) {
      assert.ok('agent_emp_code' in c, 'every report row has the agent_emp_code key');
      assert.ok('agent_branch_name' in c, 'every report row has the agent_branch_name key');
    }
    // agentC (branch) narrows deterministically past the 5-row test page size.
    const byAgent = await api('GET', `/v1/calls/report?agent_id=${ids.agentC}`,
      { token: mint(ids.admin, { role: 'admin' }) });
    assert.equal(byAgent.status, 200);
    assert.ok(byAgent.json.calls.length > 0, 'agentC has calls');
    assert.equal(byAgent.json.calls[0].agent_emp_code, 'ZZ94-C1');
    assert.equal(byAgent.json.calls[0].agent_branch_name, 'ZZ94 Branch');
  });

  it('/v1/calls/report exact page mode returns total/page/limit and preserves cursor mode', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const token = mint(ids.admin, { role: 'admin' });
    const expected = Number((await adminPool.query(
      `SELECT count(*) AS n
         FROM anvatrix.call_logs cl
         LEFT JOIN anvatrix.customers cu ON cu.id = cl.customer_id
        WHERE cl.tenant_id = $1 AND cu.name ILIKE '%Cust Three%'`,
      [ids.tenant]
    )).rows[0].n);
    assert.ok(expected >= 6, 'the report fixture has enough matching calls for multiple pages');

    const p1 = await api(
      'GET',
      '/v1/calls/report?q=Cust%20Three&page=1&limit=2',
      { token }
    );
    assert.equal(p1.status, 200);
    assert.equal(p1.json.total, expected);
    assert.equal(p1.json.page, 1);
    assert.equal(p1.json.limit, 2);
    assert.equal(p1.json.calls.length, 2);
    assert.equal(p1.json.has_more, true);
    assert.ok(p1.json.calls.every((c) => c.customer_name === 'Cust Three'));
    assert.ok(!('next_cursor' in p1.json));

    const p2 = await api(
      'GET',
      '/v1/calls/report?q=Cust%20Three&page=2&limit=2',
      { token }
    );
    assert.equal(p2.status, 200);
    assert.equal(p2.json.total, expected);
    assert.ok(
      p2.json.calls.every((c) => !p1.json.calls.some((first) => first.id === c.id)),
      'offset pages use the stable occurred_at/id order'
    );

    const legacy = await api(
      'GET',
      '/v1/calls/report?q=Cust%20Three&limit=2',
      { token }
    );
    assert.equal(legacy.status, 200);
    assert.ok(!('total' in legacy.json), 'omitting page keeps the existing keyset shape');
    assert.equal(legacy.json.calls.length, 2);
    assert.equal(legacy.json.has_more, true);
    assert.ok(legacy.json.next_cursor?.before && legacy.json.next_cursor?.before_id);

    const manager = await api(
      'GET',
      '/v1/calls/report?page=1&limit=200',
      { token: mint(ids.manager, { role: 'manager', branchId: ids.branch }) }
    );
    assert.equal(manager.status, 200);
    assert.equal(manager.json.total, manager.json.calls.length);
    assert.ok(
      manager.json.calls.every((c) => c.agent_branch_name === 'ZZ94 Branch'),
      'the exact count and rows preserve the manager branch scope'
    );
  });

  it('applies duration, lead, and recording filters before the exact count and page query', async (t) => {
    if (!ready) return t.skip('call_logs/call_recordings not migrated');
    const token = mint(ids.admin, { role: 'admin' });
    const created = [
      await insCall(ids.agentA, null, { dur: 59 }),
      await insCall(ids.agentA, ids.c1, { dur: 60 }),
      await insCall(ids.agentA, ids.c1, { dur: 300 }),
    ];
    await insRecording(created[1], ids.agentA, ids.c1, 'active');
    await insRecording(created[2], ids.agentA, ids.c1, 'pending');
    t.after(async () => {
      await adminPool.query(
        'DELETE FROM anvatrix.call_recordings WHERE call_log_id = ANY($1::uuid[])',
        [created]
      );
      await adminPool.query(
        'DELETE FROM anvatrix.call_logs WHERE id = ANY($1::uuid[])',
        [created]
      );
    });

    const cases = [
      {
        query: 'duration_bucket=under_1m',
        predicate: 'cl.duration_seconds < 60',
        matches: (row) => row.duration_seconds < 60,
      },
      {
        query: 'duration_bucket=one_to_five_min',
        predicate: 'cl.duration_seconds >= 60 AND cl.duration_seconds < 300',
        matches: (row) => row.duration_seconds >= 60 && row.duration_seconds < 300,
      },
      {
        query: 'duration_bucket=five_plus_min',
        predicate: 'cl.duration_seconds >= 300',
        matches: (row) => row.duration_seconds >= 300,
      },
      {
        query: 'lead_state=linked',
        predicate: 'cl.customer_id IS NOT NULL',
        matches: (row) => row.customer_id != null,
      },
      {
        query: 'lead_state=not_linked',
        predicate: 'cl.customer_id IS NULL',
        matches: (row) => row.customer_id == null,
      },
      {
        query: 'recording_state=ready',
        predicate: `EXISTS (
          SELECT 1 FROM anvatrix.call_recordings rf
           WHERE rf.tenant_id = cl.tenant_id
             AND rf.call_log_id = cl.id
             AND rf.status = 'active'
        )`,
        matches: (row) => row.recording_status === 'active',
      },
      {
        query: 'recording_state=none',
        predicate: `NOT EXISTS (
          SELECT 1 FROM anvatrix.call_recordings rf
           WHERE rf.tenant_id = cl.tenant_id
             AND rf.call_log_id = cl.id
             AND rf.status = 'active'
        )`,
        matches: (row) => row.recording_status !== 'active',
      },
    ];

    for (const testCase of cases) {
      const expected = Number((await adminPool.query(
        `SELECT count(*)::int AS n
           FROM anvatrix.call_logs cl
          WHERE cl.tenant_id = $1 AND ${testCase.predicate}`,
        [ids.tenant]
      )).rows[0].n);
      assert.ok(expected > 0, `${testCase.query} has a positive fixture`);

      const result = await api(
        'GET',
        `/v1/calls/report?${testCase.query}&page=1&limit=200`,
        { token }
      );
      assert.equal(result.status, 200, testCase.query);
      assert.equal(result.json.total, expected, `${testCase.query} count uses the filter`);
      assert.equal(result.json.calls.length, expected, `${testCase.query} rows match the count`);
      assert.ok(
        result.json.calls.every(testCase.matches),
        `${testCase.query} returned a row outside its filter`
      );
    }

    const combinedPredicate = `
      cl.duration_seconds >= 60 AND cl.duration_seconds < 300
      AND cl.customer_id IS NOT NULL
      AND EXISTS (
        SELECT 1 FROM anvatrix.call_recordings rf
         WHERE rf.tenant_id = cl.tenant_id
           AND rf.call_log_id = cl.id
           AND rf.status = 'active'
      )`;
    const combinedExpected = Number((await adminPool.query(
      `SELECT count(*)::int AS n
         FROM anvatrix.call_logs cl
        WHERE cl.tenant_id = $1 AND ${combinedPredicate}`,
      [ids.tenant]
    )).rows[0].n);
    assert.ok(combinedExpected >= 2, 'combined filter spans more than one exact page');

    const combinedPath = [
      '/v1/calls/report?duration_bucket=one_to_five_min',
      'lead_state=linked',
      'recording_state=ready',
    ].join('&');
    const p1 = await api('GET', `${combinedPath}&page=1&limit=1`, { token });
    const p2 = await api('GET', `${combinedPath}&page=2&limit=1`, { token });
    assert.equal(p1.status, 200);
    assert.equal(p2.status, 200);
    assert.equal(p1.json.total, combinedExpected);
    assert.equal(p2.json.total, combinedExpected, 'page two reuses the same combined exact count');
    assert.equal(p1.json.calls.length, 1);
    assert.equal(p2.json.calls.length, 1);
    assert.notEqual(p1.json.calls[0].id, p2.json.calls[0].id);
    for (const row of [...p1.json.calls, ...p2.json.calls]) {
      assert.ok(row.duration_seconds >= 60 && row.duration_seconds < 300);
      assert.ok(row.customer_id != null);
      assert.equal(row.recording_status, 'active');
    }
  });

  it('/v1/calls/report/summary by_agent rows carry agent_emp_code', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const res = await api('GET', '/v1/calls/report/summary', { token: mint(ids.admin, { role: 'admin' }) });
    assert.equal(res.status, 200);
    const rowC = res.json.by_agent.find((a) => a.agent_id === ids.agentC);
    // agentC's fixture calls are dated 2026-06-18 — inside the default 30-day window only around
    // that date, so tolerate absence of the ROW but never of the FIELD contract.
    if (rowC) assert.equal(rowC.agent_emp_code, 'ZZ94-C1');
    for (const a of res.json.by_agent) {
      assert.ok('agent_emp_code' in a, 'every by_agent row has the agent_emp_code key');
    }
    // The recent (now-dated) fixture call by agentA guarantees at least one row in the window.
    const rowA = res.json.by_agent.find((a) => a.agent_id === ids.agentA);
    assert.ok(rowA, 'agentA has an in-window call (the Day-95 recent fixture)');
    assert.equal(rowA.agent_emp_code, 'ZZ94-A1');
  });

  it('missed KPI excludes a same-day miss after any team employee connects a callback', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const now = new Date();
    const missedAt = new Date(now.getTime() - 120000);
    const callbackAt = new Date(now.getTime() - 60000);
    const marker = `zz94-callback-${RUN}`;
    t.after(async () => {
      await adminPool.query(
        `DELETE FROM anvatrix.call_logs WHERE tenant_id = $1 AND device_install_id = $2`,
        [ids.tenant, marker]
      );
    });
    const dayParts = Object.fromEntries(new Intl.DateTimeFormat('en', {
      timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
    }).formatToParts(now).filter((p) => p.type !== 'literal').map((p) => [p.type, p.value]));
    const day = `${dayParts.year}-${dayParts.month}-${dayParts.day}`;
    // Snapshot BEFORE the fixture so the total assertions are deltas — immune to whatever
    // today-dated rows earlier tests in this run left for these run-scoped agents.
    const pre = await api(
      'GET',
      `/v1/calls/report/summary?from=${day}&to=${day}`,
      { token: mint(ids.admin, { role: 'admin' }) }
    );
    assert.equal(pre.status, 200);
    const preTotal = (agentId) =>
      pre.json.by_agent.find((a) => a.agent_id === agentId)?.total ?? 0;
    const preTotalA = preTotal(ids.agentA);
    const preTotalB = preTotal(ids.agentB);
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs
         (tenant_id, agent_user_id, device_install_id, device_call_id, raw_number,
          phone_e164, call_type, occurred_at, duration_seconds)
       VALUES
         ($1,$2,$4,$5,'+91 98765 43210','+919876543210','missed',$6,0),
         ($1,$3,$4,$7,'+91 98765 43210','+919876543210','outgoing',$8,35)`,
      [
        ids.tenant, ids.agentA, ids.agentB, marker, `${marker}-miss`, missedAt,
        `${marker}-callback`, callbackAt,
      ]
    );
    const res = await api(
      'GET',
      `/v1/calls/report/summary?from=${day}&to=${day}`,
      { token: mint(ids.admin, { role: 'admin' }) }
    );
    assert.equal(res.status, 200);
    const agent = res.json.by_agent.find((a) => a.agent_id === ids.agentA);
    assert.ok(agent, 'employee summary row exists');
    assert.equal(agent.missed, 0, 'resolved same-day miss leaves the Missed KPI');
    // Owner rule (2026-07-22): the resolved miss vanishes from `total` too — its callback row is
    // the counted one, so it must not resurface in the client-derived "Other" bucket.
    assert.equal(agent.total, preTotalA, 'resolved same-day miss adds nothing to total');
    const callbackAgent = res.json.by_agent.find((a) => a.agent_id === ids.agentB);
    assert.ok(callbackAgent?.outgoing >= 1, 'the other employee keeps the callback as outgoing');
    assert.equal(callbackAgent.total, preTotalB + 1, 'the callback row itself stays counted');
  });

  it('does not cross-resolve private/blank-number missed calls', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const now = new Date();
    const missedAt = new Date(now.getTime() - 120000);
    const callbackAt = new Date(now.getTime() - 60000);
    const marker = `zz94-private-${RUN}`;
    t.after(async () => {
      await adminPool.query(
        `DELETE FROM anvatrix.call_logs WHERE tenant_id = $1 AND device_install_id = $2`,
        [ids.tenant, marker]
      );
    });
    const dayParts = Object.fromEntries(new Intl.DateTimeFormat('en', {
      timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
    }).formatToParts(now).filter((p) => p.type !== 'literal').map((p) => [p.type, p.value]));
    const day = `${dayParts.year}-${dayParts.month}-${dayParts.day}`;
    const pre = await api(
      'GET',
      `/v1/calls/report/summary?agent_id=${ids.agentA}&from=${day}&to=${day}`,
      { token: mint(ids.admin, { role: 'admin' }) }
    );
    assert.equal(pre.status, 200);
    const preTotalA = pre.json.by_agent.find((a) => a.agent_id === ids.agentA)?.total ?? 0;
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs
         (tenant_id, agent_user_id, device_install_id, device_call_id, raw_number,
          phone_e164, call_type, occurred_at, duration_seconds)
       VALUES
         ($1,$2,$4,$5,'Private',NULL,'missed',$6,0),
         ($1,$3,$4,$7,'Private',NULL,'outgoing',$8,35)`,
      [
        ids.tenant, ids.agentA, ids.agentB, marker, `${marker}-miss`, missedAt,
        `${marker}-callback`, callbackAt,
      ]
    );
    const res = await api(
      'GET',
      `/v1/calls/report/summary?agent_id=${ids.agentA}&from=${day}&to=${day}`,
      { token: mint(ids.admin, { role: 'admin' }) }
    );
    assert.equal(res.status, 200);
    const agent = res.json.by_agent.find((a) => a.agent_id === ids.agentA);
    assert.ok(agent, 'employee summary row exists');
    assert.equal(agent.missed, 1, 'private calls remain unresolved without a stable number');
    // An UNRESOLVED miss is real pending work — it must stay in total (only resolved ones vanish).
    assert.equal(agent.total, preTotalA + 1, 'unresolved miss stays counted in total');
  });

  // Owner rules 2026-07-22: rejected behaves exactly like missed (same-day callback resolves it
  // out of the report), blocked is its own always-counted bucket, and there is NO Other —
  // total must equal incoming + outgoing + missed + blocked on every row.
  it('rejected resolves like missed; blocked is its own always-counted bucket', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const now = new Date();
    const rejectedAt = new Date(now.getTime() - 180000);
    const callbackAt = new Date(now.getTime() - 120000);
    const blockedAt = new Date(now.getTime() - 60000);
    const marker = `zz94-rejblk-${RUN}`;
    t.after(async () => {
      await adminPool.query(
        `DELETE FROM anvatrix.call_logs WHERE tenant_id = $1 AND device_install_id = $2`,
        [ids.tenant, marker]
      );
    });
    const dayParts = Object.fromEntries(new Intl.DateTimeFormat('en', {
      timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit',
    }).formatToParts(now).filter((p) => p.type !== 'literal').map((p) => [p.type, p.value]));
    const day = `${dayParts.year}-${dayParts.month}-${dayParts.day}`;
    const pre = await api(
      'GET',
      `/v1/calls/report/summary?from=${day}&to=${day}`,
      { token: mint(ids.admin, { role: 'admin' }) }
    );
    assert.equal(pre.status, 200);
    const preRow = (agentId) =>
      pre.json.by_agent.find((a) => a.agent_id === agentId)
        ?? { total: 0, missed: 0, blocked: 0 };
    const preA = preRow(ids.agentA);
    const preB = preRow(ids.agentB);
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs
         (tenant_id, agent_user_id, device_install_id, device_call_id, raw_number,
          phone_e164, call_type, occurred_at, duration_seconds)
       VALUES
         ($1,$2,$4,$5,'+91 98765 00011','+919876500011','rejected',$6,0),
         ($1,$3,$4,$7,'+91 98765 00011','+919876500011','outgoing',$8,40),
         ($1,$2,$4,$9,'+91 98765 00022','+919876500022','rejected',$6,0),
         ($1,$2,$4,$10,'+91 98765 00033','+919876500033','blocked',$11,0)`,
      [
        ids.tenant, ids.agentA, ids.agentB, marker,
        `${marker}-rej-resolved`, rejectedAt,
        `${marker}-callback`, callbackAt,
        `${marker}-rej-open`,
        `${marker}-blocked`, blockedAt,
      ]
    );
    const res = await api(
      'GET',
      `/v1/calls/report/summary?from=${day}&to=${day}`,
      { token: mint(ids.admin, { role: 'admin' }) }
    );
    assert.equal(res.status, 200);
    const agent = res.json.by_agent.find((a) => a.agent_id === ids.agentA);
    assert.ok(agent, 'employee summary row exists');
    assert.equal(agent.missed, preA.missed + 1, 'only the UNRESOLVED rejected counts as missed');
    assert.equal(agent.blocked, preA.blocked + 1, 'blocked call lands in its own bucket');
    assert.equal(
      agent.total, preA.total + 2,
      'total gains the open rejected + the blocked; the resolved rejected vanishes'
    );
    const callbackAgent = res.json.by_agent.find((a) => a.agent_id === ids.agentB);
    assert.equal(callbackAgent.total, preB.total + 1, 'the callback row itself stays counted');
    for (const row of res.json.by_agent) {
      assert.equal(
        row.total, row.incoming + row.outgoing + row.missed + row.blocked,
        `no Other: total reconciles exactly for agent ${row.agent_id}`
      );
    }
    assert.equal(
      res.json.totals.total,
      res.json.totals.incoming + res.json.totals.outgoing
        + res.json.totals.missed + res.json.totals.blocked,
      'grand totals reconcile with no Other'
    );
  });

  // Owner rule 22-Jul-2026: a plain agent ('user') gets the web Call report SELF-scoped —
  // callVisibilityClause pins every aggregate/row to their own calls and stray agent/branch
  // params are ignored, never honored.
  it('a plain agent gets the report self-scoped; probes for others are ignored', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const own = await api(
      'GET', '/v1/calls/report/summary?from=2026-06-01&to=2026-06-30',
      { token: mint(ids.agentA) }
    );
    assert.equal(own.status, 200);
    assert.ok(own.json.by_agent.length >= 1, 'agent sees their own summary row');
    assert.ok(
      own.json.by_agent.every((a) => a.agent_id === ids.agentA),
      'every summary row is the agent themselves'
    );

    const probed = await api(
      'GET',
      `/v1/calls/report/summary?agent_id=${ids.agentB}&from=2026-06-01&to=2026-06-30`,
      { token: mint(ids.agentA) }
    );
    assert.equal(probed.status, 200);
    assert.ok(
      probed.json.by_agent.every((a) => a.agent_id === ids.agentA),
      'a foreign agent_id param never widens the scope'
    );

    const list = await api(
      'GET', '/v1/calls/report?page=1&from=2026-06-01&to=2026-06-30',
      { token: mint(ids.agentA) }
    );
    assert.equal(list.status, 200);
    assert.ok(list.json.calls.length >= 1, 'agent sees their own call rows');

    const exported = await api(
      'GET', '/v1/calls/report/export?from=2026-06-01&to=2026-06-30',
      { token: mint(ids.agentA) }
    );
    assert.equal(exported.status, 200, 'agent can export their own calls CSV');
  });

  // 2026-07-22 — the phone's Recordings KPI unions server truth: sync-status must expose the
  // agent's device_call_ids whose recording is ACTIVE (and never pending/failed ones).
  it('sync-status exposes active-recording device_call_ids to their own agent', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const st = await api(
      'GET', '/v1/calls/sync-status?since_ms=1',
      { token: mint(ids.agentA) }
    );
    assert.equal(st.status, 200);
    assert.ok(Array.isArray(st.json.recorded_device_call_ids));
    const l1Dc = (await adminPool.query(
      'SELECT device_call_id FROM anvatrix.call_logs WHERE id = $1', [ids.l1]
    )).rows[0].device_call_id;
    const l3Dc = (await adminPool.query(
      'SELECT device_call_id FROM anvatrix.call_logs WHERE id = $1', [ids.l3]
    )).rows[0].device_call_id;
    assert.ok(
      st.json.recorded_device_call_ids.includes(l1Dc),
      'the ACTIVE-recording call is exposed'
    );
    assert.ok(
      !st.json.recorded_device_call_ids.includes(l3Dc),
      'a pending (not yet playable) recording is NOT counted'
    );
  });

  it('rejects malformed report, summary, and coaching query inputs with deterministic 400s', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const token = mint(ids.admin, { role: 'admin' });
    const validBefore = encodeURIComponent(new Date().toISOString());
    const tooLongSearch = 'x'.repeat(81);
    const paths = [
      `/v1/calls/report?before=not-a-date&before_id=${ids.l1}`,
      `/v1/calls/report?before=${validBefore}`,
      `/v1/calls/report?before_id=${ids.l1}`,
      '/v1/calls/report?agent_id=not-a-uuid',
      '/v1/calls/report?branch_id=not-a-uuid',
      '/v1/calls/report?call_type=sideways',
      '/v1/calls/report?duration_bucket=forever',
      '/v1/calls/report?lead_state=maybe',
      '/v1/calls/report?recording_state=pending',
      '/v1/calls/report?from=2026-02-30',
      `/v1/calls/report?q=${tooLongSearch}`,
      '/v1/calls/report?page=0',
      '/v1/calls/report?page=1&limit=201',
      `/v1/calls/report?page=1&before=${validBefore}&before_id=${ids.l1}`,
      '/v1/calls/report?unknown_filter=1',
      '/v1/calls/report/summary?to=2026-13-01',
      '/v1/calls/report/summary?agent_id=not-a-uuid',
      `/v1/calls/coaching-queue?before=bad&before_id=${ids.l1}`,
      `/v1/calls/coaching-queue?q=${tooLongSearch}`,
      '/v1/calls/coaching-queue?page=0',
      '/v1/calls/coaching-queue?page=1&limit=201',
      `/v1/calls/coaching-queue?page=1&before=${validBefore}&before_id=${ids.l1}`,
      '/v1/calls/coaching-queue?from=2026-04-31',
      '/v1/calls/coaching-queue?call_type=sideways',
      '/v1/calls/coaching-queue?flagged_by_id=not-a-uuid',
      '/v1/calls/coaching-queue?feedback_state=unknown',
      '/v1/calls/coaching-queue?unknown_filter=1',
    ];
    for (const path of paths) {
      const r = await api('GET', path, { token });
      assert.equal(r.status, 400, `${path} must not 500 or silently broaden the query`);
      assert.equal(r.json.error, 'invalid_query');
    }
  });

  it('accepts every extended call type as an exact report filter without a DB migration', async (t) => {
    if (!ready) return t.skip('call_logs not migrated');
    const token = mint(ids.admin, { role: 'admin' });
    // SELECT filtering can validate the API protocol against the pre-migration test database:
    // no fixture row needs to violate its older call_type CHECK constraint.
    for (const type of ['rejected', 'blocked', 'voicemail', 'unknown']) {
      const r = await api('GET', `/v1/calls/report?call_type=${type}`, { token });
      assert.equal(r.status, 200, `${type} is a supported exact filter`);
      assert.deepEqual(r.json.calls, []);
    }
  });
});
