// ============================================================================
// Rolling call-history retention sweeper (callLogRetentionSweeper.js).
// ============================================================================
// Runs against the LIVE Neon DB. Creates rows ONLY under the `zzclr-` prefix (disjoint from the
// other sweeper tests; files run in parallel), FK-safe teardown, and EVERY tick is
// tick({ tenantId }) so it can never delete a real tenant's call history.
//
// SELF-SKIPS until call_logs.is_important exists (so `npm test` stays green before the Day-94
// migration). No R2 is touched — the sweeper deletes only DB rows (cascade removes recordings/notes).
//
// Headline safety invariants asserted: a RECENT (in-window), a coaching-FLAGGED (is_important), a
// call with a LIVE (active) recording, and ANOTHER TENANT's old call are NEVER deleted; an old call
// with no recording — or only a 'deleted' (R2-already-gone) recording — IS deleted (cascade clean).
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

require('../src/server'); // require.main !== module → no auto-listen, no sweeper timer
const { adminPool } = require('../src/db');
const sweeper = require('../src/jobs/callLogRetentionSweeper');

const PREFIX = 'zzclr-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const OTHER_SLUG = `${PREFIX}other-${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'call_logs.is_important not migrated — run: node db/run-sql.js migrate-call-coaching-notes.sql';

let ready = false;
const ids = { tenant: null, agent: null, otherTenant: null, otherAgent: null };
let seq = 0;

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  try { await adminPool.query(`DELETE FROM anvatrix.call_notes WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_recordings WHERE ${inZz}`, like); } catch {}
  try { await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like); } catch {}
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function makeTenant(slug) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [slug, slug, `${slug}@zzclr.invalid`]
  )).rows[0].id;
}
async function makeAgent(tenantId, mobile) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'user', 'ZZCLR Agent', $2, $3, $4) RETURNING id`,
    [tenantId, mobile, `a-${mobile}@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
}

// Insert a call_log occurredDaysAgo old, optionally important, optionally with a recording at a
// given status. Returns the call_log id.
async function makeCall({ tenantId, agentId, occurredDaysAgo, important = false, recordingStatus }) {
  seq += 1;
  const callLogId = (await adminPool.query(
    `INSERT INTO anvatrix.call_logs
       (tenant_id, agent_user_id, device_install_id, device_call_id, call_type, occurred_at, is_important)
     VALUES ($1, $2, $3, $4, 'outgoing', now() - ($5::int * interval '1 day'), $6) RETURNING id`,
    [tenantId, agentId, `dev-${RUN}`, `dc-${RUN}-${seq}`, occurredDaysAgo, important]
  )).rows[0].id;
  if (recordingStatus) {
    const storageKey = `tenants/${tenantId}/recordings/${callLogId}.m4a`;
    await adminPool.query(
      `INSERT INTO anvatrix.call_recordings (tenant_id, call_log_id, storage_key, status)
       VALUES ($1, $2, $3, $4)`,
      [tenantId, callLogId, storageKey, recordingStatus]
    );
  }
  return callLogId;
}

async function callExists(callLogId) {
  const { rows } = await adminPool.query(
    `SELECT 1 FROM anvatrix.call_logs WHERE id = $1`, [callLogId]
  );
  return rows.length > 0;
}
async function recordingCount(callLogId) {
  const { rows } = await adminPool.query(
    `SELECT count(*)::int AS n FROM anvatrix.call_recordings WHERE call_log_id = $1`, [callLogId]
  );
  return rows[0].n;
}

before(async () => {
  const probe = await adminPool.query(
    `SELECT EXISTS(
       SELECT 1 FROM pg_catalog.pg_attribute
        WHERE attrelid = to_regclass('anvatrix.call_logs')
          AND attname = 'is_important' AND NOT attisdropped) AS ok`
  );
  ready = !!(probe.rows[0] && probe.rows[0].ok === true);
  if (!ready) return;
  await sweep();
  ids.tenant = await makeTenant(SLUG);
  ids.agent = await makeAgent(ids.tenant, '9960000001');
  ids.otherTenant = await makeTenant(OTHER_SLUG);
  ids.otherAgent = await makeAgent(ids.otherTenant, '9960000002');
});

after(async () => {
  try {
    if (ready) await sweep();
  } finally {
    await adminPool.end();
  }
});

describe('call-log retention sweeper', () => {
  it('deletes an old (past-retention) call with no recording', async (t) => {
    if (!ready) return t.skip(SKIP);
    const id = await makeCall({ tenantId: ids.tenant, agentId: ids.agent, occurredDaysAgo: 200 });
    const n = await sweeper.tick({ tenantId: ids.tenant });
    assert.ok(n >= 1, 'sweeper deletes the past-retention call');
    assert.equal(await callExists(id), false, 'old call_log is gone');
  });

  it('NEVER deletes a recent (in-window) call', async (t) => {
    if (!ready) return t.skip(SKIP);
    const id = await makeCall({ tenantId: ids.tenant, agentId: ids.agent, occurredDaysAgo: 10 });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await callExists(id), true, 'a 10-day-old call stays inside the 180-day window');
  });

  it('NEVER deletes a coaching-flagged (is_important) call, even past retention', async (t) => {
    if (!ready) return t.skip(SKIP);
    const id = await makeCall({ tenantId: ids.tenant, agentId: ids.agent, occurredDaysAgo: 400, important: true });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await callExists(id), true, 'flagged coaching evidence survives retention');
  });

  it('NEVER deletes an old call that still has a live (active) recording', async (t) => {
    if (!ready) return t.skip(SKIP);
    const id = await makeCall({ tenantId: ids.tenant, agentId: ids.agent, occurredDaysAgo: 400, recordingStatus: 'active' });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await callExists(id), true, 'an active recording keeps the whole call (never orphan R2)');
  });

  it('NEVER deletes an old call that still has a pending recording', async (t) => {
    if (!ready) return t.skip(SKIP);
    const id = await makeCall({ tenantId: ids.tenant, agentId: ids.agent, occurredDaysAgo: 400, recordingStatus: 'pending' });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await callExists(id), true, 'a pending upload keeps the call until it resolves');
  });

  it('deletes an old call whose recording is already deleted (R2 gone) + cascades the tombstone', async (t) => {
    if (!ready) return t.skip(SKIP);
    const id = await makeCall({ tenantId: ids.tenant, agentId: ids.agent, occurredDaysAgo: 400, recordingStatus: 'deleted' });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await callExists(id), false, 'past-retention call with only a deleted recording is removed');
    assert.equal(await recordingCount(id), 0, 'ON DELETE CASCADE removed the deleted-recording row');
  });

  it('is tenant-scoped: a tick for one tenant never deletes another tenant’s old call', async (t) => {
    if (!ready) return t.skip(SKIP);
    const id = await makeCall({ tenantId: ids.otherTenant, agentId: ids.otherAgent, occurredDaysAgo: 300 });
    await sweeper.tick({ tenantId: ids.tenant });
    assert.equal(await callExists(id), true, 'other tenant untouched by a scoped tick');
  });
});

// Migration-INDEPENDENT contract checks (NOT gated on `ready`): must pass even before the Day-94
// migration, proving the degrade path and catching a broken module.exports shape.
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
