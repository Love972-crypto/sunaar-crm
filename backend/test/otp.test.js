// ============================================================================
// Day 36 — email-OTP routes (/auth/otp/send + /verify). Validation (no-DB 400 path)
// + full send/verify integration against anvatrix.otp_verifications. Safe vs live
// Neon: only `zz13test-otp-` emails, cleaned up after.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { sha256 } = require('../src/services/tokens');

const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
let server;
let BASE;

async function api(method, path, body) {
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: body === undefined ? {} : { 'content-type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) {
    try {
      json = JSON.parse(text);
    } catch {
      json = text;
    }
  }
  return { status: res.status, json };
}

async function seedCode(email, code) {
  await adminPool.query(
    `INSERT INTO anvatrix.otp_verifications (email, code_hash, expires_at)
     VALUES ($1, $2, now() + interval '10 minutes')`,
    [email, sha256(code)]
  );
}

before(async () => {
  await new Promise((resolve) => {
    server = app.listen(0, resolve);
  });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    await adminPool.query(`DELETE FROM anvatrix.otp_verifications WHERE email LIKE 'zz13test-otp-%'`);
  } catch {
    /* table absent if migrate not run — ignore */
  }
  try {
    if (server) await new Promise((r) => server.close(r));
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('email-OTP route validation (no DB)', () => {
  it('POST /auth/otp/send rejects missing/invalid email → 400 invalid_body', async () => {
    assert.equal((await api('POST', '/auth/otp/send', {})).status, 400);
    const bad = await api('POST', '/auth/otp/send', { email: 'not-an-email' });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.error, 'invalid_body');
  });

  it('POST /auth/otp/verify rejects a malformed code → 400 invalid_body', async () => {
    const shortCode = await api('POST', '/auth/otp/verify', { email: 'a@b.com', code: '12' });
    assert.equal(shortCode.status, 400);
    assert.equal(shortCode.json.error, 'invalid_body');
    assert.equal((await api('POST', '/auth/otp/verify', { code: '123456' })).status, 400);
  });
});

describe('email-OTP send/verify integration', () => {
  it('send stores a hashed code row (email skipped when SMTP off in test)', async () => {
    const email = `zz13test-otp-${RUN}-send@example.com`;
    const res = await api('POST', '/auth/otp/send', { email, name: 'Test' });
    assert.equal(res.status, 200);
    const { rows } = await adminPool.query(
      `SELECT code_hash FROM anvatrix.otp_verifications WHERE email = $1`,
      [email]
    );
    assert.equal(rows.length, 1);
    assert.notEqual(rows[0].code_hash, ''); // hashed, never plaintext
  });

  it('correct code verifies once, then replay is rejected (code burned)', async () => {
    const email = `zz13test-otp-${RUN}-ok@example.com`;
    await seedCode(email, '123456');
    const ok = await api('POST', '/auth/otp/verify', { email, code: '123456' });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.verified, true);
    // replay → the code is burned (used_at set) → no active code → 400
    assert.equal((await api('POST', '/auth/otp/verify', { email, code: '123456' })).status, 400);
  });

  it('wrong code 3× returns otp_invalid, then the code is burned (429)', async () => {
    const email = `zz13test-otp-${RUN}-bf@example.com`;
    await seedCode(email, '999999');
    for (let i = 0; i < 3; i += 1) {
      const r = await api('POST', '/auth/otp/verify', { email, code: '000000' });
      assert.equal(r.status, 400);
      assert.equal(r.json.error, 'otp_invalid');
    }
    // 4th attempt (even the correct code) → attempts maxed → burned → 429
    const burned = await api('POST', '/auth/otp/verify', { email, code: '999999' });
    assert.equal(burned.status, 429);
    assert.equal(burned.json.error, 'otp_too_many_attempts');
  });
});
