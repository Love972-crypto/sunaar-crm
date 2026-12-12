// ============================================================================
// Day 97 — call-recording retention / expiry sweeper.
// ============================================================================
// Runs against the LIVE Neon DB. Creates rows ONLY under the `zz97exp-` prefix
// (disjoint from zz92rec- / zz96mp-; files run in parallel), FK-safe teardown, and
// EVERY tick is tick({ tenantId }) so it can never reap a real tenant's recordings.
//
// SELF-SKIPS until call_recordings.expires_at exists (so `npm test` stays green before
// the owner-hand migration). R2 is faked with mock.method so no live R2 is touched and
// we can assert deleteObject was called with the right key.
//
// Headline safety invariants asserted: a NOT-yet-expired, an EXEMPT (NULL expires_at), a
// manager-FLAGGED (is_important), a PENDING, and ANOTHER TENANT's recording are NEVER reaped.
// ============================================================================

const { describe, it, before, after, mock } = require('node:test');
const assert = require('node:assert/strict');

require('../src/server'); // require.main !== module → no auto-listen, no sweeper timer
const { adminPool } = require('../src/db');
const r2 = require('../src/services/r2');
const sweeper = require('../src/jobs/callRecordingExpirySweeper');
const { recordingRetentionDays } = require('../src/services/compliance');

const PREFIX = 'zz97exp-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const OTHER_SLUG = `${PREFIX}other-${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'call_recordings.expires_at not migrated — run: node db/run-sql.js migrate-call-recordings-expiry.sql';

let ready = false;
const ids = { tenant: null, agent: null, otherTenant: null, otherAgent: null };
let seq = 0;

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.file_access_log WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_recordings WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function makeTenant(slug) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [slug, slug, `${slug}@zz97exp.invalid`]
  )).rows[0].id;
}
async function makeAgent(tenantId, mobile) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'user', 'ZZ97 Agent', $2, $3, $4) RETURNING id`,
    [tenantId, mobile, `a-${mobile}@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
}

// Insert a call_log + a recording with a given status, expiry offset (days; negative = past,
// null = exempt/NULL), and important-flag. Wires call_logs.recording_id at it.
async function makeRecording({ tenantId, agentId, status = 'active', expiresInDays, important = false, sizeBytes = 1000 }) {
  seq += 1;
  const callLogId = (await adminPool.query(
    `INSERT INTO anvatrix.call_logs
       (tenant_id, agent_user_id, device_install_id, device_call_id, call_type, occurred_at, is_important)
     VALUES ($1, $2, $3, $4, 'outgoing', now(), $5) RETURNING id`,
    [tenantId, agentId, `dev-${RUN}`, `dc-${RUN}-${seq}`, important]
  )).rows[0].id;
  const storageKey = `tenants/${tenantId}/recordings/${callLogId}.m4a`;
  const recId = (await adminPool.query(
    `INSERT INTO anvatrix.call_recordings (tenant_id, call_log_id, storage_key, status, size_bytes, expires_at)
     VALUES ($1, $2, $3, $4, $5,
             CASE WHEN $6::int IS NULL THEN NULL ELSE now() + ($6::int * interval '1 day') END)
     RETURNING id`,
    [tenantId, callLogId, storageKey, status, sizeBytes, expiresInDays ?? null]
  )).rows[0].id;
  await adminPool.query(`UPDATE anvatrix.call_logs SET recording_id = $2 WHERE id = $1`, [callLogId, recId]);
  return { callLogId, recId, storageKey };
}

async function statusOf(recId) {
  const { rows } = await adminPool.query(
    `SELECT status, deleted_at FROM anvatrix.call_recordings WHERE id = $1`, [recId]
  );
  return rows[0] || null;
}
async function deleteAuditCount(recId) {
  const { rows } = await adminPool.query(
    `SELECT count(*)::int AS n FROM anvatrix.file_access_log WHERE file_id = $1 AND action = 'delete'`, [recId]
  );
  return rows[0].n;
}

before(async () => {
  const probe = await adminPool.query(
    `SELECT EXISTS(
       SELECT 1 FROM pg_catalog.pg_attribute
        WHERE attrelid = to_regclass('anvatrix.call_recordings')
          AND attname = 'expires_at' AND NOT attisdropped) AS ok`
  );
  ready = !!(probe.rows[0] && probe.rows[0].ok === true);
  if (!ready) return;
  await sweep();
  ids.tenant = await makeTenant(SLUG);
  ids.agent = await makeAgent(ids.tenant, '9970000001');
  ids.otherTenant = await makeTenant(OTHER_SLUG);
  ids.otherAgent = await makeAgent(ids.otherTenant, '9970000002');
  mock.method(r2, 'isConfigured', () => true);
  mock.method(r2, 'deleteObject', async () => undefined);
});

after(async () => {
  mock.restoreAll();
  try {
    if (ready) await sweep();
  } finally {
    await adminPool.end();
  }
});

