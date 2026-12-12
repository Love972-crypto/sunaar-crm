// ============================================================================
// Day-92 downstream: call-sync data-integrity hardening (calls.js /sync + upsert).
// ============================================================================
// Runs against the LIVE Neon DB, safe by construction: ONLY touches rows under the
// `zz92ci-` prefix (disjoint from every other suite — files run in PARALLEL, so a
// shared prefix would let suites delete each other's fixtures), FK-safe teardown,
// every assertion tenant-scoped. SELF-SKIPS until anvatrix.call_logs exists.
//
// Covers the three hardening properties:
//   1. GREATEST duration — a same-millisecond device_call_id collision (or a re-read
//      that lost a call's connected duration) can never SHORTEN the stored call.
//   2. Server-authoritative upload-state — /sync never re-offers a recording whose
//      upload already landed (call_recordings.status = 'active'), even if the client's
//      local "already uploaded" snapshot was lost. (Self-skips until call_recordings
//      is migrated.)
//   3. Lead-cap is race-safe — two CONCURRENT syncs at cap-1 can't both create a lead;
//      the transaction-scoped advisory lock in assertLeadCapacity serializes them.
//      This is a REGRESSION GUARD for the existing lock, not a new code path.
//
// Commit-race aware: tenantContext COMMITs on the response 'finish' event, a few ms
// AFTER the client gets its 200 (see calls.test.js / SESSION-HANDOFF §0.33). Reads
// poll until the committed state appears, or time out → the assertion fails honestly.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz92ci-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
// A safely-in-the-past occurrence (clock-independent: always < now, inside the 5-min skew gate).
const PAST_MS = Date.now() - 60 * 60 * 1000;

const ids = {
  tenant: null,
  agent: null,
  capTenant: null,
  capAgent: null,
  capPlan: null,
};
let server;
let BASE;
let ready = false;
let recordingsReady = false;
let tok;
let capTok;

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

