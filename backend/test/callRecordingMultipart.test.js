// ============================================================================
// Day 96 — resumable multipart upload for large recordings (> 10 MB).
// ============================================================================
// Runs against the LIVE Neon DB. Self-creates rows ONLY under the `zz96mp-` prefix
// (disjoint from every other suite; files run in parallel), FK-safe teardown.
//
// SELF-SKIPS until anvatrix.call_recordings.multipart_upload_id exists, so `npm test`
// stays green before the owner-hand migration is applied; activates automatically after.
//
// R2 is faked with node:test mock.method() on the require()'d r2 singleton (the
// billing.test.js pattern) so NO live R2 credentials are needed and the assertions are
// deterministic: we check that createMultipartUpload is/ isn't called per branch, that
// the UploadId is server-held (never echoed), and that the sweeper aborts orphaned parts.
// Each test file runs in its own process under `node --test`, so these mocks never leak
// into other suites.
// ============================================================================

const { describe, it, before, after, mock } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken, signDeviceSyncToken } = require('../src/middleware/auth');
const r2 = require('../src/services/r2');
const realtime = require('../src/services/realtime');
const sweeper = require('../src/jobs/callRecordingCleanupSweeper');

const PREFIX = 'zz96mp-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const REG_SLUG = `${PREFIX}reg-${RUN}`;
const OTHER_SLUG = `${PREFIX}other-${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'multipart_upload_id not migrated — run: npm run migrate';
const PART_SIZE = 10 * 1024 * 1024;
const BIG = 25 * 1024 * 1024; // 25 MB → ceil(25/10) = 3 parts
const SMALL = 5 * 1024 * 1024; // 5 MB → must be rejected by the multipart endpoint

const ids = {
  tenant: null, agent: null, admin: null, call: null,
  regTenant: null, regAgent: null, regCall: null,
  otherTenant: null, otherAgent: null,
};
let server;
let BASE;
let ready = false;
let tok;
let legacyDeviceTok;
let regTok;
let otherTok;
let UPLOAD_ID = 'fake-upload-id-aaaa';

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
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(tenantId, userId, role = 'user') {
  return signAccessToken({
    id: userId, tenant_id: tenantId, branch_id: null, role,
    name: role, email: `${role}@${SLUG}.invalid`, token_version: 1,
  });
}

async function makeTenant(slug, { industry = null } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry)
     VALUES ($1, $2, $3, $4) RETURNING id`,
    [slug, slug, `${slug}@zz96mp.invalid`, industry]
  )).rows[0].id;
}

async function makeAgent(tenantId, mobile) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZ96 Agent', $2, $3, $4, TRUE) RETURNING id`,
    [tenantId, mobile, `agent-${mobile}@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
}

async function makeCall(tenantId, agentId, n) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.call_logs
       (tenant_id, agent_user_id, device_install_id, device_call_id, call_type, occurred_at)
     VALUES ($1, $2, $3, $4, 'outgoing', now()) RETURNING id`,
    [tenantId, agentId, `dev-${RUN}`, `dc-${RUN}-${n}`]
  )).rows[0].id;
}

// tenantContext COMMITs the request txn on the response 'finish' event, which can land a
// few ms AFTER the client receives the 200 — so a bare adminPool read taken right after a
// request races the commit (see calls.test.js / SESSION-HANDOFF §0.33). Poll until the
// committed state appears (or time out → the assertion still fails honestly).
async function eventually(fn, { tries = 60, delayMs = 50 } = {}) {
  let last = null;
  for (let i = 0; i < tries; i += 1) {
    last = await fn();
    if (last) return last;
    await new Promise((r) => setTimeout(r, delayMs));
  }
  return last;
}

async function recRow(callId) {
  const { rows } = await adminPool.query(
    `SELECT status, multipart_upload_id, size_bytes, expires_at FROM anvatrix.call_recordings
      WHERE call_log_id = $1 LIMIT 1`,
    [callId]
  );
  return rows[0] || null;
}

