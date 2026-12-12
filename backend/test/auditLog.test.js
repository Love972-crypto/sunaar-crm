// ============================================================================
// Day 139 — Tenant audit log (Sprint 28). Coverage for routes/auditLog.js over the DURABLE audit
// trail anvatrix.tenant_audit_log (D-344 — the route no longer reads the purgeable domain_events
// queue): admin gating, filters (user / action / entity / date range), keyset pagination, the CSV
// export (BOM + header), survival of a domain_events purge, and the LEFT JOIN that keeps rows whose
// actor user is gone. Live Neon DB, ONLY `zz139al-` rows. SELF-SKIPS if not migrated.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz139al-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
// A marker that belongs to NOBODY the caller can see. Any appearance of it in a response is a leak.
const OTHER_ACTION = 'zz139al.other.tenant.only';
const REDACT_ACTION = 'zz139al.redaction.probe';
// The route reads tenant_audit_log; the fixture seeds domain_events and relies on the capture
// trigger to project. Both tables must exist, so probe both — probing only the queue would let the
// suite RUN (and fail with misleading "expected 3, got 0") on a DB stopped before D-344.
const SKIP = 'anvatrix.domain_events / anvatrix.tenant_audit_log not migrated';

let server; let BASE; let tableReady = false;
const ids = { tenant: null, admin: null, agent: null, cust: null, other: null, otherCust: null };
const tokens = {};

async function api(method, path, { token } = {}) {
  const h = {};
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json, text, headers: res.headers };
}

function mint(u) {
  return signAccessToken({ id: u.id, tenant_id: ids.tenant, branch_id: null, role: u.role, name: u.name, email: u.email, token_version: 1 });
}

