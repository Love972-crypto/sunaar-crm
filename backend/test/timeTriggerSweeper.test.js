// ============================================================================
// Day 122 — Time-trigger cron scanner (§7.11). Per-minute birthday/anniversary scan that
// EMITS anvatrix.domain_events (which the Day-121 dispatcher drains). Tests call tick({tenantId})
// directly (the sweeper is DISABLED by default until Day 123), scoped to this run's fixtures.
//
// Runs against the LIVE Neon DB; ONLY creates rows under the `zz122ts-` prefix (collision-free
// vs the ~55 existing zzNNtest- prefixes), FK-safe teardown. SELF-SKIPS if anvatrix.domain_events
// is not migrated yet.
//
// Non-vacuous coverage (per the Day-122 review): asserts the emitted row's event_type / source=
// 'automation' / generation=0 / dedupe_key FORMAT and payload — NOT merely that the no-op dispatcher
// marked it processed. Plus: branch-local timezone (Kolkata vs New_York), NULL-branch (default tz),
// do_not_contact suppression (DPDP), won-customer INCLUSION (D127 birthday template), not-today
// exclusion, anniversary, and once-per-day idempotency (run tick twice → no duplicate).
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { pool, adminPool } = require('../src/db');
const sweeper = require('../src/jobs/timeTriggerSweeper');
const eventBus = require('../src/services/eventBus');

const PREFIX = 'zz122ts-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const SKIP = 'anvatrix.domain_events not migrated yet — run: node db/run-sql.js migrate-domain-events.sql && npm run migrate:rls';

let tableReady = false;
const ids = {
  tenant: null, branchKol: null, branchNy: null,
  todayKol: null, todayNy: null, dnc: null, won: null, notToday: null, anniv: null,
};
let kol = null; // { m, d, ymd } today in Asia/Kolkata
let ny = null; // { m, d, ymd } today in America/New_York

async function tzToday(tz) {
  return (await adminPool.query(
    `SELECT EXTRACT(MONTH FROM (now() AT TIME ZONE $1)::date)::int AS m,
            EXTRACT(DAY   FROM (now() AT TIME ZONE $1)::date)::int AS d,
            (now() AT TIME ZONE $1)::date::text AS ymd`, [tz]
  )).rows[0];
}

// Create a customer with explicit dob/doa month-day (year 2000 = leap-safe so Feb-29 constructs).
async function mkCustomer(label, { dobM = null, dobD = null, doaM = null, doaD = null,
  branchId = null, doNotContact = false, lifecycle = 'lead' } = {}) {
  const { rows } = await adminPool.query(
    `INSERT INTO anvatrix.customers
       (tenant_id, name, branch_id, do_not_contact, lifecycle_stage,
        dob, doa)
     VALUES ($1, $2, $3, $4, $5,
        CASE WHEN $6::int IS NULL THEN NULL ELSE make_date(2000, $6::int, $7::int) END,
        CASE WHEN $8::int IS NULL THEN NULL ELSE make_date(2000, $8::int, $9::int) END)
     RETURNING id`,
    [ids.tenant, `${PREFIX}${label}`, branchId, doNotContact, lifecycle, dobM, dobD, doaM, doaD]
  );
  return rows[0].id;
}

