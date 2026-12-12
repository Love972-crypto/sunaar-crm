'use strict';
// Day 189 — per-tenant custom legal documents (DPA / contract addenda). Two layers:
//   • PURE (always runs): the DB-free key-prefix validator + the download-name sanitizer.
//   • INTEGRATION (self-skips until migrate-tenant-documents.sql has run on the dev DB): an admin
//     confirms an uploaded doc row (mocking the R2 key), lists it, fetches a download URL; a plain
//     user is 403; cross-tenant isolation (tenant B cannot see / download / delete tenant A's doc);
//     and the pre-migration 503 gate.
//
// Runs against the LIVE Neon dev DB via the app pool (RLS active as anvatrix_app) so the cross-tenant
// isolation assertions actually exercise the tenant_iso_ policy — NOT adminPool, which bypasses RLS.
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { __test } = require('../src/routes/tenantDocuments');

const PREFIX = 'zztdoc-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const FAKE_HASH = 'x_not_a_real_password_hash';

let server; let BASE; let ready = false;
const SKIP = 'tenant_documents not migrated yet — run: npm run migrate:all';
const ids = { tenantA: null, tenantB: null, adminA: null, agentA: null, adminB: null, docA: null };
const tokens = {};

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

async function mkTenant(slug) {
  return (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [slug, slug, `${slug}@zztdoc.invalid`]
  )).rows[0].id;
}
async function mkUser(tenantId, role, label, mobile) {
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,TRUE,TRUE) RETURNING id`,
    [tenantId, role, `${PREFIX}${RUN}-${label}`, mobile, `${PREFIX}${RUN}-${label}@zztdoc.invalid`, FAKE_HASH]
  )).rows[0].id;
  return { id, token: signAccessToken({ id, tenant_id: tenantId, branch_id: null, role, name: label, email: `${label}@x`, token_version: 1 }) };
}
async function sweep() {
  // Child-first: a CRASHED earlier run leaves users/documents under the zz tenants, and a bare
  // tenants delete then dies on users_tenant_id_fkey (no cascade) — permanently poisoning every
  // later run of this file. Delete exactly what this file creates, children before parents.
  await adminPool.query(
    `DELETE FROM anvatrix.tenant_documents
      WHERE tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    [`${PREFIX}%`]
  );
  await adminPool.query(
    `DELETE FROM anvatrix.users
      WHERE tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`,
    [`${PREFIX}%`]
  );
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, [`${PREFIX}%`]);
}

before(async () => {
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.tenant_documents') AS t")).rows[0].t != null;
  // Boot the server even before the migration so the pre-migration 503 gate test can hit a 503.
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  if (!ready) return;

  // The cross-tenant isolation assertions only mean something when the app pool is RLS-active.
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app') {
    // Dev DB without RLS roles — the isolation test can't be trusted, so treat as not-ready (self-skip).
    ready = false;
    return;
  }

  await sweep();
  ids.tenantA = await mkTenant(`${PREFIX}${RUN}a`);
  ids.tenantB = await mkTenant(`${PREFIX}${RUN}b`);
  // Suffix AFTER the slice: RUN grew past 11 chars (base36 epoch + 4 random), so the old
  // ('9'+RUN+'01').slice(0,12) sliced the distinguishing suffix OFF — three identical mobiles
  // → users_tenant_id_mobile_key collision within tenantA.
  const adminA = await mkUser(ids.tenantA, 'admin', 'adminA', ('9' + RUN).slice(0, 10) + '01');
  const agentA = await mkUser(ids.tenantA, 'user', 'agentA', ('9' + RUN).slice(0, 10) + '02');
  const adminB = await mkUser(ids.tenantB, 'admin', 'adminB', ('9' + RUN).slice(0, 10) + '03');
  ids.adminA = adminA.id; ids.agentA = agentA.id; ids.adminB = adminB.id;
  tokens.adminA = adminA.token; tokens.agentA = agentA.token; tokens.adminB = adminB.token;
});

after(async () => {
  try { if (ready) await sweep(); }
  finally {
    if (server) await new Promise((r) => server.close(r));
    await pool.end();
    await adminPool.end();
  }
});

