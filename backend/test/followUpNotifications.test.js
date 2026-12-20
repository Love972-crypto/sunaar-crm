// ============================================================================
// Follow-up notifications (20-Dec-2026) — integration tests.
// ============================================================================
// Three things the owner asked for, each locked here against the REAL Express app, the real
// sweepers and the database (RLS roles active):
//
//   1. A reminder for a lead's task reads as a follow-up and names the lead
//      ("Follow-up due soon: <lead>"), and a tap opens the lead for the lead's owner.
//      A task with no live lead keeps the pre-existing "Task due …" copy.
//   2. customers.next_follow_up_at follows the lead's open tasks (create / re-date / done /
//      cancelled / reopened), in the same transaction as the task write.
//   3. The morning list: once per company per local day, inside the 09:30–13:00 window, one
//      "Today's follow-ups" notification per person who has follow-ups due that day.
//
// Safe by construction: only rows under the `zzfu-` prefix are created, and every sweeper call
// is scoped with { tenantId } so it can never read, send for, or stamp a real company.
// The morning list takes an explicit `now`, so nothing here depends on the wall clock.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool, withTenant } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const reminders = require('../src/services/reminders');
const reminderSweeper = require('../src/jobs/reminderSweeper');
const digest = require('../src/jobs/followupDigestSweeper');
const { syncNextFollowUp } = require('../src/services/followUpSync');

const PREFIX = 'zzfu-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {};
const tokens = {};
let server;
let BASE;

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h, body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mintToken(id, tenantId, role) {
  return signAccessToken({
    id, tenant_id: tenantId, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1,
  });
}

const iso = (d) => (d == null ? null : new Date(d).toISOString());

// tenantContext COMMITs on the response 'finish' event — a read issued straight after a write
// can beat it. Poll until the lead's next_follow_up_at is the expected instant.
async function nextFollowUp(customerId, expected) {
  let got;
  for (let i = 0; i < 40; i += 1) {
    // eslint-disable-next-line no-await-in-loop
    const { rows } = await adminPool.query(
      `SELECT next_follow_up_at FROM anvatrix.customers WHERE id = $1`, [customerId]);
    got = iso(rows[0].next_follow_up_at);
    if (got === iso(expected)) return got;
    // eslint-disable-next-line no-await-in-loop
    await new Promise((r) => setTimeout(r, 25));
  }
  return got;
}