// Seeds the QUEUE on purpose: the row reaches the audit screen only via the AFTER INSERT trigger
// trg_domain_events_audit_capture (db/migrate-tenant-audit-log.sql:106-109), so every test below is
// also end-to-end proof that producer → trigger → tenant_audit_log → screen is wired. If that
// trigger is ever dropped, these tests fail with "expected 3, got 0" — start there.
async function seedEvent({ eventType, entityType = 'customer', entityId, actor, agoMins = 0, tenantId, payload }) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.domain_events (tenant_id, event_type, entity_type, entity_id, actor_user_id, payload, occurred_at)
     VALUES ($1, $2, $3, $4, $5, $6::jsonb, now() - make_interval(mins => $7)) RETURNING id`,
    [tenantId || ids.tenant, eventType, entityType, entityId, actor,
     JSON.stringify(payload || { note: eventType }), agoMins]
  )).rows[0].id;
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE ${inZz}`, like);
  // Explicit: projected rows have NO FK to domain_events, so the delete above does not touch them.
  // The tenants delete below would cascade them away, but the suite's own table must be swept by name.
  await adminPool.query(`DELETE FROM anvatrix.tenant_audit_log WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const probe = (await adminPool.query(
    `SELECT to_regclass('anvatrix.domain_events') AS q, to_regclass('anvatrix.tenant_audit_log') AS a`
  )).rows[0];
  tableReady = !!probe.q && !!probe.a;
  if (!tableReady) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ139 Audit', `${SLUG}@zz139al.invalid`]
  )).rows[0].id;
  const mkUser = async (role, label, mobile, displayName) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [ids.tenant, role, displayName || label, mobile, `${PREFIX}${RUN}-${label}@zz139al.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = await mkUser('admin', 'admin', '9740000001', 'Admin Person');
  ids.agent = await mkUser('user', 'agent', '9740000002', 'Agent Person');
  ids.cust = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage) VALUES ($1,$2,'lead') RETURNING id`,
    [ids.tenant, `${PREFIX}cust`]
  )).rows[0].id;
  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'Admin Person', email: 'a@x' });
  tokens.agent = mint({ id: ids.agent, role: 'user', name: 'agent', email: 'g@x' });

  // A SECOND tenant, seeded with its own trail. The route carries NO tenant_id predicate — isolation
  // here is delegated entirely to the tenant_iso_ RLS policy — and since D-344 it reads a table that
  // keeps every tenant's history indefinitely. Before this, all ten cases asserted positive counts
  // against a single tenant, so a total isolation failure would have gone unnoticed by the suite.
  // Same PREFIX, so sweep() (slug LIKE) cleans it with the rest.
  ids.other = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [`${SLUG}-other`, 'ZZ139 Audit Other', `${SLUG}-other@zz139al.invalid`]
  )).rows[0].id;
  ids.otherCust = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage) VALUES ($1,$2,'lead') RETURNING id`,
    [ids.other, `${PREFIX}other-cust`]
  )).rows[0].id;

  // Seed a small audit trail: 2 by admin (customer.created, customer.assigned), 1 by agent (task.completed).
  await seedEvent({ eventType: 'customer.created', entityId: ids.cust, actor: ids.admin, agoMins: 30 });
  await seedEvent({ eventType: 'customer.assigned', entityId: ids.cust, actor: ids.admin, agoMins: 20 });
  await seedEvent({ eventType: 'task.completed', entityType: 'task', entityId: ids.cust, actor: ids.agent, agoMins: 10 });

  // The other tenant's rows, deliberately the NEWEST so they would sort to the top of an unfiltered
  // list — a leak shows up on page one rather than hiding in the tail.
  for (const agoMins of [2, 1]) {
    await seedEvent({
      eventType: OTHER_ACTION, entityId: ids.otherCust, actor: null, agoMins, tenantId: ids.other,
    });
  }

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((r) => server.close(r));
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('audit-log', () => {
  it('lists tenant events newest-first with actor name joined; agent is 403', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const denied = await api('GET', '/v1/audit-log', { token: tokens.agent });
    assert.equal(denied.status, 403);

    const r = await api('GET', '/v1/audit-log', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.data.length, 3);
    assert.equal(r.json.data[0].event_type, 'task.completed', 'newest first');
    const created = r.json.data.find((e) => e.event_type === 'customer.created');
    assert.equal(created.actor_name, 'Admin Person', 'actor name joined from users');
    assert.equal(created.entity_type, 'customer');
  });

  it('filters by action (event_type)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('GET', '/v1/audit-log?action=customer.assigned', { token: tokens.admin });
    assert.equal(r.json.data.length, 1);
    assert.equal(r.json.data[0].event_type, 'customer.assigned');
  });

  it('filters by user (actor_user_id)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('GET', `/v1/audit-log?user=${ids.agent}`, { token: tokens.admin });
    assert.equal(r.json.data.length, 1);
    assert.equal(r.json.data[0].event_type, 'task.completed');
  });

  it('filters by entity_type', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const r = await api('GET', '/v1/audit-log?entity_type=task', { token: tokens.admin });
    assert.equal(r.json.data.length, 1);
    assert.equal(r.json.data[0].entity_type, 'task');
  });

  it('filters by date range (only the last 15 minutes)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const from = new Date(Date.now() - 15 * 60 * 1000).toISOString();
    const r = await api('GET', `/v1/audit-log?from=${encodeURIComponent(from)}`, { token: tokens.admin });
    assert.equal(r.json.data.length, 1, 'only the 10-min-ago task.completed is within 15 min');
    assert.equal(r.json.data[0].event_type, 'task.completed');
  });

  it('paginates with a keyset cursor', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const p1 = await api('GET', '/v1/audit-log?limit=2', { token: tokens.admin });
    assert.equal(p1.json.data.length, 2);
    assert.ok(p1.json.next_cursor, 'a cursor is returned when more remain');
    const p2 = await api('GET', `/v1/audit-log?limit=2&cursor=${encodeURIComponent(p1.json.next_cursor)}`, { token: tokens.admin });
    assert.equal(p2.json.data.length, 1);
    assert.equal(p2.json.next_cursor, null, 'no cursor on the last page');
    // no overlap between pages
    const idsSeen = new Set([...p1.json.data, ...p2.json.data].map((e) => e.id));
    assert.equal(idsSeen.size, 3);
  });

  it('returns exact totals for offset pages and applies the same filters to count + data', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const p1 = await api('GET', '/v1/audit-log?page=1&limit=2', { token: tokens.admin });
    assert.equal(p1.status, 200);
    assert.equal(p1.json.page, 1);
    assert.equal(p1.json.limit, 2);
    assert.equal(p1.json.total, 3);
    assert.equal(p1.json.data.length, 2);

    const p2 = await api('GET', '/v1/audit-log?page=2&limit=2', { token: tokens.admin });
    assert.equal(p2.json.total, 3, 'total remains exact on the final page');
    assert.equal(p2.json.data.length, 1);
    assert.equal(new Set([...p1.json.data, ...p2.json.data].map((e) => e.id)).size, 3);

    const filtered = await api(
      'GET',
      '/v1/audit-log?page=1&limit=2&action=customer.assigned',
      { token: tokens.admin }
    );
    assert.equal(filtered.json.total, 1);
    assert.equal(filtered.json.data.length, 1);
    assert.equal(filtered.json.data[0].event_type, 'customer.assigned');
  });

  it('exports CSV with a UTF-8 BOM + header row', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    // Read raw bytes: fetch's text() decoder STRIPS a leading BOM, so assert on the actual bytes.
    const res = await fetch(`${BASE}/v1/audit-log/export.csv`, { headers: { authorization: `Bearer ${tokens.admin}` } });
    assert.equal(res.status, 200);
    assert.match(res.headers.get('content-type'), /text\/csv/);
    assert.match(res.headers.get('content-disposition') || '', /attachment; filename="audit-log\.csv"/);
    const buf = Buffer.from(await res.arrayBuffer());
    assert.equal(buf[0], 0xef, 'UTF-8 BOM byte 0');
    assert.equal(buf[1], 0xbb, 'UTF-8 BOM byte 1');
    assert.equal(buf[2], 0xbf, 'UTF-8 BOM byte 2');
    const lines = buf.toString('utf8').replace(/^﻿/, '').trim().split('\r\n');
    assert.match(lines[0], /^When \(UTC\),Action,Entity Type,Entity ID,User,Email,Source,Details$/);
    assert.equal(lines.length, 1 + 3, 'header + 3 events');
  });

  // ── D-344 ── The whole reason the projection exists. domain_events is a WORK QUEUE the schema
  // designates as disposable ("drained/PURGED over time", db/migrate-automation-runs.sql:21); the
  // day someone implements that purge, a route still reading it loses the audit trail. This test
  // performs the purge and asserts the screen is untouched — through ALL THREE query sites
  // (keyset list, offset page + its count, CSV export), so reverting any one of them fails here.
  // Destructive to the fixture's queue rows, so it runs after the read-path cases above.
  it('serves the durable projection — the trail survives a domain_events purge', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const purged = await adminPool.query(`DELETE FROM anvatrix.domain_events WHERE tenant_id = $1`, [ids.tenant]);
    assert.equal(purged.rowCount, 3, 'the queue rows really were deleted');
    const left = await adminPool.query(`SELECT count(*)::int AS n FROM anvatrix.domain_events WHERE tenant_id = $1`, [ids.tenant]);
    assert.equal(left.rows[0].n, 0, 'nothing remains in the queue for this tenant');

    // 1) keyset list
    const r = await api('GET', '/v1/audit-log', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.data.length, 3, 'audit trail outlives the queue');
    assert.equal(r.json.data[0].event_type, 'task.completed', 'still newest-first');
    const created = r.json.data.find((e) => e.event_type === 'customer.created');
    assert.equal(created.actor_name, 'Admin Person', 'the users join still resolves');
    assert.deepEqual(created.payload, { note: 'customer.created' }, 'payload projected intact');

    // 2) offset page + count (the shared fromWhere fragment)
    const p = await api('GET', '/v1/audit-log?page=1&limit=50', { token: tokens.admin });
    assert.equal(p.json.total, 3, 'count query reads the projection too');
    assert.equal(p.json.data.length, 3);

    // 3) CSV export
    const res = await fetch(`${BASE}/v1/audit-log/export.csv`, { headers: { authorization: `Bearer ${tokens.admin}` } });
    assert.equal(res.status, 200);
    const csvLines = (await res.text()).replace(/^﻿/, '').trim().split('\r\n');
    assert.equal(csvLines.length, 1 + 3, 'export reads the projection: header + 3 events');
  });

  // ── D-344 ── tenant_audit_log.actor_user_id is a bare UUID with NO FK on purpose
  // (db/migrate-tenant-audit-log.sql:54 — "a deleted user must not erase the trail"), and is NULL
  // for system/cron rows. The users join MUST stay LEFT: an INNER JOIN would drop both classes off
  // the screen, i.e. quietly delete history. Assert the row survives its actor.
  it('keeps rows whose actor user no longer exists (LEFT JOIN, not INNER)', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const ACTION = 'zz139al.orphan_actor';
    const ghost = (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
       VALUES ($1,'user',$2,$3,$4,$5) RETURNING id`,
      [ids.tenant, 'Ghost Person', '9740000003', `${PREFIX}${RUN}-ghost@zz139al.invalid`, FAKE_HASH]
    )).rows[0].id;
    await seedEvent({ eventType: ACTION, entityId: ids.cust, actor: ghost, agoMins: 5 });
    await adminPool.query(`DELETE FROM anvatrix.users WHERE id = $1`, [ghost]);

    const r = await api('GET', `/v1/audit-log?action=${encodeURIComponent(ACTION)}`, { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.data.length, 1, 'the deleted actor must not erase what they did');
    assert.equal(r.json.data[0].actor_user_id, ghost, 'the actor id is retained (no FK, no SET NULL)');
    assert.equal(r.json.data[0].actor_name, null, 'name is null because the user row is gone');
    assert.equal(r.json.data[0].actor_email, null);

    // Same guarantee on the offset branch and the export, which build their FROM/JOIN separately.
    const p = await api('GET', `/v1/audit-log?page=1&limit=50&action=${encodeURIComponent(ACTION)}`, { token: tokens.admin });
    assert.equal(p.json.total, 1, 'the count query must not drop the actorless row either');
    assert.equal(p.json.data.length, 1);
    const res = await fetch(`${BASE}/v1/audit-log/export.csv?action=${encodeURIComponent(ACTION)}`, {
      headers: { authorization: `Bearer ${tokens.admin}` },
    });
    const csvLines = (await res.text()).replace(/^﻿/, '').trim().split('\r\n');
    assert.equal(csvLines.length, 1 + 1, 'export keeps the actorless row: header + 1 event');
    assert.match(csvLines[1], new RegExp(`,${ACTION.replace('.', '\\.')},`), 'and it is that event');
  });

  it('never shows another tenant rows - list, count, offset page or CSV', async (t) => {
    if (!tableReady) return t.skip(SKIP);

    // The other tenant HAS rows, projected by the same trigger, newer than everything the caller
    // owns. Assert that first, or a passing isolation test could just mean an empty table.
    const seeded = await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.tenant_audit_log WHERE tenant_id = $1 AND event_type = $2`,
      [ids.other, OTHER_ACTION]
    );
    assert.equal(seeded.rows[0].n, 2, 'the other tenant must actually have projected rows');

    // 1) the keyset list
    const list = await api('GET', '/v1/audit-log?limit=50', { token: tokens.admin });
    assert.equal(list.status, 200);
    assert.equal(
      list.json.data.filter((e) => e.event_type === OTHER_ACTION).length, 0,
      'another tenant events must not reach the list'
    );

    // 2) the count query and the offset page share one fromWhere fragment — check both.
    const page = await api('GET', '/v1/audit-log?page=1&limit=50', { token: tokens.admin });
    // Measured, not hard-coded: earlier cases in this file seed extra rows for this tenant, so an
    // absolute number here would assert test ORDER rather than isolation.
    const mine = await adminPool.query(
      `SELECT count(*)::int AS n FROM anvatrix.tenant_audit_log WHERE tenant_id = $1`,
      [ids.tenant]
    );
    assert.equal(page.json.total, mine.rows[0].n, 'the count must be scoped to the caller tenant');
    assert.ok(mine.rows[0].n > 0, 'and the caller must actually have rows, or this proves nothing');
    assert.equal(page.json.data.filter((e) => e.event_type === OTHER_ACTION).length, 0);

    // 3) filtering BY the foreign action must return nothing, not rows belonging to others.
    const probe = await api(`GET`, `/v1/audit-log?action=${OTHER_ACTION}`, { token: tokens.admin });
    assert.equal(probe.json.data.length, 0, 'a foreign action filter must find nothing');

    // 4) the CSV export runs its own query with the same 10,000-row cap.
    const res = await fetch(`${BASE}/v1/audit-log/export.csv`, {
      headers: { authorization: `Bearer ${tokens.admin}` },
    });
    const csv = await res.text();
    assert.ok(!csv.includes(OTHER_ACTION), 'the CSV export must be tenant-scoped too');
  });

  it('strips PII-shaped payload keys on the way into the durable trail', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    // D-352. The catalogue can show the capture function REFERENCES the predicate; only an insert
    // shows it actually redacts. Seed a payload carrying both a PII-shaped key and an id-shaped one,
    // then read the projected row back: the id must survive and the address must not.
    const id = await seedEvent({
      eventType: REDACT_ACTION,
      entityId: ids.cust,
      actor: ids.admin,
      agoMins: 3,
      payload: { guardian_email: 'leak@zz139al.invalid', customer_id: ids.cust, field_name: 'kept' },
    });

    // The QUEUE row keeps what the producer wrote — the redaction belongs to the projection, and
    // asserting that keeps the two halves honest about which one is responsible.
    const queued = (await adminPool.query(
      'SELECT payload FROM anvatrix.domain_events WHERE id = $1', [id]
    )).rows[0];
    assert.ok('guardian_email' in queued.payload, 'the queue row is not rewritten by this');

    const projected = (await adminPool.query(
      'SELECT payload FROM anvatrix.tenant_audit_log WHERE id = $1', [id]
    )).rows[0];
    assert.ok(projected, 'the capture trigger must have projected the row at all');
    assert.ok(
      !('guardian_email' in projected.payload),
      'a PII-shaped key must not reach the durable trail (D-352)'
    );
    assert.equal(projected.payload.customer_id, ids.cust, 'ids survive — the audit still says WHICH record');
    assert.equal(projected.payload.field_name, 'kept', 'field_name is not a bare name and must survive');

    // ...and it must not reach the screen either, by any route.
    const r = await api(`GET`, `/v1/audit-log?action=${REDACT_ACTION}`, { token: tokens.admin });
    assert.equal(r.json.data.length, 1, 'the event itself is still auditable');
    assert.ok(!JSON.stringify(r.json.data[0]).includes('leak@zz139al.invalid'), 'and carries no address');
  });
});
