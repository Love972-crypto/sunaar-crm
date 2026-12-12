// ============================================================================
// Day 147 — Right-to-erasure sweeper (Sprint 30 · DPDP §12). Coverage for
// jobs/erasureSweeper.js: an APPROVED erasure DSR (status='in_progress') hard-deletes the
// customer + CASCADE children, deletes message PII, writes a 'customer.erased' audit event,
// and closes the DSR — while a NON-approved (pending) erasure DSR is left untouched, and a
// call_log is RETAINED with its customer link SET NULL (legal retention).
// Live Neon DB, ONLY `zz147ers-` rows. SELF-SKIPS if dpdp_requests isn't migrated.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

require('../src/server'); // load app (no listen) so all modules/migrations resolve
const { pool, adminPool } = require('../src/db');
const erasure = require('../src/jobs/erasureSweeper');

const PREFIX = 'zz147ers-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const SKIP = 'anvatrix.dpdp_requests not migrated';

let ready = false;
const ids = { tenant: null, admin: null, custErase: null, custKeep: null, task: null, dsrApproved: null, dsrPending: null };

async function exists(table, id) {
  const { rows } = await adminPool.query(`SELECT 1 FROM anvatrix.${table} WHERE id = $1`, [id]);
  return rows.length > 0;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['dpdp_requests', 'domain_events', 'customer_communications', 'call_logs', 'tasks', 'customer_sources', 'customers', 'users']) {
    // eslint-disable-next-line no-await-in-loop
    await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inZz}`, like).catch(() => {});
  }
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  ready = !!(await adminPool.query(`SELECT to_regclass('anvatrix.dpdp_requests') AS t`)).rows[0].t;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ147 Erasure', `${SLUG}@zz147ers.invalid`]
  )).rows[0].id;
  ids.admin = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,'admin','Admin','9747000001',$2,'x') RETURNING id`,
    [ids.tenant, `${PREFIX}${RUN}-admin@zz147ers.invalid`]
  )).rows[0].id;

  const mkCust = async (name, phone) => (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, phone_e164) VALUES ($1,$2,'lead',$3) RETURNING id`,
    [ids.tenant, `${PREFIX}${name}`, phone]
  )).rows[0].id;
  ids.custErase = await mkCust('erase-me', '+919812000111');
  ids.custKeep = await mkCust('keep-me', '+919812000222');

  // A child task (CASCADE) + a message (soft ref, explicit delete) + a call_log (SET NULL) on custErase.
  ids.task = (await adminPool.query(
    `INSERT INTO anvatrix.tasks (tenant_id, customer_id, title) VALUES ($1,$2,'follow up') RETURNING id`,
    [ids.tenant, ids.custErase]
  )).rows[0].id;
  await adminPool.query(
    `INSERT INTO anvatrix.customer_communications (tenant_id, customer_id, channel, direction, status, content, metadata)
     VALUES ($1,$2,'whatsapp','outbound','sent','hello',$3::jsonb)`,
    [ids.tenant, ids.custErase, '{}']
  );
  ids.callLog = (await adminPool.query(
    `INSERT INTO anvatrix.call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id, call_type, occurred_at)
     VALUES ($1,$2,$3,'dev-147',$4,'outgoing',now()) RETURNING id`,
    [ids.tenant, ids.admin, ids.custErase, `dc-${RUN}`]
  )).rows[0].id;

  // Approved erasure DSR (in_progress) for custErase; pending (NOT approved) erasure DSR for custKeep.
  ids.dsrApproved = (await adminPool.query(
    `INSERT INTO anvatrix.dpdp_requests (tenant_id, customer_id, request_type, status, subject_name, requested_by)
     VALUES ($1,$2,'erasure','in_progress','Erase Me',$3) RETURNING id`,
    [ids.tenant, ids.custErase, ids.admin]
  )).rows[0].id;
  ids.dsrPending = (await adminPool.query(
    `INSERT INTO anvatrix.dpdp_requests (tenant_id, customer_id, request_type, status, subject_name, requested_by)
     VALUES ($1,$2,'erasure','pending','Keep Me',$3) RETURNING id`,
    [ids.tenant, ids.custKeep, ids.admin]
  )).rows[0].id;
});

after(async () => {
  try { if (ready) await sweep(); } finally { await Promise.allSettled([pool.end(), adminPool.end()]); }
});

describe('erasure-sweeper', () => {
  it('hard-deletes the approved-erasure customer + cascades + audits + closes the DSR', async (t) => {
    if (!ready) return t.skip(SKIP);

    const erasedId = await erasure.eraseOne();
    assert.equal(erasedId, ids.custErase, 'the approved erasure was processed');

    // Customer + CASCADE child (task) + message PII are gone.
    assert.equal(await exists('customers', ids.custErase), false, 'customer hard-deleted');
    assert.equal(await exists('tasks', ids.task), false, 'task cascade-deleted');
    const comms = await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.customer_communications WHERE customer_id = $1`, [ids.custErase]);
    assert.equal(comms.rows[0].n, 0, 'message content deleted');

    // call_log is RETAINED but de-linked (SET NULL) — legal-retention behaviour.
    const call = await adminPool.query(`SELECT customer_id FROM anvatrix.call_logs WHERE id = $1`, [ids.callLog]);
    assert.equal(call.rows.length, 1, 'call log retained');
    assert.equal(call.rows[0].customer_id, null, 'call log customer link severed (SET NULL)');

    // The DSR closed (its customer_id was SET NULL by the delete, but it survives as the audit record).
    const dsr = (await adminPool.query(
      `SELECT status, resolved_at, resolution_note FROM anvatrix.dpdp_requests WHERE id = $1`, [ids.dsrApproved])).rows[0];
    assert.equal(dsr.status, 'completed');
    assert.ok(dsr.resolved_at, 'resolved_at stamped');
    assert.match(dsr.resolution_note, /erasure/i);

    // A 'customer.erased' audit event was written to the domain-event ledger (the tenant audit log).
    const ev = await adminPool.query(
      `SELECT actor_user_id, payload, source FROM anvatrix.domain_events
        WHERE tenant_id = $1 AND event_type = 'customer.erased' AND entity_id = $2`,
      [ids.tenant, ids.custErase]);
    assert.equal(ev.rows.length, 1, 'exactly one erasure audit event');
    assert.equal(ev.rows[0].payload.reason, 'right_to_erasure');
    assert.equal(ev.rows[0].payload.dsr_id, ids.dsrApproved);
  });

  it('leaves a NON-approved (pending) erasure DSR untouched', async (t) => {
    if (!ready) return t.skip(SKIP);
    // After the first erase, a second eraseOne() finds nothing else approved → returns null.
    const next = await erasure.eraseOne();
    assert.equal(next, null, 'no more approved erasures to process');
    // custKeep (only a PENDING DSR) is still present.
    assert.equal(await exists('customers', ids.custKeep), true, 'pending-DSR customer is NOT erased');
    const keep = (await adminPool.query(
      `SELECT status FROM anvatrix.dpdp_requests WHERE id = $1`, [ids.dsrPending])).rows[0];
    assert.equal(keep.status, 'pending', 'pending DSR stays pending');
  });
});