async function eventually(fn, { tries = 60, delayMs = 50 } = {}) {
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
  await adminPool.query(`DELETE FROM anvatrix.customer_sources WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  try { await adminPool.query(`DELETE FROM anvatrix.tenant_subscriptions WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
  try { await adminPool.query('DELETE FROM anvatrix.subscription_plans WHERE code LIKE $1', like); } catch {}
}

function mint(userId, tenantId, role = 'user') {
  return signAccessToken({
    id: userId,
    tenant_id: tenantId,
    branch_id: null,
    role,
    name: role,
    email: `${role}@${SLUG}.invalid`,
    token_version: 1,
  });
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.call_logs') AS t")).rows[0].t != null;
  if (!ready) return;
  recordingsReady =
    (await adminPool.query("SELECT to_regclass('anvatrix.call_recordings') AS t")).rows[0].t != null;
  await sweep();

  // Main tenant (default Free plan, max_leads = 500) — duration + recording tests.
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1, 'ZZ92 CallIntegrity', $2) RETURNING id`,
    [SLUG, `${SLUG}@zz92ci.invalid`]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZ92 Agent', '9920000001', $2, $3, TRUE) RETURNING id`,
    [ids.tenant, `agent@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  tok = mint(ids.agent, ids.tenant);

  // Cap tenant — a DEDICATED plan with max_leads = 1, zero customers, so the concurrency
  // test starts exactly one slot below the cap. Isolated plan row (own code prefix).
  ids.capTenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1, 'ZZ92 CapTenant', $2) RETURNING id`,
    [`${SLUG}-cap`, `${SLUG}-cap@zz92ci.invalid`]
  )).rows[0].id;
  ids.capAgent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZ92 CapAgent', '9920000002', $2, $3, TRUE) RETURNING id`,
    [ids.capTenant, `capagent@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.capPlan = (await adminPool.query(
    `INSERT INTO anvatrix.subscription_plans (code, name, limits, features, is_public)
     VALUES ($1, 'ZZ92 Tiny', '{"max_leads":1}'::jsonb, '{}'::jsonb, FALSE) RETURNING id`,
    [`${SLUG}-plan`]
  )).rows[0].id;
  await adminPool.query(
    `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status)
     VALUES ($1, $2, 'active')`,
    [ids.capTenant, ids.capPlan]
  );
  capTok = mint(ids.capAgent, ids.capTenant);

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

async function durationRow() {
  const r = await adminPool.query(
    `SELECT duration_seconds, updated_at
       FROM anvatrix.call_logs
      WHERE tenant_id = $1 AND device_call_id = 'dc_dur_collision'`,
    [ids.tenant]
  );
  return r.rows[0] || null;
}

function durationCall(durationSeconds) {
  return {
    device_install_id: `flutter-dur-${RUN}`,
    calls: [
      {
        // A 'missed' call carries no recording and never creates a lead — keeps this test
        // focused purely on the upsert's duration arithmetic.
        device_call_id: 'dc_dur_collision',
        number: '+91 98765 43210',
        type: 'missed',
        duration_seconds: durationSeconds,
        date_ms: PAST_MS,
      },
    ],
  };
}

describe('Day92 call-sync hardening', () => {
  it('GREATEST duration: a shorter colliding call can never overwrite the longer one', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    // First observation: 100s.
    const s1 = await api('POST', '/v1/calls/sync', { token: tok, body: durationCall(100) });
    assert.equal(s1.status, 200);
    assert.equal(s1.json.inserted, 1);
    const r1 = await eventually(async () => {
      const row = await durationRow();
      return row && row.duration_seconds === 100 ? row : null;
    });
    assert.equal(r1.duration_seconds, 100, 'first sync stores the observed duration');

    // A longer re-read (250s) for the SAME device_call_id → duration rises.
    const s2 = await api('POST', '/v1/calls/sync', { token: tok, body: durationCall(250) });
    assert.equal(s2.status, 200);
    assert.equal(s2.json.deduped, 1);
    const r2 = await eventually(async () => {
      const row = await durationRow();
      return row && row.duration_seconds === 250 ? row : null;
    });
    assert.equal(r2.duration_seconds, 250, 'a longer duration grows the stored value');

    // A SHORTER colliding call (50s) must NOT shorten it. updated_at always bumps on upsert,
    // so poll on updated_at advancing past sync-2's to prove sync-3 actually committed before
    // asserting the duration held — defeats a "read the pre-sync-3 value" false pass.
    const t2 = new Date(r2.updated_at).getTime();
    const s3 = await api('POST', '/v1/calls/sync', { token: tok, body: durationCall(50) });
    assert.equal(s3.status, 200);
    assert.equal(s3.json.deduped, 1);
    const r3 = await eventually(async () => {
      const row = await durationRow();
      return row && new Date(row.updated_at).getTime() > t2 ? row : null;
    });
    assert.equal(
      r3.duration_seconds,
      250,
      'a shorter colliding call must NOT shorten a real call (GREATEST, not EXCLUDED)'
    );
  });

  it('server-authoritative upload-state: an already-active recording is never re-offered', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');
    if (!recordingsReady) return t.skip('call_recordings not migrated - run: npm run migrate');

    const body = {
      device_install_id: `flutter-rec-${RUN}`,
      calls: [
        {
          device_call_id: 'dc_rec_offer',
          number: '+91 99888 77766',
          type: 'outgoing',
          duration_seconds: 73,
          date_ms: PAST_MS,
          cached_name: 'Recorded Lead',
          recording: {
            file_name: 'rec-call.m4a',
            timestamp_ms: PAST_MS,
            size_bytes: 240000,
            mime_type: 'audio/mp4',
            matched_delta_ms: 800,
            duration_ms: 73000,
          },
        },
      ],
    };

    // First sync: no upload has landed yet → the recording IS offered.
    const first = await api('POST', '/v1/calls/sync', { token: tok, body });
    assert.equal(first.status, 200);
    assert.equal(first.json.recordings_already_active, 0);
    const offered = (first.json.pending_recordings || []).map((p) => p.device_call_id);
    assert.ok(offered.includes('dc_rec_offer'), 'a fresh recording must be offered for upload');

    // Simulate the upload landing: write a committed status='active' recording for that call
    // (mirrors what /recording/confirm does), bypassing R2 so the test stays hermetic.
    const callRow = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT id FROM anvatrix.call_logs
          WHERE tenant_id = $1 AND device_call_id = 'dc_rec_offer' LIMIT 1`,
        [ids.tenant]
      );
      return r.rowCount === 1 ? r.rows[0] : null;
    });
    assert.ok(callRow, 'the call_log row must have committed');
    await adminPool.query(
      `INSERT INTO anvatrix.call_recordings (tenant_id, call_log_id, storage_key, status)
       VALUES ($1, $2, $3, 'active')`,
      [ids.tenant, callRow.id, `tenants/${ids.tenant}/recordings/${callRow.id}.m4a`]
    );

    // Second sync (the client lost its local "uploaded" snapshot and re-offers): the server
    // must EXCLUDE it because the upload is already active — no re-PUT to R2.
    const second = await api('POST', '/v1/calls/sync', { token: tok, body });
    assert.equal(second.status, 200);
    const reoffered = (second.json.pending_recordings || []).map((p) => p.device_call_id);
    assert.ok(
      !reoffered.includes('dc_rec_offer'),
      'an already-active recording must NOT be re-offered'
    );
    assert.equal(
      second.json.recordings_already_active,
      1,
      'the excluded recording must be counted in recordings_already_active'
    );
  });

  it('call sync ignores the lead cap — unknown numbers never create a customer', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    const install = `flutter-cap-${RUN}`;
    const callBody = (callId, number) => ({
      device_install_id: install,
      calls: [
        {
          device_call_id: callId,
          number,
          type: 'outgoing',
          duration_seconds: 30,
          date_ms: PAST_MS,
          cached_name: 'Cap Race',
        },
      ],
    });

    // Two unknown numbers synced into a max_leads=1 tenant. Calls are no longer leads, so
    // the lead cap is never consulted: BOTH syncs succeed and store their call, and NOT a
    // single customer is created. (Pre-change this raced on the lead-cap advisory lock.)
    const [a, b] = await Promise.all([
      api('POST', '/v1/calls/sync', { token: capTok, body: callBody('dc_cap_a', '+91 90000 00001') }),
      api('POST', '/v1/calls/sync', { token: capTok, body: callBody('dc_cap_b', '+91 90000 00002') }),
    ]);
    assert.equal(a.status, 200);
    assert.equal(b.status, 200);
    assert.equal(a.json.inserted, 1);
    assert.equal(b.json.inserted, 1);

    // Both calls landed (the cap never blocks a call)...
    const calls = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT count(*)::int AS n FROM anvatrix.call_logs WHERE tenant_id = $1`,
        [ids.capTenant]
      );
      return r.rows[0].n === 2 ? r.rows[0] : null;
    });
    assert.equal(calls.n, 2, 'both unknown calls are stored regardless of the lead cap');

    // ...and ZERO customers were created — a call is never a lead.
    const counted = await adminPool.query(
      `SELECT count(*)::int AS n
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL`,
      [ids.capTenant]
    );
    assert.equal(counted.rows[0].n, 0, 'a call must never create a customer — even under the cap');
  });
});