function sawCallsEmit(tenantId) {
  return realtime.emit.mock.calls.some(
    (c) => c.arguments[0] === tenantId && c.arguments[1] === 'calls',
  );
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.call_recordings WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const probe = await adminPool.query(
    `SELECT EXISTS(
       SELECT 1 FROM pg_catalog.pg_attribute
        WHERE attrelid = to_regclass('anvatrix.call_recordings')
          AND attname = 'multipart_upload_id' AND NOT attisdropped
     ) AS ok`
  );
  ready = !!(probe.rows[0] && probe.rows[0].ok === true);
  if (!ready) return;

  await sweep();
  ids.tenant = await makeTenant(SLUG);
  ids.agent = await makeAgent(ids.tenant, '9960000001');
  ids.call = await makeCall(ids.tenant, ids.agent, 1);
  ids.regTenant = await makeTenant(REG_SLUG, { industry: 'loan_dsa' });
  ids.regAgent = await makeAgent(ids.regTenant, '9960000002');
  ids.regCall = await makeCall(ids.regTenant, ids.regAgent, 2);
  ids.otherTenant = await makeTenant(OTHER_SLUG);
  ids.otherAgent = await makeAgent(ids.otherTenant, '9960000003');

  tok = mint(ids.tenant, ids.agent);
  legacyDeviceTok = signDeviceSyncToken({
    id: ids.agent,
    tenant_id: ids.tenant,
    branch_id: null,
    role: 'user',
    token_version: 1,
  });
  regTok = mint(ids.regTenant, ids.regAgent);
  otherTok = mint(ids.otherTenant, ids.otherAgent);

  // Fake R2 — no live credentials needed; deterministic part math + call tracking.
  mock.method(r2, 'isConfigured', () => true);
  mock.method(r2, 'createMultipartUpload', async () => UPLOAD_ID);
  mock.method(r2, 'presignUploadPart', async ({ partNumber }) => `https://r2.invalid/part/${partNumber}?sig=x`);
  mock.method(r2, 'completeMultipartUpload', async () => 'ok');
  mock.method(r2, 'abortMultipartUpload', async () => undefined);
  mock.method(r2, 'listMultipartParts', async () => [
    { part_number: 1, etag: '"etag-1"', size_bytes: PART_SIZE },
  ]);
  mock.method(r2, 'headObject', async () => ({ size: BIG, contentType: 'audio/mp4' }));
  // Spy on the realtime notify so the multipart-complete emit can be asserted deterministically
  // (and so the coalesce timer never fires during the suite). No connected SSE clients here anyway.
  mock.method(realtime, 'emit', () => {});

  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  mock.restoreAll();
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

const INIT_BODY = (size) => ({ file_name: 'rec.m4a', content_type: 'audio/mp4', size_bytes: size });

describe('Day96 multipart init', () => {
  it('rejects an under-threshold file (server decides the path, not a client flag)', async (t) => {
    if (!ready) return t.skip(SKIP);
    r2.createMultipartUpload.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${ids.call}/recording/multipart/init`, {
      token: tok, body: INIT_BODY(SMALL),
    });
    assert.equal(res.status, 400);
    assert.equal(res.json.error, 'recording_too_small_for_multipart');
    assert.equal(r2.createMultipartUpload.mock.calls.length, 0, 'no R2 session for a small file');
  });

  it('opens a session for a large file: ceil part_count, UploadId persisted but NEVER echoed', async (t) => {
    if (!ready) return t.skip(SKIP);
    r2.createMultipartUpload.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${ids.call}/recording/multipart/init`, {
      token: tok, body: INIT_BODY(BIG),
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.part_size_bytes, PART_SIZE);
    assert.equal(res.json.part_count, 3, 'ceil(25MB / 10MB) = 3 parts');
    assert.ok(res.json.recording_id, 'returns the recording id');
    assert.equal(res.json.upload_id, undefined, 'UploadId must not leak to the client');
    assert.equal(res.json.multipart_upload_id, undefined, 'UploadId must not leak to the client');
    assert.equal(r2.createMultipartUpload.mock.calls.length, 1, 'exactly one R2 session opened');
    const row = await eventually(async () => {
      const r = await recRow(ids.call);
      return r && r.multipart_upload_id ? r : null;
    });
    assert.ok(row, 'recording row exists after init');
    assert.equal(row.status, 'pending', 'in-flight multipart reuses the pending status');
    assert.equal(row.multipart_upload_id, UPLOAD_ID, 'UploadId is persisted server-side');
  });

  it('accepts OEM OGG recordings and preserves their media type', async (t) => {
    if (!ready) return t.skip(SKIP);
    const callId = await makeCall(
      ids.tenant,
      ids.agent,
      `ogg-${Math.random().toString(36).slice(2, 6)}`,
    );
    r2.createMultipartUpload.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${callId}/recording/multipart/init`, {
      token: tok,
      // No extension: the server must still derive .ogg from the MIME type.
      body: { file_name: 'rec', content_type: 'audio/ogg', size_bytes: BIG },
    });

    assert.equal(res.status, 200);
    assert.equal(r2.createMultipartUpload.mock.calls.length, 1);
    const init = r2.createMultipartUpload.mock.calls[0].arguments[0];
    assert.equal(init.contentType, 'audio/ogg');
    assert.match(init.key, /\.ogg$/);
  });

  it('reuses a matching pending session and reports already-uploaded parts', async (t) => {
    if (!ready) return t.skip(SKIP);
    r2.createMultipartUpload.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${ids.call}/recording/multipart/init`, {
      token: tok, body: INIT_BODY(BIG),
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.resumed, true);
    assert.equal(res.json.uploaded_parts[0].part_number, 1);
    assert.equal(r2.createMultipartUpload.mock.calls.length, 0, 'resume must not open a new R2 session');
  });

  it('blocks a regulated tenant BEFORE opening any R2 session (compliance gate first)', async (t) => {
    if (!ready) return t.skip(SKIP);
    r2.createMultipartUpload.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${ids.regCall}/recording/multipart/init`, {
      token: regTok, body: INIT_BODY(BIG),
    });
    assert.ok(res.status >= 400 && res.status < 500, `expected a 4xx, got ${res.status}`);
    assert.match(String(res.json.error), /disclosure/, 'rejected for a disclosure reason');
    assert.equal(r2.createMultipartUpload.mock.calls.length, 0, 'no billable R2 session for a gated recording');
  });

  it('re-init aborts the PRIOR session using ITS OWN stored key (not the new extension)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // Seed an in-flight multipart row whose stored key uses a DIFFERENT extension than
    // the re-init request will derive — proves the abort targets the prior key, so the
    // orphaned parts are actually freed (regression guard for the storage_key abort fix).
    const callId = await makeCall(ids.tenant, ids.agent, `extchg-${Math.random().toString(36).slice(2, 6)}`);
    const priorKey = `tenants/${ids.tenant}/recordings/${callId}.aac`;
    await adminPool.query(
      `INSERT INTO anvatrix.call_recordings (tenant_id, call_log_id, storage_key, status, multipart_upload_id)
       VALUES ($1, $2, $3, 'pending', 'prior-upl-extchg')`,
      [ids.tenant, callId, priorKey]
    );
    r2.abortMultipartUpload.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${callId}/recording/multipart/init`, {
      token: tok, body: { file_name: 'rec.mp3', content_type: 'audio/mpeg', size_bytes: BIG },
    });
    assert.equal(res.status, 200);
    const aborted = r2.abortMultipartUpload.mock.calls.find((c) => c.arguments[0]?.uploadId === 'prior-upl-extchg');
    assert.ok(aborted, 'the prior session was aborted');
    assert.equal(aborted.arguments[0].key, priorKey, 'aborted with the PRIOR stored key, not the new extension');
  });
});

