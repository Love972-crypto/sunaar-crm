// ============================================================================
// GPStacking Phase 1 — movement request → approval workflow endpoints (HTTP, live Neon).
// ============================================================================
// zzmvreq- prefix (distinct from movement_rls.test.js's zzmvtest-), FK-safe teardown. SELF-SKIPS until
// movement_requests is migrated. Needs NODE_ENV=test (or `npm test`) so the write limiter is relaxed.
// Seeds via adminPool; drives via HTTP on an ephemeral app.listen — mirrors corrections.test.js.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { MOVEMENT_EVENTS } = require('../src/services/notify');

const PREFIX = 'zzmvreq-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'movement_requests not migrated yet — run: npm run migrate:rls';

let ready = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, brA: null, brB: null };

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

// tenantContext COMMITs on the response 'finish' event — a chained follow-up can race that commit.
// Poll (adminPool sees only committed rows) so a step never reads a half-committed write.
async function eventually(fn, tries = 60, gapMs = 20) {
  for (let i = 0; i < tries; i += 1) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, gapMs)); }
  return null;
}
const reqSeen = (id, status) => eventually(() => adminPool.query(
  status ? 'SELECT 1 FROM anvatrix.movement_requests WHERE id=$1 AND status=$2'
         : 'SELECT 1 FROM anvatrix.movement_requests WHERE id=$1',
  status ? [id, status] : [id]
).then((r) => r.rowCount > 0));
// A notification row for THIS request (filter by payload.movement_request_id — admins accumulate
// across tests in the shared tenant, so absolute counts are flaky).
const notifSeen = (id, eventType) => eventually(() => adminPool.query(
  `SELECT 1 FROM anvatrix.notifications WHERE tenant_id=$1 AND event_type=$2 AND payload->>'movement_request_id'=$3`,
  [ids.tenant, eventType, id]
).then((r) => r.rowCount > 0));

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['notifications', 'device_tokens', 'movement_points', 'movement_stops',
    'movement_activity_log', 'movement_access_log', 'movement_sessions', 'movement_requests',
    'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkBranch() {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude)
     VALUES ($1,$2,$3,12.97,77.59) RETURNING id`,
    [ids.tenant, `${SLUG}-br${seq}`, `ZZMVR${seq}`]
  )).rows[0].id;
}

async function mkUser({ role = 'user', branchId, reportingTo } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, reporting_to_user_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, reportingTo ?? null, role, `${SLUG}-u${seq}`,
     `9220${String(seq).padStart(6, '0')}`, `${SLUG}-u${seq}@zzmvr.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role,
    name: `u${seq}`, email: `${SLUG}-u${seq}@zzmvr.invalid`, token_version: 1 });
  return { id, token };
}

before(async () => {
  const present = (await adminPool.query("SELECT to_regclass('anvatrix.movement_requests') AS t")).rows[0].t != null;
  ready = present;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZMV Movement', `${SLUG}@zzmvr.invalid`]
  )).rows[0].id;
  ids.brA = await mkBranch();
  ids.brB = await mkBranch();
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

