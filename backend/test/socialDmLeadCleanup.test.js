'use strict';
// ============================================================================
// Owner order 22-Aug-2026 — migrate-social-dm-lead-cleanup.sql: deletes ONLY the
// residue leads the retired social auto-create rule made from DMs/comments.
// Seeds three leads and runs the real migration file:
//   1. pure auto-created DM lead, zero activity              → DELETED
//   2. auto-created DM lead that has a task (someone worked) → KEPT
//   3. manually linked social lead (linked_from marker)      → KEPT
// Also proves the inbox side: the deleted lead's social identity/thread rows
// survive with customer_id unlinked (FK SET NULL), so the conversation stays in
// the Social Inbox. Mirrors calls.test.js' harness + skip discipline.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const { adminPool } = require('../src/db');

const PREFIX = 'zzdmclean-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;

const ids = {
  tenant: null,
  junkLead: null,
  workedLead: null,
  linkedLead: null,
  junkIdentity: null,
};
let ready = false;

const MIGRATION_SQL = fs.readFileSync(
  path.join(__dirname, '..', 'db', 'migrate-social-dm-lead-cleanup.sql'),
  'utf8'
);

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  for (const table of [
    'social_threads', 'social_identities', 'tasks', 'customer_sources', 'customers',
  ]) {
    try { await adminPool.query(`DELETE FROM anvatrix.${table} WHERE ${inZz}`, like); } catch {}
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function insertLead(name) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage)
     VALUES ($1, $2, 'lead') RETURNING id`,
    [ids.tenant, name]
  )).rows[0].id;
}

async function insertSource(customerId, subtype, metadata) {
  await adminPool.query(
    `INSERT INTO anvatrix.customer_sources
       (tenant_id, customer_id, source, source_subtype, is_first_touch, is_last_touch, captured_at, metadata)
     VALUES ($1, $2, 'instagram_dm', $3, TRUE, TRUE, now(), $4::jsonb)`,
    [ids.tenant, customerId, subtype, JSON.stringify(metadata)]
  );
}

before(async () => {
  ready = (await adminPool.query(
    `SELECT to_regclass('anvatrix.customers') IS NOT NULL
        AND to_regclass('anvatrix.social_identities') IS NOT NULL
        AND to_regclass('anvatrix.sheet_sync_rows') IS NOT NULL AS ready`
  )).rows[0]?.ready === true;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email)
     VALUES ($1, 'ZZ DM Cleanup', $2) RETURNING id`,
    [SLUG, `${SLUG}@zztest.invalid`]
  )).rows[0].id;

  // 1. Pure auto-created DM residue (deletable) + its inbox identity/thread.
  ids.junkLead = await insertLead('Instagram igsid-junk-1');
  await insertSource(ids.junkLead, 'igsid-junk-1', { account_external_id: 'ig-1', channel_kind: 'dm' });
  ids.junkIdentity = (await adminPool.query(
    `INSERT INTO anvatrix.social_identities
       (tenant_id, platform, external_user_id, customer_id, last_seen_at, updated_at)
     VALUES ($1, 'instagram', 'igsid-junk-1', $2, now(), now()) RETURNING id`,
    [ids.tenant, ids.junkLead]
  )).rows[0].id;
  await adminPool.query(
    `INSERT INTO anvatrix.social_threads
       (tenant_id, platform, identity_id, customer_id, external_thread_key, channel_kind,
        last_message_at, updated_at)
     VALUES ($1, 'instagram', $2, $3, $4, 'dm', now(), now())`,
    [ids.tenant, ids.junkIdentity, ids.junkLead, `instagram:dm:igsid-junk-1:${RUN}`]
  );

  // 2. Auto-created DM lead someone actually worked (has a task) — must survive.
  ids.workedLead = await insertLead('Instagram igsid-worked-1');
  await insertSource(ids.workedLead, 'igsid-worked-1', { account_external_id: 'ig-1', channel_kind: 'dm' });
  await adminPool.query(
    `INSERT INTO anvatrix.tasks (tenant_id, customer_id, title, due_at)
     VALUES ($1, $2, 'Call back this prospect', now())`,
    [ids.tenant, ids.workedLead]
  );

  // 3. Manually linked social lead (linked_from marker) — must survive.
  ids.linkedLead = await insertLead('Asha Mehta');
  await insertSource(ids.linkedLead, 'igsid-linked-1', {
    linked_from: 'social_inbox', account_external_id: 'ig-1',
  });
});

after(async () => {
  if (ready) await sweep();
});

describe('social DM auto-lead cleanup migration', () => {
  it('deletes only untouched auto-created DM leads and unlinks their inbox rows', async (t) => {
    if (!ready) return t.skip('social/customer tables not migrated');
    await adminPool.query(MIGRATION_SQL);

    const survivors = (await adminPool.query(
      'SELECT id FROM anvatrix.customers WHERE tenant_id=$1 ORDER BY created_at',
      [ids.tenant]
    )).rows.map((r) => r.id);
    assert.equal(survivors.includes(ids.junkLead), false, 'pure DM residue must be deleted');
    assert.equal(survivors.includes(ids.workedLead), true, 'a worked lead must survive');
    assert.equal(survivors.includes(ids.linkedLead), true, 'a manually linked lead must survive');

    // The conversation itself stays in the Social Inbox, just unlinked.
    const identity = (await adminPool.query(
      'SELECT customer_id FROM anvatrix.social_identities WHERE tenant_id=$1 AND id=$2',
      [ids.tenant, ids.junkIdentity]
    )).rows[0];
    assert.ok(identity, 'social identity row must survive the customer delete');
    assert.equal(identity.customer_id, null);
    const thread = (await adminPool.query(
      'SELECT customer_id FROM anvatrix.social_threads WHERE tenant_id=$1 AND identity_id=$2',
      [ids.tenant, ids.junkIdentity]
    )).rows[0];
    assert.ok(thread, 'social thread row must survive the customer delete');
    assert.equal(thread.customer_id, null);
  });

  it('is idempotent — a second run deletes nothing further', async (t) => {
    if (!ready) return t.skip('social/customer tables not migrated');
    const beforeCount = (await adminPool.query(
      'SELECT count(*)::int AS n FROM anvatrix.customers WHERE tenant_id=$1',
      [ids.tenant]
    )).rows[0].n;
    await adminPool.query(MIGRATION_SQL);
    const afterCount = (await adminPool.query(
      'SELECT count(*)::int AS n FROM anvatrix.customers WHERE tenant_id=$1',
      [ids.tenant]
    )).rows[0].n;
    assert.equal(afterCount, beforeCount);
    assert.equal(afterCount, 2);
  });
});
