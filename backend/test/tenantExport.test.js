// ============================================================================
// Day 146 — Tenant data export (Sprint 30 · DPDP §11). Coverage for routes/dpdpExport.js
// (queue/list/status, admin gating, in-flight dedup) AND the full sweeper pipeline
// (jobs/tenantExportSweeper.js → services/tenantExport.js): build an ENCRYPTED ZIP of all
// tenant data → R2 → presigned link → email. R2 + mail faked with mock.method(); the
// captured encrypted bytes are DECRYPTED back to a ZIP and asserted to contain the tenant's
// customer. Live Neon DB, ONLY `zz146exp-` rows. SELF-SKIPS if the table isn't migrated or
// DB_ENCRYPTION_KEY is unset.
// ============================================================================
const { describe, it, before, after, mock } = require('node:test');
const assert = require('node:assert/strict');
const JSZip = require('jszip');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const r2 = require('../src/services/r2');
const mail = require('../src/mail');
const encrypt = require('../src/services/encrypt');
const exportSweeper = require('../src/jobs/tenantExportSweeper');

const PREFIX = 'zz146exp-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const SKIP = 'anvatrix.tenant_data_exports not migrated';
const SKIP_ENC = 'DB_ENCRYPTION_KEY not configured';

let server; let BASE; let tableReady = false; let encReady = false;
const ids = { tenant: null, admin: null, agent: null, cust: null };
const tokens = {};
let lastPut = null; // { key, body } captured from r2.putObjectBytes
let lastMail = null; // args captured from mail.sendDataExportEmail

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h, body: body ? JSON.stringify(body) : undefined });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

