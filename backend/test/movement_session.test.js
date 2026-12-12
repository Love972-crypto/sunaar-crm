// ============================================================================
// GPStacking Phase 2 — trip session lifecycle: start → point ingestion → complete/force-stop → trail.
// ============================================================================
// zzmvsess- prefix (distinct from Phase-1's zzmvreq-). Seeds an on-duty employee (open attendance row)
// + an APPROVED movement_request via adminPool; drives /start, /points/batch, /completion, /force-stop,
// /complete-review, /trail over HTTP. Needs NODE_ENV=test. SELF-SKIPS until movement_sessions is migrated.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken, verifyMovementToken } = require('../src/middleware/auth');
const realtime = require('../src/services/realtime');

const PREFIX = 'zzmvsess-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'movement_sessions not migrated yet — run: npm run migrate:rls';

let ready = false;
let hasConsentCol = false;
let hasEffectiveSessionCols = false;
let hasReliabilityCols = false;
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

async function eventually(fn, tries = 60, gapMs = 20) {
  for (let i = 0; i < tries; i += 1) { const v = await fn(); if (v) return v; await new Promise((r) => setTimeout(r, gapMs)); }
  return null;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['movement_points', 'movement_stops', 'movement_activity_log', 'movement_access_log',
    'movement_sessions', 'movement_requests', 'attendance_records', 'notifications', 'device_tokens',
    'users', 'branches']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like); } catch (_) { /* absent */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkBranch() {
  seq += 1;
  return (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude)
     VALUES ($1,$2,$3,12.9700000,77.5900000) RETURNING id`,
    [ids.tenant, `${SLUG}-br${seq}`, `ZZMS${seq}`]
  )).rows[0].id;
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9230${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zzms.invalid`, FAKE_HASH]
  )).rows[0].id;
  // Phase 5 — seeded employees consent by default so /start's consent gate is satisfied (the dedicated
  // consent test creates a NON-consenting user). No-op pre-migration (the column is absent).
  if (hasConsentCol) await adminPool.query('UPDATE anvatrix.users SET movement_tracking_consent_at=now() WHERE id=$1', [id]);
  const token = signAccessToken({ id, tenant_id: ids.tenant, branch_id: branchId ?? null, role,
    name: `u${seq}`, email: `${SLUG}-u${seq}@zzms.invalid`, token_version: 1 });
  return { id, token };
}

async function mkOpenAttendance(userId, branchId) {
  await adminPool.query(
    `INSERT INTO anvatrix.attendance_records (tenant_id, user_id, branch_id, attendance_date, punch_in_at)
     VALUES ($1,$2,$3, CURRENT_DATE, now())`,
    [ids.tenant, userId, branchId]
  );
}