async function eventsFor(customerId, eventType) {
  return (await adminPool.query(
    `SELECT event_type, source, generation, dedupe_key, payload, entity_type, entity_id
       FROM anvatrix.domain_events
      WHERE tenant_id = $1 AND entity_id = $2 AND event_type = $3
      ORDER BY occurred_at`,
    [ids.tenant, customerId, eventType]
  )).rows;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.domain_events') AS t`)).rows[0].t;
  if (!tableReady) return;
  await sweep();

  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ122 TimeTriggers', `${SLUG}@zz122ts.invalid`]
  )).rows[0].id;

  const mkBranch = async (label, tz) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.branches (tenant_id, name, code, timezone) VALUES ($1, $2, $3, $4) RETURNING id`,
      [ids.tenant, `${PREFIX}${label}`, `${label.toUpperCase()}-${RUN}`.slice(0, 24), tz]
    )).rows[0].id;
  ids.branchKol = await mkBranch('kol', 'Asia/Kolkata');
  ids.branchNy = await mkBranch('ny', 'America/New_York');

  kol = await tzToday('Asia/Kolkata');
  ny = await tzToday('America/New_York');
  const plus40 = (await adminPool.query(
    `SELECT EXTRACT(MONTH FROM ((now() AT TIME ZONE 'Asia/Kolkata')::date + 40))::int AS m,
            EXTRACT(DAY   FROM ((now() AT TIME ZONE 'Asia/Kolkata')::date + 40))::int AS d`
  )).rows[0];

  // Birthday today in each branch's tz; null-branch (default tz = Kolkata); DPDP; won; not-today; anniversary.
  ids.todayKol = await mkCustomer('today-kol', { dobM: kol.m, dobD: kol.d, branchId: ids.branchKol });
  ids.todayNy = await mkCustomer('today-ny', { dobM: ny.m, dobD: ny.d, branchId: ids.branchNy });
  ids.nullBranch = await mkCustomer('null-branch', { dobM: kol.m, dobD: kol.d, branchId: null });
  ids.dnc = await mkCustomer('dnc', { dobM: kol.m, dobD: kol.d, branchId: ids.branchKol, doNotContact: true });
  ids.won = await mkCustomer('won', { dobM: kol.m, dobD: kol.d, branchId: ids.branchKol, lifecycle: 'won' });
  ids.notToday = await mkCustomer('not-today', { dobM: plus40.m, dobD: plus40.d, branchId: ids.branchKol });
  ids.anniv = await mkCustomer('anniv', { doaM: kol.m, doaD: kol.d, branchId: ids.branchKol });

  // Emit once for the whole fixture set (scoped to this tenant).
  await sweeper.tick({ tenantId: ids.tenant });
});

after(async () => {
  try {
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('timeTriggerSweeper — event shape + correctness', () => {
  it('event-type strings are registered in eventBus.DOMAIN_EVENT_TYPES', (t) => {
    assert.equal(eventBus.isKnownEventType('customer.birthday'), true);
    assert.equal(eventBus.isKnownEventType('customer.anniversary'), true);
  });

  it('emits a well-formed customer.birthday (source=automation, gen=0, dated dedupe_key)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const rows = await eventsFor(ids.todayKol, 'customer.birthday');
    assert.equal(rows.length, 1, 'exactly one birthday event for the Kolkata customer');
    const r = rows[0];
    assert.equal(r.entity_type, 'customer');
    assert.equal(r.source, 'automation', 'clock trigger is system-originated');
    assert.equal(r.generation, 0, 'a root trigger is generation 0');
    assert.equal(r.payload.kind, 'birthday');
    assert.match(r.dedupe_key, /^customer\.birthday:[0-9a-f-]{36}:\d{4}-\d{2}-\d{2}$/, 'dedupe_key embeds id + a date');
    assert.equal(r.dedupe_key.endsWith(kol.ymd), true, 'birthday date is the BRANCH-LOCAL (Kolkata) date');
  });

  it('respects branch-local timezone (New_York branch uses NY date)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const rows = await eventsFor(ids.todayNy, 'customer.birthday');
    assert.equal(rows.length, 1, 'NY-branch customer fired in the NY tz group');
    assert.equal(rows[0].dedupe_key.endsWith(ny.ymd), true, 'dedupe_key date is the NY branch-local date');
  });

  it('fires for a NULL-branch customer via the default timezone (exactly once)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const rows = await eventsFor(ids.nullBranch, 'customer.birthday');
    assert.equal(rows.length, 1, 'branch-less customer is not silently dropped');
  });

  it('does NOT fire for a do_not_contact customer (DPDP suppression at scan)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const rows = await eventsFor(ids.dnc, 'customer.birthday');
    assert.equal(rows.length, 0, 'opted-out customers never enter the ledger as a greeting trigger');
  });

  it('DOES fire for a won customer (D127 birthday template targets won relationships)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const rows = await eventsFor(ids.won, 'customer.birthday');
    assert.equal(rows.length, 1, 'won customers still get birthday greetings');
  });

  it('does NOT fire for a customer whose birthday is not today', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const rows = await eventsFor(ids.notToday, 'customer.birthday');
    assert.equal(rows.length, 0);
  });

  it('emits customer.anniversary for a doa-today customer', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const rows = await eventsFor(ids.anniv, 'customer.anniversary');
    assert.equal(rows.length, 1);
    assert.equal(rows[0].payload.kind, 'anniversary');
  });

  it('is idempotent — a second tick the same day adds no duplicate (ON CONFLICT dedupe_key)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    await sweeper.tick({ tenantId: ids.tenant });
    const rows = await eventsFor(ids.todayKol, 'customer.birthday');
    assert.equal(rows.length, 1, 'per-minute re-scan must not re-emit the same day');
  });
});
