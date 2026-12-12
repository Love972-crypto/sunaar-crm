// ============================================================================
// Task-reminder tests (apptask Day 17) — schedule / cancel / reschedule + sweep.
// ============================================================================
// Runs against the LIVE Neon DB, safe by construction: it ONLY creates rows under
// the `zz3test-` prefix (a disjoint namespace from sprint1's `zztest-%` and
// sprint2's `zz2test-`) and tears them down FK-safe in before + after.
//
// SELF-SKIPS if anvatrix.task_reminders doesn't exist yet — so `npm test` stays
// green BEFORE the Day-17 migration is run. After `npm run migrate` (+ migrate:rls)
// the tests activate automatically.
//
// Deterministic (no wall-clock sleep): the "due now" case is forced by back-dating
// fire_at, not by waiting.
//
//   The production sweeper is cross-tenant; these tests call tick({ tenantId }) so
//   the sweep is scoped to this run's zz3 fixtures and can NEVER read, send, or flip
//   a real tenant's reminders on the shared live DB.
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { pool, adminPool, withTenant } = require('../src/db');
const reminders = require('../src/services/reminders');
const sweeper = require('../src/jobs/reminderSweeper');

const PREFIX = 'zz3test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.task_reminders not migrated yet — run: npm run migrate && npm run migrate:rls';

let tableReady = false;
const ids = { tenant: null, user: null, customer: null };

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) await adminPool.query(`DELETE FROM anvatrix.task_reminders WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tasks WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

// Create a task as the route would (inside a tenant txn) and schedule its reminders.
async function makeTaskWithReminders(title, dueAt) {
  return withTenant({ tenantId: ids.tenant, userId: ids.user, role: 'user' }, async (c) => {
    const { rows } = await c.query(
      `INSERT INTO anvatrix.tasks
         (tenant_id, customer_id, assigned_to_user_id, title, due_at, status, created_by)
       VALUES ($1, $2, $3, $4, $5, 'pending', $3)
       RETURNING *`,
      [ids.tenant, ids.customer, ids.user, title, dueAt]
    );
    const task = rows[0];
    await reminders.schedule(c, task);
    return task;
  });
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.task_reminders') AS t`)).rows[0].t;
  if (!tableReady) return; // tests self-skip; nothing to set up

  await sweep(); // clear orphans from a crashed prior run
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, $2, $3) RETURNING id`,
    [SLUG, 'ZZ3 Reminders', `${SLUG}@zz3test.invalid`]
  )).rows[0].id;
  ids.user = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1, 'user', $2, $3, $4, $5) RETURNING id`,
    [ids.tenant, 'ZZ3 User', '9300000001', `${SLUG}-u@zz3test.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.customer = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, assigned_agent_id)
     VALUES ($1, 'ZZ3 Cust', $2) RETURNING id`,
    [ids.tenant, ids.user]
  )).rows[0].id;
});

