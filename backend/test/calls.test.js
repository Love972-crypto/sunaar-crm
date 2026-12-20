const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken, signDeviceSyncToken } = require('../src/middleware/auth');
const { issueRefreshToken } = require('../src/services/tokens');

const PREFIX = 'zz82call-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {
  tenant: null,
  agent: null,
  admin: null,
  nonCrm: null,
  inactive: null,
  existingCustomer: null,
};
let server;
let BASE;
let ready = false;
let tok;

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

// tenantContext commits the request's transaction on the response 'finish' event,
// which can land a few ms AFTER the client receives the 200. A bare adminPool read
// taken right after a sync therefore races the commit (see SESSION-HANDOFF §0.33).
// Poll the read until the committed state appears (or time out → the assertion fails
// honestly, so a real regression is still caught).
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
  try { await adminPool.query(`DELETE FROM anvatrix.refresh_tokens WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.customer_sources WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

function mint(id, role = 'user') {
  return signAccessToken({
    id,
    tenant_id: ids.tenant,
    branch_id: null,
    role,
    name: role,
    email: `${role}@${SLUG}.invalid`,
    token_version: 1,
  });
}

function callsPayload() {
  return {
    device_install_id: `flutter-${RUN}`,
    calls: [
      {
        device_call_id: 'dc_existing_1',
        number: '+91 98111 22233',
        type: 'incoming',
        duration_seconds: 122,
        date_ms: Date.UTC(2026, 5, 18, 4, 30),
        cached_name: 'Existing Buyer',
      },
      {
        device_call_id: 'dc_unknown_1',
        number: '+91 98222 33344',
        type: 'outgoing',
        duration_seconds: 64,
        date_ms: Date.UTC(2026, 5, 18, 5, 30),
        cached_name: 'Unknown Lead',
      },
      {
        device_call_id: 'dc_private_1',
        number: '',
        type: 'missed',
        duration_seconds: 0,
        date_ms: Date.UTC(2026, 5, 18, 6, 30),
      },
    ],
  };
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.call_logs') AS t")).rows[0].t != null;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1, 'ZZ82 Calls', $2) RETURNING id`,
    [SLUG, `${SLUG}@zztest.invalid`]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZ82 Agent', '9828200001', $2, $3, TRUE) RETURNING id`,
    [ids.tenant, `agent@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'admin', 'ZZ82 Admin', '9828200002', $2, $3, TRUE) RETURNING id`,
    [ids.tenant, `admin@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.nonCrm = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZ82 Non CRM', '9828200003', $2, $3, FALSE) RETURNING id`,
    [ids.tenant, `non-crm@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.inactive = (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, role, name, mobile, email, password_hash, is_crm_user, is_active)
     VALUES ($1, 'user', 'ZZ82 Inactive CRM', '9828200004', $2, $3, TRUE, FALSE)
     RETURNING id`,
    [ids.tenant, `inactive@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.existingCustomer = (await adminPool.query(
    `INSERT INTO anvatrix.customers
       (tenant_id, name, phone_e164, lifecycle_stage, assigned_agent_id, created_by)
     VALUES ($1, 'Existing Buyer', '+919811122233', 'lead', $2, $3)
     RETURNING id`,
    [ids.tenant, ids.agent, ids.admin]
  )).rows[0].id;
  tok = mint(ids.agent);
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

describe('Day82 call-log sync', () => {
  it('dedupes device calls, links known customers, and never auto-creates a lead', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    const first = await api('POST', '/v1/calls/sync', { token: tok, body: callsPayload() });
    assert.equal(first.status, 200);
    assert.equal(first.json.received, 3);
    assert.equal(first.json.inserted, 3);
    assert.equal(first.json.deduped, 0);
    assert.equal(first.json.matched_customers, 1);
    assert.equal(first.json.skipped_private_numbers, 1);
    assert.equal(first.json.skipped_disclosure_short, 0);
    assert.equal(first.json.skipped_disclosure_metadata, 0);
    // Auto-lead creation is gone — these counters are no longer returned.
    assert.equal(first.json.created_leads, undefined);
    assert.equal(first.json.skipped_lead_limit, undefined);

    const rows = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT count(*)::int AS calls,
                count(*) FILTER (WHERE customer_id = $2)::int AS linked_existing,
                count(*) FILTER (WHERE customer_id IS NULL)::int AS unlinked,
                count(*) FILTER (WHERE raw_number IS NULL)::int AS private_rows
           FROM anvatrix.call_logs
          WHERE tenant_id = $1`,
        [ids.tenant, ids.existingCustomer]
      );
      return r.rows[0].calls === 3 ? r : null;
    });
    // 1 linked to the existing buyer; the unknown number + the private call stay unlinked.
    assert.deepEqual(rows.rows[0], { calls: 3, linked_existing: 1, unlinked: 2, private_rows: 1 });

    // The unknown outgoing number must NOT have become a lead.
    const unknown = await adminPool.query(
      `SELECT count(*)::int AS n
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND phone_e164 = '+919822233344'`,
      [ids.tenant]
    );
    assert.equal(unknown.rows[0].n, 0);
    // ...and no 'call_log_unknown' source row may exist anywhere in the tenant.
    const autoSource = await adminPool.query(
      `SELECT count(*)::int AS n
         FROM anvatrix.customer_sources
        WHERE tenant_id = $1 AND source = 'call_log_unknown'`,
      [ids.tenant]
    );
    assert.equal(autoSource.rows[0].n, 0);
    // The unknown call is still stored, just unlinked (customer_id IS NULL).
    const unknownCall = await adminPool.query(
      `SELECT customer_id FROM anvatrix.call_logs
        WHERE tenant_id = $1 AND device_call_id = 'dc_unknown_1'`,
      [ids.tenant]
    );
    assert.equal(unknownCall.rows[0].customer_id, null);

    const touched = await adminPool.query(
      `SELECT last_contacted_at, last_engaged_at
         FROM anvatrix.customers
        WHERE id = $1`,
      [ids.existingCustomer]
    );
    assert.equal(touched.rows[0].last_contacted_at.getTime(), Date.UTC(2026, 5, 18, 4, 30));
    assert.equal(touched.rows[0].last_engaged_at.getTime(), Date.UTC(2026, 5, 18, 4, 30));

    const repeat = await api('POST', '/v1/calls/sync', { token: tok, body: callsPayload() });
    assert.equal(repeat.status, 200);
    assert.equal(repeat.json.inserted, 0);
    assert.equal(repeat.json.deduped, 3);

    const missedKnown = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: `flutter-${RUN}`,
        calls: [
          {
            device_call_id: 'dc_existing_missed',
            number: '+91 98111 22233',
            type: 'missed',
            duration_seconds: 0,
            date_ms: Date.UTC(2026, 5, 18, 7, 30),
            cached_name: 'Existing Buyer',
          },
        ],
      },
    });
    assert.equal(missedKnown.status, 200);
    assert.equal(missedKnown.json.inserted, 1);
    assert.equal(missedKnown.json.matched_customers, 1);

    const notTouchedByMissed = await adminPool.query(
      `SELECT last_contacted_at, last_engaged_at
         FROM anvatrix.customers
        WHERE id = $1`,
      [ids.existingCustomer]
    );
    assert.equal(notTouchedByMissed.rows[0].last_contacted_at.getTime(), Date.UTC(2026, 5, 18, 4, 30));
    assert.equal(notTouchedByMissed.rows[0].last_engaged_at.getTime(), Date.UTC(2026, 5, 18, 4, 30));

    const future = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: `flutter-${RUN}`,
        calls: [
          {
            device_call_id: 'dc_future_bad_clock',
            number: '+91 98333 44455',
            type: 'incoming',
            duration_seconds: 31,
            date_ms: Date.now() + 24 * 60 * 60 * 1000,
          },
        ],
      },
    });
    assert.equal(future.status, 200);
    assert.equal(future.json.inserted, 0);
    assert.equal(future.json.skipped_invalid_numbers, 1);

    // Only the pre-seeded existing buyer exists — not a single call created a customer.
    const customers = await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.customers WHERE tenant_id = $1`,
      [ids.tenant]
    );
    assert.equal(customers.rows[0].n, 1);
  });

  it('preserves the exact device call type regardless of duration', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    const installId = `flutter-mistag-${RUN}`;
    const deviceCallId = 'dc_mistag_selfheal';
    const occurredAt = Date.UTC(2026, 5, 19, 4, 30);

    // A row written by an OLDER backend (pre-fix): stored as 'missed' despite a real 14s duration.
    // The phone will re-sync the SAME device_call_id (the hash is keyed on the raw 'missed' type, so
    // correcting the display type never changes it) → this must HEAL in place, never duplicate.
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs
         (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
          raw_number, phone_e164, call_type, occurred_at, duration_seconds, cached_name)
       VALUES ($1, $2, NULL, $3, $4, '+91 93584 02382', '+919358402382', 'missed', $5, 14, 'Mistag')`,
      [ids.tenant, ids.agent, installId, deviceCallId, new Date(occurredAt)]
    );

    const res = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: installId,
        calls: [
          {
            device_call_id: deviceCallId,
            number: '+91 93584 02382',
            type: 'outgoing',
            duration_seconds: 14,
            date_ms: occurredAt,
            cached_name: 'Mistag',
          },
        ],
      },
    });
    assert.equal(res.status, 200);
    // ON CONFLICT match → deduped, NOT a new insert. No duplicate row for the mis-tag correction.
    assert.equal(res.json.inserted, 0);
    assert.equal(res.json.deduped, 1);

    const healed = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT call_type FROM anvatrix.call_logs
          WHERE tenant_id = $1 AND device_install_id = $2 AND device_call_id = $3`,
        [ids.tenant, installId, deviceCallId]
      );
      return r.rowCount === 1 && r.rows[0].call_type === 'outgoing' ? r : null;
    });
    assert.ok(healed, 'stored row should heal to the device-reported outgoing type in place');

    // A brand-new mis-tagged call (never stored before) is INSERTED directly as 'incoming'.
    const freshOccurredAt = Date.UTC(2026, 5, 19, 5, 30);
    const fresh = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: installId,
        calls: [
          {
            device_call_id: 'dc_mistag_fresh',
            number: '+91 93584 02383',
            type: 'outgoing',
            duration_seconds: 22,
            date_ms: freshOccurredAt,
          },
        ],
      },
    });
    assert.equal(fresh.status, 200);
    assert.equal(fresh.json.inserted, 1);
    const freshRow = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT call_type FROM anvatrix.call_logs
          WHERE tenant_id = $1 AND device_call_id = 'dc_mistag_fresh' LIMIT 1`,
        [ids.tenant]
      );
      return r.rowCount === 1 ? r : null;
    });
    assert.equal(freshRow.rows[0].call_type, 'outgoing');

    // A genuine 0s missed call is stored as 'missed' (the correction is duration-gated).
    const genuine = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: installId,
        calls: [
          {
            device_call_id: 'dc_genuine_missed',
            number: '+91 93584 02384',
            type: 'missed',
            duration_seconds: 0,
            date_ms: Date.UTC(2026, 5, 19, 6, 30),
          },
        ],
      },
    });
    assert.equal(genuine.status, 200);
    const genuineRow = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT call_type FROM anvatrix.call_logs
          WHERE tenant_id = $1 AND device_call_id = 'dc_genuine_missed' LIMIT 1`,
        [ids.tenant]
      );
      return r.rowCount === 1 ? r : null;
    });
    assert.equal(genuineRow.rows[0].call_type, 'missed');
  });

  it('rejects call types outside the exact device protocol before any DB write', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');
    const deviceCallId = `dc_invalid_type_${RUN}`;
    const res = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: `flutter-invalid-type-${RUN}`,
        calls: [{
          device_call_id: deviceCallId,
          number: '+91 90000 00009',
          type: 'declined',
          duration_seconds: 0,
          date_ms: Date.now(),
        }],
      },
    });
    assert.equal(res.status, 400);
    assert.equal(res.json.error, 'invalid_body');
    const stored = await adminPool.query(
      `SELECT COUNT(*)::int AS n FROM anvatrix.call_logs
        WHERE tenant_id = $1 AND device_call_id = $2`,
      [ids.tenant, deviceCallId]
    );
    assert.equal(stored.rows[0].n, 0);
  });

  it('never tracks the owner: super_admin call sync is hard-blocked (403)', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    // The guard is the first line of POST /sync (before body parse + any DB touch), so any
    // super_admin-claim token is rejected outright — mirrors the attendance owner_cannot_punch.
    const ownerTok = mint(ids.admin, 'super_admin');
    const blocked = await api('POST', '/v1/calls/sync', { token: ownerTok, body: callsPayload() });
    assert.equal(blocked.status, 403);
    assert.equal(blocked.json.error, 'owner_not_tracked');

    // And nothing was written under that user id — the owner's calls never reach call_logs.
    const owned = await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.call_logs WHERE tenant_id = $1 AND agent_user_id = $2`,
      [ids.tenant, ids.admin]
    );
    assert.equal(owned.rows[0].n, 0);
  });

  it('rejects device-token, sync, and heartbeat for inactive or non-CRM users', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    for (const [label, userId] of [['non-crm', ids.nonCrm], ['inactive', ids.inactive]]) {
      const token = mint(userId);
      const deviceToken = await api('POST', '/v1/calls/device-token', { token });
      assert.equal(deviceToken.status, 403, `${label} user cannot mint a background token`);
      assert.equal(deviceToken.json.error, 'crm_call_tracking_disabled');

      const sync = await api('POST', '/v1/calls/sync', {
        token,
        body: { device_install_id: `blocked-${label}-${RUN}`, calls: [] },
      });
      assert.equal(sync.status, 403, `${label} user cannot sync calls`);
      assert.equal(sync.json.error, 'crm_call_tracking_disabled');

      const heartbeat = await api('POST', '/v1/calls/heartbeat', {
        token,
        body: { device_install_id: `blocked-${label}-${RUN}`, status: 'ok', platform: 'android' },
      });
      assert.equal(heartbeat.status, 403, `${label} user cannot report call-sync health`);
      assert.equal(heartbeat.json.error, 'crm_call_tracking_disabled');
    }

    const stored = await adminPool.query(
      `SELECT COUNT(*)::int AS n
         FROM anvatrix.call_logs
        WHERE tenant_id = $1 AND agent_user_id = ANY($2::uuid[])`,
      [ids.tenant, [ids.nonCrm, ids.inactive]]
    );
    assert.equal(stored.rows[0].n, 0, 'blocked users leave no call metadata behind');
  });

  it('keeps legacy device tokens V2-compatible and a session logout never stops the phone', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');
    const logoutUser = (await adminPool.query(
      `INSERT INTO anvatrix.users
         (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
       VALUES ($1, 'user', 'ZZ82 Logout Agent', $2, $3, $4, TRUE)
       RETURNING id, token_version`,
      [ids.tenant, `98${String(Date.now()).slice(-8)}`, `logout@${SLUG}.invalid`, FAKE_HASH]
    )).rows[0];
    const deviceToken = signDeviceSyncToken({
      id: logoutUser.id,
      tenant_id: ids.tenant,
      branch_id: null,
      role: 'user',
      token_version: logoutUser.token_version,
    });
    const envelope = {
      batch_id: `legacy-${RUN}`,
      device_install_id: `legacy-device-${RUN}`,
      calls: [],
    };

    // The rollout keeps the old /calls/device-token JWT valid on V2. A pre-migration DB may
    // correctly answer 503, but authentication itself must never reject the legacy token.
    const before = await api('POST', '/v2/calls/sync', { token: deviceToken, body: envelope });
    assert.notEqual(before.status, 401, 'legacy call_sync JWT authenticates the V2 route');
    const refresh = await issueRefreshToken(adminPool, {
      userId: logoutUser.id,
      tenantId: ids.tenant,
      userType: 'tenant',
    });
    const mobileReady = (await adminPool.query(
      "SELECT to_regclass('anvatrix.mobile_device_credentials') AS t"
    )).rows[0].t != null;
    if (mobileReady) {
      await adminPool.query(
        `INSERT INTO anvatrix.mobile_device_credentials
           (tenant_id,user_id,device_install_id,credential_hash,token_version,capabilities)
         VALUES ($1,$2,$3,$4,$5,ARRAY['call_metadata']::text[])`,
        [ids.tenant, logoutUser.id, envelope.device_install_id, 'a'.repeat(64),
          logoutUser.token_version]
      );
    }

    const loggedOut = await api('POST', '/auth/logout', {
      body: { refresh_token: refresh.token },
    });
    assert.equal(loggedOut.status, 200);
    assert.equal(loggedOut.json.ok, true);
    // Logging out one session (e.g. the website) must NOT stop call capture on the agent's phone:
    // token_version is unchanged, the device token still authenticates, the credential stays active.
    const afterUser = (await adminPool.query(
      'SELECT token_version FROM anvatrix.users WHERE id=$1', [logoutUser.id]
    )).rows[0];
    assert.equal(afterUser.token_version, logoutUser.token_version);
    const after = await api('POST', '/v2/calls/sync', { token: deviceToken, body: envelope });
    assert.notEqual(after.status, 401, 'phone keeps syncing after a session logout');
    if (mobileReady) {
      const credential = (await adminPool.query(
        `SELECT status, revoke_reason FROM anvatrix.mobile_device_credentials
          WHERE tenant_id=$1 AND user_id=$2 AND device_install_id=$3`,
        [ids.tenant, logoutUser.id, envelope.device_install_id]
      )).rows[0];
      assert.equal(credential.status, 'active');
      assert.equal(credential.revoke_reason, null);
    }
    const refreshRow = (await adminPool.query(
      'SELECT revoked_at FROM anvatrix.refresh_tokens WHERE user_id=$1', [logoutUser.id]
    )).rows[0];
    assert.ok(refreshRow.revoked_at, 'the logged-out session itself is revoked');

    // A retried logout against the already-revoked refresh token is a no-op.
    const replay = await api('POST', '/auth/logout', {
      body: { refresh_token: refresh.token },
    });
    assert.equal(replay.status, 200);
    const replayUser = (await adminPool.query(
      'SELECT token_version FROM anvatrix.users WHERE id=$1', [logoutUser.id]
    )).rows[0];
    assert.equal(replayUser.token_version, logoutUser.token_version);
  });

  it('flags short recordings for regulated tenants during sync', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    await adminPool.query(
      `UPDATE anvatrix.tenants
          SET industry = 'loan_dsa',
              settings = '{}'::jsonb
        WHERE id = $1`,
      [ids.tenant]
    );

    const occurredAt = Date.UTC(2026, 5, 18, 8, 30);
    const r = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: `flutter-disclosure-${RUN}`,
        calls: [
          {
            device_call_id: 'dc_disclosure_short',
            number: '+91 98444 55566',
            type: 'incoming',
            duration_seconds: 12,
            date_ms: occurredAt,
            cached_name: 'Disclosure Short',
            recording: {
              file_name: 'short-call.m4a',
              timestamp_ms: occurredAt,
              size_bytes: 12000,
              mime_type: 'audio/mp4',
              matched_delta_ms: 900,
              duration_ms: 2400,
            },
          },
        ],
      },
    });

    assert.equal(r.status, 200);
    assert.equal(r.json.inserted, 1);
    assert.equal(r.json.skipped_disclosure_short, 1);
    assert.equal(r.json.skipped_disclosure_metadata, 0);
  });

  it('rejects recording upload URLs until required disclosure metadata is present', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');

    await adminPool.query(
      `UPDATE anvatrix.tenants
          SET industry = 'loan_dsa',
              settings = '{}'::jsonb
        WHERE id = $1`,
      [ids.tenant]
    );

    const occurredAt = Date.UTC(2026, 5, 18, 9, 30);
    const sync = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: `flutter-upload-${RUN}`,
        calls: [
          {
            device_call_id: 'dc_upload_disclosure',
            number: '+91 98555 66677',
            type: 'outgoing',
            duration_seconds: 61,
            date_ms: occurredAt,
            cached_name: 'Upload Disclosure',
          },
        ],
      },
    });
    assert.equal(sync.status, 200);

    const callRow = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT id
           FROM anvatrix.call_logs
          WHERE tenant_id = $1
            AND device_call_id = 'dc_upload_disclosure'
          LIMIT 1`,
        [ids.tenant]
      );
      return r.rowCount === 1 ? r : null;
    });
    assert.equal(callRow.rowCount, 1);
    const callId = callRow.rows[0].id;

    const body = {
      file_name: 'call.m4a',
      content_type: 'audio/mp4',
      size_bytes: 481920,
      duration_ms: 61000,
    };

    const missingPreamble = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: tok,
      body,
    });
    assert.equal(missingPreamble.status, 409);
    assert.equal(missingPreamble.json.error, 'recording_disclosure_preamble_missing');

    await adminPool.query(
      `UPDATE anvatrix.tenants
          SET settings = settings || $2::jsonb
        WHERE id = $1`,
      [
        ids.tenant,
        JSON.stringify({
          recording_disclosure_preamble:
            'This call may be recorded for quality and record keeping.',
        }),
      ]
    );

    const tooShort = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: tok,
      body: { ...body, duration_ms: 2400 },
    });
    assert.equal(tooShort.status, 422);
    assert.equal(tooShort.json.error, 'recording_too_short_for_disclosure');
    assert.equal(tooShort.json.min_duration_ms, 3000);

    const missingProof = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: tok,
      body,
    });
    assert.equal(missingProof.status, 422);
    assert.equal(missingProof.json.error, 'recording_disclosure_required');
  });
});

// Day 107 — follow-up hardenings for the background recording-upload path. The long-lived
// device-sync token now drives recording uploads headlessly; these lock in that it can only ever
// touch the agent's OWN calls, and that a regulated tenant without auto-attest can never have a
// recording uploaded with a worker-self-generated disclosure proof.
describe('Call V2 set-based reconciliation', () => {
  it('claims one V1 collision, inserts the next V2 event, and preserves per-event ACK order', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run normal migration catch-up');
    const v2Ready = (await adminPool.query(
      `SELECT count(*)::int AS n
         FROM information_schema.columns
        WHERE table_schema='anvatrix' AND table_name='call_logs'
          AND column_name IN ('device_call_id_v2','legacy_device_call_id')`
    )).rows[0].n === 2;
    if (!v2Ready) return t.skip('mobile reliability migration not applied');

    const installId = `v2-collision-${RUN}`;
    const legacyId = `legacy-collision-${RUN}`;
    const firstEventId = `v2-row-a-${RUN}`;
    const secondEventId = `v2-row-b-${RUN}`;
    const occurredAt = Date.UTC(2026, 6, 15, 8, 30, 0, 123);
    const legacyRow = (await adminPool.query(
      `INSERT INTO anvatrix.call_logs
         (tenant_id, agent_user_id, device_install_id, device_call_id,
          raw_number, phone_e164, call_type, occurred_at, duration_seconds)
       VALUES ($1,$2,$3,$4,$5,$6,'outgoing',$7,12)
       RETURNING id`,
      [ids.tenant, ids.agent, installId, legacyId, '+91 97444 00001',
        '+919744400001', new Date(occurredAt)]
    )).rows[0];

    const envelope = {
      batch_id: `v2-batch-${RUN}`,
      device_install_id: installId,
      calls: [
        {
          event_id: firstEventId,
          legacy_device_call_id: legacyId,
          number: '+91 97444 00001',
          type: 'outgoing',
          duration_seconds: 18,
          date_ms: occurredAt,
        },
        { event_id: `v2-invalid-${RUN}` },
        {
          event_id: `v2-future-${RUN}`,
          legacy_device_call_id: `legacy-future-${RUN}`,
          number: '+91 97444 00002',
          type: 'incoming',
          duration_seconds: 1,
          date_ms: Date.now() + 24 * 60 * 60 * 1000,
        },
        {
          event_id: secondEventId,
          legacy_device_call_id: legacyId,
          number: '+91 97444 00001',
          type: 'outgoing',
          duration_seconds: 21,
          date_ms: occurredAt,
        },
        {
          event_id: secondEventId,
          legacy_device_call_id: legacyId,
          number: '+91 97444 00001',
          type: 'outgoing',
          duration_seconds: 25,
          date_ms: occurredAt,
        },
      ],
    };

    const synced = await api('POST', '/v2/calls/sync', { token: tok, body: envelope });
    assert.equal(synced.status, 200);
    assert.deepEqual(synced.json.results.map(result => result.status), [
      'duplicate',
      'terminal_reject',
      'retryable_reject',
      'accepted',
      'duplicate',
    ]);
    assert.equal(synced.json.results[0].call_id, legacyRow.id);
    assert.equal(synced.json.results[3].call_id, synced.json.results[4].call_id);

    const stored = await eventually(async () => {
      const rows = await adminPool.query(
        `SELECT id, device_call_id, device_call_id_v2, legacy_device_call_id,
                duration_seconds
           FROM anvatrix.call_logs
          WHERE tenant_id=$1 AND agent_user_id=$2 AND device_install_id=$3
          ORDER BY device_call_id_v2`,
        [ids.tenant, ids.agent, installId]
      );
      return rows.rowCount === 2 ? rows : null;
    });
    assert.ok(stored);
    const claimed = stored.rows.find(row => row.id === legacyRow.id);
    const inserted = stored.rows.find(row => row.id !== legacyRow.id);
    assert.equal(claimed.device_call_id, legacyId, 'V1 identity remains available');
    assert.equal(claimed.device_call_id_v2, firstEventId);
    assert.equal(claimed.legacy_device_call_id, legacyId);
    assert.equal(claimed.duration_seconds, 18);
    assert.equal(inserted.device_call_id_v2, secondEventId);
    assert.equal(inserted.legacy_device_call_id, legacyId);
    assert.equal(inserted.duration_seconds, 25, 'same-batch duplicates converge to max duration');

    const repeated = await api('POST', '/v2/calls/sync', { token: tok, body: envelope });
    assert.equal(repeated.status, 200);
    assert.deepEqual(repeated.json.results.map(result => result.status), [
      'duplicate',
      'terminal_reject',
      'retryable_reject',
      'duplicate',
      'duplicate',
    ]);
  });
});

describe('Day107 device-sync recording-upload hardening', () => {
  // A long-lived call-sync token (the native background worker presents this, not an access token).
  function mintDeviceSync(id, role = 'user') {
    return signDeviceSyncToken({
      id,
      tenant_id: ids.tenant,
      branch_id: null,
      role,
      token_version: 1,
    });
  }

  // Insert a call_log owned by `agentUserId`, returning its id. Bypasses /sync so the test
  // controls ownership directly (the ownership gate, not the sync pipeline, is under test).
  async function insertOwnedCall(agentUserId, deviceCallId, callType = 'outgoing') {
    const { rows } = await adminPool.query(
      `INSERT INTO anvatrix.call_logs
         (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
          raw_number, phone_e164, call_type, occurred_at, duration_seconds, cached_name)
       VALUES ($1, $2, NULL, $3, $4, '+91 90000 00001', '+919000000001', $5, now(), 61, 'Owned Call')
       RETURNING id`,
      [ids.tenant, agentUserId, `flutter-h7-${RUN}`, deviceCallId, callType]
    );
    return rows[0].id;
  }

  const UPLOAD_BODY = {
    file_name: 'call.m4a',
    content_type: 'audio/mp4',
    size_bytes: 481920,
    duration_ms: 61000,
  };

  it('scopes every recording writer to the agent OWN calls (no admin bypass)', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');
    // Non-regulated so disclosure never interferes with the ownership assertion.
    await adminPool.query(
      `UPDATE anvatrix.tenants SET industry = NULL, settings = '{}'::jsonb WHERE id = $1`,
      [ids.tenant]
    );
    const callId = await insertOwnedCall(ids.agent, 'dc_h7_own_scope');

    // Admin's BACKGROUND worker (device-sync token) must NOT reach the agent's call → 404.
    const adminWorker = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: mintDeviceSync(ids.admin, 'admin'), body: UPLOAD_BODY,
    });
    assert.equal(adminWorker.status, 404);
    assert.equal(adminWorker.json.error, 'not_found');

    // Admin's FOREGROUND session has coaching PLAYBACK access, but must never attach forged
    // audio to another employee's call through the recording WRITE endpoints.
    const adminForeground = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: mint(ids.admin, 'admin'), body: UPLOAD_BODY,
    });
    assert.equal(adminForeground.status, 404);
    assert.equal(adminForeground.json.error, 'not_found');

    // The agent's OWN background worker still reaches its own call.
    const agentWorker = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: mintDeviceSync(ids.agent, 'user'), body: UPLOAD_BODY,
    });
    assert.notEqual(agentWorker.status, 404);
  });

  it('returns 422 from every recording-write route for a non-recordable call', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');
    const callId = await insertOwnedCall(ids.agent, `dc_h7_nonrecordable_${RUN}`, 'missed');
    const accessToken = mint(ids.agent);
    const bigUpload = { ...UPLOAD_BODY, size_bytes: 11 * 1024 * 1024 };
    const requests = [
      ['single upload init', `/v1/calls/${callId}/recording/upload-url`, UPLOAD_BODY],
      ['single confirm', `/v1/calls/${callId}/recording/confirm`, undefined],
      ['multipart init', `/v1/calls/${callId}/recording/multipart/init`, bigUpload],
      ['multipart part URL', `/v1/calls/${callId}/recording/multipart/part-url`, { part_number: 1 }],
      ['multipart complete', `/v1/calls/${callId}/recording/multipart/complete`, {
        parts: [{ part_number: 1, etag: '"non-recordable"' }],
      }],
    ];
    for (const [label, path, body] of requests) {
      const res = await api('POST', path, { token: accessToken, body });
      assert.equal(res.status, 422, `${label} must reject a missed call`);
      assert.equal(res.json.error, 'recording_not_allowed_for_call');
    }
  });

  it('refuses a device-sync recording upload when auto-attest is disabled (DPDP defense-in-depth)', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');
    // Regulated tenant with a preamble configured but auto-attest OFF.
    await adminPool.query(
      `UPDATE anvatrix.tenants SET industry = 'loan_dsa', settings = $2::jsonb WHERE id = $1`,
      [
        ids.tenant,
        JSON.stringify({
          recording_disclosure_preamble: 'This call may be recorded for quality and record keeping.',
        }),
      ]
    );
    const callId = await insertOwnedCall(ids.agent, 'dc_h7_autoattest');
    const proofBody = {
      ...UPLOAD_BODY,
      disclosure_preamble_version: 'p-deadbeefdeadbeef',
      disclosure_accepted_at: new Date().toISOString(),
      disclosure_language: 'hi',
    };

    // Background worker on a regulated tenant WITHOUT auto-attest → 403, even though the body
    // carries a (worker-self-generated) proof. It must defer to the foreground attestation flow.
    const worker = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: mintDeviceSync(ids.agent, 'user'), body: proofBody,
    });
    assert.equal(worker.status, 403);
    assert.equal(worker.json.error, 'auto_attest_not_enabled');

    // Same call, FOREGROUND access token + a real per-call attestation → NOT blocked by the
    // auto-attest gate (passes disclosure; stops only at storage/migration readiness).
    const foreground = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: mint(ids.agent, 'user'), body: proofBody,
    });
    assert.notEqual(foreground.status, 403);
    assert.notEqual(foreground.json?.error, 'auto_attest_not_enabled');

    // Turn auto-attest ON → the worker's standing proof is now accepted past the gate.
    await adminPool.query(
      `UPDATE anvatrix.tenants SET settings = settings || $2::jsonb WHERE id = $1`,
      [ids.tenant, JSON.stringify({ recording_disclosure_auto_attest: true })]
    );
    const workerOn = await api('POST', `/v1/calls/${callId}/recording/upload-url`, {
      token: mintDeviceSync(ids.agent, 'user'), body: proofBody,
    });
    assert.notEqual(workerOn.status, 403);
    assert.notEqual(workerOn.json?.error, 'auto_attest_not_enabled');
  });

  it('stores optional hangup timing without rewriting occurred_at', async (t) => {
    if (!ready) return t.skip('call_logs not migrated - run db/migrate-call-logs.sql');
    const cols = await adminPool.query(
      `SELECT count(*)::int AS n FROM information_schema.columns
        WHERE table_schema='anvatrix' AND table_name='call_logs'
          AND column_name IN ('started_at','ended_at','connected_at','timing_source')`
    );
    if (cols.rows[0].n !== 4) {
      return t.skip('call timing columns not migrated - owner runs migrate:all');
    }
    const deviceCallId = `dc_timing_${RUN}`;
    const occurredMs = Date.UTC(2026, 8, 18, 6, 30);
    const startedMs = occurredMs - 120_000;
    const endedMs = occurredMs;
    const first = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: `flutter-timing-${RUN}`,
        calls: [{
          device_call_id: deviceCallId,
          number: '+91 90000 00077',
          type: 'incoming',
          duration_seconds: 0,
          date_ms: occurredMs,
        }],
      },
    });
    assert.equal(first.status, 200);
    const withTiming = await api('POST', '/v1/calls/sync', {
      token: tok,
      body: {
        device_install_id: `flutter-timing-${RUN}`,
        calls: [{
          device_call_id: deviceCallId,
          number: '+91 90000 00077',
          type: 'incoming',
          duration_seconds: 90,
          date_ms: occurredMs,
          started_at_ms: startedMs,
          ended_at_ms: endedMs,
          connected_at_ms: startedMs + 15_000,
          timing_source: 'phone_state',
        }],
      },
    });
    assert.equal(withTiming.status, 200);
    const row = await eventually(async () => {
      const r = await adminPool.query(
        `SELECT occurred_at, duration_seconds, started_at, ended_at, connected_at, timing_source
           FROM anvatrix.call_logs
          WHERE tenant_id = $1 AND device_call_id = $2 LIMIT 1`,
        [ids.tenant, deviceCallId]
      );
      return r.rowCount === 1 && r.rows[0].started_at ? r : null;
    });
    assert.ok(row, 'timing columns must persist on the same identity row');
    assert.equal(new Date(row.rows[0].occurred_at).getTime(), occurredMs);
    assert.equal(Number(row.rows[0].duration_seconds), 90);
    assert.equal(new Date(row.rows[0].started_at).getTime(), startedMs);
    assert.equal(new Date(row.rows[0].ended_at).getTime(), endedMs);
    assert.equal(row.rows[0].timing_source, 'phone_state');
  });
});