describe('Day96 multipart part-url + complete', () => {
  it('mints a part URL using the SERVER-stored UploadId and never echoes it', async (t) => {
    if (!ready) return t.skip(SKIP);
    // ensure an in-flight session exists
    await api('POST', `/v1/calls/${ids.call}/recording/multipart/init`, { token: tok, body: INIT_BODY(BIG) });
    r2.presignUploadPart.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${ids.call}/recording/multipart/part-url`, {
      token: tok, body: { part_number: 2 },
    });
    assert.equal(res.status, 200);
    assert.ok(typeof res.json.upload_url === 'string' && res.json.upload_url.length > 0);
    assert.equal(res.json.upload_id, undefined, 'UploadId must not leak');
    const call = r2.presignUploadPart.mock.calls[0].arguments[0];
    assert.equal(call.uploadId, UPLOAD_ID, 'server uses the stored UploadId, not a client-supplied one');
    assert.equal(call.partNumber, 2);
  });

  it('reports resumable server parts without exposing the provider UploadId', async (t) => {
    if (!ready) return t.skip(SKIP);
    await api('POST', `/v1/calls/${ids.call}/recording/multipart/init`, {
      token: tok, body: INIT_BODY(BIG),
    });
    const res = await api('GET', `/v1/calls/${ids.call}/recording/multipart/status`, { token: tok });
    assert.equal(res.status, 200);
    assert.equal(res.json.status, 'pending');
    assert.equal(res.json.uploaded_parts[0].part_number, 1);
    assert.equal(res.json.upload_id, undefined);
    assert.equal(res.json.multipart_upload_id, undefined);
  });

  it('completes → headObject size-verify → status flips to active', async (t) => {
    if (!ready) return t.skip(SKIP);
    await api('POST', `/v1/calls/${ids.call}/recording/multipart/init`, { token: tok, body: INIT_BODY(BIG) });
    const parts = [
      { part_number: 1, etag: '"e1"' },
      { part_number: 2, etag: '"e2"' },
      { part_number: 3, etag: '"e3"' },
    ];
    realtime.emit.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${ids.call}/recording/multipart/complete`, {
      token: tok, body: { parts },
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.status, 'active');
    // The large-recording play button must appear on its own — the multipart /complete MUST emit a
    // realtime 'calls' notify (parity with single-PUT confirm), else a >10 MB recording only surfaces
    // on a manual refresh. Guards the regression the calls.js comment at this emit explicitly warns of.
    assert.ok(
      await eventually(async () => (sawCallsEmit(ids.tenant) ? true : null)),
      'multipart complete emits a post-commit realtime "calls" notify',
    );
    const row = await eventually(async () => {
      const r = await recRow(ids.call);
      return r && r.status === 'active' ? r : null;
    });
    assert.ok(row, 'recording row went active after complete');
    assert.equal(row.status, 'active');
    // Day 97 — the multipart /complete stamp site must bake in expires_at (non-regulated
    // tenant → ~180 days). Missing this = large recordings are invisible to the expiry sweep.
    assert.ok(row.expires_at, 'expires_at is stamped at multipart complete time');
  });

  it('is idempotent: a retried complete on an already-active row replays 200, no re-upload', async (t) => {
    if (!ready) return t.skip(SKIP);
    realtime.emit.mock.resetCalls();
    const res = await api('POST', `/v1/calls/${ids.call}/recording/multipart/complete`, {
      token: tok, body: { parts: [{ part_number: 1, etag: '"e1"' }] },
    });
    assert.equal(res.status, 200);
    assert.equal(res.json.status, 'active');
    // The idempotent-replay branch must ALSO emit, so a screen that missed the original push (first
    // complete flipped the row then crashed/timed-out before its emit) still lights the play button.
    assert.ok(
      await eventually(async () => (sawCallsEmit(ids.tenant) ? true : null)),
      'idempotent replay also emits a post-commit realtime "calls" notify',
    );
  });

  it('reports active state so a restarted single-PUT worker can finish locally', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('GET', `/v1/calls/${ids.call}/recording/status`, { token: tok });
    assert.equal(res.status, 200);
    assert.equal(res.json.status, 'active');
    assert.ok(res.json.recording_id);
    assert.equal(res.json.storage_key, undefined, 'storage keys must remain server-side');
    assert.equal(res.json.upload_id, undefined, 'provider upload ids must remain server-side');
  });

  it('cross-tenant part-url is a 404 (UploadId/storage_key are never client-trusted)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const res = await api('POST', `/v1/calls/${ids.call}/recording/multipart/part-url`, {
      token: otherTok, body: { part_number: 1 },
    });
    assert.equal(res.status, 404);
  });
});

