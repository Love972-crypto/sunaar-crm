// ============================================================================
// GPStacking Phase 3 — live tracking board + history/reports endpoints (HTTP, live Neon).
// ============================================================================
// zzmvrep- prefix. Seeds requests + sessions across two branches via adminPool; drives /live, /reports,
// /reports/export over HTTP. Needs NODE_ENV=test. SELF-SKIPS until movement_sessions is migrated.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzmvrep-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'movement_sessions not migrated yet — run: npm run migrate:rls';

let ready = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, brA: null, brB: null };
const seeded = { emp1: null, emp2: null, emp3: null, mgrA: null, admin: null };

async function api(method, path, { token } = {}) {
  const h = {};
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h });
  const ct = res.headers.get('content-type') || '';
  const text = await res.text();
  let json = null;
  if (ct.includes('application/json') && text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json, text, ct };
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['movement_points', 'movement_stops', 'movement_activity_log', 'movement_access_log',
    'movement_sessions', 'movement_requests', 'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkBranch() {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude)
     VALUES ($1,$2,$3,12.97,77.59) RETURNING id`,
    [ids.tenant, `${SLUG}-br${seq}`, `ZZMR${seq}`]
  )).rows[0].id;
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9240${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zzmr.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role,
    name: `u${seq}`, email: `${SLUG}-u${seq}@zzmr.invalid`, token_version: 1 });
  return { id, token };
}

async function mkRequest(userId, branchId, status, purpose = 'Field visit for reporting') {
  return (await adminPool.query(
    `INSERT INTO anvatrix.movement_requests (tenant_id, requested_by_user_id, branch_id, purpose, status)
     VALUES ($1,$2,$3,$4,$5) RETURNING id`,
    [ids.tenant, userId, branchId, purpose, status]
  )).rows[0].id;
}

async function mkSession(userId, branchId, requestId, status) {
  const sid = (await adminPool.query(
    `INSERT INTO anvatrix.movement_sessions
       (tenant_id, request_id, user_id, branch_id, branch_lat, branch_lng, status,
        point_count, distance_m, max_distance_from_branch_m, started_at, ended_at)
     VALUES ($1,$2,$3,$4,12.97,77.59,$5,3,1200,900, now() - interval '1 hour',
             CASE WHEN $5='active' THEN NULL ELSE now() END) RETURNING id`,
    [ids.tenant, requestId, userId, branchId, status]
  )).rows[0].id;
  await adminPool.query(
    `INSERT INTO anvatrix.movement_points (tenant_id, movement_id, user_id, device_point_id, recorded_at, lat, lng)
     VALUES ($1,$2,$3,0, now(), 12.975, 77.595)`,
    [ids.tenant, sid, userId]
  );
  return sid;
}

before(async () => {
  const present = (await adminPool.query("SELECT to_regclass('anvatrix.movement_sessions') AS t")).rows[0].t != null;
  ready = present;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZMV Reports', `${SLUG}@zzmr.invalid`]
  )).rows[0].id;
  ids.brA = await mkBranch();
  ids.brB = await mkBranch();

  seeded.mgrA = await mkUser({ role: 'manager', branchId: ids.brA });
  seeded.admin = await mkUser({ role: 'admin' });

  // brA: emp1 approved + ACTIVE trip; emp2 approved + COMPLETED trip; a pending request (no session).
  seeded.emp1 = await mkUser({ branchId: ids.brA });
  const r1 = await mkRequest(seeded.emp1.id, ids.brA, 'approved');
  await mkSession(seeded.emp1.id, ids.brA, r1, 'active');
  seeded.emp2 = await mkUser({ branchId: ids.brA });
  const r2 = await mkRequest(seeded.emp2.id, ids.brA, 'approved');
  await mkSession(seeded.emp2.id, ids.brA, r2, 'completed');
  const empPending = await mkUser({ branchId: ids.brA });
  await mkRequest(empPending.id, ids.brA, 'pending', '=formula injection attempt');

  // brB: emp3 approved + ACTIVE trip.
  seeded.emp3 = await mkUser({ branchId: ids.brB });
  const r3 = await mkRequest(seeded.emp3.id, ids.brB, 'approved');
  await mkSession(seeded.emp3.id, ids.brB, r3, 'active');

  // Force the primary sort key to tie so the HTTP assertion below exercises
  // the required stable request-id tiebreaker.
  await adminPool.query(
    `UPDATE anvatrix.movement_requests
        SET created_at='2026-07-10T10:00:00Z'
      WHERE tenant_id=$1`,
    [ids.tenant]
  );

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

describe('GPStacking Phase 3 — live board + reports', () => {
  it('/live is branch-scoped: admin sees all active, a branch manager sees only their branch', async (t) => {
    if (!ready) return t.skip(SKIP);
    const all = await api('GET', '/v1/movement/live', { token: seeded.admin.token });
    assert.equal(all.status, 200, JSON.stringify(all.json));
    assert.ok(Number.isFinite(Date.parse(all.json.server_time)), 'live board includes server time for freshness');
    const users = all.json.active.map((x) => x.user_id);
    assert.ok(users.includes(seeded.emp1.id), 'admin sees the brA active trip');
    assert.ok(users.includes(seeded.emp3.id), 'admin sees the brB active trip');
    // the latest point is projected for the map marker.
    const one = all.json.active.find((x) => x.user_id === seeded.emp1.id);
    assert.ok(one.last_lat != null && one.last_lng != null, 'the marker position is present');
    assert.ok(Object.hasOwn(one, 'collector_state'), 'live board carries the native collector lifecycle');
    assert.ok(Object.hasOwn(one, 'collector_failure_code'));
    assert.ok(Object.hasOwn(one, 'collector_started_at'));
    assert.ok(Object.hasOwn(one, 'collector_last_heartbeat_at'));

    const repeat = await api('GET', '/v1/movement/live', { token: seeded.admin.token });
    assert.equal(repeat.status, 200, JSON.stringify(repeat.json));
    const auditCount = Number((await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.movement_access_log
        WHERE tenant_id=$1 AND accessed_by_user_id=$2 AND action='view_live'`,
      [ids.tenant, seeded.admin.id]
    )).rows[0].n);
    assert.equal(auditCount, 1, 'repeat polling is audit-debounced per tenant/user/5 minutes');

    const mgr = await api('GET', '/v1/movement/live', { token: seeded.mgrA.token });
    assert.equal(mgr.status, 200);
    const mgrUsers = mgr.json.active.map((x) => x.user_id);
    assert.ok(mgrUsers.includes(seeded.emp1.id), 'the brA manager sees the brA active trip');
    assert.ok(!mgrUsers.includes(seeded.emp3.id), 'the brA manager does NOT see the brB active trip');
  });

  it('/reports paginates + filters by status and branch; count is accurate', async (t) => {
    if (!ready) return t.skip(SKIP);
    // admin, unfiltered → all 4 requests in the tenant.
    const all = await api('GET', '/v1/movement/reports?limit=50', { token: seeded.admin.token });
    assert.equal(all.status, 200, JSON.stringify(all.json));
    assert.equal(all.json.total, 4, 'four requests total');
    const stableIds = all.json.rows.map((row) => row.request_id);
    const expectedStableIds = [...stableIds].sort((a, b) => (a < b ? 1 : (a > b ? -1 : 0)));
    assert.deepEqual(stableIds, expectedStableIds, 'created-at ties use request id descending');

    // status=approved → the three approved ones (the pending is excluded).
    const approved = await api('GET', '/v1/movement/reports?status=approved', { token: seeded.admin.token });
    assert.equal(approved.json.total, 3);

    // Current clients can combine independent request + latest-trip predicates.
    const approvedActive = await api(
      'GET',
      '/v1/movement/reports?request_status=approved&trip_status=active',
      { token: seeded.admin.token }
    );
    assert.equal(approvedActive.status, 200, JSON.stringify(approvedActive.json));
    assert.equal(approvedActive.json.total, 2);
    assert.ok(approvedActive.json.rows.every((row) => (
      row.request_status === 'approved' && row.session_status === 'active'
    )));

    const approvedCompleted = await api(
      'GET',
      '/v1/movement/reports?request_status=approved&trip_status=completed',
      { token: seeded.admin.token }
    );
    assert.equal(approvedCompleted.status, 200, JSON.stringify(approvedCompleted.json));
    assert.equal(approvedCompleted.json.total, 1);
    assert.equal(approvedCompleted.json.rows[0].request_status, 'approved');
    assert.equal(approvedCompleted.json.rows[0].session_status, 'completed');

    const impossibleCombination = await api(
      'GET',
      '/v1/movement/reports?request_status=pending&trip_status=active',
      { token: seeded.admin.token }
    );
    assert.equal(impossibleCombination.status, 200, JSON.stringify(impossibleCombination.json));
    assert.equal(impossibleCombination.json.total, 0, 'COUNT and rows share both predicates');
    assert.deepEqual(impossibleCombination.json.rows, []);

    const invalidRequestStatus = await api(
      'GET',
      '/v1/movement/reports?request_status=active',
      { token: seeded.admin.token }
    );
    assert.equal(invalidRequestStatus.status, 400);
    const ambiguousLegacyStatus = await api(
      'GET',
      '/v1/movement/reports?status=approved&trip_status=active',
      { token: seeded.admin.token }
    );
    assert.equal(ambiguousLegacyStatus.status, 400);

    // Session lifecycle statuses are a separate, explicit filter namespace.
    const active = await api('GET', '/v1/movement/reports?status=active', { token: seeded.admin.token });
    assert.equal(active.status, 200, JSON.stringify(active.json));
    assert.equal(active.json.total, 2);
    assert.ok(active.json.rows.every((row) => row.session_status === 'active'));

    const completed = await api('GET', '/v1/movement/reports?status=completed', { token: seeded.admin.token });
    assert.equal(completed.status, 200, JSON.stringify(completed.json));
    assert.equal(completed.json.total, 1);
    assert.ok(completed.json.rows.every((row) => row.session_status === 'completed'));

    const pending = await api('GET', '/v1/movement/reports?status=pending', { token: seeded.admin.token });
    assert.equal(pending.status, 200, JSON.stringify(pending.json));
    assert.equal(pending.json.total, 1);
    assert.equal(pending.json.rows[0].request_status, 'pending');

    // a manager is scoped to their branch (brA has 3 requests: two approved + one pending).
    const mgr = await api('GET', '/v1/movement/reports', { token: seeded.mgrA.token });
    assert.equal(mgr.json.total, 3, 'the brA manager sees only brA requests');
    assert.ok(mgr.json.rows.every((r) => r.branch_id === ids.brA));

    // a completed trip carries its session rollup (distance/points) into the report row.
    const done = all.json.rows.find((r) => r.session_status === 'completed');
    assert.ok(done && done.distance_m > 0 && done.point_count > 0, 'the session rollup rides along');
  });

  it('/reports/export returns a CSV with a header + guards formula injection', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', '/v1/movement/reports/export', { token: seeded.admin.token });
    assert.equal(res.status, 200);
    assert.ok(res.ct.includes('text/csv'), 'served as CSV');
    assert.ok(res.text.startsWith('"Requested at","Employee code"'), 'has the header row');
    // the '=formula injection attempt' purpose is neutralised with a leading apostrophe.
    assert.ok(res.text.includes(`"'=formula injection attempt"`), 'formula-injection guard applied');

    const filtered = await api(
      'GET',
      '/v1/movement/reports/export?request_status=approved&trip_status=completed',
      { token: seeded.admin.token }
    );
    assert.equal(filtered.status, 200);
    assert.equal(filtered.text.trim().split('\n').length, 2, 'header plus the one matching row');
    assert.ok(filtered.text.includes('"approved","completed"'));
    assert.ok(!filtered.text.includes('formula injection attempt'));
  });
});