describe('GPStacking Phase 1 — movement request/approval', () => {
  it('happy path: employee requests → approver notified → admin approves → employee notified', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });

    const r = await api('POST', '/v1/movement/requests',
      { token: emp.token, body: { purpose: 'Client site visit — ABC Corp' } });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.status, 'pending');
    const id = r.json.id;
    await reqSeen(id);
    assert.ok(await notifSeen(id, MOVEMENT_EVENTS.requested), 'the approver got a movement_requested notification');

    const d = await api('POST', `/v1/movement/requests/${id}/decide`, { token: admin.token, body: { decision: 'approve' } });
    assert.equal(d.status, 200, JSON.stringify(d.json));
    assert.equal(d.json.status, 'approved');
    await reqSeen(id, 'approved');
    assert.ok(await notifSeen(id, MOVEMENT_EVENTS.decided), 'the employee got a movement_decided notification');
  });

  it('a branch manager can approve their own branch; a manager of ANOTHER branch cannot (404)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const mgrA = await mkUser({ role: 'manager', branchId: ids.brA });
    const mgrB = await mkUser({ role: 'manager', branchId: ids.brB });

    const r = await api('POST', '/v1/movement/requests', { token: emp.token, body: { purpose: 'Bank deposit run' } });
    const id = r.json.id;
    await reqSeen(id);

    const wrong = await api('POST', `/v1/movement/requests/${id}/decide`, { token: mgrB.token, body: { decision: 'approve' } });
    assert.equal(wrong.status, 404, 'out-of-branch manager gets 404 (not 403), so the id cannot be probed');

    const ok = await api('POST', `/v1/movement/requests/${id}/decide`, { token: mgrA.token, body: { decision: 'approve' } });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    assert.equal(ok.json.status, 'approved');
  });

  it('no self-approval — a manager cannot decide their OWN request (403)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mgr = await mkUser({ role: 'manager', branchId: ids.brA });
    const r = await api('POST', '/v1/movement/requests', { token: mgr.token, body: { purpose: 'Vendor meeting' } });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    await reqSeen(r.json.id);
    const d = await api('POST', `/v1/movement/requests/${r.json.id}/decide`, { token: mgr.token, body: { decision: 'approve' } });
    assert.equal(d.status, 403);
    assert.equal(d.json.error, 'cannot_approve_own_request');
  });

  it('reject requires a note; with a note it rejects', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const admin = await mkUser({ role: 'admin' });
    const r = await api('POST', '/v1/movement/requests', { token: emp.token, body: { purpose: 'Site inspection' } });
    const id = r.json.id;
    await reqSeen(id);

    const noNote = await api('POST', `/v1/movement/requests/${id}/decide`, { token: admin.token, body: { decision: 'reject' } });
    assert.equal(noNote.status, 400);
    assert.equal(noNote.json.error, 'note_required_on_reject');

    const rej = await api('POST', `/v1/movement/requests/${id}/decide`,
      { token: admin.token, body: { decision: 'reject', note: 'Not billable to this client' } });
    assert.equal(rej.status, 200, JSON.stringify(rej.json));
    assert.equal(rej.json.status, 'rejected');
  });

  it('super_admin (the owner) cannot file a movement request (403)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const owner = await mkUser({ role: 'super_admin', branchId: ids.brA });
    const r = await api('POST', '/v1/movement/requests', { token: owner.token, body: { purpose: 'anything' } });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'owner_cannot_request_movement');
  });

  it('a branchless employee cannot request (422 — no anchor branch)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: null });
    const r = await api('POST', '/v1/movement/requests', { token: emp.token, body: { purpose: 'field work' } });
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'no_branch_assigned');
  });

  it('an expected return without a planned departure is rejected', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const r = await api('POST', '/v1/movement/requests', {
      token: emp.token,
      body: {
        purpose: 'Customer visit',
        planned_end_at: '2026-07-10T17:30:00+05:30',
      },
    });
    assert.equal(r.status, 400, JSON.stringify(r.json));
    assert.equal(r.json.error, 'invalid_body');
  });

  it('a second pending request from the same employee is refused (409)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const r1 = await api('POST', '/v1/movement/requests', { token: emp.token, body: { purpose: 'First trip' } });
    assert.equal(r1.status, 201);
    await reqSeen(r1.json.id);
    const r2 = await api('POST', '/v1/movement/requests', { token: emp.token, body: { purpose: 'Second trip' } });
    assert.equal(r2.status, 409);
    assert.equal(r2.json.error, 'pending_request_exists');
  });

  it('an employee can cancel their OWN pending request', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const r = await api('POST', '/v1/movement/requests', { token: emp.token, body: { purpose: 'Trip to cancel' } });
    const id = r.json.id;
    await reqSeen(id);
    const c = await api('POST', `/v1/movement/requests/${id}/cancel`, { token: emp.token });
    assert.equal(c.status, 200, JSON.stringify(c.json));
    assert.equal(c.json.status, 'cancelled');
  });

  it('the approval queue is branch-scoped and shows the pending request', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.brA });
    const mgrA = await mkUser({ role: 'manager', branchId: ids.brA });
    const r = await api('POST', '/v1/movement/requests', { token: emp.token, body: { purpose: 'Queue visibility trip' } });
    const id = r.json.id;
    await reqSeen(id);
    const q = await api('GET', '/v1/movement/requests?status=pending&exclude_self=true', { token: mgrA.token });
    assert.equal(q.status, 200, JSON.stringify(q.json));
    assert.ok(q.json.requests.some((x) => x.id === id), 'the branch manager sees the branch request in the queue');
  });

  it('own_only keeps an admin employee self-service view private', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin', branchId: ids.brA });
    const other = await mkUser({ branchId: ids.brA });
    const marker = `Own-only ${RUN}-${seq}`;
    const mine = await api('POST', '/v1/movement/requests', {
      token: admin.token,
      body: { purpose: marker },
    });
    const theirs = await api('POST', '/v1/movement/requests', {
      token: other.token,
      body: { purpose: `${marker} other` },
    });
    assert.equal(mine.status, 201, JSON.stringify(mine.json));
    assert.equal(theirs.status, 201, JSON.stringify(theirs.json));
    await reqSeen(mine.json.id);
    await reqSeen(theirs.json.id);

    const q = await api(
      'GET',
      `/v1/movement/requests?own_only=true&search=${encodeURIComponent(marker)}`,
      { token: admin.token },
    );
    assert.equal(q.status, 200, JSON.stringify(q.json));
    assert.equal(q.json.total, 1);
    assert.deepEqual(q.json.requests.map((x) => x.id), [mine.json.id]);

    // Explicit false values must not be coerced through JavaScript truthiness.
    for (const falseValue of ['false', '0']) {
      const unscoped = await api(
        'GET',
        `/v1/movement/requests?own_only=${falseValue}&search=${encodeURIComponent(marker)}`,
        { token: admin.token },
      );
      assert.equal(unscoped.status, 200, JSON.stringify(unscoped.json));
      assert.equal(unscoped.json.total, 2, `own_only=${falseValue}`);
    }
  });

  it('terminal status paginates the Done bucket without pending rows', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const empA = await mkUser({ branchId: ids.brA });
    const empB = await mkUser({ branchId: ids.brA });
    const marker = `Terminal ${RUN}-${seq}`;
    const a = await api('POST', '/v1/movement/requests', {
      token: empA.token,
      body: { purpose: `${marker} approved` },
    });
    const b = await api('POST', '/v1/movement/requests', {
      token: empB.token,
      body: { purpose: `${marker} pending` },
    });
    assert.equal(a.status, 201, JSON.stringify(a.json));
    assert.equal(b.status, 201, JSON.stringify(b.json));
    await reqSeen(a.json.id);
    await reqSeen(b.json.id);
    const approved = await api('POST', `/v1/movement/requests/${a.json.id}/decide`, {
      token: admin.token,
      body: { decision: 'approve' },
    });
    assert.equal(approved.status, 200, JSON.stringify(approved.json));
    await reqSeen(a.json.id, 'approved');

    const q = await api(
      'GET',
      `/v1/movement/requests?status=terminal&search=${encodeURIComponent(marker)}&limit=1&page=1`,
      { token: admin.token },
    );
    assert.equal(q.status, 200, JSON.stringify(q.json));
    assert.equal(q.json.total, 1);
    assert.equal(q.json.requests.length, 1);
    assert.equal(q.json.requests[0].id, a.json.id);
    assert.notEqual(q.json.requests[0].status, 'pending');
  });
});