async function mkTask({ tenant, customer, user, title, dueAt, status = 'pending' }) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tasks (tenant_id, customer_id, assigned_to_user_id, title, due_at, status, created_by)
     VALUES ($1, $2, $3, $4, $5, $6, $3) RETURNING *`,
    [tenant, customer, user, title, dueAt, status])).rows[0];
}

// A task made the way the route makes it (tenant txn + reminders), then its `kind` reminder is
// back-dated so the sweeper sees it as due right now — no wall-clock waiting.
async function taskWithDueReminder({ customer, user, title, kind }) {
  const task = await withTenant({ tenantId: ids.tenantA, userId: user, role: 'user' }, async (c) => {
    const { rows } = await c.query(
      `INSERT INTO anvatrix.tasks (tenant_id, customer_id, assigned_to_user_id, title, due_at, status, created_by)
       VALUES ($1, $2, $3, $4, $5, 'pending', $3) RETURNING *`,
      [ids.tenantA, customer, user, title, new Date(Date.now() + 3 * 3600 * 1000)]);
    await reminders.schedule(c, rows[0]);
    return rows[0];
  });
  // Only the reminder under test stays live; the sibling is parked so one tick = one notification.
  await adminPool.query(
    `UPDATE anvatrix.task_reminders SET status = 'cancelled' WHERE task_id = $1 AND kind <> $2`, [task.id, kind]);
  await adminPool.query(
    `UPDATE anvatrix.task_reminders SET fire_at = now() - interval '1 minute' WHERE task_id = $1 AND kind = $2`,
    [task.id, kind]);
  return task;
}

async function notificationFor(taskId) {
  const { rows } = await adminPool.query(
    `SELECT user_id, event_type, title, body, deep_link, payload, priority
       FROM anvatrix.notifications
      WHERE tenant_id = $1 AND payload->>'task_id' = $2`,
    [ids.tenantA, taskId]);
  return rows;
}

async function digests(tenantId) {
  const { rows } = await adminPool.query(
    `SELECT user_id, title, body, deep_link, payload, priority
       FROM anvatrix.notifications
      WHERE tenant_id = $1 AND event_type = 'followup.reminder'
      ORDER BY id`,
    [tenantId]);
  return rows;
}

async function setSettings(tenantId, patch) {
  await adminPool.query(
    `UPDATE anvatrix.tenants SET settings = COALESCE(settings, '{}'::jsonb) || $2::jsonb WHERE id = $1`,
    [tenantId, JSON.stringify(patch)]);
}

async function clearStamp(tenantId) {
  await adminPool.query(
    `UPDATE anvatrix.tenants SET settings = settings - 'followup_digest_last_date' WHERE id = $1`, [tenantId]);
  await adminPool.query(
    `DELETE FROM anvatrix.notifications WHERE tenant_id = $1 AND event_type = 'followup.reminder'`, [tenantId]);
}

async function stamp(tenantId) {
  return (await adminPool.query(
    `SELECT settings->>'followup_digest_last_date' AS d FROM anvatrix.tenants WHERE id = $1`, [tenantId])).rows[0].d;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.task_reminders WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.notifications WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tasks WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  await sweep();

  const mkTenant = async (label) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry) VALUES ($1,$2,$3,$4) RETURNING id`,
    [`${PREFIX}${RUN}-${label}`, `ZZFU ${label}`, `${PREFIX}${RUN}-${label}@zzfu.invalid`, 'real_estate'],
  )).rows[0].id;
  ids.tenantA = await mkTenant('a');
  ids.tenantB = await mkTenant('b');

  let n = 0;
  const mkUser = async (tenant, role, label, active = true) => {
    n += 1;
    return (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_active)
       VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING id`,
      [tenant, role, `ZZFU ${label}`, `93${String(Date.now() % 1e6).padStart(6, '0')}${String(n).padStart(2, '0')}`,
       `${PREFIX}${RUN}-${label}@zzfu.invalid`, FAKE_HASH, active],
    )).rows[0].id;
  };
  ids.admin = await mkUser(ids.tenantA, 'super_admin', 'admin');
  ids.agent1 = await mkUser(ids.tenantA, 'user', 'agent1');
  ids.agent2 = await mkUser(ids.tenantA, 'user', 'agent2');
  ids.gone = await mkUser(ids.tenantA, 'user', 'gone', false);
  // Owns ONLY the morning-list fixtures, so the tasks the other suites create can't change its counts.
  ids.caller = await mkUser(ids.tenantA, 'user', 'caller');
  ids.agentB = await mkUser(ids.tenantB, 'user', 'agentb');

  const mkCustomer = async (tenant, name, agent) => (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, assigned_agent_id) VALUES ($1,$2,$3) RETURNING id`,
    [tenant, name, agent])).rows[0].id;
  ids.amit = await mkCustomer(ids.tenantA, 'Amit Gupta', ids.agent1);
  ids.removed = await mkCustomer(ids.tenantA, 'Removed Lead', ids.agent1);
  ids.syncLead = await mkCustomer(ids.tenantA, 'Sync Lead', ids.agent1);
  ids.digestLead = await mkCustomer(ids.tenantA, 'Digest Lead', ids.agent1);
  ids.leadB = await mkCustomer(ids.tenantB, 'B Lead', ids.agentB);

  tokens.agent1 = mintToken(ids.agent1, ids.tenantA, 'user');

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await new Promise((r) => setTimeout(r, 300)); // let the last response's COMMIT land
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// ── 1. the timed reminder reads as a follow-up ───────────────────────────────
describe('follow-up reminder copy', () => {
  it('names the lead and opens the lead for its owner (one hour before)', async () => {
    const task = await taskWithDueReminder({
      customer: ids.amit, user: ids.agent1, title: 'Call about the gold set', kind: 'early',
    });
    await reminderSweeper.tick({ tenantId: ids.tenantA });
    const rows = await notificationFor(task.id);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].user_id, ids.agent1);
    assert.equal(rows[0].event_type, 'task.due_1h'); // unchanged → existing mutes keep working
    assert.equal(rows[0].title, 'Follow-up due soon: Amit Gupta');
    assert.equal(rows[0].body, 'Call about the gold set');
    assert.equal(rows[0].deep_link, `anvatrix://leads/${ids.amit}`);
    assert.equal(rows[0].payload.customer_id, ids.amit);
    assert.equal(rows[0].priority, 'MED');
  });

  it('says "due now" at the follow-up time', async () => {
    const task = await taskWithDueReminder({
      customer: ids.amit, user: ids.agent1, title: 'Visit the showroom', kind: 'due',
    });
    await reminderSweeper.tick({ tenantId: ids.tenantA });
    const rows = await notificationFor(task.id);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].event_type, 'task.due_now');
    assert.equal(rows[0].title, 'Follow-up due now: Amit Gupta');
    assert.equal(rows[0].priority, 'HIGH');
  });

  it('someone who is not the lead owner still gets the name, but lands on Tasks', async () => {
    const task = await taskWithDueReminder({
      customer: ids.amit, user: ids.agent2, title: 'Help with the order', kind: 'due',
    });
    await reminderSweeper.tick({ tenantId: ids.tenantA });
    const rows = await notificationFor(task.id);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].user_id, ids.agent2);
    assert.equal(rows[0].title, 'Follow-up due now: Amit Gupta');
    assert.equal(rows[0].deep_link, `anvatrix://tasks/${task.id}`);
  });

  it('a task whose lead was deleted keeps the old "Task due" copy and the Tasks link', async () => {
    const task = await taskWithDueReminder({
      customer: ids.removed, user: ids.agent1, title: 'Old task', kind: 'due',
    });
    await adminPool.query(`UPDATE anvatrix.customers SET deleted_at = now() WHERE id = $1`, [ids.removed]);
    await reminderSweeper.tick({ tenantId: ids.tenantA });
    const rows = await notificationFor(task.id);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].title, 'Task due now');
    assert.equal(rows[0].body, 'Old task');
    assert.equal(rows[0].deep_link, `anvatrix://tasks/${task.id}`);
    assert.equal(rows[0].payload.customer_id, undefined);
  });

  it('copy(): no lead → exactly the pre-existing titles', () => {
    const { copy } = reminderSweeper._test;
    assert.deepEqual(copy('due', 'X', null),
      { eventType: 'task.due_now', title: 'Task due now', body: 'X', priority: 'HIGH' });
    assert.deepEqual(copy('early', '', '   '),
      { eventType: 'task.due_1h', title: 'Task due soon', body: 'Untitled task', priority: 'MED' });
  });
});

