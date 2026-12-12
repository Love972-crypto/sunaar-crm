'use strict';
// ============================================================================
// Call-recording reliability audit 21-Aug-2026 — server-side reconciliation:
//   1. /v1/calls/sync persists the device's recording claim (recording_expected_at)
//      in the same transaction that stores the call.
//   2. An aged, unfulfilled promise is re-offered via wanted_recordings on the
//      /heartbeat (and /sync) response — the re-offer channel a device whose upload
//      jobs died recovers from.
//   3. A device-reported terminal loss (recording_blocked_reason=source_file_missing)
//      becomes an explicit recording_missing_reason and stops the re-offers.
//   4. A fulfilled (active) recording drops out of wanted_recordings.
//   5. GET multipart/status reports a sweeper-reaped 'failed' row as 'not_initialized'
//      so clients re-init instead of wedging in an infinite status→retry loop.
// Mirrors calls.test.js' harness + skip discipline.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const r2 = require('../src/services/r2');

const PREFIX = 'zzrecrec-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const INSTALL = `flutter-${RUN}`;

const ids = { tenant: null, agent: null };
let server;
let BASE;
let ready = false;
let tok;
let realIsConfigured;

async function api(method, path, { token, body } = {}) {
  const headers = {};
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers['content-type'] = 'application/json';
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) {
    try { json = JSON.parse(text); } catch { json = text; }
  }
  return { status: res.status, json };
}