function mint(u) {
  return signAccessToken({ id: u.id, tenant_id: ids.tenant, branch_id: null, role: u.role, name: u.name, email: u.email, token_version: 1 });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  if (tableReady) await adminPool.query(`DELETE FROM anvatrix.tenant_data_exports WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  tableReady = !!(await adminPool.query(`SELECT to_regclass('anvatrix.tenant_data_exports') AS t`)).rows[0].t;
  encReady = encrypt.isConfigured();
  if (!tableReady) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ146 Export', `${SLUG}@zz146exp.invalid`]
  )).rows[0].id;
  const mkUser = async (role, label, mobile) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
     VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
    [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zz146exp.invalid`, FAKE_HASH]
  )).rows[0].id;
  ids.admin = await mkUser('admin', 'admin', '9746000001');
  ids.agent = await mkUser('user', 'agent', '9746000002');
  ids.cust = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, lifecycle_stage, phone_e164) VALUES ($1,$2,'lead',$3) RETURNING id`,
    [ids.tenant, `${PREFIX}exported-lead`, '+919811000111']
  )).rows[0].id;
  tokens.admin = mint({ id: ids.admin, role: 'admin', name: 'Admin', email: 'a@x' });
  tokens.agent = mint({ id: ids.agent, role: 'user', name: 'Agent', email: 'g@x' });

  // Fake R2 + mail (no live creds). putObjectBytes captures the encrypted bytes; presignGet returns a stub.
  mock.method(r2, 'isConfigured', () => true);
  mock.method(r2, 'putObjectBytes', async (key, body) => { lastPut = { key, body }; return key; });
  mock.method(r2, 'presignGet', async () => 'https://r2.invalid/get?sig=x');
  mock.method(mail, 'isEnabled', () => true);
  mock.method(mail, 'sendDataExportEmail', async (...args) => { lastMail = args; });

  server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  mock.restoreAll();
  try {
    if (server) await new Promise((r) => server.close(r));
    if (tableReady) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('tenant-data-export route', () => {
  it('agent is 403; admin queues an export (201 pending); a second request dedups', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    const denied = await api('POST', '/v1/dpdp/export', { token: tokens.agent });
    assert.equal(denied.status, 403);

    const first = await api('POST', '/v1/dpdp/export', { token: tokens.admin });
    assert.equal(first.status, 201);
    assert.equal(first.json.export.status, 'pending');

    const second = await api('POST', '/v1/dpdp/export', { token: tokens.admin });
    assert.equal(second.status, 200);
    assert.equal(second.json.already_queued, true);
    assert.equal(second.json.export.id, first.json.export.id, 'no duplicate job stacked');

    const list = await api('GET', '/v1/dpdp/export', { token: tokens.admin });
    assert.equal(list.status, 200);
    assert.ok(list.json.data.some((e) => e.id === first.json.export.id));
  });
});

describe('tenant-data-export sweeper', () => {
  it('processes a job → encrypted ZIP to R2 + presigned link + email; ZIP decrypts to the tenant data', async (t) => {
    if (!tableReady) return t.skip(SKIP);
    if (!encReady) return t.skip(SKIP_ENC);

    // A fresh pending job for this tenant (direct insert so the sweeper claims exactly this one).
    const jobId = (await adminPool.query(
      `INSERT INTO anvatrix.tenant_data_exports (tenant_id, requested_by) VALUES ($1, $2) RETURNING id`,
      [ids.tenant, ids.admin]
    )).rows[0].id;

    lastPut = null; lastMail = null;
    // Drain — the sweeper claims pending jobs and processes them. (Only this tenant's zz job + any
    // route-created one are pending; both belong to this tenant, so the capture is this tenant's data.)
    await exportSweeper.tick();
    // This suite runs against the SHARED Neon database, which a deployed backend also serves - and
    // that backend runs its OWN tenantExportSweeper on a timer, with real R2 and no mocks. It can
    // claim this job first, which is why the row was sometimes still 'processing' here and sometimes
    // carried a real presigned URL instead of the stub. A dedicated test database is the only real
    // fix. What the wait below removes is the in-process half of the race: tick() has an overlap
    // guard, so if another tick is already running it returns 0 IMMEDIATELY without waiting for that
    // tick's work - awaiting it never meant "the queue is drained". Wait for this job's own terminal
    // state instead.
    for (let i = 0; i < 60; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      const cur = (await adminPool.query(
        'SELECT status FROM anvatrix.tenant_data_exports WHERE id = $1', [jobId]
      )).rows[0];
      if (cur && cur.status !== 'pending' && cur.status !== 'processing') break;
      // eslint-disable-next-line no-await-in-loop
      await exportSweeper.tick();
      // eslint-disable-next-line no-await-in-loop
      await new Promise((resolve) => { setTimeout(resolve, 250); });
    }

    const row = (await adminPool.query(
      `SELECT status, storage_key, download_url, url_expires_at, size_bytes, table_count, row_count, delivered_to
         FROM anvatrix.tenant_data_exports WHERE id = $1`, [jobId])).rows[0];
    assert.equal(row.status, 'completed', 'job completed');
    assert.ok(row.storage_key.includes(ids.tenant), 'storage key is tenant-scoped');
    assert.equal(row.download_url, 'https://r2.invalid/get?sig=x');
    assert.ok(row.url_expires_at, 'a TTL is stamped');
    assert.ok(Number(row.size_bytes) > 0);
    assert.ok(row.row_count >= 1, 'at least the seeded customer was exported');
    assert.equal(row.delivered_to, `${PREFIX}${RUN}-admin@zz146exp.invalid`);

    // The captured R2 bytes are the ENCRYPTED archive — decrypt → ZIP → customers.json has our lead.
    assert.ok(lastPut, 'r2.putObjectBytes was called');
    const zipBuf = Buffer.from(encrypt.decrypt(lastPut.body.toString('utf8')), 'base64');
    const zip = await JSZip.loadAsync(zipBuf);
    assert.ok(zip.file('manifest.json'), 'archive has a manifest');
    const customers = JSON.parse(await zip.file('customers.json').async('string'));
    assert.ok(customers.some((c) => c.id === ids.cust), 'the seeded customer is in the export');
    // Secret tables are excluded from a data-subject export.
    assert.equal(zip.file('tenant_comms_config.json'), null, 'secret-holding tables are denylisted');

    // The link was emailed to the requester.
    assert.ok(lastMail, 'export email sent');
    assert.equal(lastMail[2], 'https://r2.invalid/get?sig=x', 'email carries the download link');
  });
});
