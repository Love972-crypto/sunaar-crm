// Regression tests for three failures found in the live server log on 20-Dec-2026.
//
//   1. Password reset — POST /auth/reset-confirm changed the password and then crashed with
//      "invalidatePurposeTokenRevalidation is not defined" (the import had been dropped), so the
//      person saw an error for a reset that had actually worked.
//   2. Call health alerts — every sweep failed with "operator does not exist: timestamp with
//      time zone <= interval": the as-of parameter had no type, so `$1 - interval '60 minutes'`
//      was read as interval - interval. No "phone stopped syncing" alert was ever sent.
//   3. Meta subscription repair — channelConnections.markStatusByAccount() called connect() on a
//      client the caller had already checked out: "Client has already been connected. You cannot
//      reuse a client." An expired connection was never marked token_expired.
//
// All three need the real database: the bugs were in SQL typing and in pg client handling,
// which a stubbed pool cannot show.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

const app = require('../src/server');
const { adminPool } = require('../src/db');
const { sha256 } = require('../src/services/tokens');
const channelConnections = require('../src/services/channelConnections');
const callHealthAlertSweeper = require('../src/jobs/callHealthAlertSweeper');

const PREFIX = 'zzlb-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {};
let server;
let BASE;

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  await adminPool.query(`DELETE FROM anvatrix.password_reset_tokens WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  await sweep();
  ids.tenant = (await adminPool.query(
    'INSERT INTO anvatrix.tenants (slug, name, billing_email, industry) VALUES ($1,$2,$3,$4) RETURNING id',
    [`${PREFIX}${RUN}`, 'ZZLB live regressions', `${PREFIX}${RUN}@zzlb.invalid`, 'retail'],
  )).rows[0].id;
  ids.user = (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_crm_user, is_active)
     VALUES ($1,'user','Reset Tester','9700000001',$2,$3,TRUE,TRUE,TRUE) RETURNING id`,
    [ids.tenant, `${PREFIX}${RUN}-reset@zzlb.invalid`, FAKE_HASH],
  )).rows[0].id;
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await new Promise((r) => setTimeout(r, 300));
    await sweep();
  } finally {
    await adminPool.end().catch(() => {});
  }
});

describe('password reset confirm', () => {
  it('answers 200 after changing the password, and the link cannot be used twice', async () => {
    const rawToken = crypto.randomBytes(24).toString('hex');
    await adminPool.query(
      `INSERT INTO anvatrix.password_reset_tokens (tenant_id, user_id, token_hash, expires_at)
       VALUES ($1,$2,$3, now() + interval '1 hour')`,
      [ids.tenant, ids.user, sha256(rawToken)],
    );
    const before_ = (await adminPool.query(
      'SELECT token_version FROM anvatrix.users WHERE id=$1', [ids.user],
    )).rows[0];

    const res = await fetch(`${BASE}/auth/reset-confirm`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ token: rawToken, password: 'A-new-Passw0rd-for-test' }),
    });
    const body = await res.json().catch(() => ({}));
    assert.equal(res.status, 200, JSON.stringify(body));
    assert.equal(body.ok, true);

    const after_ = (await adminPool.query(
      'SELECT password_hash, token_version FROM anvatrix.users WHERE id=$1', [ids.user],
    )).rows[0];
    assert.notEqual(after_.password_hash, FAKE_HASH, 'the password was changed');
    assert.equal(after_.token_version, before_.token_version + 1, 'old sessions are signed out');

    const again = await fetch(`${BASE}/auth/reset-confirm`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ token: rawToken, password: 'Another-Passw0rd-for-test' }),
    });
    assert.equal(again.status, 400);
    assert.equal((await again.json()).error, 'invalid_or_expired');
  });
});

describe('channelConnections.markStatusByAccount', () => {
  const args = () => ['facebook', `zzlb-${RUN}`, 'token_expired', 'zzlb_test', {
    tenantId: ids.tenant,
    connectionId: crypto.randomUUID(),
    tokenGeneration: 'zzlb-generation',
  }];

  it('uses a client the caller already checked out, and leaves it checked out', async () => {
    const client = await adminPool.connect();
    try {
      // No such connection exists, so the honest answer is "stale" — the point is that it
      // answers at all instead of throwing "Client has already been connected".
      const result = await channelConnections.markStatusByAccount(...args(), client);
      assert.deepEqual(result, { ok: false, stale: true });
      // Still the caller's: usable, and not handed back to the pool behind its back.
      assert.equal((await client.query('SELECT 1 AS one')).rows[0].one, 1);
    } finally {
      client.release();
    }
  });

  it('still checks a client out for itself when it is given a pool', async () => {
    const idleBefore = adminPool.idleCount + adminPool.waitingCount;
    const result = await channelConnections.markStatusByAccount(...args(), adminPool);
    assert.deepEqual(result, { ok: false, stale: true });
    assert.equal(adminPool.waitingCount, 0, 'nothing is left waiting for a client');
    assert.ok(adminPool.idleCount + adminPool.waitingCount >= idleBefore, 'its client went back');
  });
});

