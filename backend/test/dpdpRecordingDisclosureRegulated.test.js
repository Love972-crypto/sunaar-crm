// ============================================================================
// Day 144 — Recording disclosure UX verified end-to-end on the REGULATED verticals
// (Sprint 29 · DPDP §10.4). Complements e2e_day110 (which proves the NON-regulated,
// settings opt-in path). Here the disclosure requirement comes from the tenant's
// INDUSTRY alone (loan_dsa / collection_nbfc / insurance → recordingDisclosureRequired
// returns true with no settings toggle), and we assert the FULL chain:
//
//   /sync (with disclosure metadata) → /upload-url → PUT (faked) → /confirm
//
// lands a call_recordings row with disclosure_required = true, disclosure_accepted_at
// populated, status = 'active', and expires_at = NULL (regulated industries are EXEMPT
// from the retention sweeper). Plus the Day-107 device-sync gate: a background-worker
// token without standing auto-attest is refused (403 auto_attest_not_enabled).
//
// Live Neon DB, ONLY `zz144reg-` rows. R2 + realtime faked with node:test mock.method().
// SELF-SKIPS until call_logs + call_recordings are migrated (npm run migrate:all).
// ============================================================================
const { describe, it, before, after, mock } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken, signDeviceSyncToken } = require('../src/middleware/auth');
const r2 = require('../src/services/r2');
const realtime = require('../src/services/realtime');

const PREFIX = 'zz144reg-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'call_logs/call_recordings not migrated — run: npm run migrate:all';
const PREAMBLE = 'This call is recorded for compliance and record-keeping.';

// The three regulated verticals (compliance.RECORDING_DISCLOSURE_REQUIRED_INDUSTRIES).
const VERTICALS = ['loan_dsa', 'collection_nbfc', 'insurance'];

let server; let BASE; let ready = false;
// per-vertical seeded ids/tokens
const v = {}; // v[industry] = { tenantId, agentId, leadId, token, deviceSyncToken, phone, deviceInstall }