// ── 2. the lead's "Next follow-up" follows its tasks ─────────────────────────
describe('next_follow_up_at follows the lead\'s open tasks', () => {
  const day = (n) => new Date(Date.UTC(2031, 0, n, 6, 30, 0)); // far future → reminders never fire here
  let far;
  let near;

  it('starts empty', async () => {
    assert.equal(await nextFollowUp(ids.syncLead, null), null);
  });

  it('creating a follow-up sets it', async () => {
    const r = await api('POST', `/v1/customers/${ids.syncLead}/tasks`, {
      token: tokens.agent1, body: { title: 'Second call', type: 'call', due_at: day(20).toISOString() },
    });
    assert.equal(r.status, 201);
    far = r.json.task.id;
    assert.equal(await nextFollowUp(ids.syncLead, day(20)), iso(day(20)));
  });

  it('an earlier follow-up becomes the next one', async () => {
    const r = await api('POST', `/v1/customers/${ids.syncLead}/tasks`, {
      token: tokens.agent1, body: { title: 'First call', type: 'call', due_at: day(10).toISOString() },
    });
    assert.equal(r.status, 201);
    near = r.json.task.id;
    assert.equal(await nextFollowUp(ids.syncLead, day(10)), iso(day(10)));
  });

  it('a task with no date does not change it', async () => {
    const r = await api('POST', `/v1/customers/${ids.syncLead}/tasks`, {
      token: tokens.agent1, body: { title: 'Sometime' },
    });
    assert.equal(r.status, 201);
    assert.equal(await nextFollowUp(ids.syncLead, day(10)), iso(day(10)));
  });

  it('finishing the nearest one moves to the following one', async () => {
    const r = await api('PATCH', `/v1/tasks/${near}`, { token: tokens.agent1, body: { status: 'completed' } });
    assert.equal(r.status, 200);
    assert.equal(await nextFollowUp(ids.syncLead, day(20)), iso(day(20)));
  });

  it('re-dating a follow-up moves it', async () => {
    const r = await api('PATCH', `/v1/tasks/${far}`, { token: tokens.agent1, body: { due_at: day(25).toISOString() } });
    assert.equal(r.status, 200);
    assert.equal(await nextFollowUp(ids.syncLead, day(25)), iso(day(25)));
  });

  it('a title-only edit leaves it alone', async () => {
    const r = await api('PATCH', `/v1/tasks/${far}`, { token: tokens.agent1, body: { title: 'Second call (renamed)' } });
    assert.equal(r.status, 200);
    assert.equal(await nextFollowUp(ids.syncLead, day(25)), iso(day(25)));
  });

  it('cancelling the last dated one clears it; reopening brings it back', async () => {
    let r = await api('PATCH', `/v1/tasks/${far}`, { token: tokens.agent1, body: { status: 'cancelled' } });
    assert.equal(r.status, 200);
    assert.equal(await nextFollowUp(ids.syncLead, null), null);
    r = await api('PATCH', `/v1/tasks/${far}`, { token: tokens.agent1, body: { status: 'pending' } });
    assert.equal(r.status, 200);
    assert.equal(await nextFollowUp(ids.syncLead, day(25)), iso(day(25)));
  });

  it('never reaches another company\'s lead', async () => {
    await adminPool.query(
      `UPDATE anvatrix.customers SET next_follow_up_at = $2 WHERE id = $1`, [ids.leadB, day(5)]);
    // Tenant A's context + tenant B's lead id: the tenant filter (and RLS) match no row.
    await withTenant({ tenantId: ids.tenantA, userId: ids.agent1, role: 'user' },
      (c) => syncNextFollowUp(c, ids.tenantA, ids.leadB));
    assert.equal(await nextFollowUp(ids.leadB, day(5)), iso(day(5)));
  });
});