describe('recording worker live-eligibility revocation', () => {
  it('blocks every upload/status handshake immediately after CRM access is removed', async (t) => {
    if (!ready) return t.skip(SKIP);
    const callId = await makeCall(
      ids.tenant,
      ids.agent,
      `revoked-${Math.random().toString(36).slice(2, 7)}`,
    );
    const routes = [
      { method: 'GET', path: `/v1/calls/${callId}/recording/status` },
      {
        method: 'POST',
        path: `/v1/calls/${callId}/recording/upload-url`,
        body: INIT_BODY(BIG),
      },
      { method: 'POST', path: `/v1/calls/${callId}/recording/confirm`, body: {} },
      {
        method: 'POST',
        path: `/v1/calls/${callId}/recording/multipart/init`,
        body: INIT_BODY(BIG),
      },
      { method: 'GET', path: `/v1/calls/${callId}/recording/multipart/status` },
      {
        method: 'POST',
        path: `/v1/calls/${callId}/recording/multipart/part-url`,
        body: { part_number: 1 },
      },
      {
        method: 'POST',
        path: `/v1/calls/${callId}/recording/multipart/complete`,
        body: { parts: [{ part_number: 1, etag: 'etag-1' }] },
      },
    ];

    r2.createMultipartUpload.mock.resetCalls();
    r2.presignUploadPart.mock.resetCalls();
    try {
      await adminPool.query(
        `UPDATE anvatrix.users SET is_crm_user=FALSE WHERE id=$1`,
        [ids.agent]
      );
      for (const route of routes) {
        // eslint-disable-next-line no-await-in-loop
        const response = await api(route.method, route.path, {
          token: legacyDeviceTok,
          body: route.body,
        });
        assert.equal(
          response.status,
          403,
          `${route.method} ${route.path}: ${JSON.stringify(response.json)}`,
        );
        assert.equal(response.json.error, 'crm_call_tracking_disabled');
      }
      assert.equal(
        r2.createMultipartUpload.mock.calls.length,
        0,
        'revoked access opens no provider multipart session',
      );
      assert.equal(
        r2.presignUploadPart.mock.calls.length,
        0,
        'revoked access mints no provider part URL',
      );
    } finally {
      await adminPool.query(
        `UPDATE anvatrix.users SET is_crm_user=TRUE WHERE id=$1`,
        [ids.agent]
      );
    }
  });
});