describe('recordingRetentionDays helper', () => {
  it('regulated industries are exempt (null = never auto-delete)', () => {
    assert.equal(recordingRetentionDays({ industry: 'loan_dsa' }), null);
    assert.equal(recordingRetentionDays({ industry: 'collection_nbfc' }), null);
    assert.equal(recordingRetentionDays({ industry: 'INSURANCE' }), null);
  });
  it('defaults to 180 days and clamps junk/out-of-range to [30, 3650]', () => {
    assert.equal(recordingRetentionDays({}), 180);
    assert.equal(recordingRetentionDays({ settings: {} }), 180);
    assert.equal(recordingRetentionDays({ settings: { recording_retention_days: 'abc' } }), 180);
    assert.equal(recordingRetentionDays({ settings: { recording_retention_days: 0 } }), 30);
    assert.equal(recordingRetentionDays({ settings: { recording_retention_days: -5 } }), 30);
    assert.equal(recordingRetentionDays({ settings: { recording_retention_days: 99999 } }), 3650);
    assert.equal(recordingRetentionDays({ settings: { recording_retention_days: 90 } }), 90);
  });
});

describe('call-recording expiry sweeper', () => {
  it('reaps an expired, unflagged recording: status→deleted + deleted_at + R2 delete + audit', async (t) => {
    if (!ready) return t.skip(SKIP);
    r2.deleteObject.mock.resetCalls();
    const { recId, storageKey } = await makeRecording({ tenantId: ids.tenant, agentId: ids.agent, expiresInDays: -1 });
    const n = await sweeper.tick({ tenantId: ids.tenant });
    assert.ok(n >= 1, 'sweeper reaps the expired recording');
    const row = await statusOf(recId);
    assert.equal(row.status, 'deleted', 'status flipped to deleted');
    assert.ok(row.deleted_at, 'deleted_at stamped');
    const aborted = r2.deleteObject.mock.calls.find((c) => c.arguments[0] === storageKey);
    assert.ok(aborted, 'R2 deleteObject called with the stored key');
    assert.equal(await deleteAuditCount(recId), 1, 'a file_access_log delete row was written');
  });

  it('NEVER reaps a not-yet-expired recording', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ tenantId: ids.tenant, agentId: ids.agent, expiresInDays: 30 });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal((await statusOf(recId)).status, 'active', 'future-expiry recording stays active');
  });

  it('NEVER reaps an EXEMPT recording (NULL expires_at, e.g. regulated)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ tenantId: ids.tenant, agentId: ids.agent, expiresInDays: null });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal((await statusOf(recId)).status, 'active', 'NULL-expiry recording is exempt');
  });

  it('NEVER reaps a manager-flagged (is_important) recording, even past expiry', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ tenantId: ids.tenant, agentId: ids.agent, expiresInDays: -10, important: true });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal((await statusOf(recId)).status, 'active', 'flagged coaching evidence survives retention');
  });

  it('NEVER touches a pending recording', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ tenantId: ids.tenant, agentId: ids.agent, status: 'pending', expiresInDays: -1 });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal((await statusOf(recId)).status, 'pending', 'pending is the cleanup sweeper’s job, not this one');
  });

  it('is tenant-scoped: a tick for one tenant never reaps another tenant’s expired recording', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ tenantId: ids.otherTenant, agentId: ids.otherAgent, expiresInDays: -1 });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal((await statusOf(recId)).status, 'active', 'other tenant untouched by a scoped tick');
  });

  it('is idempotent: a second tick does not re-touch an already-deleted row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ tenantId: ids.tenant, agentId: ids.agent, expiresInDays: -1 });
    await sweeper.tick({ tenantId: ids.tenant });
    const first = await statusOf(recId);
    r2.deleteObject.mock.resetCalls();
    await sweeper.tick({ tenantId: ids.tenant });
    const second = await statusOf(recId);
    assert.equal(second.status, 'deleted');
    assert.deepEqual(second.deleted_at, first.deleted_at, 'deleted_at not rewritten on the second tick');
  });

  it('R2-FIRST: if deleteObject throws, the row stays active (retried next tick), no audit', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ tenantId: ids.tenant, agentId: ids.agent, expiresInDays: -1 });
    r2.deleteObject.mock.mockImplementationOnce(async () => { throw new Error('R2 down'); });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal((await statusOf(recId)).status, 'active', 'a failed R2 delete must NOT flip the DB row');
    assert.equal(await deleteAuditCount(recId), 0, 'no audit row when the delete did not happen');
  });
});

// Migration-INDEPENDENT contract checks (NOT gated on `ready`): they must pass even before the
// expiry migration, proving the degrade path and catching a broken module.exports shape.
describe('module contract', () => {
  it('a non-existent tenant matches nothing → 0 deleted, no crash', async () => {
    const n = await sweeper.tick({ tenantId: '00000000-0000-0000-0000-000000000000' });
    assert.equal(n, 0);
  });

  it('exposes the sweeper contract', () => {
    assert.equal(typeof sweeper.tick, 'function');
    assert.equal(typeof sweeper.start, 'function');
    assert.equal(typeof sweeper.stop, 'function');
  });
});