// ── PURE (no DB) ────────────────────────────────────────────────────────────────
describe('tenant-documents pure helpers', () => {
  it('isOwnTenantDocumentKey accepts only THIS tenant + purpose prefix', () => {
    const t = '11111111-1111-1111-1111-111111111111';
    const other = '22222222-2222-2222-2222-222222222222';
    assert.equal(__test.tenantDocumentPrefix(t), `tenant/${t}/tenant_document/`);
    assert.equal(__test.isOwnTenantDocumentKey(`tenant/${t}/tenant_document/abc.pdf`, t), true);
    // Wrong tenant, wrong purpose, and a non-string are all rejected.
    assert.equal(__test.isOwnTenantDocumentKey(`tenant/${other}/tenant_document/abc.pdf`, t), false);
    assert.equal(__test.isOwnTenantDocumentKey(`tenant/${t}/employee_document/x/abc.pdf`, t), false);
    assert.equal(__test.isOwnTenantDocumentKey(`../tenant/${t}/tenant_document/abc.pdf`, t), false);
    assert.equal(__test.isOwnTenantDocumentKey(null, t), false);
  });
  it('sanitizeDownloadName strips header-breaking chars and falls back deterministically', () => {
    assert.equal(__test.sanitizeDownloadName('My DPA v2.pdf', 'd1'), 'My_DPA_v2.pdf');
    // No usable extension → deterministic fallback (no CRLF / quote injection possible).
    assert.equal(__test.sanitizeDownloadName('"; drop\r\n', 'd7'), 'document-d7');
    assert.equal(__test.sanitizeDownloadName('', 'd9'), 'document-d9');
  });
});