async function mkApprovedRequest(userId, branchId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.movement_requests (tenant_id, requested_by_user_id, branch_id, purpose, status)
     VALUES ($1,$2,$3,'Client site visit','approved') RETURNING id`,
    [ids.tenant, userId, branchId]
  )).rows[0].id;
}

// Wait until THIS host's clock has passed the server-issued `started_at`.
//
// `started_at` is written by the database (`now()`), and against a managed Postgres the database
// and the app do not share a clock — 2.95s of skew measured on Neon. `boundPoints`
// (movement.js:509-511) deliberately rewrites any point whose timestamp is ahead of the APP's
// clock to app-now, so while the app is still behind the database every point posted after a
// start collapses onto the same instant, destroying the ordering these tests assert on. Waiting
// for the two clocks to meet costs a few seconds once and makes the ordering deterministic
// whichever way the skew runs.
async function afterServerClock(startedAt, marginMs = 20) {
  const target = new Date(startedAt).getTime() + marginMs;
  while (Date.now() < target) {
    await new Promise((r) => setTimeout(r, Math.min(250, target - Date.now())));
  }
}

// A batch of points for the given device ids — a short walk away from the branch anchor.
//
// Timestamps are derived from the SERVER's `started_at` and never clamped to this machine's
// clock. `started_at` is written by the database (`now()`), and against a managed Postgres the
// database host and the app host do not share a clock — measured 2.95s of skew on Neon. The
// earlier version clamped every point with `Math.min(Date.now(), …)`, which on a DB running
// ahead pulled every point BEFORE `started_at`; the route then rejected the whole batch as
// `before_start` and `accepted` came back 0. Points sit 1ms apart from `started_at + 1`, which
// keeps the deliberate impossible-speed spacing the distance assertions rely on and stays well
// inside `MAX_FUTURE_POINT_SKEW_MS` (2 minutes, movement.js:92) no matter which way the skew runs.
function mkPoints(pointIds, startedAt) {
  const startedAtMs = new Date(startedAt).getTime();
  return pointIds.map((id, index) => ({
    device_point_id: id,
    recorded_at: new Date(startedAtMs + 1 + index).toISOString(),
    lat: 12.97 + id * 0.0005,
    lng: 77.59 + id * 0.0005,
    accuracy_m: 10,
  }));
}

// A fully on-duty employee with an approved request, ready to /start.
async function onDutyEmployee(branchId) {
  const emp = await mkUser({ branchId });
  await mkOpenAttendance(emp.id, branchId);
  const requestId = await mkApprovedRequest(emp.id, branchId);
  return { emp, requestId };
}

async function enrollMovementDevice(emp, deviceInstallId) {
  const enrolled = await api('POST', '/v1/mobile/devices/enroll', {
    token: emp.token,
    body: {
      device_install_id: deviceInstallId,
      platform: 'android',
      capabilities: ['movement_collection', 'movement_upload'],
    },
  });
  assert.equal(enrolled.status, 201, JSON.stringify(enrolled.json));
  return enrolled.json;
}

before(async () => {
  const present = (await adminPool.query("SELECT to_regclass('anvatrix.movement_sessions') AS t")).rows[0].t != null;
  ready = present;
  if (!ready) return;
  hasConsentCol = (await adminPool.query(
    "SELECT 1 FROM information_schema.columns WHERE table_schema='anvatrix' AND table_name='users' AND column_name='movement_tracking_consent_at'"
  )).rowCount > 0;
  hasEffectiveSessionCols = Number((await adminPool.query(
    `SELECT count(*)::int AS n FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='movement_sessions'
        AND column_name IN ('effective_tracking_interval_s','effective_batch_max_points')`
  )).rows[0].n) === 2;
  hasReliabilityCols = Number((await adminPool.query(
    `SELECT count(*)::int AS n FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name='movement_sessions'
        AND column_name IN ('collector_state','collector_started_at',
                            'collector_last_heartbeat_at','collector_failure_code',
                            'collector_device_install_id')`
  )).rows[0].n) === 5;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZMV Session', `${SLUG}@zzms.invalid`]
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

describe('GPStacking Phase 2 — movement session lifecycle', () => {
  it('start guards: not-own 404, not-approved 409, not-on-duty 409; happy start issues a token', async (t) => {
    if (!ready) return t.skip(SKIP);

    // not-approved: a fresh pending request (seed one) → 409 not_approved.
    const emp = await mkUser({ branchId: ids.brA });
    await mkOpenAttendance(emp.id, ids.brA);
    const pendingReq = (await adminPool.query(
      `INSERT INTO anvatrix.movement_requests (tenant_id, requested_by_user_id, branch_id, purpose, status)
       VALUES ($1,$2,$3,'Pending trip','pending') RETURNING id`, [ids.tenant, emp.id, ids.brA]
    )).rows[0].id;
    const na = await api('POST', `/v1/movement/requests/${pendingReq}/start`, { token: emp.token });
    assert.equal(na.status, 409, JSON.stringify(na.json));
    assert.equal(na.json.error, 'not_approved');

    // not-own: another employee's approved request → 404.
    const other = await onDutyEmployee(ids.brA);
    const notOwn = await api('POST', `/v1/movement/requests/${other.requestId}/start`, { token: emp.token });
    assert.equal(notOwn.status, 404);

    // not-on-duty: an approved request but NO open attendance row → 409.
    const offDuty = await mkUser({ branchId: ids.brA });
    const offReq = await mkApprovedRequest(offDuty.id, ids.brA);
    const off = await api('POST', `/v1/movement/requests/${offReq}/start`, { token: offDuty.token });
    assert.equal(off.status, 409);
    assert.equal(off.json.error, 'not_on_duty');

    // very-late punch-in: classifyLate marks the OPEN row 'absent' (a PAYROLL outcome) — the
    // employee is punched in and the day is open, so an approved trip must still start.
    // Regression: this used to 409 not_on_duty while the attendance page showed a live timer.
    const lateEmp = await mkUser({ branchId: ids.brA });
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, attendance_date, punch_in_at, status)
       VALUES ($1,$2,$3, CURRENT_DATE, now(), 'absent')`,
      [ids.tenant, lateEmp.id, ids.brA]
    );
    const lateReq = await mkApprovedRequest(lateEmp.id, ids.brA);
    const lateOk = await api('POST', `/v1/movement/requests/${lateReq}/start`, { token: lateEmp.token });
    assert.equal(lateOk.status, 201, JSON.stringify(lateOk.json));
    assert.ok(lateOk.json.session_id, 'late-classified but on-duty employee got a session');

    // stale forgotten row: an open row PAST its auto-close midnight must not read as on duty,
    // even before the stale sweeper flips it to missing_punch_out.
    const staleEmp = await mkUser({ branchId: ids.brA });
    await adminPool.query(
      `INSERT INTO anvatrix.attendance_records
         (tenant_id, user_id, branch_id, attendance_date, punch_in_at, status)
       VALUES ($1,$2,$3, CURRENT_DATE - 2, now() - interval '2 days', 'present')`,
      [ids.tenant, staleEmp.id, ids.brA]
    );
    const staleReq = await mkApprovedRequest(staleEmp.id, ids.brA);
    const stale = await api('POST', `/v1/movement/requests/${staleReq}/start`, { token: staleEmp.token });
    assert.equal(stale.status, 409, JSON.stringify(stale.json));
    assert.equal(stale.json.error, 'not_on_duty');

    // happy: the on-duty employee (other) starts → 201 with a session + movement token.
    const ok = await api('POST', `/v1/movement/requests/${other.requestId}/start`, { token: other.emp.token });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));
    assert.ok(ok.json.session_id, 'a session id came back');
    assert.ok(ok.json.movement_token, 'a movement upload token came back');
    assert.equal(ok.json.tracking_interval_s, 5, 'new/default movement cadence is practical-live 5s');

    // Repeating START for the SAME request is the collector reconnect path: it reissues credentials
    // for the existing session instead of marooning an active server session after an app restart.
    const dup = await api('POST', `/v1/movement/requests/${other.requestId}/start`, { token: other.emp.token });
    assert.equal(dup.status, 200, JSON.stringify(dup.json));
    assert.equal(dup.json.session_id, ok.json.session_id);
    assert.ok(dup.json.movement_token, 'reconnect receives fresh upload credentials');
    assert.equal(dup.json.resumed, true);

    // A DIFFERENT approved request for that employee remains blocked while the first trip is active.
    const otherRequest = await mkApprovedRequest(other.emp.id, ids.brA);
    const conflict = await api('POST', `/v1/movement/requests/${otherRequest}/start`, { token: other.emp.token });
    assert.equal(conflict.status, 409, JSON.stringify(conflict.json));
    assert.equal(conflict.json.error, 'already_tracking');
  });

  it('snapshots cadence/cap at start, preserves them on resume, and enforces the session cap', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!hasEffectiveSessionCols) return t.skip('run migrate-movement-live.sql for session policy snapshots');

    const previous = (await adminPool.query(
      `SELECT tracking_interval_s, batch_max_points
         FROM anvatrix.movement_settings WHERE tenant_id=$1`,
      [ids.tenant]
    )).rows[0] || null;
    try {
      await adminPool.query(
        `INSERT INTO anvatrix.movement_settings (tenant_id, tracking_interval_s, batch_max_points)
         VALUES ($1,11,2)
         ON CONFLICT (tenant_id) DO UPDATE
           SET tracking_interval_s=EXCLUDED.tracking_interval_s,
               batch_max_points=EXCLUDED.batch_max_points`,
        [ids.tenant]
      );
      const { emp, requestId } = await onDutyEmployee(ids.brA);
      const started = await api('POST', `/v1/movement/requests/${requestId}/start`, { token: emp.token });
      assert.equal(started.status, 201, JSON.stringify(started.json));
      assert.equal(started.json.tracking_interval_s, 11);
      assert.equal(started.json.batch_max_points, 2);
      assert.equal(started.json.collector_state, 'collector_pending');
      assert.equal(started.json.collector_failure_code, null);
      assert.equal(started.json.collector_started_at, null);
      assert.equal(started.json.collector_last_heartbeat_at, null);

      await adminPool.query(
        `UPDATE anvatrix.movement_settings
            SET tracking_interval_s=25, batch_max_points=5
          WHERE tenant_id=$1`,
        [ids.tenant]
      );
      const resumed = await api('POST', `/v1/movement/requests/${requestId}/start`, { token: emp.token });
      assert.equal(resumed.status, 200, JSON.stringify(resumed.json));
      assert.equal(resumed.json.resumed, true);
      assert.equal(resumed.json.session_id, started.json.session_id);
      assert.equal(resumed.json.tracking_interval_s, 11, 'resume returns the stored session cadence');
      assert.equal(resumed.json.batch_max_points, 2, 'resume returns the stored session cap');

      const snapshot = await api('GET', `/v1/movement/requests/${requestId}/points`, { token: emp.token });
      assert.equal(snapshot.status, 200, JSON.stringify(snapshot.json));
      assert.equal(snapshot.json.expected_interval_s, 11, 'live cursor uses the session snapshot');
      assert.equal(snapshot.json.collector_state, 'collector_pending');

      const oversized = await api('POST', '/v1/movement/points/batch', {
        token: started.json.movement_token,
        body: { points: mkPoints([0, 1, 2], started.json.started_at) },
      });
      assert.equal(oversized.status, 400, JSON.stringify(oversized.json));
      assert.deepEqual(oversized.json, { error: 'batch_too_large', limit: 2 });

      const withinCap = await api('POST', '/v1/movement/points/batch', {
        token: started.json.movement_token,
        body: { points: mkPoints([0, 1], started.json.started_at) },
      });
      assert.equal(withinCap.status, 200, JSON.stringify(withinCap.json));
      assert.equal(withinCap.json.accepted, 2);

      const acknowledged = await api('GET', `/v1/movement/requests/${requestId}/points`, {
        token: emp.token,
      });
      const reliabilityReady = (await adminPool.query(
        `SELECT count(*)::int AS n FROM information_schema.columns
          WHERE table_schema='anvatrix' AND table_name='movement_sessions'
            AND column_name IN ('collector_state','collector_started_at',
                                'collector_last_heartbeat_at','collector_failure_code',
                                'collector_device_install_id')`
      )).rows[0].n === 5;
      assert.equal(
        acknowledged.json.collector_state,
        reliabilityReady ? 'running' : 'collector_pending',
        'only a successful native batch promotes the collector to running',
      );

      const stored = (await adminPool.query(
        `SELECT effective_tracking_interval_s, effective_batch_max_points
           FROM anvatrix.movement_sessions WHERE id=$1`,
        [started.json.session_id]
      )).rows[0];
      assert.deepEqual(stored, {
        effective_tracking_interval_s: 11,
        effective_batch_max_points: 2,
      });
    } finally {
      if (previous) {
        await adminPool.query(
          `UPDATE anvatrix.movement_settings
              SET tracking_interval_s=$2, batch_max_points=$3
            WHERE tenant_id=$1`,
          [ids.tenant, previous.tracking_interval_s, previous.batch_max_points]
        );
      } else {
        await adminPool.query('DELETE FROM anvatrix.movement_settings WHERE tenant_id=$1', [ids.tenant]);
      }
    }
  });

  it('strictly binds start and resume to one persisted device installation', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!hasReliabilityCols) return t.skip('run migrate-mobile-reliability.sql for device binding');

    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const deviceInstallId = `android-start-${RUN}`;
    await enrollMovementDevice(emp, deviceInstallId);
    const invalid = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
      body: { device_install_id: deviceInstallId, unexpected: true },
    });
    assert.equal(invalid.status, 400);
    assert.equal(invalid.json.error, 'invalid_body');

    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
      body: { device_install_id: deviceInstallId },
    });
    assert.equal(started.status, 201, JSON.stringify(started.json));
    assert.equal(verifyMovementToken(started.json.movement_token).did, deviceInstallId);
    const stored = (await adminPool.query(
      `SELECT collector_device_install_id FROM anvatrix.movement_sessions WHERE id=$1`,
      [started.json.session_id]
    )).rows[0];
    assert.equal(stored.collector_device_install_id, deviceInstallId);

    const resumed = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
      body: { device_install_id: deviceInstallId },
    });
    assert.equal(resumed.status, 200, JSON.stringify(resumed.json));
    assert.equal(verifyMovementToken(resumed.json.movement_token).did, deviceInstallId);

    // A second ENROLLED phone still cannot claim the session — binding is per install,
    // not per enrollment. (An un-enrolled install is rejected earlier, as its own error.)
    await enrollMovementDevice(emp, `${deviceInstallId}-other`);
    const mismatch = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
      body: { device_install_id: `${deviceInstallId}-other` },
    });
    assert.equal(mismatch.status, 409, JSON.stringify(mismatch.json));
    assert.equal(mismatch.json.error, 'collector_device_mismatch');

    const unenrolled = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
      body: { device_install_id: `${deviceInstallId}-ghost` },
    });
    assert.equal(unenrolled.status, 409, JSON.stringify(unenrolled.json));
    assert.equal(unenrolled.json.error, 'movement_device_not_enrolled');
  });

  it('a healthy collector heartbeat cannot overwrite degraded movement upload health', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!hasReliabilityCols) return t.skip('run migrate-mobile-reliability.sql for pipeline health');
    const healthReady = (await adminPool.query(
      "SELECT to_regclass('anvatrix.mobile_pipeline_health') AS t"
    )).rows[0].t != null;
    if (!healthReady) return t.skip('run migrate-mobile-reliability.sql for pipeline health');

    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const deviceInstallId = `android-health-${RUN}-${seq}`;
    const enrolled = await enrollMovementDevice(emp, deviceInstallId);
    const lastAttemptAt = new Date(Date.now() - 10 * 60 * 1000).toISOString();
    const lastSuccessAt = new Date(Date.now() - 20 * 60 * 1000).toISOString();
    const oldestPendingAt = new Date(Date.now() - 30 * 60 * 1000).toISOString();
    // Upload health is credential-scoped, not active-session-scoped. Report a
    // failed upload BEFORE /start creates any movement session.
    const uploadFailure = await api('POST', '/v1/mobile/devices/health', {
      body: {
        device_credential: enrolled.device_credential,
        health: [{
          pipeline: 'movement_upload',
          status_code: 'network_unavailable',
          last_attempt_at: lastAttemptAt,
          last_success_at: lastSuccessAt,
          backlog_count: 37,
          oldest_pending_at: oldestPendingAt,
        }],
      },
    });
    assert.equal(uploadFailure.status, 200, JSON.stringify(uploadFailure.json));
    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
      body: { device_install_id: deviceInstallId },
    });
    assert.equal(started.status, 201, JSON.stringify(started.json));

    const beforeUpload = (await adminPool.query(
      `SELECT status_code,last_attempt_at,last_success_at,backlog_count,
              oldest_pending_at,updated_at
         FROM anvatrix.mobile_pipeline_health
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
          AND pipeline='movement_upload'`,
      [ids.tenant, emp.id, deviceInstallId]
    )).rows[0];

    const control = await api(
      'POST',
      `/v1/movement/sessions/${started.json.session_id}/control`,
      {
        token: started.json.movement_token,
        body: {
          device_install_id: deviceInstallId,
          status_code: 'healthy',
          backlog_count: 0,
          battery_restricted: false,
        },
      }
    );
    assert.equal(control.status, 200, JSON.stringify(control.json));
    assert.equal(control.json.collector_state, 'running');

    const healthRows = await eventually(async () => {
      const rows = (await adminPool.query(
        `SELECT pipeline,status_code,last_attempt_at,last_success_at,backlog_count,
                oldest_pending_at,updated_at
           FROM anvatrix.mobile_pipeline_health
          WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
            AND pipeline IN ('movement_collection','movement_upload')`,
        [ids.tenant, emp.id, deviceInstallId]
      )).rows;
      return rows.length === 2 ? rows : null;
    });
    assert.ok(healthRows, 'collection heartbeat committed its independent health row');
    const collection = healthRows.find((row) => row.pipeline === 'movement_collection');
    const upload = healthRows.find((row) => row.pipeline === 'movement_upload');
    assert.equal(collection.status_code, 'healthy');
    assert.equal(upload.status_code, 'network_unavailable');
    assert.equal(Number(upload.backlog_count), 37);
    for (const field of ['last_attempt_at', 'last_success_at', 'oldest_pending_at', 'updated_at']) {
      assert.equal(
        upload[field]?.toISOString(),
        beforeUpload[field]?.toISOString(),
        `collector control must not mutate movement_upload.${field}`,
      );
    }

    const successAt = new Date().toISOString();
    const uploadRecovered = await api('POST', '/v1/mobile/devices/health', {
      body: {
        device_credential: enrolled.device_credential,
        health: [{
          pipeline: 'movement_upload',
          status_code: 'healthy',
          last_attempt_at: successAt,
          last_success_at: successAt,
          backlog_count: 0,
          oldest_pending_at: null,
        }],
      },
    });
    assert.equal(uploadRecovered.status, 200, JSON.stringify(uploadRecovered.json));
    const recovered = await eventually(async () => {
      const row = (await adminPool.query(
        `SELECT status_code,backlog_count,oldest_pending_at,last_success_at
           FROM anvatrix.mobile_pipeline_health
          WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3
            AND pipeline='movement_upload'`,
        [ids.tenant, emp.id, deviceInstallId]
      )).rows[0];
      return row?.status_code === 'healthy' && Number(row.backlog_count) === 0 ? row : null;
    });
    assert.ok(recovered, 'the dedicated upload outcome is allowed to recover upload health');
    assert.equal(recovered.oldest_pending_at, null);
    assert.equal(recovered.last_success_at.toISOString(), successAt);
  });

  it('reissues only an exact same-device final-drain token after token-version logout rotation', async (t) => {
    if (!ready) return t.skip(SKIP);
    if (!hasReliabilityCols) return t.skip('run migrate-mobile-reliability.sql for final-drain recovery');

    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const deviceInstallId = `android-drain-${RUN}`;
    await enrollMovementDevice(emp, deviceInstallId);
    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
      body: { device_install_id: deviceInstallId },
    });
    assert.equal(started.status, 201, JSON.stringify(started.json));
    const completed = await api('POST', `/v1/movement/requests/${requestId}/completion`, {
      token: emp.token,
    });
    assert.equal(completed.status, 200, JSON.stringify(completed.json));

    // Simulate the committed logout contract: token-version bump plus credential
    // revocation, followed by a later login/enrollment on the SAME installation.
    await adminPool.query(
      `UPDATE anvatrix.users SET token_version=token_version+1 WHERE id=$1`,
      [emp.id]
    );
    await adminPool.query(
      `UPDATE anvatrix.mobile_device_credentials
          SET status='revoked', revoked_at=now(), revoke_reason='explicit_logout',
              previous_credential_hash=NULL, previous_valid_until=NULL
        WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3`,
      [ids.tenant, emp.id, deviceInstallId]
    );
    const currentToken = signAccessToken({
      id: emp.id,
      tenant_id: ids.tenant,
      branch_id: ids.brA,
      role: 'user',
      name: 'drain user',
      email: `${SLUG}-drain@zzms.invalid`,
      token_version: 2,
    });
    await enrollMovementDevice({ id: emp.id, token: currentToken }, deviceInstallId);

    const reconciled = await api('POST', '/v1/movement/sessions/reconcile', {
      token: currentToken,
      body: {
        device_install_id: deviceInstallId,
        pending_session_id: started.json.session_id,
      },
    });
    assert.equal(reconciled.status, 200, JSON.stringify(reconciled.json));
    assert.equal(reconciled.json.active, false);
    assert.equal(reconciled.json.final_drain, true);
    assert.equal(reconciled.json.drain_expired, false);
    assert.equal(reconciled.json.session_id, started.json.session_id);
    const claims = verifyMovementToken(reconciled.json.movement_token);
    assert.equal(claims.mid, started.json.session_id);
    assert.equal(claims.did, deviceInstallId);
    assert.equal(claims.ver, 2);

    await adminPool.query(
      `UPDATE anvatrix.movement_sessions SET end_reason='consent_revoked' WHERE id=$1`,
      [started.json.session_id]
    );
    const ineligible = await api('POST', '/v1/movement/sessions/reconcile', {
      token: currentToken,
      body: {
        device_install_id: deviceInstallId,
        pending_session_id: started.json.session_id,
      },
    });
    assert.deepEqual(ineligible.json, {
      active: false,
      final_drain: false,
      drain_expired: true,
      session_id: started.json.session_id,
    });
  });

  it('ingest keeps raw fixes, rejects impossible-speed distance, and is partial-apply idempotent', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, { token: emp.token });
    const mvToken = started.json.movement_token;
    await afterServerClock(started.json.started_at);

    const a = await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: { points: mkPoints([0, 1, 2], started.json.started_at) },
    });
    assert.equal(a.status, 200, JSON.stringify(a.json));
    assert.equal(a.json.accepted, 3);

    // overlap: ids 2,3,4 — id 2 is a duplicate → accepted 2, duplicates 1 (partial-apply safe).
    const b = await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: { points: mkPoints([2, 3, 4], started.json.started_at) },
    });
    assert.equal(b.status, 200, JSON.stringify(b.json));
    assert.equal(b.json.accepted, 2);
    assert.equal(b.json.duplicates, 1);

    // a FULL replay of the first batch → 0 accepted (row-level idempotent via ON CONFLICT).
    const replay = await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: { points: mkPoints([0, 1, 2], started.json.started_at) },
    });
    assert.equal(replay.json.accepted, 0);
    assert.equal(replay.json.duplicates, 3);

    // the trail shows all 5 unique points + a non-zero travelled distance.
    const trail = await api('GET', `/v1/movement/requests/${requestId}/trail`, { token: emp.token });
    assert.equal(trail.status, 200, JSON.stringify(trail.json));
    assert.equal(trail.json.points.length, 5, 'five unique breadcrumb points');
    assert.equal(trail.json.session.point_count, 5);
    assert.ok(Object.hasOwn(trail.json.session, 'collector_state'));
    assert.ok(Object.hasOwn(trail.json.session, 'collector_failure_code'));
    assert.ok(Object.hasOwn(trail.json.session, 'collector_started_at'));
    assert.ok(Object.hasOwn(trail.json.session, 'collector_last_heartbeat_at'));
    // mkPoints deliberately uses millisecond-spaced coordinates so the test
    // stays fast. That is impossible physical speed: raw fixes remain, but the
    // trusted route/distance must not credit the spoof-like jump.
    assert.equal(trail.json.session.distance_m, 0);

    const snapshot = await api('GET', `/v1/movement/requests/${requestId}/points`, {
      token: emp.token,
    });
    assert.equal(snapshot.status, 200, JSON.stringify(snapshot.json));
    assert.equal(snapshot.json.request_id, requestId);
    assert.equal(snapshot.json.status, 'active');
    assert.equal(snapshot.json.expected_interval_s, 5);
    assert.equal(snapshot.json.raw_point_count, 5);
    assert.equal(typeof snapshot.json.next_after_id, 'string');
    assert.ok(snapshot.json.points.every((p) => typeof p.id === 'string'));
    assert.ok(snapshot.json.points.every((p) => typeof p.device_point_id === 'string'));

    // A delayed/offline fix has an older recorded_at but a newer durable DB id.
    // The id cursor must catch it; a recorded_at cursor would lose it forever.
    const oldRecordedAt = new Date(new Date(started.json.started_at).getTime() + 1).toISOString();
    const oldRecordedAt2 = new Date(new Date(started.json.started_at).getTime() + 2).toISOString();
    const emitted = [];
    const originalEmit = realtime.emit;
    realtime.emit = (tenantId, resource) => { emitted.push({ tenantId, resource }); };
    try {
      const late = await api('POST', '/v1/movement/points/batch', {
        token: mvToken,
        body: { points: [
          {
            device_point_id: 999,
            recorded_at: oldRecordedAt,
            lat: 12.9701,
            lng: 77.5901,
            accuracy_m: 8,
          },
          {
            device_point_id: 1000,
            recorded_at: oldRecordedAt2,
            lat: 12.9702,
            lng: 77.5902,
            accuracy_m: 8,
          },
        ] },
      });
      assert.equal(late.status, 200, JSON.stringify(late.json));
      assert.equal(late.json.accepted, 2);
      assert.ok(await eventually(() => emitted.some((e) => e.resource === 'movement_points')));
    } finally {
      realtime.emit = originalEmit;
    }

    const delta = await api(
      'GET',
      `/v1/movement/requests/${requestId}/points?after_id=${snapshot.json.next_after_id}&limit=1`,
      { token: emp.token }
    );
    assert.equal(delta.status, 200, JSON.stringify(delta.json));
    assert.equal(delta.json.points.length, 1);
    assert.equal(delta.json.points[0].device_point_id, '999');
    assert.equal(delta.json.points[0].recorded_at, oldRecordedAt);
    assert.equal(delta.json.has_more, true);
    assert.equal(delta.json.raw_point_count, 7, 'delta carries the total session rollup, not page size');
    assert.equal(typeof delta.json.next_after_id, 'string');

    const delta2 = await api(
      'GET',
      `/v1/movement/requests/${requestId}/points?after_id=${delta.json.next_after_id}&limit=1`,
      { token: emp.token }
    );
    assert.equal(delta2.status, 200, JSON.stringify(delta2.json));
    assert.equal(delta2.json.points.length, 1);
    assert.equal(delta2.json.points[0].device_point_id, '1000');
    assert.equal(delta2.json.points[0].recorded_at, oldRecordedAt2);
    assert.equal(delta2.json.has_more, false);
    assert.notEqual(delta2.json.points[0].id, delta.json.points[0].id);
  });

  it('rejects invalid timestamps and stores delayed points without inflating route distance', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, {
      token: emp.token,
    });
    assert.equal(started.status, 201, JSON.stringify(started.json));
    const sessionId = started.json.session_id;
    const startedAtMs = new Date(started.json.started_at).getTime();

    // Leave enough wall-clock room to create deterministic post-start samples, and let this
    // host's clock pass the database-issued start before any point is timestamped.
    await afterServerClock(started.json.started_at);
    const baselineAt = startedAtMs + 2;
    const baseline = [
      {
        device_point_id: 10,
        recorded_at: new Date(baselineAt).toISOString(),
        lat: 12.9700,
        lng: 77.5900,
      },
      {
        device_point_id: 11,
        recorded_at: new Date(baselineAt + 2).toISOString(),
        lat: 12.9710,
        lng: 77.5910,
      },
    ];
    const first = await api('POST', '/v1/movement/points/batch', {
      token: started.json.movement_token,
      body: { points: baseline },
    });
    assert.equal(first.status, 200, JSON.stringify(first.json));
    assert.equal(first.json.accepted, 2);

    const before = (await adminPool.query(
      'SELECT distance_m, last_point_at FROM anvatrix.movement_sessions WHERE id=$1',
      [sessionId]
    )).rows[0];
    const delayed = await api('POST', '/v1/movement/points/batch', {
      token: started.json.movement_token,
      body: {
        points: [{
          device_point_id: 12,
          recorded_at: new Date(baselineAt + 1).toISOString(),
          lat: 13.5000,
          lng: 78.5000,
        }],
      },
    });
    assert.equal(delayed.status, 200, JSON.stringify(delayed.json));
    assert.equal(delayed.json.accepted, 1);
    const delayedRow = (await adminPool.query(
      `SELECT segment_distance_m, speed_kmh
         FROM anvatrix.movement_points
        WHERE movement_id=$1 AND device_point_id=12`,
      [sessionId]
    )).rows[0];
    assert.equal(delayedRow.segment_distance_m, null);
    assert.equal(delayedRow.speed_kmh, null);
    const afterDelayed = (await adminPool.query(
      'SELECT distance_m, last_point_at FROM anvatrix.movement_sessions WHERE id=$1',
      [sessionId]
    )).rows[0];
    assert.equal(afterDelayed.distance_m, before.distance_m);
    assert.equal(
      new Date(afterDelayed.last_point_at).getTime(),
      new Date(before.last_point_at).getTime()
    );

    const bounded = await api('POST', '/v1/movement/points/batch', {
      token: started.json.movement_token,
      body: {
        points: [
          {
            device_point_id: 13,
            recorded_at: new Date(startedAtMs - 1).toISOString(),
            lat: 12.9720,
            lng: 77.5920,
          },
          {
            device_point_id: 14,
            recorded_at: new Date(Date.now() + 3 * 60_000).toISOString(),
            lat: 12.9730,
            lng: 77.5930,
          },
          {
            device_point_id: 15,
            recorded_at: new Date().toISOString(),
            lat: 12.9720,
            lng: 77.5920,
          },
        ],
      },
    });
    assert.equal(bounded.status, 200, JSON.stringify(bounded.json));
    assert.equal(bounded.json.accepted, 1);
    assert.equal(bounded.json.rejected, 2);
    assert.equal(bounded.json.rejected_before_start, 1);
    assert.equal(bounded.json.rejected_in_future, 1);
  });

  it('completion drains the final phone buffer, then revokes the upload token', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, { token: emp.token });
    const mvToken = started.json.movement_token;
    const sessionId = started.json.session_id;
    await new Promise((resolve) => setTimeout(resolve, 5));
    await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: { points: mkPoints([0, 1], started.json.started_at) },
    });
    // Pin the buffered fix just after start so this cross-machine integration
    // test is independent of local-vs-Neon wall-clock drift around completion.
    const finalBuffer = [{
      device_point_id: 2,
      recorded_at: new Date(new Date(started.json.started_at).getTime() + 3).toISOString(),
      lat: 12.971,
      lng: 77.591,
      accuracy_m: 10,
    }];

    const done = await api('POST', `/v1/movement/requests/${requestId}/completion`, { token: emp.token, body: { note: 'Done' } });
    assert.equal(done.status, 200, JSON.stringify(done.json));
    assert.equal(done.json.status, 'completed');

    const endedAt = (await adminPool.query(
      'SELECT ended_at FROM anvatrix.movement_sessions WHERE id=$1',
      [sessionId]
    )).rows[0].ended_at;
    await new Promise((resolve) => setTimeout(resolve, 10));

    // The 24-hour offline-retry grace accepts only this matching phone token's
    // final pre-end buffer; a point recorded after completion is rejected.
    const finalDrain = await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: {
        points: [
          ...finalBuffer,
          {
            device_point_id: 99,
            recorded_at: new Date(new Date(endedAt).getTime() + 1).toISOString(),
            lat: 12.98,
            lng: 77.60,
          },
        ],
      },
    });
    assert.equal(finalDrain.status, 200, JSON.stringify(finalDrain.json));
    assert.equal(finalDrain.json.final_drain, true);
    assert.equal(finalDrain.json.accepted, 1);
    assert.equal(finalDrain.json.rejected_after_end, 1);

    // Outside the grace the session-scoped token is dead.
    await adminPool.query(
      `UPDATE anvatrix.movement_sessions
          SET started_at=now() - interval '26 hours', ended_at=now() - interval '25 hours'
        WHERE id=$1`,
      [sessionId]
    );
    const after = await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: { points: mkPoints([3], started.json.started_at) },
    });
    assert.equal(after.status, 401, JSON.stringify(after.json));
    assert.equal(after.json.error, 'session_not_active');

    // A lost completion response is safe to retry after reconnect/logout.
    const again = await api('POST', `/v1/movement/requests/${requestId}/completion`, { token: emp.token });
    assert.equal(again.status, 200, JSON.stringify(again.json));
    assert.deepEqual(again.json, {
      id: sessionId,
      status: 'completed',
      review_required: false,
      already_ended: true,
    });
  });

  it('required completion review is visible in trail/reports until a manager reviews it', async (t) => {
    if (!ready) return t.skip(SKIP);
    const admin = await mkUser({ role: 'admin' });
    const enabled = await api('PATCH', '/v1/movement/settings', {
      token: admin.token,
      body: { require_completion_approval: true },
    });
    assert.equal(enabled.status, 200, JSON.stringify(enabled.json));

    try {
      const { emp, requestId } = await onDutyEmployee(ids.brA);
      const started = await api('POST', `/v1/movement/requests/${requestId}/start`, { token: emp.token });
      assert.equal(started.status, 201, JSON.stringify(started.json));

      const done = await api('POST', `/v1/movement/requests/${requestId}/completion`, {
        token: emp.token,
        body: { note: 'Customer visit finished' },
      });
      assert.equal(done.status, 200, JSON.stringify(done.json));
      assert.equal(done.json.review_required, true);

      const trail = await api('GET', `/v1/movement/requests/${requestId}/trail`, { token: emp.token });
      assert.equal(trail.status, 200, JSON.stringify(trail.json));
      assert.equal(trail.json.session.end_reason, 'employee_completed_review_required');
      assert.equal(trail.json.session.reviewed_at, null);

      const pending = await api('GET', '/v1/movement/reports?status=review_required', { token: admin.token });
      assert.equal(pending.status, 200, JSON.stringify(pending.json));
      assert.ok(pending.json.rows.some((row) => row.request_id === requestId));

      const reviewed = await api('POST', `/v1/movement/requests/${requestId}/complete-review`, {
        token: admin.token,
        body: { note: 'Route verified' },
      });
      assert.equal(reviewed.status, 200, JSON.stringify(reviewed.json));

      const cleared = await api('GET', '/v1/movement/reports?status=review_required', { token: admin.token });
      assert.equal(cleared.status, 200, JSON.stringify(cleared.json));
      assert.ok(!cleared.json.rows.some((row) => row.request_id === requestId));
    } finally {
      await api('PATCH', '/v1/movement/settings', {
        token: admin.token,
        body: { require_completion_approval: false },
      });
    }
  });

  it('admin force-stop ends the trip and revokes the token; a cross-branch manager is 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, { token: emp.token });
    const mvToken = started.json.movement_token;

    // a manager of ANOTHER branch cannot force-stop this trip → 404 (can't probe).
    const mgrB = await mkUser({ role: 'manager', branchId: ids.brB });
    const wrong = await api('POST', `/v1/movement/requests/${requestId}/force-stop`, { token: mgrB.token });
    assert.equal(wrong.status, 404);

    const admin = await mkUser({ role: 'admin' });
    const fs = await api('POST', `/v1/movement/requests/${requestId}/force-stop`, { token: admin.token });
    assert.equal(fs.status, 200, JSON.stringify(fs.json));
    assert.equal(fs.json.status, 'force_stopped');

    // The employee phone may still have an offline stop queued. A retry reports
    // the already-terminal server state rather than manufacturing a conflict.
    const completionRetry = await api(
      'POST',
      `/v1/movement/requests/${requestId}/completion`,
      { token: emp.token }
    );
    assert.equal(completionRetry.status, 200, JSON.stringify(completionRetry.json));
    assert.equal(completionRetry.json.id, fs.json.id);
    assert.equal(completionRetry.json.status, 'force_stopped');
    assert.equal(completionRetry.json.already_ended, true);

    const after = await api('POST', '/v1/movement/points/batch', {
      token: mvToken,
      body: { points: mkPoints([0], started.json.started_at) },
    });
    assert.equal(after.status, 401);
  });

  it('complete-review: a manager reviews a trip; cannot review their OWN', async (t) => {
    if (!ready) return t.skip(SKIP);
    // A MANAGER is a tracked employee too — start + complete their own trip, then try to review it.
    const mgr = await mkUser({ role: 'manager', branchId: ids.brA });
    await mkOpenAttendance(mgr.id, ids.brA);
    const reqId = await mkApprovedRequest(mgr.id, ids.brA);
    await api('POST', `/v1/movement/requests/${reqId}/start`, { token: mgr.token });
    const admin = await mkUser({ role: 'admin' });
    const early = await api('POST', `/v1/movement/requests/${reqId}/complete-review`, {
      token: admin.token,
      body: { note: 'Must not review an active trip' },
    });
    assert.equal(early.status, 409);
    assert.equal(early.json.error, 'trip_not_ended');
    await api('POST', `/v1/movement/requests/${reqId}/completion`, { token: mgr.token });

    const own = await api('POST', `/v1/movement/requests/${reqId}/complete-review`, { token: mgr.token, body: { note: 'looks fine' } });
    assert.equal(own.status, 403);
    assert.equal(own.json.error, 'cannot_review_own');

    const rev = await api('POST', `/v1/movement/requests/${reqId}/complete-review`, { token: admin.token, body: { note: 'Verified' } });
    assert.equal(rev.status, 200, JSON.stringify(rev.json));
    assert.equal(rev.json.reviewed, true);
  });

  it('trail is branch-scoped and writes a DPDP access-log for a third-party view (not for self)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { emp, requestId } = await onDutyEmployee(ids.brA);
    const started = await api('POST', `/v1/movement/requests/${requestId}/start`, { token: emp.token });
    await new Promise((resolve) => setTimeout(resolve, 5));
    await api('POST', '/v1/movement/points/batch', {
      token: started.json.movement_token,
      body: { points: mkPoints([0, 1], started.json.started_at) },
    });

    // a cross-branch manager cannot see the trail → 404.
    const mgrB = await mkUser({ role: 'manager', branchId: ids.brB });
    const wrong = await api('GET', `/v1/movement/requests/${requestId}/trail`, { token: mgrB.token });
    assert.equal(wrong.status, 404);
    const wrongLive = await api('GET', `/v1/movement/requests/${requestId}/points`, { token: mgrB.token });
    assert.equal(wrongLive.status, 404);

    // A plain employee never inherits another employee's exact GPS access merely
    // because reporting configuration points at them; manager-tier is required.
    const plainReporter = await mkUser({ role: 'user', branchId: ids.brA });
    await adminPool.query(
      'UPDATE anvatrix.users SET reporting_to_user_id=$2 WHERE id=$1',
      [emp.id, plainReporter.id]
    );
    const leakedDetail = await api('GET', `/v1/movement/requests/${requestId}`, { token: plainReporter.token });
    assert.equal(leakedDetail.status, 404);
    const leakedTrail = await api('GET', `/v1/movement/requests/${requestId}/trail`, { token: plainReporter.token });
    assert.equal(leakedTrail.status, 404);
    const leakedLive = await api('GET', `/v1/movement/requests/${requestId}/points`, { token: plainReporter.token });
    assert.equal(leakedLive.status, 404);

    // the employee sees their OWN trail → 200, and NO access-log row (self view is not third-party).
    const mine = await api('GET', `/v1/movement/requests/${requestId}/trail`, { token: emp.token });
    assert.equal(mine.status, 200);
    const myLive = await api('GET', `/v1/movement/requests/${requestId}/points`, { token: emp.token });
    assert.equal(myLive.status, 200);

    // an admin views it → 200 AND a movement_access_log row is written (per-open DPDP audit).
    const admin = await mkUser({ role: 'admin' });
    const seen = await api('GET', `/v1/movement/requests/${requestId}/trail`, { token: admin.token });
    assert.equal(seen.status, 200, JSON.stringify(seen.json));
    const logged = await eventually(() => adminPool.query(
      `SELECT 1 FROM anvatrix.movement_access_log
        WHERE tenant_id=$1 AND accessed_by_user_id=$2 AND target_user_id=$3 AND action='view_trail'`,
      [ids.tenant, admin.id, emp.id]
    ).then((r) => r.rowCount > 0));
    assert.ok(logged, 'an admin viewing a third-party trail is DPDP-logged');

    const liveSeen = await api('GET', `/v1/movement/requests/${requestId}/points`, {
      token: admin.token,
    });
    assert.equal(liveSeen.status, 200, JSON.stringify(liveSeen.json));
    const liveLogged = await eventually(() => adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.movement_access_log
        WHERE tenant_id=$1 AND accessed_by_user_id=$2 AND target_user_id=$3
          AND action='view_live_route'`,
      [ids.tenant, admin.id, emp.id]
    ).then((r) => r.rows[0].n === 1));
    assert.ok(liveLogged, 'initial third-party live route is DPDP-logged once');

    const delta = await api(
      'GET',
      `/v1/movement/requests/${requestId}/points?after_id=${liveSeen.json.next_after_id}`,
      { token: admin.token }
    );
    assert.equal(delta.status, 200, JSON.stringify(delta.json));
    const liveLogCount = (await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.movement_access_log
        WHERE tenant_id=$1 AND accessed_by_user_id=$2 AND target_user_id=$3
          AND action='view_live_route'`,
      [ids.tenant, admin.id, emp.id]
    )).rows[0].n;
    assert.equal(liveLogCount, 1, 'cursor deltas do not explode the access ledger');
  });
});