// ── 3. the morning list ──────────────────────────────────────────────────────
describe('morning follow-up list', () => {
  // India (the default timezone) is UTC+05:30 all year.
  const ist = (date, hhmm) => new Date(`${date}T${hhmm}:00+05:30`);
  const D = '2031-03-10';
  const NEXT = '2031-03-11';

  before(async () => {
    await setSettings(ids.tenantA, { keep_me: 'untouched' });
    const t = (title, dueAt, extra = {}) => mkTask({
      tenant: ids.tenantA, customer: ids.digestLead, user: ids.caller, title, dueAt, ...extra,
    });
    await t('today, early morning', ist(D, '00:05'));      // start of the local day counts
    await t('today, late evening', ist(D, '23:55'));       // end of the local day counts
    await t('overdue from last week', ist('2031-03-03', '11:00'));
    await t('tomorrow just after midnight', ist(NEXT, '00:10'));
    await t('today but already done', ist(D, '12:00'), { status: 'completed' });
    await t('today but cancelled', ist(D, '12:00'), { status: 'cancelled' });
    await t('no date at all', null);
    // agent2 (and agent1, from the suites above): nothing today, only older ones → no morning list.
    await mkTask({ tenant: ids.tenantA, customer: ids.digestLead, user: ids.agent2,
      title: 'only overdue', dueAt: ist('2031-03-01', '10:00') });
    // A deactivated person never gets one.
    await mkTask({ tenant: ids.tenantA, customer: ids.digestLead, user: ids.gone,
      title: 'belongs to someone who left', dueAt: ist(D, '11:00') });
    // The other company has its own follow-up the same day.
    await mkTask({ tenant: ids.tenantB, customer: ids.leadB, user: ids.agentB,
      title: 'company B today', dueAt: ist(D, '15:00') });
  });

  it('does nothing before 09:30 local time', async () => {
    const n = await digest.tick({ tenantId: ids.tenantA, now: ist(D, '09:29') });
    assert.equal(n, 0);
    assert.equal(await stamp(ids.tenantA), null);
    assert.equal((await digests(ids.tenantA)).length, 0);
  });

  it('at 09:30 sends one list to each person with follow-ups today — and only to them', async () => {
    const n = await digest.tick({ tenantId: ids.tenantA, now: ist(D, '09:30') });
    assert.equal(n, 1);
    const rows = await digests(ids.tenantA);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].user_id, ids.caller);
    assert.equal(rows[0].title, "Today's follow-ups");
    assert.equal(rows[0].body, 'You have 2 follow-ups today. 1 more is overdue.');
    assert.equal(rows[0].deep_link, 'anvatrix://tasks');
    assert.equal(rows[0].priority, 'MED');
    assert.deepEqual(rows[0].payload, { digest_date: D, today: 2, overdue: 1 });
    assert.equal(await stamp(ids.tenantA), D);
  });

  it('keeps the company\'s other settings and never touches another company', async () => {
    const { rows } = await adminPool.query(
      `SELECT settings->>'keep_me' AS k FROM anvatrix.tenants WHERE id = $1`, [ids.tenantA]);
    assert.equal(rows[0].k, 'untouched');
    assert.equal(await stamp(ids.tenantB), null);
    assert.equal((await digests(ids.tenantB)).length, 0);
  });

  it('never sends the same day twice', async () => {
    assert.equal(await digest.tick({ tenantId: ids.tenantA, now: ist(D, '09:35') }), 0);
    assert.equal(await digest.tick({ tenantId: ids.tenantA, now: ist(D, '12:59') }), 0);
    assert.equal((await digests(ids.tenantA)).length, 1);
  });

  it('two ticks racing for the same morning send one list, not two', async () => {
    await clearStamp(ids.tenantA);
    // tick() has an in-process guard, so race the per-company step itself on two connections.
    const fresh = () => {
      const p = require.resolve('../src/jobs/followupDigestSweeper');
      const cached = require.cache[p];
      delete require.cache[p];
      const mod = require(p); // a second copy = a second server instance
      require.cache[p] = cached;
      return mod;
    };
    const other = fresh();
    const [a, b] = await Promise.all([
      digest.tick({ tenantId: ids.tenantA, now: ist(D, '10:00') }),
      other.tick({ tenantId: ids.tenantA, now: ist(D, '10:00') }),
    ]);
    assert.equal(a + b, 1);
    assert.equal((await digests(ids.tenantA)).length, 1);
  });

  it('the next morning sends again, with yesterday\'s unfinished ones counted as overdue', async () => {
    const n = await digest.tick({ tenantId: ids.tenantA, now: ist(NEXT, '09:45') });
    assert.equal(n, 1);
    const rows = await digests(ids.tenantA);
    assert.equal(rows.length, 2);
    assert.equal(rows[1].body, 'You have 1 follow-up today. 3 more are overdue.');
    assert.equal(await stamp(ids.tenantA), NEXT);
  });

  it('does not send a late "morning" list from 13:00 onwards', async () => {
    await clearStamp(ids.tenantA);
    assert.equal(await digest.tick({ tenantId: ids.tenantA, now: ist(D, '13:00') }), 0);
    assert.equal(await stamp(ids.tenantA), null);
    // …but a server that was down at 09:30 still sends it late in the morning.
    assert.equal(await digest.tick({ tenantId: ids.tenantA, now: ist(D, '12:59') }), 1);
  });

  it('uses the company\'s own timezone', async () => {
    await setSettings(ids.tenantB, { timezone: 'America/New_York' });
    // 09:45 in India is the previous evening in New York → not yet.
    assert.equal(await digest.tick({ tenantId: ids.tenantB, now: ist(D, '09:45') }), 0);
    assert.equal(await stamp(ids.tenantB), null);
    // 09:45 in New York on the same calendar day (EDT, UTC-4, from 9 March 2031).
    const n = await digest.tick({ tenantId: ids.tenantB, now: new Date(`${D}T09:45:00-04:00`) });
    assert.equal(n, 1);
    const rows = await digests(ids.tenantB);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].user_id, ids.agentB);
    assert.equal(rows[0].body, 'You have 1 follow-up today.');
    assert.equal(await stamp(ids.tenantB), D);
  });

  it('a mistyped timezone falls back to India time instead of failing', async () => {
    await clearStamp(ids.tenantA);
    await setSettings(ids.tenantA, { timezone: 'Mars/Phobos' });
    assert.equal(await digest.tick({ tenantId: ids.tenantA, now: ist(D, '09:40') }), 1);
    assert.equal(await stamp(ids.tenantA), D);
    await setSettings(ids.tenantA, { timezone: 'Asia/Kolkata' });
  });

  it('skips a suspended company', async () => {
    await clearStamp(ids.tenantA);
    await adminPool.query(`UPDATE anvatrix.tenants SET status = 'suspended' WHERE id = $1`, [ids.tenantA]);
    assert.equal(await digest.tick({ tenantId: ids.tenantA, now: ist(D, '09:40') }), 0);
    assert.equal(await stamp(ids.tenantA), null);
    await adminPool.query(`UPDATE anvatrix.tenants SET status = 'trial' WHERE id = $1`, [ids.tenantA]);
  });

  it('wording: one follow-up, none overdue', () => {
    const { digestBody, localClock } = digest._test;
    assert.equal(digestBody(1, 0), 'You have 1 follow-up today.');
    assert.equal(digestBody(3, 2), 'You have 3 follow-ups today. 2 more are overdue.');
    assert.deepEqual(localClock(new Date('2031-03-10T04:00:00Z'), 'Asia/Kolkata'), { date: D, minutes: 570 });
    assert.equal(localClock(new Date(), 'Mars/Phobos'), null);
  });
});
