// ============================================================================
// GPStacking Phase 4 — movement watcher sweeper + per-tenant settings (live Neon).
// ============================================================================
// zzmvwatch- prefix. The watcher tick() is called DIRECTLY (never start() → no timer). Settings drive
// over HTTP. Seeds via adminPool. Needs NODE_ENV=test. SELF-SKIPS until movement_sessions is migrated.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const watcher = require('../src/jobs/movementWatcherSweeper');

const PREFIX = 'zzmvwatch-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'movement_sessions not migrated yet — run: npm run migrate:rls';

let ready = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, br: null, admin: null, user: null };

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function eventually(fn, tries = 40, gapMs = 25) {
  for (let i = 0; i < tries; i += 1) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, gapMs)); }
  return null;
}
const alertSeen = (requestId, kind) => eventually(() => adminPool.query(
  `SELECT 1 FROM anvatrix.notifications
    WHERE tenant_id=$1 AND event_type='movement.tracking_alert'
      AND payload->>'movement_request_id'=$2 AND payload->>'kind'=$3`,
  [ids.tenant, requestId, kind]
).then((r) => r.rowCount > 0));

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['movement_points', 'movement_stops', 'movement_activity_log', 'movement_access_log',
    'movement_sessions', 'movement_requests', 'movement_settings', 'attendance_records', 'notifications',
    'device_tokens', 'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9250${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zzmw.invalid`, FAKE_HASH]
  )).rows[0].id;
  return { id, token: signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role, name: `u${seq}`, email: `${SLUG}-u${seq}@zzmw.invalid`, token_version: 1 }) };
}

async function mkAttendance(userId, { closed }) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date, punch_in_at, punch_out_at)
     VALUES ($1,$2,$3, CURRENT_DATE, now() - interval '3 hours', ${closed ? 'now()' : 'NULL'}) RETURNING id`,
    [ids.tenant, userId, ids.br]
  )).rows[0].id;
}

async function mkRequest(userId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.movement_requests (tenant_id, requested_by_user_id, branch_id, purpose, status)
     VALUES ($1,$2,$3,'Watcher trip','approved') RETURNING id`,
    [ids.tenant, userId, ids.br]
  )).rows[0].id;
}

// startedAgoMin: how long ago the trip started; attendanceId links the parent (null = unlinked).
async function mkSession(userId, requestId, { attendanceId = null, startedAgoMin = 1 } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.movement_sessions
       (tenant_id, request_id, user_id, branch_id, attendance_record_id, branch_lat, branch_lng, status, started_at)
     VALUES ($1,$2,$3,$4,$5,12.97,77.59,'active', now() - ($6 * interval '1 minute')) RETURNING id`,
    [ids.tenant, requestId, userId, ids.br, attendanceId, startedAgoMin]
  )).rows[0].id;
}

async function mkPoint(sessionId, userId, agoDays, deviceId) {
  await adminPool.query(
    `INSERT INTO anvatrix.movement_points (tenant_id, movement_id, user_id, device_point_id, recorded_at, lat, lng)
     VALUES ($1,$2,$3,$5, now() - ($4 * interval '1 day'), 12.97, 77.59)`,
    [ids.tenant, sessionId, userId, agoDays, deviceId]
  );
}

const sessionStatus = (id) => adminPool.query('SELECT status FROM anvatrix.movement_sessions WHERE id=$1', [id]).then((r) => r.rows[0]?.status);

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.movement_sessions') AS t")).rows[0].t != null;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZMV Watcher', `${SLUG}@zzmw.invalid`]
  )).rows[0].id;
  ids.br = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude) VALUES ($1,$2,$3,12.97,77.59) RETURNING id`,
    [ids.tenant, `${SLUG}-br`, 'ZZMW1']
  )).rows[0].id;
  ids.admin = await mkUser({ role: 'admin' });
  ids.user = await mkUser({ branchId: ids.br });
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

