// ============================================================================
// Day-92 stranded call-recording cleanup sweeper.
// ============================================================================
// Runs against the LIVE Neon DB, safe by construction: ONLY creates rows under the
// `zz92rec-` prefix (disjoint from every other suite's prefix — files run in
// PARALLEL, so a shared prefix would let suites delete each other's fixtures),
// FK-safe teardown, and EVERY sweeper.tick() is tenant-scoped so it can never touch
// a real tenant's rows on the shared DB.
//
// SELF-SKIPS until anvatrix.call_recordings exists (so `npm test` stays green
// before the migration is applied); activates automatically afterwards.
//
// Deterministic (no wall-clock sleep): "stranded" is forced by back-dating
// created_at, not by waiting. The headline assertion is the safety property —
// an 'active' recording is NEVER reaped, only 'pending'.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

require('../src/server'); // require.main !== module → no auto-listen, no sweeper timer
const { adminPool } = require('../src/db');
const sweeper = require('../src/jobs/callRecordingCleanupSweeper');

const PREFIX = 'zz92rec-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.call_recordings not migrated yet — run: npm run migrate';

let ready = false;
const ids = { tenant: null, agent: null };
let seq = 0;

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.call_recordings WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

// Insert a call_log + its recording with a given status and age (hours), wire
// call_logs.recording_id at it, and return both ids. ageHours back-dates the
// recording's created_at so retention can be exercised without sleeping.
async function makeRecording({ status, ageHours }) {
  seq += 1;
  const callLogId = (await adminPool.query(
    `INSERT INTO anvatrix.call_logs
       (tenant_id, agent_user_id, device_install_id, device_call_id, call_type, occurred_at)
     VALUES ($1, $2, $3, $4, 'outgoing', now())
     RETURNING id`,
    [ids.tenant, ids.agent, `dev-${RUN}`, `dc-${RUN}-${seq}`]
  )).rows[0].id;
  const recId = (await adminPool.query(
    `INSERT INTO anvatrix.call_recordings
       (tenant_id, call_log_id, storage_key, status, created_at, updated_at)
     VALUES ($1, $2, $3, $4, now() - ($5::int * interval '1 hour'), now() - ($5::int * interval '1 hour'))
     RETURNING id`,
    [ids.tenant, callLogId, `tenants/${ids.tenant}/recordings/${callLogId}.m4a`, status, ageHours]
  )).rows[0].id;
  await adminPool.query(
    `UPDATE anvatrix.call_logs SET recording_id = $2 WHERE id = $1`,
    [callLogId, recId]
  );
  return { callLogId, recId };
}

async function recStatus(recId) {
  const { rows } = await adminPool.query(
    `SELECT status FROM anvatrix.call_recordings WHERE id = $1`, [recId]
  );
  return rows[0] ? rows[0].status : null;
}

async function recordingIdOf(callLogId) {
  const { rows } = await adminPool.query(
    `SELECT recording_id FROM anvatrix.call_logs WHERE id = $1`, [callLogId]
  );
  return rows[0] ? rows[0].recording_id : null;
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.call_recordings') AS t")).rows[0].t != null;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [SLUG, 'ZZ92 Recordings', `${SLUG}@zz92rec.invalid`]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'user', $2, $3, $4, $5) RETURNING id`,
    [ids.tenant, 'ZZ92 Agent', '9490000001', `${SLUG}-a@zz92rec.invalid`, FAKE_HASH]
  )).rows[0].id;
});

after(async () => {
  try {
    if (ready) await sweep();
  } finally {
    await adminPool.end();
  }
});

describe('call-recording cleanup sweeper', () => {
  it('reaps a stranded pending recording: status→failed + recording_id detached', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { callLogId, recId } = await makeRecording({ status: 'pending', ageHours: 30 });
    const n = await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    assert.ok(n >= 1, 'sweeper should reap the stranded pending recording');
    assert.equal(await recStatus(recId), 'failed', 'pending recording must be marked failed');
    assert.equal(await recordingIdOf(callLogId), null, 'dangling call_logs.recording_id must be NULLed');
  });

  it('NEVER reaps an active recording, even when old', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { callLogId, recId } = await makeRecording({ status: 'active', ageHours: 240 });
    await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    assert.equal(await recStatus(recId), 'active', 'active recording must stay active');
    assert.equal(
      await recordingIdOf(callLogId),
      recId,
      'an active recording must keep its call_logs.recording_id link'
    );
  });

  it('leaves a fresh pending recording alone (inside retention window)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { callLogId, recId } = await makeRecording({ status: 'pending', ageHours: 1 });
    await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    assert.equal(await recStatus(recId), 'pending', 'a fresh pending recording must not be reaped');
    assert.equal(await recordingIdOf(callLogId), recId, 'its recording_id link must be intact');
  });

  it('is idempotent: a second tick does not re-touch an already-failed row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { recId } = await makeRecording({ status: 'pending', ageHours: 30 });
    await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    const updatedAt1 = (await adminPool.query(
      `SELECT updated_at FROM anvatrix.call_recordings WHERE id = $1`, [recId]
    )).rows[0].updated_at;
    const n2 = await sweeper.tick({ tenantId: ids.tenant, retentionHours: 24 });
    const updatedAt2 = (await adminPool.query(
      `SELECT updated_at FROM anvatrix.call_recordings WHERE id = $1`, [recId]
    )).rows[0].updated_at;
    assert.equal(await recStatus(recId), 'failed', 'row stays failed');
    assert.deepEqual(updatedAt2, updatedAt1, 'a second tick must not rewrite an already-failed row');
    assert.ok(typeof n2 === 'number', 'tick returns a count');
  });
});

describe('module contract', () => {
  it('a non-existent tenant matches nothing → 0 reaped, no crash', async () => {
    const n = await sweeper.tick({
      tenantId: '00000000-0000-0000-0000-000000000000',
      retentionHours: 0,
    });
    assert.equal(n, 0);
  });

  it('exposes the sweeper contract', () => {
    assert.equal(typeof sweeper.tick, 'function');
    assert.equal(typeof sweeper.start, 'function');
    assert.equal(typeof sweeper.stop, 'function');
  });
});