describe('Day96 sweeper aborts orphaned multipart sessions', () => {
  async function makeStrandedMultipart({ uploadId, ageHours }) {
    const callId = await makeCall(ids.tenant, ids.agent, `sw-${Math.random().toString(36).slice(2, 7)}`);
    const recId = (await adminPool.query(
      `INSERT INTO anvatrix.call_recordings
         (tenant_id, call_log_id, storage_key, status, multipart_upload_id, created_at, updated_at)
       VALUES ($1, $2, $3, 'pending', $4, now() - ($5::int * interval '1 hour'), now() - ($5::int * interval '1 hour'))
       RETURNING id`,
      [ids.tenant, callId, `tenants/${ids.tenant}/recordings/${callId}.m4a`, uploadId, ageHours]
    )).rows[0].id;
    return { callId, recId, storageKey: `tenants/${ids.tenant}/recordings/${callId}.m4a` };
  }

  it('reaps a stranded multipart row AND aborts its R2 session', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId, storageKey } = await makeStrandedMultipart({ uploadId: 'sweep-upl-1', ageHours: 30 });
    r2.abortMultipartUpload.mock.resetCalls();
    await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    const { rows } = await adminPool.query('SELECT status FROM anvatrix.call_recordings WHERE id = $1', [recId]);
    assert.equal(rows[0].status, 'failed', 'stranded multipart row is reaped');
    const calls = r2.abortMultipartUpload.mock.calls;
    assert.ok(calls.length >= 1, 'abortMultipartUpload was called for the orphaned session');
    const arg = calls.find((c) => c.arguments[0]?.uploadId === 'sweep-upl-1');
    assert.ok(arg, 'aborted with the stored UploadId');
    assert.equal(arg.arguments[0].key, storageKey, 'aborted with the stored storage_key');
  });

  it('does NOT call abort for a stranded SINGLE-PUT row (no UploadId)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeStrandedMultipart({ uploadId: null, ageHours: 30 });
    r2.abortMultipartUpload.mock.resetCalls();
    await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    const { rows } = await adminPool.query('SELECT status FROM anvatrix.call_recordings WHERE id = $1', [recId]);
    assert.equal(rows[0].status, 'failed');
    const aborted = r2.abortMultipartUpload.mock.calls.some((c) => c.arguments[0]?.key?.includes(recId));
    assert.equal(aborted, false, 'no abort for a row without a multipart_upload_id');
  });

  it('an abort that throws (NoSuchUpload) never crashes the tick', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeStrandedMultipart({ uploadId: 'sweep-upl-throw', ageHours: 30 });
    r2.abortMultipartUpload.mock.mockImplementationOnce(async () => {
      const e = new Error('NoSuchUpload');
      e.name = 'NoSuchUpload';
      throw e;
    });
    const n = await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    assert.equal(typeof n, 'number', 'tick still returns a count');
    const { rows } = await adminPool.query('SELECT status FROM anvatrix.call_recordings WHERE id = $1', [recId]);
    assert.equal(rows[0].status, 'failed', 'row is still reaped despite the abort throwing');
  });
});