describe('call health alert sweep SQL', () => {
  // The sweep only reaches its claim queries when a candidate query returns a row. This pool
  // sends every statement to the real database (so PostgreSQL type-checks each one) and, where
  // a candidate query comes back empty, hands the sweep one made-up row. The made-up ids match
  // nothing, so every claim is a no-op — but each claim statement is still parsed and planned.
  const seen = [];
  // tick() logs and swallows its own errors (a failed sweep must not crash the server), so a
  // returned result proves nothing. Every statement's failure is recorded here instead.
  const failures = [];
  const run = async (query, text, params) => {
    seen.push(String(text));
    try {
      return await query(text, params);
    } catch (error) {
      failures.push(error.message);
      throw error;
    }
  };
  const fakeRow = () => ({
    id: crypto.randomUUID(),
    tenant_id: ids.tenant,
    user_id: ids.user,
    branch_id: null,
    pipeline: 'call_metadata',
    status_code: 'zzlb',
    alert_state: 'degraded',
    heartbeat_at: new Date(Date.now() - 3 * 3600 * 1000),
    degraded_since: new Date(Date.now() - 3 * 3600 * 1000),
  });
  const typeCheckingPool = {
    async query(text, params) {
      const real = (t, p) => adminPool.query(t, p);
      if (/FROM anvatrix\.device_tokens/.test(text) && /^\s*SELECT/i.test(text)) {
        await run(real, text, params);
        return { rows: [{ fcm_token: 'zzlb-not-a-real-token' }], rowCount: 1 };
      }
      const result = await run(real, text, params);
      const isCandidateSelect = /^\s*SELECT/i.test(text)
        && /FROM anvatrix\.mobile_pipeline_health/.test(text)
        && !/information_schema/.test(text);
      if (isCandidateSelect && result.rows.length === 0) {
        return { ...result, rows: [fakeRow()], rowCount: 1 };
      }
      return result;
    },
    async connect() {
      const client = await adminPool.connect();
      const query = client.query.bind(client);
      client.query = (text, params) => run(query, text, params);
      const release = client.release.bind(client);
      client.release = (...a) => { client.query = query; return release(...a); };
      return client;
    },
  };

  it('runs a whole sweep without a type error', async () => {
    seen.length = 0;
    failures.length = 0;
    const out = await callHealthAlertSweeper.tick({ tenantId: ids.tenant, pool: typeCheckingPool });
    assert.deepEqual(failures, [], 'no statement of the sweep was rejected by PostgreSQL');
    assert.equal(typeof out.degradedTransitions, 'number');
    assert.equal(out.nudgesSent, 0, 'a made-up device is never nudged');
    assert.equal(out.employeeDegraded + out.managerDegraded, 0);
    assert.equal(out.employeeRecovered + out.managerRecovered, 0);
    // The sweep got past its first statement and all the way to the claims: only the
    // recovered claim locks a row.
    assert.ok(seen.some((sql) => /FOR UPDATE/.test(sql)), 'the recovered claim reached the database');
    assert.ok(seen.length >= 8, `the whole sweep ran (${seen.length} statements)`);
  });

  it('types the as-of parameter in the nudge queries too', async () => {
    const { nudgeCandidates, claimAndNudge } = callHealthAlertSweeper.__test;
    const asOf = new Date();
    const rows = await nudgeCandidates(asOf, { tenantId: ids.tenant, pool: adminPool });
    assert.ok(Array.isArray(rows));
    // 'backlog' re-arm is the variant that compares against the as-of time.
    failures.length = 0;
    const nudged = await claimAndNudge(fakeRow(), asOf, typeCheckingPool, { rearm: 'backlog' });
    assert.equal(nudged, false, 'the made-up row matches nothing, so nothing is sent');
    assert.deepEqual(failures, []);
  });

  it('never compares a timestamp with an untyped parameter', () => {
    const fs = require('node:fs');
    const path = require('node:path');
    const source = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'jobs', 'callHealthAlertSweeper.js'), 'utf8',
    );
    assert.equal((source.match(/\$\d - /g) || []).length, 0, 'every "$n - interval" is cast');
    assert.equal((source.match(/\$\{asOf\} - /g) || []).length, 0, 'the predicate placeholder is cast');
  });
});
