// ============================================================================
// Day 110 (Phase 2 close) — end-to-end smoke of the communications chain that
// ACTUALLY fires, stitched across the two live producers + the recording path.
// ============================================================================
// Re-scoped from the original T1 wording after the mandatory Day-110 plan review
// (run wf_f9e00e12-495, 2026-06-22; 21 agents, 6 adversarial reviewers). The original
// chain referenced producers that DO NOT EXIST:
//   • there is NO `lead.created` event — the only wired lead producer is `lead.assigned`
//     (fires on PATCH /v1/customers/:id when the assignee changes to a different real user);
//   • there is NO `call.completed`/`call.missed` producer — `/recording/confirm` fires ONLY
//     `realtime.emit(tenantId,'calls')` (the SSE play-button signal), NOT an FCM push and NOT
//     a durable notifications row. `call.missed` is `producer:false` in eventTypes.js.
// So this test asserts the DURABLE / observable artifacts, never an FCM tray push (post-commit
// best-effort, manual real-device step) and never a phantom call-completion notification.
//
// Scope split with D144: this uses the NON-REGULATED, opt-in disclosure path
// (settings.recording_disclosure_required = true) + a FOREGROUND session token
// (isDeviceSync = false, so the device-sync auto_attest 403 gate is never reached).
// D144 owns the regulated-vertical seeding (loan_dsa / collection_nbfc / insurance).
//
// Runs against the LIVE Neon DB. Creates rows ONLY under the `zz110e2e-` prefix (disjoint
// from every other suite — files run in PARALLEL under --test-concurrency), FK-safe teardown.
// R2 + realtime are faked with node:test mock.method() on the require()'d singletons (the
// callRecordingMultipart.test.js pattern) so NO live R2 credentials are needed. The recording
// leg SELF-SKIPS until the call_logs + call_recordings migrations are applied; the lead.assigned
// leg always runs (notifications + customers tables have always existed).
// EOD check: the recording leg must REPORT AS RUN, not skipped (run `npm run migrate:all` first).
// ============================================================================

const { describe, it, before, after, mock } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server'); // require.main !== module → no auto-listen
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const r2 = require('../src/services/r2');
const realtime = require('../src/services/realtime');

const PREFIX = 'zz110e2e-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP_REC = 'call_logs/call_recordings not migrated — run: npm run migrate:all';
const CUSTOMER_PHONE = '+919800012345';
const DEVICE_INSTALL = `dev-install-${RUN}`;
const DISCLOSURE_PREAMBLE = 'This call is recorded for quality and training purposes.';

let server;
let BASE;
let recordingReady = false;
const ids = { tenant: null, admin: null, agentA: null, agentB: null, lead: null };
const tokens = {};

async function api(method, path, { token, body } = {}) {
  const h = {};
  if (token) h.authorization = `Bearer ${token}`;
  if (body !== undefined) h['content-type'] = 'application/json';
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({
    id: u.id, tenant_id: ids.tenant, branch_id: null,
    role: u.role, name: u.name, email: u.email, token_version: 1,
  });
}

// tenantContext COMMITs the request txn on the Express response 'finish' event, which can land a
// few ms AFTER fetch() resolves — so any bare adminPool read taken right after a write races the
// commit. Poll until the committed state appears (or time out → the assertion still fails honestly).
async function eventually(fn, ms = 4000) {
  const t0 = Date.now();
  for (;;) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    if (Date.now() - t0 > ms) return v;
    await new Promise((r) => setTimeout(r, 50)); // eslint-disable-line no-await-in-loop
  }
}

function sawCallsEmit() {
  return realtime.emit.mock.calls.some(
    (c) => c.arguments[0] === ids.tenant && c.arguments[1] === 'calls',
  );
}

async function leadAssignedRows(userId) {
  return (await adminPool.query(
    `SELECT id, event_type, deep_link, payload, priority FROM anvatrix.notifications
      WHERE tenant_id = $1 AND user_id = $2 AND event_type = 'lead.assigned'
      ORDER BY id`,
    [ids.tenant, userId]
  )).rows;
}

async function callLogByDeviceId(deviceCallId) {
  return (await adminPool.query(
    `SELECT id, customer_id, agent_user_id, call_type FROM anvatrix.call_logs
      WHERE tenant_id = $1 AND device_call_id = $2 LIMIT 1`,
    [ids.tenant, deviceCallId]
  )).rows[0] || null;
}

async function recRow(callId) {
  return (await adminPool.query(
    `SELECT status, disclosure_required, disclosure_accepted_at, size_bytes
       FROM anvatrix.call_recordings WHERE call_log_id = $1 LIMIT 1`,
    [callId]
  )).rows[0] || null;
}