describe('GPStacking Phase 4 — movement watcher', () => {
  it('force-completes a trip whose parent attendance row has closed (+ alerts the employee)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.br });
    const att = await mkAttendance(emp.id, { closed: true });
    const req = await mkRequest(emp.id);
    const s = await mkSession(emp.id, req, { attendanceId: att });

    const out = await watcher.tick({ tenantId: ids.tenant });
    assert.ok(out.forceCompleted >= 1, `forceCompleted=${out.forceCompleted}`);
    assert.equal(await sessionStatus(s), 'auto_completed');
    assert.ok(await alertSeen(req, 'auto_completed'), 'the employee got an auto-completed alert');
  });

  it('alerts offline once (not twice), then resumed when fixes come back', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.br });
    const req = await mkRequest(emp.id);
    // Session on an OPEN attendance row (production always has a parent — /start
    // requires one) started 30 min ago with NO points → stale past the 10-min default.
    const att = await mkAttendance(emp.id, { closed: false });
    const s = await mkSession(emp.id, req, { attendanceId: att, startedAgoMin: 30 });

    const first = await watcher.tick({ tenantId: ids.tenant });
    assert.ok(first.offline >= 1, `offline=${first.offline}`);
    assert.ok(await alertSeen(req, 'gps_offline'), 'an offline alert fired');

    // An unrelated lifecycle action after the offline marker must not erase the
    // degraded transition. The watcher reads the last relevant offline/resumed
    // marker, not simply the latest activity row.
    await adminPool.query(
      `INSERT INTO anvatrix.movement_activity_log
         (tenant_id,request_id,movement_id,action,detail)
       VALUES ($1,$2,$3,'reviewed','{}'::jsonb)`,
      [ids.tenant, req, s]
    );
    // A second tick must NOT re-fire.
    const second = await watcher.tick({ tenantId: ids.tenant });
    const offlineCount = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.notifications
        WHERE tenant_id=$1 AND event_type='movement.tracking_alert'
          AND payload->>'movement_request_id'=$2 AND payload->>'kind'='gps_offline'`,
      [ids.tenant, req]
    )).rows[0].n;
    assert.equal(offlineCount, 1, 'exactly one offline alert (no re-fire)');
    assert.equal(second.offline, 0, 'the second tick raised no new offline alert');

    // Fixes resume → last_point_at recent → the next tick fires 'resumed'.
    await adminPool.query('UPDATE anvatrix.movement_sessions SET last_point_at=now() WHERE id=$1', [s]);
    const third = await watcher.tick({ tenantId: ids.tenant });
    assert.ok(third.resumed >= 1, `resumed=${third.resumed}`);
    assert.ok(await alertSeen(req, 'resumed'), 'a resumed alert fired');
  });

  it('never alerts before three 60-second control-heartbeat intervals', async (t) => {
    if (!ready) return t.skip(SKIP);
    await adminPool.query(
      `INSERT INTO anvatrix.movement_settings (tenant_id,offline_alert_minutes)
       VALUES ($1,1)
       ON CONFLICT (tenant_id) DO UPDATE SET offline_alert_minutes=EXCLUDED.offline_alert_minutes`,
      [ids.tenant]
    );
    const emp = await mkUser({ branchId: ids.br });
    const req = await mkRequest(emp.id);
    const att = await mkAttendance(emp.id, { closed: false });
    const s = await mkSession(emp.id, req, { attendanceId: att, startedAgoMin: 2 });

    await watcher.tick({ tenantId: ids.tenant });
    const early = (await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.notifications
        WHERE tenant_id=$1 AND event_type='movement.tracking_alert'
          AND payload->>'movement_request_id'=$2 AND payload->>'kind'='gps_offline'`,
      [ids.tenant, req]
    )).rows[0].n;
    assert.equal(early, 0, 'two missed one-minute heartbeats do not degrade movement');

    await adminPool.query(
      `UPDATE anvatrix.movement_sessions SET started_at=now()-interval '4 minutes' WHERE id=$1`,
      [s]
    );
    await watcher.tick({ tenantId: ids.tenant });
    assert.ok(await alertSeen(req, 'gps_offline'), 'the third-plus missed interval degrades movement');
  });

  it('purges raw points past the retention window (default 180 days)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const emp = await mkUser({ branchId: ids.br });
    const req = await mkRequest(emp.id);
    const att = await mkAttendance(emp.id, { closed: false });
    const s = await mkSession(emp.id, req, { attendanceId: att, startedAgoMin: 1 });
    await mkPoint(s, emp.id, 200, 0); // 200 days old → past the 180-day default
    await mkPoint(s, emp.id, 1, 1); // recent → kept

    const before = (await adminPool.query('SELECT count(*)::int n FROM anvatrix.movement_points WHERE movement_id=$1', [s])).rows[0].n;
    assert.equal(before, 2);
    const out = await watcher.tick({ tenantId: ids.tenant });
    assert.ok(out.purged >= 1, `purged=${out.purged}`);
    const after = (await adminPool.query('SELECT count(*)::int n FROM anvatrix.movement_points WHERE movement_id=$1', [s])).rows[0].n;
    assert.equal(after, 1, 'the old point was purged, the recent one kept');
  });
});

describe('GPStacking Phase 4 — movement settings (admin-only)', () => {
  it('GET seeds + returns defaults; PATCH updates; validation + RBAC hold', async (t) => {
    if (!ready) return t.skip(SKIP);
    const get = await api('GET', '/v1/movement/settings', { token: ids.admin.token });
    assert.equal(get.status, 200, JSON.stringify(get.json));
    assert.equal(get.json.tracking_interval_s, 5);
    assert.equal(get.json.point_retention_days, 180);

    const patch = await api('PATCH', '/v1/movement/settings', { token: ids.admin.token, body: { offline_alert_minutes: 15, require_completion_approval: true } });
    assert.equal(patch.status, 200, JSON.stringify(patch.json));
    assert.equal(patch.json.offline_alert_minutes, 15);
    assert.equal(patch.json.require_completion_approval, true);

    const bad = await api('PATCH', '/v1/movement/settings', { token: ids.admin.token, body: { tracking_interval_s: 2 } }); // below min 5
    assert.equal(bad.status, 400);

    const forbidden = await api('GET', '/v1/movement/settings', { token: ids.user.token });
    assert.equal(forbidden.status, 403);
  });
});