async function api(method, path, { token, body } = {}) {
  const h = {};
  if (token) h.authorization = `Bearer ${token}`;
  if (body !== undefined) h['content-type'] = 'application/json';
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

async function eventually(fn, ms = 4000) {
  const t0 = Date.now();
  for (;;) {
    const x = await fn(); // eslint-disable-line no-await-in-loop
    if (x) return x;
    if (Date.now() - t0 > ms) return x;
    await new Promise((r) => setTimeout(r, 50)); // eslint-disable-line no-await-in-loop
  }
}

async function callLogByDeviceId(tenantId, deviceCallId) {
  return (await adminPool.query(
    `SELECT id FROM anvatrix.call_logs WHERE tenant_id = $1 AND device_call_id = $2 LIMIT 1`,
    [tenantId, deviceCallId]
  )).rows[0] || null;
}

async function recRow(callId) {
  return (await adminPool.query(
    `SELECT status, disclosure_required, disclosure_accepted_at, expires_at, size_bytes
       FROM anvatrix.call_recordings WHERE call_log_id = $1 LIMIT 1`,
    [callId]
  )).rows[0] || null;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.call_recordings WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_sync_heartbeats WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app') {
    throw new Error(`RLS role not active (app pool=${appUser}); need ANVATRIX_APP_DB_* in backend/.env`);
  }
  const probe = await adminPool.query(
    `SELECT to_regclass('anvatrix.call_logs') AS logs, to_regclass('anvatrix.call_recordings') AS recs`
  );
  ready = !!(probe.rows[0] && probe.rows[0].logs != null && probe.rows[0].recs != null);
  await sweep();

  let i = 0;
  for (const industry of VERTICALS) {
    i += 1;
    // slug CHECK is ^[a-z0-9][a-z0-9-]{2,62}$ — no underscores (the `industry` column keeps them).
    const slug = `${PREFIX}${RUN}-${industry.replace(/_/g, '-')}`.slice(0, 60);
    const tenantId = (await adminPool.query(
      `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry, settings)
       VALUES ($1, $2, $3, $4, $5::jsonb) RETURNING id`,
      // A configured regulated tenant: the preamble editor (already shipped) has a value, so the
      // upload gate falls through to the per-call attestation check (not 409 preamble_missing).
      [slug, `ZZ144 ${industry}`, `${slug}@zz144reg.invalid`, industry,
        JSON.stringify({ recording_disclosure_preamble: PREAMBLE })]
    )).rows[0].id;

    const phone = `+91980014${String(1000 + i).slice(-4)}`;
    const agentId = (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
       VALUES ($1, 'user', $2, $3, $4, $5, TRUE) RETURNING id`,
      [tenantId, `agent-${industry}`, `97140000${i}0`, `${PREFIX}${RUN}-${industry}@zz144reg.invalid`, FAKE_HASH]
    )).rows[0].id;
    const leadId = (await adminPool.query(
      `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, assigned_agent_id, phone_e164)
       VALUES ($1, $2, 'lead', $3, $4) RETURNING id`,
      [tenantId, `${PREFIX}lead-${industry}`, agentId, phone]
    )).rows[0].id;

    const userClaims = { id: agentId, tenant_id: tenantId, branch_id: null, role: 'user', name: `agent-${industry}`, email: 'a@x', token_version: 1 };
    v[industry] = {
      tenantId, agentId, leadId, phone,
      deviceInstall: `dev-${RUN}-${industry}`,
      token: signAccessToken(userClaims),
      deviceSyncToken: signDeviceSyncToken(userClaims),
    };
  }

  mock.method(r2, 'isConfigured', () => true);
  mock.method(r2, 'presignPut', async () => 'https://r2.invalid/put?sig=x');
  mock.method(r2, 'headObject', async () => ({ size: 481920, contentType: 'audio/mp4' }));
  mock.method(realtime, 'emit', () => {});

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  mock.restoreAll();
  try {
    if (server) await new Promise((r) => server.close(r));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('Day 144 — regulated-vertical recording disclosure E2E', () => {
  for (const industry of VERTICALS) {
    it(`${industry}: /sync→/upload-url→/confirm lands disclosure_required + accepted_at + active + expires_at NULL`, async (t) => {
      if (!ready) return t.skip(SKIP);
      const ctx = v[industry];
      const deviceCallId = `dc-${RUN}-${industry}`;
      const acceptedAt = new Date().toISOString();

      // 1) /sync WITH disclosure metadata — a regulated tenant requires it before offering the upload.
      const sync = await api('POST', '/v1/calls/sync', {
        token: ctx.token,
        body: {
          device_install_id: ctx.deviceInstall,
          calls: [{
            device_call_id: deviceCallId,
            number: ctx.phone,
            type: 'outgoing',
            duration_seconds: 61,
            date_ms: Date.now() - 60_000,
            recording: {
              file_name: 'rec.m4a',
              timestamp_ms: Date.now() - 60_000,
              size_bytes: 481920,
              mime_type: 'audio/mp4',
              duration_ms: 61_000,
              disclosure_preamble_version: 'v1',
              disclosure_accepted_at: acceptedAt,
            },
          }],
        },
      });
      assert.equal(sync.status, 200, `sync accepted (${industry})`);
      assert.ok(
        sync.json.pending_recordings.some((p) => p.device_call_id === deviceCallId),
        'the recording passed the /sync disclosure gate and is offered for upload',
      );

      const call = await eventually(async () => callLogByDeviceId(ctx.tenantId, deviceCallId));
      assert.ok(call, 'the synced call landed in call_logs');

      // 2) /upload-url with the attestation proof. Regulated → disclosure_required true by INDUSTRY.
      const up = await api('POST', `/v1/calls/${call.id}/recording/upload-url`, {
        token: ctx.token,
        body: {
          file_name: 'rec.m4a',
          content_type: 'audio/mp4',
          size_bytes: 481920,
          duration_ms: 61_000,
          disclosure_preamble_version: 'v1',
          disclosure_accepted_at: acceptedAt,
        },
      });
      assert.equal(up.status, 200, `upload-url issued (${industry})`);
      assert.equal(up.json.disclosure_required, true, 'disclosure required by the regulated industry');
      assert.ok(up.json.recording_id);

      // 3) PUT to R2 is faked; 4) /confirm flips to active.
      const conf = await api('POST', `/v1/calls/${call.id}/recording/confirm`, { token: ctx.token });
      assert.equal(conf.status, 200, `confirm succeeded (${industry})`);
      assert.equal(conf.json.status, 'active');

      // 5) The persisted row: required + attested + active + retention-exempt.
      const rec = await eventually(async () => {
        const row = await recRow(call.id);
        return row && row.status === 'active' ? row : null;
      });
      assert.ok(rec, 'recording row went active');
      assert.equal(rec.status, 'active');
      assert.equal(rec.disclosure_required, true, 'disclosure_required = true persisted');
      assert.ok(rec.disclosure_accepted_at, 'disclosure_accepted_at populated (attestation proof)');
      assert.equal(rec.expires_at, null, 'regulated industries are EXEMPT from retention (expires_at NULL)');
    });
  }

  it('device-sync (background worker) token without standing auto-attest is refused (Day-107 gate)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const industry = 'loan_dsa';
    const ctx = v[industry];
    // A fresh call synced via the device-sync token. The worker can't perform a per-call attestation,
    // and this tenant has NOT enabled auto_attest → the upload must be refused 403.
    const deviceCallId = `dc-${RUN}-${industry}-worker`;
    const sync = await api('POST', '/v1/calls/sync', {
      token: ctx.deviceSyncToken,
      body: {
        device_install_id: ctx.deviceInstall,
        calls: [{ device_call_id: deviceCallId, number: ctx.phone, type: 'outgoing', duration_seconds: 61, date_ms: Date.now() - 30_000 }],
      },
    });
    assert.equal(sync.status, 200);
    const call = await eventually(async () => callLogByDeviceId(ctx.tenantId, deviceCallId));
    assert.ok(call);

    const up = await api('POST', `/v1/calls/${call.id}/recording/upload-url`, {
      token: ctx.deviceSyncToken,
      body: {
        file_name: 'rec.m4a', content_type: 'audio/mp4', size_bytes: 481920, duration_ms: 61_000,
        disclosure_preamble_version: 'v1', disclosure_accepted_at: new Date().toISOString(),
      },
    });
    assert.equal(up.status, 403, 'background worker upload refused without auto-attest');
    assert.equal(up.json.error, 'auto_attest_not_enabled');
  });
});