// ── INTEGRATION (self-skips until migrated) ───────────────────────────────────────
describe('tenant-documents admin lifecycle', () => {
  it('admin confirms a doc row (mock R2 key), then lists it', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r2Key = `${__test.tenantDocumentPrefix(ids.tenantA)}${RUN}-dpa.pdf`;
    const create = await api('POST', '/v1/tenant-documents', {
      token: tokens.adminA,
      body: { doc_type: 'dpa_custom', title: 'Custom DPA 2026', r2_key: r2Key, file_name: 'dpa.pdf', mime_type: 'application/pdf', size_bytes: 1024 },
    });
    assert.equal(create.status, 201, JSON.stringify(create.json));
    assert.equal(create.json.document.doc_type, 'dpa_custom');
    assert.equal(create.json.document.title, 'Custom DPA 2026');
    assert.equal(create.json.document.uploaded_by, ids.adminA);
    ids.docA = create.json.document.id;

    const list = await api('GET', '/v1/tenant-documents', { token: tokens.adminA });
    assert.equal(list.status, 200);
    assert.ok(Array.isArray(list.json.documents));
    const mine = list.json.documents.find((d) => d.id === ids.docA);
    assert.ok(mine, 'the created doc appears in the tenant list');
    assert.equal(mine.title, 'Custom DPA 2026');
    // download_url is present only when R2 is configured; either way the field exists.
    assert.ok('download_url' in mine);
  });

  it('rejects a confirm whose r2_key is under ANOTHER tenant (400 invalid_key)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const foreignKey = `${__test.tenantDocumentPrefix(ids.tenantB)}${RUN}-x.pdf`;
    const r = await api('POST', '/v1/tenant-documents', {
      token: tokens.adminA,
      body: { doc_type: 'other', title: 'sneaky', r2_key: foreignKey },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_key');
  });

  it('rejects an invalid doc_type / empty title (zod 400)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const badType = await api('POST', '/v1/tenant-documents', {
      token: tokens.adminA,
      body: { doc_type: 'nope', title: 'x', r2_key: `${__test.tenantDocumentPrefix(ids.tenantA)}y.pdf` },
    });
    assert.equal(badType.status, 400);
    const emptyTitle = await api('POST', '/v1/tenant-documents', {
      token: tokens.adminA,
      body: { doc_type: 'other', title: '', r2_key: `${__test.tenantDocumentPrefix(ids.tenantA)}y.pdf` },
    });
    assert.equal(emptyTitle.status, 400);
  });

  it('presign: unsupported content_type → 400; supported → url + tenant-scoped key (or 503 if storage off)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const bad = await api('POST', '/v1/tenant-documents/presign', {
      token: tokens.adminA,
      body: { doc_type: 'dpa_custom', title: 'x', file_name: 'x.svg', content_type: 'image/svg+xml' },
    });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.error, 'unsupported_media_type');

    const ok = await api('POST', '/v1/tenant-documents/presign', {
      token: tokens.adminA,
      body: { doc_type: 'dpa_custom', title: 'x', file_name: 'x.pdf', content_type: 'application/pdf' },
    });
    if (ok.status === 503) {
      assert.equal(ok.json.error, 'storage_unconfigured'); // R2 not set in this env — acceptable
    } else {
      assert.equal(ok.status, 200, JSON.stringify(ok.json));
      assert.ok(__test.isOwnTenantDocumentKey(ok.json.key, ids.tenantA), 'key binds THIS tenant');
      assert.ok(ok.json.upload_url);
    }
  });

  it('non-admin (plain user) is 403 on every handler', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/tenant-documents', { token: tokens.agentA })).status, 403);
    assert.equal((await api('POST', '/v1/tenant-documents', {
      token: tokens.agentA, body: { doc_type: 'other', title: 'x', r2_key: `${__test.tenantDocumentPrefix(ids.tenantA)}z.pdf` },
    })).status, 403);
    if (ids.docA) {
      assert.equal((await api('DELETE', `/v1/tenant-documents/${ids.docA}`, { token: tokens.agentA })).status, 403);
    }
  });

  it('cross-tenant isolation: tenant B admin cannot see / download / delete tenant A doc', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.ok(ids.docA, 'tenant A doc was created earlier');
    // B lists → does NOT include A's doc.
    const listB = await api('GET', '/v1/tenant-documents', { token: tokens.adminB });
    assert.equal(listB.status, 200);
    assert.equal(listB.json.documents.some((d) => d.id === ids.docA), false, 'tenant B never sees tenant A doc');
    // B download-url of A's doc → 404 (RLS makes A's row invisible).
    const dl = await api('GET', `/v1/tenant-documents/${ids.docA}/download-url`, { token: tokens.adminB });
    assert.equal(dl.status, 404);
    // B delete of A's doc → 404 (and A's row survives).
    const del = await api('DELETE', `/v1/tenant-documents/${ids.docA}`, { token: tokens.adminB });
    assert.equal(del.status, 404);
    const survives = (await adminPool.query('SELECT id FROM anvatrix.tenant_documents WHERE id = $1', [ids.docA])).rows[0];
    assert.ok(survives, "tenant A's doc row is untouched by tenant B's delete attempt");
  });

  it('admin deletes their own doc (row gone); repeat delete → 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.ok(ids.docA);
    const del = await api('DELETE', `/v1/tenant-documents/${ids.docA}`, { token: tokens.adminA });
    assert.equal(del.status, 200);
    assert.equal(del.json.ok, true);
    const gone = (await adminPool.query('SELECT id FROM anvatrix.tenant_documents WHERE id = $1', [ids.docA])).rows[0];
    assert.equal(gone, undefined, 'row is deleted');
    const again = await api('DELETE', `/v1/tenant-documents/${ids.docA}`, { token: tokens.adminA });
    assert.equal(again.status, 404);
  });
});

// ── pre-migration 503 gate (runs even when NOT migrated) ───────────────────────────
describe('tenant-documents ready-gate', () => {
  it('every handler → 503 not_migrated before the migration', async (t) => {
    if (ready) return t.skip('already migrated — 503 gate not exercisable');
    // An admin token still 503s on the to_regclass gate (auth runs before it). Without a seeded tenant
    // we mint one against random uuids — the gate fires before any tenant/row lookup.
    const tok = signAccessToken({
      id: '00000000-0000-0000-0000-000000000001', tenant_id: '00000000-0000-0000-0000-000000000002',
      branch_id: null, role: 'admin', name: 'x', email: 'x@x', token_version: 1,
    });
    const r = await api('GET', '/v1/tenant-documents', { token: tok });
    assert.equal(r.status, 503, JSON.stringify(r.json));
    assert.equal(r.json.error, 'not_migrated');
  });
});