// tenantContext commits on the response 'finish' event, which can land a few ms after
// the client sees the 200 — poll committed state instead of racing it.
async function eventually(fn, { tries = 40, delayMs = 50 } = {}) {
  let last = null;
  for (let i = 0; i < tries; i += 1) {
    last = await fn();
    if (last) return last;
    await new Promise((r) => setTimeout(r, delayMs));
  }
  return last;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.call_recordings WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_sync_heartbeats WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

function callWithRecording(deviceCallId, dateMs, { blockedReason } = {}) {
  const call = {
    device_call_id: deviceCallId,
    number: '+91 98111 22233',
    type: 'incoming',
    duration_seconds: 90,
    date_ms: dateMs,
    cached_name: 'Recorded Buyer',
  };
  if (blockedReason) {
    call.recording_blocked_reason = blockedReason;
  } else {
    call.recording = {
      file_name: `${deviceCallId}.m4a`,
      timestamp_ms: dateMs,
      size_bytes: 350_000,
      mime_type: 'audio/mp4',
      duration_ms: 88_000,
    };
  }
  return call;
}

async function callRow(deviceCallId) {
  return (await adminPool.query(
    `SELECT id, device_call_id, recording_expected_at, recording_missing_reason
       FROM anvatrix.call_logs
      WHERE tenant_id = $1 AND device_call_id = $2`,
    [ids.tenant, deviceCallId]
  )).rows[0] || null;
}

before(async () => {
  const probes = await adminPool.query(
    `SELECT to_regclass('anvatrix.call_logs') IS NOT NULL
        AND to_regclass('anvatrix.call_recordings') IS NOT NULL
        AND (SELECT count(*)::int FROM information_schema.columns
              WHERE table_schema='anvatrix' AND table_name='call_logs'
                AND column_name IN ('recording_expected_at','recording_missing_reason')) = 2
        AS ready`
  );
  ready = probes.rows[0]?.ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1, 'ZZ RecRec', $2) RETURNING id`,
    [SLUG, `${SLUG}@zztest.invalid`]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZ RecRec Agent', '9828230001', $2, $3, TRUE) RETURNING id`,
    [ids.tenant, `agent@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  tok = signAccessToken({
    id: ids.agent,
    tenant_id: ids.tenant,
    branch_id: null,
    role: 'user',
    name: 'agent',
    email: `agent@${SLUG}.invalid`,
    token_version: 1,
  });
  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  if (realIsConfigured) r2.isConfigured = realIsConfigured;
  if (ready) await sweep();
  if (server) await new Promise((resolve) => server.close(resolve));
});

describe('call recording reconciliation (audit 21-Aug-2026)', () => {
  it('persists the recording promise from /sync and offers the upload', async (t) => {
    if (!ready) return t.skip('call reconciliation migrations not applied');
    const res = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: INSTALL,
        calls: [callWithRecording('dc_promise_1', Date.now() - 60_000)],
      },
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.pending_recordings.length, 1);
    assert.equal(res.json.pending_recordings[0].device_call_id, 'dc_promise_1');
    // Fresh promises stay out of wanted_recordings (10-minute grace for in-flight uploads).
    assert.deepEqual(res.json.wanted_recordings, []);
    const row = await eventually(async () => {
      const found = await callRow('dc_promise_1');
      return found && found.recording_expected_at ? found : null;
    });
    assert.ok(row, 'recording_expected_at must be stamped in the /sync transaction');
  });

  it('re-offers an aged unfulfilled promise via the heartbeat wanted_recordings', async (t) => {
    if (!ready) return t.skip('call reconciliation migrations not applied');
    await adminPool.query(
      `UPDATE anvatrix.call_logs
          SET recording_expected_at = now() - interval '20 minutes'
        WHERE tenant_id = $1 AND device_call_id = 'dc_promise_1'`,
      [ids.tenant]
    );
    const res = await api('POST', '/v1/calls/heartbeat', {
      token: tok,
      body: { device_install_id: INSTALL, status: 'ok', platform: 'android' },
    });
    assert.equal(res.status, 200);
    const wanted = res.json.wanted_recordings || [];
    const entry = wanted.find((w) => w.device_call_id === 'dc_promise_1');
    assert.ok(entry, 'aged promise must be re-offered on the heartbeat');
    assert.ok(entry.call_id, 're-offer carries the server call id');
  });

  it('records a device-reported terminal loss and stops re-offering it', async (t) => {
    if (!ready) return t.skip('call reconciliation migrations not applied');
    const res = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: INSTALL,
        calls: [callWithRecording('dc_promise_1', Date.now() - 60_000, {
          blockedReason: 'source_file_missing',
        })],
      },
    });
    assert.equal(res.status, 200);
    const row = await eventually(async () => {
      const found = await callRow('dc_promise_1');
      return found && found.recording_missing_reason ? found : null;
    });
    assert.ok(row, 'loss must be recorded');
    assert.equal(row.recording_missing_reason, 'source_file_missing');
    assert.equal(row.recording_expected_at, null);
    const heartbeat = await api('POST', '/v1/calls/heartbeat', {
      token: tok,
      body: { device_install_id: INSTALL, status: 'ok', platform: 'android' },
    });
    const wanted = heartbeat.json.wanted_recordings || [];
    assert.equal(wanted.find((w) => w.device_call_id === 'dc_promise_1'), undefined);
  });

  it('drops a fulfilled recording out of wanted_recordings', async (t) => {
    if (!ready) return t.skip('call reconciliation migrations not applied');
    const sync = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: INSTALL,
        calls: [callWithRecording('dc_promise_2', Date.now() - 30_000)],
      },
    });
    assert.equal(sync.status, 200);
    const row = await eventually(() => callRow('dc_promise_2'));
    assert.ok(row);
    await adminPool.query(
      `UPDATE anvatrix.call_logs
          SET recording_expected_at = now() - interval '30 minutes'
        WHERE tenant_id = $1 AND device_call_id = 'dc_promise_2'`,
      [ids.tenant]
    );
    await adminPool.query(
      `INSERT INTO anvatrix.call_recordings
         (tenant_id, call_log_id, agent_user_id, storage_key, status)
       VALUES ($1, $2, $3, $4, 'active')`,
      [ids.tenant, row.id, ids.agent, `zz-test/${SLUG}/rec2.m4a`]
    );
    const heartbeat = await api('POST', '/v1/calls/heartbeat', {
      token: tok,
      body: { device_install_id: INSTALL, status: 'ok', platform: 'android' },
    });
    const wanted = heartbeat.json.wanted_recordings || [];
    assert.equal(wanted.find((w) => w.device_call_id === 'dc_promise_2'), undefined);
  });

  it('reports a sweeper-reaped failed multipart row as not_initialized', async (t) => {
    if (!ready) return t.skip('call reconciliation migrations not applied');
    const multipartReady = (await adminPool.query(
      `SELECT count(*)::int AS n FROM information_schema.columns
        WHERE table_schema='anvatrix' AND table_name='call_recordings'
          AND column_name='multipart_upload_id'`
    )).rows[0]?.n === 1;
    if (!multipartReady) return t.skip('multipart migration not applied');
    const sync = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: INSTALL,
        calls: [callWithRecording('dc_promise_3', Date.now() - 30_000)],
      },
    });
    assert.equal(sync.status, 200);
    const row = await eventually(() => callRow('dc_promise_3'));
    assert.ok(row);
    await adminPool.query(
      `INSERT INTO anvatrix.call_recordings
         (tenant_id, call_log_id, agent_user_id, storage_key, status, size_bytes)
       VALUES ($1, $2, $3, $4, 'failed', 42000000)`,
      [ids.tenant, row.id, ids.agent, `zz-test/${SLUG}/rec3.m4a`]
    );
    // The 'failed' short-circuit answers before any R2 call; only the config probe runs.
    realIsConfigured = realIsConfigured || r2.isConfigured;
    r2.isConfigured = () => true;
    try {
      const res = await api('GET', `/v1/calls/${row.id}/recording/multipart/status`, { token: tok });
      assert.equal(res.status, 200);
      assert.equal(res.json.status, 'not_initialized');
      assert.deepEqual(res.json.uploaded_parts, []);
    } finally {
      r2.isConfigured = realIsConfigured;
    }
  });
});
