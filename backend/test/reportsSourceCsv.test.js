'use strict';
// ============================================================================
// Source-performance CSV export (additive /v1/reports/source-performance/export).
// Integration proof over the live dev DB (the pure builder is covered in reports.test.js):
//   • text/csv content type + an attachment filename carrying the surface + range
//   • a human-readable header row
//   • the SAME ?from/?to filter + cohort semantics as the JSON report (a lead outside the
//     window must NOT appear; widening the window pulls it in)
//   • role-gated exactly like the JSON route (plain agent → 403)
// Mirrors syncHealth.test.js conventions: zz-prefixed throwaway tenant, adminPool for
// setup/sweep, a real listening server.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz119csv-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = { tenant: null, admin: null, agent: null, c1: null, c2: null, c3: null };
let server;
let BASE;

// IST today (or N IST-days ago) as YYYY-MM-DD — the same clock the route's resolveRange uses,
// so the window assertions are deterministic at ANY run date (no fixed calendar dates).
function istYmd(offsetDays = 0) {
  const ms = Date.now() + 5.5 * 3600 * 1000 - offsetDays * 86400000;
  return new Date(ms).toISOString().slice(0, 10);
}

// Raw fetch (NOT the JSON helper other suites use) — the CSV assertions need headers + body text.
async function raw(path, token) {
  const res = await fetch(`${BASE}${path}`, {
    headers: token ? { authorization: `Bearer ${token}` } : {},
  });
  return { status: res.status, headers: res.headers, text: await res.text() };
}

function mint(id, role) {
  return signAccessToken({
    id, tenant_id: ids.tenant, branch_id: null, role,
    name: role, email: `${role}@${SLUG}.invalid`, token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  // customer_sources cascades off customers, but delete defensively first anyway.
  for (const t of ['customer_sources', 'customers', 'users']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inZz}`, like); } catch {}
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function insCustomer(name, { lifecycle = 'lead', dealValue = null } = {}) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.customers
       (tenant_id, name, phone_e164, lifecycle_stage, deal_value, assigned_agent_id, created_by)
     VALUES ($1, $2, NULL, $3, $4, $5, $5) RETURNING id`,
    [ids.tenant, name, lifecycle, dealValue, ids.admin]
  )).rows[0].id;
}

async function insSource(customerId, source) {
  await adminPool.query(
    `INSERT INTO anvatrix.customer_sources
       (tenant_id, customer_id, source, is_first_touch, captured_at)
     VALUES ($1, $2, $3, TRUE, now())`,
    [ids.tenant, customerId, source]
  );
}

before(async () => {
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, 'ZZ119 Csv', $2) RETURNING id`,
    [SLUG, `${SLUG}@zztest.invalid`]
  )).rows[0].id;
  ids.admin = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'admin', 'ZZ119 Admin', '9119000001', $2, $3, TRUE) RETURNING id`,
    [ids.tenant, `admin@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.agent = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_crm_user)
     VALUES ($1, 'user', 'ZZ119 Agent', '9119000002', $2, $3, TRUE) RETURNING id`,
    [ids.tenant, `agent@${SLUG}.invalid`, FAKE_HASH]
  )).rows[0].id;

  // Cohort fixtures anchored on customers.created_at (the report's cohort clock):
  //   c1 web_form, TODAY, open lead
  //   c2 referral, TODAY, WON with a recorded deal value
  //   c3 web_form, 45 IST-days AGO — must fall OUT of a narrow window and INTO a wide one
  ids.c1 = await insCustomer('ZZ119 Lead Today');
  ids.c2 = await insCustomer('ZZ119 Won Today', { lifecycle: 'won', dealValue: 50000 });
  ids.c3 = await insCustomer('ZZ119 Lead Old');
  await insSource(ids.c1, 'web_form');
  await insSource(ids.c2, 'referral');
  await insSource(ids.c3, 'web_form');
  await adminPool.query(
    `UPDATE anvatrix.customers SET created_at = now() - interval '45 days' WHERE id = $1`,
    [ids.c3]
  );

  server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('source-performance CSV export', () => {
  const NARROW = `from=${istYmd(1)}&to=${istYmd(0)}`; // yesterday..today — excludes the 45-day-old lead
  const WIDE = `from=${istYmd(60)}&to=${istYmd(0)}`; // 60 days — includes it

  it('returns text/csv with a human-readable header + an attachment filename', async () => {
    const res = await raw(`/v1/reports/source-performance/export?${NARROW}`, mint(ids.admin, 'admin'));
    assert.equal(res.status, 200);
    assert.ok((res.headers.get('content-type') || '').startsWith('text/csv'), 'content-type is text/csv');
    const disp = res.headers.get('content-disposition') || '';
    assert.ok(disp.includes('attachment'), 'served as a download');
    assert.ok(disp.includes(`source-performance-${istYmd(1)}-to-${istYmd(0)}.csv`), 'filename carries surface + range');
    const lines = res.text.trim().split('\n');
    assert.equal(lines[0], '"Source","Leads captured","Won","Conversion %","Won value"');
  });

  it('rows mirror the JSON report’s cohort for the SAME window (labels, won value, Total footer)', async () => {
    const res = await raw(`/v1/reports/source-performance/export?${NARROW}`, mint(ids.admin, 'admin'));
    assert.equal(res.status, 200);
    const lines = res.text.trim().split('\n');
    // referral: 1 lead, 1 won, 100% conversion, ₹50000 — the win sorts first (ORDER BY won DESC).
    assert.ok(lines.includes('"Referral","1","1","100","50000"'), `referral row present in:\n${res.text}`);
    // web_form: today's open lead only (the 45-day-old one is OUTSIDE this window).
    assert.ok(lines.includes('"Website","1","0","0","0"'), `website row shows 1 lead in:\n${res.text}`);
    assert.equal(lines[lines.length - 1], '"Total","2","1","50","50000"', 'Total footer reconciles');
  });

  it('respects the from/to filter: widening the window pulls the older lead in', async () => {
    const res = await raw(`/v1/reports/source-performance/export?${WIDE}`, mint(ids.admin, 'admin'));
    assert.equal(res.status, 200);
    const lines = res.text.trim().split('\n');
    assert.ok(lines.includes('"Website","2","0","0","0"'), `website row shows BOTH leads in:\n${res.text}`);
    assert.equal(lines[lines.length - 1], '"Total","3","1","33.3","50000"');
  });

  it('CSV totals reconcile with the JSON route for the same window', async () => {
    const json = await raw(`/v1/reports/source-performance?${WIDE}`, mint(ids.admin, 'admin'));
    assert.equal(json.status, 200);
    const body = JSON.parse(json.text);
    assert.equal(body.totals.leads, 3);
    assert.equal(body.totals.won, 1);
    assert.equal(body.totals.won_value, 50000);
  });

  it('is role-gated exactly like the JSON route: a plain agent gets 403; a bad window a clean 400', async () => {
    const denied = await raw(`/v1/reports/source-performance/export?${NARROW}`, mint(ids.agent, 'user'));
    assert.equal(denied.status, 403);
    const bad = await raw('/v1/reports/source-performance/export?from=2026-13-40&to=2026-13-41', mint(ids.admin, 'admin'));
    assert.equal(bad.status, 400);
    assert.equal(JSON.parse(bad.text).error, 'invalid_params');
  });
});
