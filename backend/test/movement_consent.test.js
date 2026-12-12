// ============================================================================
// GPStacking Phase 5 — DPDP movement-tracking consent (HTTP, live Neon).
// ============================================================================
// zzmvcon- prefix. SELF-SKIPS until BOTH movement_sessions AND the users.movement_tracking_consent_at
// column are migrated (run: node db/run-sql.js migrate-movement-consent.sql). Needs NODE_ENV=test.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zzmvcon-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'consent column not migrated yet — run: node db/run-sql.js migrate-movement-consent.sql';

let ready = false;
let server;
let BASE;
let seq = 0;
const ids = { tenant: null, br: null };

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

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['movement_points', 'movement_activity_log', 'movement_sessions', 'movement_requests',
    'attendance_records', 'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9260${String(seq).padStart(6, '0')}`, `${SLUG}-u${seq}@zzc.invalid`, FAKE_HASH]
  )).rows[0].id;
  return { id, token: signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role, name: `u${seq}`, email: `${SLUG}-u${seq}@zzc.invalid`, token_version: 1 }) };
}
async function mkOnDuty() {
  const emp = await mkUser({ branchId: ids.br });
  await adminPool.query(
    `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date, punch_in_at)
     VALUES ($1,$2,$3, CURRENT_DATE, now())`, [ids.tenant, emp.id, ids.br]
  );
  const req = (await adminPool.query(
    `INSERT INTO anvatrix.movement_requests (tenant_id, requested_by_user_id, branch_id, purpose, status)
     VALUES ($1,$2,$3,'Consent trip','approved') RETURNING id`, [ids.tenant, emp.id, ids.br]
  )).rows[0].id;
  return { emp, req };
}

before(async () => {
  const tableOk = (await adminPool.query("SELECT to_regclass('anvatrix.movement_sessions') AS t")).rows[0].t != null;
  const colOk = tableOk && (await adminPool.query(
    "SELECT 1 FROM information_schema.columns WHERE table_schema='anvatrix' AND table_name='users' AND column_name='movement_tracking_consent_at'"
  )).rowCount > 0;
  ready = tableOk && colOk;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(`INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`, [SLUG, 'ZZMV Consent', `${SLUG}@zzc.invalid`])).rows[0].id;
  ids.br = (await adminPool.query(`INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude) VALUES ($1,$2,$3,12.97,77.59) RETURNING id`, [ids.tenant, `${SLUG}-br`, 'ZZC1'])).rows[0].id;
  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally { if (server) await new Promise((r) => server.close(r)); await adminPool.end(); }
});

describe('GPStacking Phase 5 — movement consent', () => {
  it('a trip cannot start without consent; consenting unblocks it', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, req } = await mkOnDuty();

    const g0 = await api('GET', '/v1/movement/consent', { token: emp.token });
    assert.equal(g0.status, 200);
    assert.equal(g0.json.consented, false);

    const blocked = await api('POST', `/v1/movement/requests/${req}/start`, { token: emp.token });
    assert.equal(blocked.status, 403, JSON.stringify(blocked.json));
    assert.equal(blocked.json.error, 'consent_required');

    const give = await api('POST', '/v1/movement/consent', { token: emp.token, body: { consent: true } });
    assert.equal(give.status, 200);
    assert.equal(give.json.consented, true);

    const g1 = await api('GET', '/v1/movement/consent', { token: emp.token });
    assert.equal(g1.json.consented, true);

    const ok = await api('POST', `/v1/movement/requests/${req}/start`, { token: emp.token });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));
  });

  it('revoking consent mid-trip stops collection: the active trip auto-completes + the token dies', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, req } = await mkOnDuty();
    await api('POST', '/v1/movement/consent', { token: emp.token, body: { consent: true } });
    const started = await api('POST', `/v1/movement/requests/${req}/start`, { token: emp.token });
    assert.equal(started.status, 201, JSON.stringify(started.json));
    const mvToken = started.json.movement_token;

    const revoke = await api('POST', '/v1/movement/consent', { token: emp.token, body: { consent: false } });
    assert.equal(revoke.status, 200);
    assert.equal(revoke.json.consented, false);

    // the live trip is closed with end_reason consent_revoked …
    const closed = await eventually(() => adminPool.query(
      `SELECT 1 FROM anvatrix.movement_sessions WHERE request_id=$1 AND status='auto_completed' AND end_reason='consent_revoked'`,
      [req]
    ).then((r) => r.rowCount > 0));
    assert.ok(closed, 'the active trip auto-completed on revoke');

    // … and its upload token is dead (no active session).
    const after = await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: { points: [{ device_point_id: 0, recorded_at: new Date().toISOString(), lat: 12.97, lng: 77.59 }] },
    });
    assert.equal(after.status, 401, JSON.stringify(after.json));
  });

  it('the owner (super_admin) is never tracked → consent is refused', async (t) => {
    if (!ready) return t.skip(SKIP);
    const owner = await mkUser({ role: 'super_admin', branchId: ids.br });
    const r = await api('POST', '/v1/movement/consent', { token: owner.token, body: { consent: true } });
    assert.equal(r.status, 403);
    assert.equal(r.json.error, 'owner_not_tracked');
  });
});