// Insert a call_log directly (bypasses /sync) — used only by the gate-is-real guard test so it
// doesn't collide with the happy-path call's already-active recording.
async function insertCall(deviceCallId) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.call_logs
       (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id, call_type, occurred_at)
     VALUES ($1, $2, $3, $4, $5, 'outgoing', now()) RETURNING id`,
    [ids.tenant, ids.agentB, ids.lead, DEVICE_INSTALL, deviceCallId]
  )).rows[0].id;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  try { await adminPool.query(`DELETE FROM anvatrix.call_recordings WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_sync_heartbeats WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.device_tokens WHERE ${inZz}`, like); } catch {} // bare FK to users → delete BEFORE users
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app') {
    throw new Error(`RLS role not active (app pool=${appUser}); need ANVATRIX_APP_DB_* in backend/.env`);
  }
  // Composite migration probe: the recording leg needs BOTH call_logs and call_recordings.
  const probe = await adminPool.query(
    `SELECT to_regclass('anvatrix.call_logs') AS logs, to_regclass('anvatrix.call_recordings') AS recs`
  );
  recordingReady = !!(probe.rows[0] && probe.rows[0].logs != null && probe.rows[0].recs != null);

  await sweep();

  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings)
     VALUES ($1, $2, $3, $4::jsonb) RETURNING id`,
    [
      SLUG, 'ZZ110 Phase2 close', `${SLUG}@zz110e2e.invalid`,
      // Non-regulated tenant, disclosure via the OPT-IN settings path (NOT industry).
      JSON.stringify({ recording_disclosure_required: true, recording_disclosure_preamble: DISCLOSURE_PREAMBLE }),
    ]
  )).rows[0].id;

  const mkUser = async (role, label, mobile, isCrm = false) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
       VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING id`,
      [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz110e2e.invalid`, FAKE_HASH, isCrm]
    )).rows[0].id;

  ids.admin = await mkUser('admin', 'admin', '9710000001');        // reassignment actor (full scope)
  ids.agentA = await mkUser('user', 'agentA', '9710000002', true);  // initial assignee
  ids.agentB = await mkUser('user', 'agentB', '9710000003', true);  // reassignment target + the caller

  // Lead starts assigned to agentA, branch_id NULL (avoids the scope-clause 404 on PATCH), phone set
  // so a synced call links to it.
  ids.lead = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, phone_e164, branch_id)
     VALUES ($1, 'ZZ110 Lead', 'lead', $2, $3, NULL) RETURNING id`,
    [ids.tenant, ids.agentA, CUSTOMER_PHONE]
  )).rows[0].id;

  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'admin', email: 'admin@x' });
  tokens.agentB = mint({ id: ids.agentB, role: 'user', name: 'agentB', email: 'b@x' });

  // Fake R2 — no live creds. headObject is MANDATORY: /confirm calls it AFTER the route-level
  // isConfigured() gate, and r2.headObject → client() re-throws "R2 not configured" if left unmocked.
  // contentType 'audio/mp4' is browser-decodable, so maybeTranscodeToMp3 early-returns (never touches
  // r2.getObjectBytes) regardless of whether ffmpeg-static is installed in the dev env.
  mock.method(r2, 'isConfigured', () => true);
  mock.method(r2, 'presignPut', async () => 'https://r2.invalid/put?sig=x');
  mock.method(r2, 'headObject', async () => ({ size: 481920, contentType: 'audio/mp4' }));
  // Spy the realtime notify so the /confirm 'calls' emit is assertable (and the 300ms coalesce never
  // fires during the suite). No SSE clients are connected here anyway.
  mock.method(realtime, 'emit', () => {});

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  mock.restoreAll();
  try {
    if (server) await new Promise((r) => server.close(r));
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('Day 110 — Phase 2 close E2E (lead.assigned → call sync → recording confirm)', () => {
  it('leg 1: reassigning the lead writes a durable lead.assigned row + unread-count for the new assignee', async () => {
    const r = await api('PATCH', `/v1/customers/${ids.lead}`, {
      token: tokens.admin, body: { assigned_agent_id: ids.agentB },
    });
    assert.equal(r.status, 200);
    assert.equal(r.json.customer.assigned_agent_id, ids.agentB);

    // Positive assertion on the RECIPIENT row. (Note: dispatch() always writes the durable in-app row
    // for every recipient; the actor self-suppression in notify.js only skips the FCM PUSH, never the
    // row — so we assert what the recipient receives, NOT a "no row for the actor" claim.)
    const rows = await eventually(async () => {
      const x = await leadAssignedRows(ids.agentB);
      return x.length ? x : null;
    });
    assert.equal(rows.length, 1, 'exactly one lead.assigned row for the new assignee');
    assert.equal(rows[0].deep_link, `anvatrix://lead/${ids.lead}`, 'deep link targets the lead');
    assert.equal(rows[0].priority, 'HIGH', 'lead.assigned is HIGH per the catalogue');
    assert.equal(rows[0].payload.customer_id, ids.lead, 'payload carries the customer id');

    // The previous assignee (agentA) must NOT be notified.
    assert.equal((await leadAssignedRows(ids.agentA)).length, 0, 'the previous assignee is not notified');

    // The in-app deliverable: the public unread-count reflects it for the new assignee.
    const c = await api('GET', '/v1/notifications/unread-count', { token: tokens.agentB });
    assert.equal(c.status, 200);
    assert.ok(c.json.count >= 1, 'new assignee has an unread notification');
  });

  it('leg 2: synced call → upload-url + confirm flips recording to active (disclosure stamped) + emits realtime "calls"', async (t) => {
    if (!recordingReady) return t.skip(SKIP_REC);

    // The agent's phone reports the call (device → backend ingestion). A foreground session token is
    // accepted by callSyncAuth; agentB is a 'user' (super_admin is owner_not_tracked).
    const deviceCallId = `dc-${RUN}-happy`;
    const sync = await api('POST', '/v1/calls/sync', {
      token: tokens.agentB,
      body: {
        device_install_id: DEVICE_INSTALL,
        calls: [{
          device_call_id: deviceCallId,
          number: CUSTOMER_PHONE,
          type: 'outgoing',
          duration_seconds: 61,
          date_ms: Date.now() - 60_000,
        }],
      },
    });
    assert.equal(sync.status, 200, 'sync accepted');
    assert.equal(sync.json.ok, true);

    const call = await eventually(async () => callLogByDeviceId(deviceCallId));
    assert.ok(call, 'the synced call landed in call_logs');
    const callId = call.id;

    realtime.emit.mock.resetCalls();

    // Foreground per-call attestation upload (isDeviceSync = false → the auto_attest 403 gate is
    // never reached). The opt-in tenant requires the disclosure proof fields.
    const up = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: tokens.agentB,
      body: {
        file_name: 'rec.m4a',
        content_type: 'audio/mp4',
        size_bytes: 481920,
        duration_ms: 61_000,
        disclosure_preamble_version: 'v1',
        disclosure_accepted_at: new Date().toISOString(),
      },
    });
    assert.equal(up.status, 200, 'upload-url issued');
    assert.ok(up.json.recording_id, 'returns a recording id');
    assert.ok(typeof up.json.upload_url === 'string' && up.json.upload_url.length > 0);
    assert.equal(up.json.disclosure_required, true, 'the disclosure gate is engaged for this tenant');

    // The client PUTs the bytes to the presigned URL (no-op in test). Then confirms.
    const conf = await api('POST', `/v1/calls/${callId}/recording/confirm`, { token: tokens.agentB });
    assert.equal(conf.status, 200, 'confirm succeeded');
    assert.equal(conf.json.status, 'active');

    // "Notification of call completion" == the realtime SSE play-button signal (NOT an FCM push).
    assert.ok(
      await eventually(async () => (sawCallsEmit() ? true : null)),
      'recording confirm emits a post-commit realtime "calls" signal so the play button appears',
    );

    const rec = await eventually(async () => {
      const row = await recRow(callId);
      return row && row.status === 'active' ? row : null;
    });
    assert.ok(rec, 'recording row went active after confirm');
    assert.equal(rec.status, 'active');
    assert.equal(rec.disclosure_required, true, 'disclosure_required persisted on the row');
    assert.ok(rec.disclosure_accepted_at, 'disclosure_accepted_at is stamped (attestation proof landed)');
  });

  it('leg 2 guard: the disclosure gate is NON-VACUOUS — upload-url without the attestation proof is 422', async (t) => {
    if (!recordingReady) return t.skip(SKIP_REC);
    // A fresh call (the happy-path recording is already active → a re-upload would 409). With the
    // tenant preamble set and a foreground token, the gate falls through to the proof check: a body
    // carrying a valid duration but NO disclosure_preamble_version/accepted_at MUST be refused. This
    // proves the opt-in disclosure path actually fired (guards against a green-but-compliance-blind test).
    const callId = await insertCall(`dc-${RUN}-nogate`);
    const res = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: tokens.agentB,
      body: { file_name: 'rec.m4a', content_type: 'audio/mp4', size_bytes: 481920, duration_ms: 61_000 },
    });
    assert.equal(res.status, 422, 'a disclosure-required tenant refuses an upload missing the attestation proof');
    assert.equal(res.json.error, 'recording_disclosure_required');
  });
});