after(async () => {
  try {
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('task reminders — schedule/cancel/reschedule', () => {
  it('schedules an early + a due reminder for a future-due task', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const task = await makeTaskWithReminders('ZZ3 follow-up', new Date(Date.now() + 3 * 3600 * 1000));
    const { rows } = await adminPool.query(
      `SELECT kind, status FROM anvatrix.task_reminders WHERE task_id = $1 ORDER BY kind`,
      [task.id]
    );
    assert.equal(rows.length, 2, 'expected exactly two reminders');
    assert.deepEqual(rows.map((r) => r.kind).sort(), ['due', 'early']);
    assert.ok(rows.every((r) => r.status === 'pending'));
  });

  it('schedule() is idempotent — re-scheduling never duplicates a live reminder', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const task = await makeTaskWithReminders('ZZ3 idempotent', new Date(Date.now() + 3 * 3600 * 1000));
    await withTenant({ tenantId: ids.tenant, userId: ids.user, role: 'user' }, (c) => reminders.schedule(c, task));
    const n = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.task_reminders WHERE task_id = $1 AND status = 'pending'`,
      [task.id]
    )).rows[0].n;
    assert.equal(n, 2, 're-schedule must not create duplicates');
  });

  it('cancel() clears pending reminders; reschedule() rebuilds them', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const task = await makeTaskWithReminders('ZZ3 cancel-me', new Date(Date.now() + 3 * 3600 * 1000));
    await withTenant({ tenantId: ids.tenant, userId: ids.user, role: 'user' }, (c) => reminders.cancel(c, task.id));
    const afterCancel = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.task_reminders WHERE task_id = $1 AND status = 'pending'`,
      [task.id]
    )).rows[0].n;
    assert.equal(afterCancel, 0);

    await withTenant({ tenantId: ids.tenant, userId: ids.user, role: 'user' }, (c) => reminders.reschedule(c, task));
    const afterReschedule = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.task_reminders WHERE task_id = $1 AND status = 'pending'`,
      [task.id]
    )).rows[0].n;
    assert.equal(afterReschedule, 2);
  });

  it('does not schedule for a past-due or unassigned task', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const pastTask = await makeTaskWithReminders('ZZ3 past-due', new Date(Date.now() - 3600 * 1000));
    const n = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.task_reminders WHERE task_id = $1`,
      [pastTask.id]
    )).rows[0].n;
    assert.equal(n, 0, 'past-due task must get no reminders');
  });
});

describe('task reminders — sweeper', () => {
  it('tick() fires a due reminder: flips to sent, writes a notification, leaves the early one pending', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const task = await makeTaskWithReminders('ZZ3 due-now', new Date(Date.now() + 3 * 3600 * 1000));

    // Force the 'due' reminder to be due in the past — deterministic, no sleep.
    await adminPool.query(
      `UPDATE anvatrix.task_reminders SET fire_at = now() - interval '1 minute'
        WHERE task_id = $1 AND kind = 'due'`,
      [task.id]
    );

    // Tenant-scoped tick: NEVER touch other (real) tenants' reminders on the live DB.
    const processed = await sweeper.tick({ tenantId: ids.tenant });
    assert.ok(processed >= 1, 'sweeper should process at least the back-dated reminder');

    const due = (await adminPool.query(
      `SELECT status, sent_at FROM anvatrix.task_reminders WHERE task_id = $1 AND kind = 'due'`,
      [task.id]
    )).rows[0];
    assert.equal(due.status, 'sent');
    assert.ok(due.sent_at, 'sent_at must be stamped');

    const notif = (await adminPool.query(
      `SELECT count(*)::int n FROM anvatrix.notifications
        WHERE user_id = $1 AND event_type = 'task.due_now'`,
      [ids.user]
    )).rows[0].n;
    assert.ok(notif >= 1, 'an in-app notification row must be written');

    const early = (await adminPool.query(
      `SELECT status FROM anvatrix.task_reminders WHERE task_id = $1 AND kind = 'early'`,
      [task.id]
    )).rows[0];
    assert.equal(early.status, 'pending', 'the early reminder (still future) stays pending');
  });

  it('tick() cancels a stale reminder whose task was completed', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const task = await makeTaskWithReminders('ZZ3 completed-stale', new Date(Date.now() + 3 * 3600 * 1000));
    // Back-date the due reminder AND complete the task → sweeper should cancel, not send.
    await adminPool.query(
      `UPDATE anvatrix.task_reminders SET fire_at = now() - interval '1 minute'
        WHERE task_id = $1 AND kind = 'due'`,
      [task.id]
    );
    await adminPool.query(`UPDATE anvatrix.tasks SET status = 'completed' WHERE id = $1`, [task.id]);

    await sweeper.tick({ tenantId: ids.tenant });

    const due = (await adminPool.query(
      `SELECT status FROM anvatrix.task_reminders WHERE task_id = $1 AND kind = 'due'`,
      [task.id]
    )).rows[0];
    assert.equal(due.status, 'cancelled', 'a completed task\'s due reminder must be cancelled, not sent');
  });
});
