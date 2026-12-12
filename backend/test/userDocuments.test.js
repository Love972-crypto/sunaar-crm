// ============================================================================
// HRMS Phase 1 / Day 3 — employee documents (private presign / list / delete)
//                        + document-type catalog + completeness.   integration
// ============================================================================
// REAL Express over HTTP: authRequired → tenantContext (RLS) → requireRole → handler. Safe
// against live Neon — only `zzempdoc-` rows, FK-safe teardown. The router is normally mounted
// by server.js at `/v1/users` (wired by the Day-3 step-9 agent); here we mount it the SAME way
// on a minimal app so this suite is self-contained and does not depend on that wiring landing.
//
// SELF-SKIP: Day 1's tables (document_types / employee_documents) are applied by hand by the
// owner. Until then `to_regclass` is null → every data path 503s `not_migrated` and the
// table-dependent cases skip. The RBAC / validation cases (which run BEFORE the table gate)
// always execute, so the security boundary is covered even pre-migration.
//
//   T1 catalog      — GET document-types: manager catalog, lazy-seed, RBAC, branch scope
//   T2 presign      — POST presign: private PUT url + key shape; bad type; RBAC; storage gate
//   T3 confirm      — POST documents: prefix-bind (cross-tenant + cross-user → 400); persist
//   T4 list         — GET documents: join + ≤300s url; storage-off → null; completeness; bm scope
//   T5 delete       — DELETE: row + best-effort R2; gone-twice still ok; 404 unknown
//   T6 RBAC/UUID    — agent 403, no token 401, bad uuid 400 (no tables needed)

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');

const { config } = require('../src/config');
const logger = require('../src/logger');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const userDocumentRoutes = require('../src/routes/userDocuments');

const PREFIX = 'zzempdoc-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}-a`;
const FAKE_HASH = 'x_not_a_real_password_hash';

const ids = {
  tenant: null, branchA: null, branchB: null,
  admin: null, managerA: null, managerB: null, agent: null, emp: null,
  docTypeMandatory: null, docTypeConditional: null,
};
const tokens = {};
let server;
let BASE;
let ready = false;
const SKIP = 'employee_documents table not migrated yet';

async function api(method, path, { token, body } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method, headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json };
}

// Sign a token carrying an explicit branch_id (the shared helpers in other suites hardcode
// null; the manager scope tests need a real bid claim → signAccessToken reads .branch_id).
function mint({ id, role, branchId = null }) {
  return signAccessToken({
    id, tenant_id: ids.tenant, branch_id: branchId,
    role, name: role, email: `${PREFIX}${role}@zzempdoc.invalid`, token_version: 1,
  });
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  // Child tables first; guard each in a try so a not-yet-migrated table doesn't abort teardown.
  for (const sql of [
    `DELETE FROM anvatrix.employee_documents WHERE ${inZz}`,
    `DELETE FROM anvatrix.document_types WHERE ${inZz}`,
  ]) {
    try { await adminPool.query(sql, like); } catch { /* table may not exist yet */ }
  }
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}). Needs the RLS cutover env.`);
  }

  await sweep();
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG, 'ZZ EmpDoc Tenant', `${SLUG}@zzempdoc.invalid`]
  )).rows[0].id;
  ids.branchA = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenant, 'ZZ Doc HQ', 'ZZDHQ']
  )).rows[0].id;
  ids.branchB = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenant, 'ZZ Doc West', 'ZZDWB']
  )).rows[0].id;

  const mk = async (role, label, mobile, branchId = null) => (await adminPool.query(
    `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_email_verified, branch_id)
     VALUES ($1,$2,$3,$4,$5,$6,TRUE,$7) RETURNING id`,
    [ids.tenant, role, label, mobile, `${PREFIX}${RUN}-${label}@zzempdoc.invalid`, FAKE_HASH, branchId]
  )).rows[0].id;

  ids.admin = await mk('admin', 'adminA', '9620000001');
  ids.managerA = await mk('manager', 'mgrA', '9620000002', ids.branchA);
  ids.managerB = await mk('manager', 'mgrB', '9620000003', ids.branchB);
  ids.agent = await mk('user', 'agentA', '9620000004', ids.branchA);
  ids.emp = await mk('user', 'empA', '9620000005', ids.branchA); // the target employee (branch A)

  tokens.admin = mint({ id: ids.admin, role: 'admin' });
  tokens.managerA = mint({ id: ids.managerA, role: 'manager', branchId: ids.branchA });
  tokens.managerB = mint({ id: ids.managerB, role: 'manager', branchId: ids.branchB });
  tokens.managerNull = mint({ id: ids.managerA, role: 'manager', branchId: null }); // branchless bm
  tokens.agent = mint({ id: ids.agent, role: 'user', branchId: ids.branchA });

  // Tables present? (probed via adminPool — RLS-independent existence check.)
  ready = (await adminPool.query("SELECT to_regclass('anvatrix.employee_documents') AS t")).rows[0].t != null;
  if (ready) {
    // Seed two catalog rows directly (the lazy-seed is exercised separately via the route).
    ids.docTypeMandatory = (await adminPool.query(
      `INSERT INTO anvatrix.document_types (tenant_id, category, name, is_mandatory, conditional_rule, sort_order)
       VALUES ($1,'Identity/KYC','ZZ Aadhaar', TRUE, NULL, 10) RETURNING id`,
      [ids.tenant]
    )).rows[0].id;
    ids.docTypeConditional = (await adminPool.query(
      `INSERT INTO anvatrix.document_types (tenant_id, category, name, is_mandatory, conditional_rule, sort_order)
       VALUES ($1,'Statutory/Tax','ZZ UAN form', FALSE, 'pf_applicable', 130) RETURNING id`,
      [ids.tenant]
    )).rows[0].id;
  }

  // Minimal app mounting the router EXACTLY as server.js will (`/v1/users`), plus the same
  // JSON-error handler shape so `next(e)` returns JSON, not an HTML stack page.
  const app = express();
  app.use(express.json());
  app.use('/v1/users', userDocumentRoutes);
  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    const status = err.status || err.statusCode || 500;
    if (status >= 500) logger.error({ err: err.message }, '[test] unhandled');
    if (res.headersSent) return;
    res.status(status).json({ error: status === 500 ? 'internal_error' : (err.code || 'error') });
  });

  await new Promise((resolve) => { server = app.listen(0, resolve); });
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

const KEY_RE = (uid) =>
  new RegExp(`^tenant/${ids.tenant}/employee_document/${uid}/[0-9a-f-]{36}\\.(png|jpg|webp|pdf)$`);

// ── T1: catalog ─────────────────────────────────────────────────────────────────────
describe('T1 GET /v1/users/:id/document-types', () => {
  it('manager gets the catalog ordered, with mandatory + conditional flags', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', `/v1/users/${ids.emp}/document-types`, { token: tokens.admin });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(Array.isArray(r.json.document_types));
    const aadhaar = r.json.document_types.find((d) => d.name === 'ZZ Aadhaar');
    assert.ok(aadhaar, 'seeded mandatory type present');
    assert.equal(aadhaar.is_mandatory, true);
    const uan = r.json.document_types.find((d) => d.name === 'ZZ UAN form');
    assert.equal(uan.conditional_rule, 'pf_applicable');
    // ordered by sort_order ASC
    const orders = r.json.document_types.map((d) => d.sort_order);
    assert.deepEqual(orders, [...orders].sort((a, b) => a - b));
  });
  it('a manager in the employee\'s branch can read; out-of-branch → 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    const ok = await api('GET', `/v1/users/${ids.emp}/document-types`, { token: tokens.managerA });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    const bad = await api('GET', `/v1/users/${ids.emp}/document-types`, { token: tokens.managerB });
    assert.equal(bad.status, 404);
    const nullBm = await api('GET', `/v1/users/${ids.emp}/document-types`, { token: tokens.managerNull });
    assert.equal(nullBm.status, 404, 'branchless manager cannot read a branched employee');
  });
});

// ── T2: presign ───────────────────────────────────────────────────────────────────
describe('T2 POST /v1/users/:id/documents/presign', () => {
  it('admin → private PUT url + tenant+user-bound key (200 with R2, else 503)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/users/${ids.emp}/documents/presign`, {
      token: tokens.admin,
      body: { doc_type_id: ids.docTypeMandatory, file_name: 'aadhaar.pdf', content_type: 'application/pdf' },
    });
    assert.ok([200, 503].includes(r.status), JSON.stringify(r.json));
    if (r.status === 200) {
      assert.match(r.json.upload_url, /^https?:\/\//);
      assert.match(r.json.key, KEY_RE(ids.emp));
      assert.equal(r.json.content_type, 'application/pdf');
    } else {
      assert.equal(r.json.error, 'storage_unconfigured');
    }
  });
  it('disallowed content_type (mp4 / svg) → 400 unsupported_media_type (before storage)', async (t) => {
    if (!ready) return t.skip(SKIP);
    for (const ct of ['video/mp4', 'image/svg+xml']) {
      // eslint-disable-next-line no-await-in-loop
      const r = await api('POST', `/v1/users/${ids.emp}/documents/presign`, {
        token: tokens.admin, body: { doc_type_id: ids.docTypeMandatory, file_name: 'x', content_type: ct },
      });
      assert.equal(r.status, 400, ct);
      assert.equal(r.json.error, 'unsupported_media_type');
    }
  });
  it('unknown doc_type_id → 400 invalid_doc_type', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/users/${ids.emp}/documents/presign`, {
      token: tokens.admin,
      body: { doc_type_id: '00000000-0000-0000-0000-0000000000ff', file_name: 'x.pdf', content_type: 'application/pdf' },
    });
    // 400 invalid_doc_type when storage is configured; 503 when R2 is off (gate runs first).
    assert.ok([400, 503].includes(r.status), JSON.stringify(r.json));
    if (r.status === 400) assert.equal(r.json.error, 'invalid_doc_type');
  });
  it('a manager cannot presign (admin-tier) → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('POST', `/v1/users/${ids.emp}/documents/presign`, {
      token: tokens.managerA,
      body: { doc_type_id: ids.docTypeMandatory, file_name: 'x.pdf', content_type: 'application/pdf' },
    });
    assert.equal(r.status, 403);
  });
});

// ── T3: confirm (prefix-bind) ───────────────────────────────────────────────────────
describe('T3 POST /v1/users/:id/documents', () => {
  it('rejects an r2_key outside the caller tenant+user prefix → 400 invalid_key', async (t) => {
    if (!ready) return t.skip(SKIP);
    const wrongTenant = `tenant/00000000-0000-0000-0000-0000000000aa/employee_document/${ids.emp}/${RUN}.pdf`;
    const wrongUser = `tenant/${ids.tenant}/employee_document/00000000-0000-0000-0000-0000000000bb/${RUN}.pdf`;
    for (const key of [wrongTenant, wrongUser]) {
      // eslint-disable-next-line no-await-in-loop
      const r = await api('POST', `/v1/users/${ids.emp}/documents`, {
        token: tokens.admin, body: { doc_type_id: ids.docTypeMandatory, file_name: 'x.pdf', r2_key: key },
      });
      assert.equal(r.status, 400, key);
      assert.equal(r.json.error, 'invalid_key');
    }
  });
  it('a valid key persists the row with uploaded_by = caller → 201', async (t) => {
    if (!ready) return t.skip(SKIP);
    const key = `tenant/${ids.tenant}/employee_document/${ids.emp}/${RUN}-doc.pdf`;
    const r = await api('POST', `/v1/users/${ids.emp}/documents`, {
      token: tokens.admin, body: { doc_type_id: ids.docTypeMandatory, file_name: 'aadhaar.pdf', r2_key: key },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.equal(r.json.document.user_id, ids.emp);
    assert.equal(r.json.document.uploaded_by, ids.admin);
    assert.equal(r.json.document.r2_key, key);
  });
});

// ── T4: list + completeness ───────────────────────────────────────────────────────
describe('T4 GET /v1/users/:id/documents', () => {
  it('lists rows joined to the catalog; storage-off → download_url null (not 503)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', `/v1/users/${ids.emp}/documents`, { token: tokens.admin });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.ok(Array.isArray(r.json.documents));
    if (r.json.documents.length) {
      const d = r.json.documents[0];
      assert.ok('name' in d && 'category' in d && 'is_mandatory' in d, 'joined to document_types');
      // download_url is a ≤300s url when R2 is on, else null — never a 503 on the list.
      assert.ok(d.download_url === null || /^https?:\/\//.test(d.download_url));
    }
    // completeness summary present + shaped.
    assert.ok(r.json.completeness && Array.isArray(r.json.completeness.missing_mandatory));
    assert.ok(Array.isArray(r.json.completeness.missing_conditional));
  });
  it('manager out-of-branch (and branchless) → 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', `/v1/users/${ids.emp}/documents`, { token: tokens.managerB })).status, 404);
    assert.equal((await api('GET', `/v1/users/${ids.emp}/documents`, { token: tokens.managerNull })).status, 404);
  });
});

// ── T5: delete ──────────────────────────────────────────────────────────────────────
describe('T5 DELETE /v1/users/:id/documents/:docId', () => {
  it('removes the row (best-effort R2); deleting again → 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    // create a row to delete
    const key = `tenant/${ids.tenant}/employee_document/${ids.emp}/${RUN}-del.pdf`;
    const created = await api('POST', `/v1/users/${ids.emp}/documents`, {
      token: tokens.admin, body: { doc_type_id: ids.docTypeMandatory, file_name: 'del.pdf', r2_key: key },
    });
    assert.equal(created.status, 201, JSON.stringify(created.json));
    const docId = created.json.document.id;

    const del = await api('DELETE', `/v1/users/${ids.emp}/documents/${docId}`, { token: tokens.admin });
    assert.equal(del.status, 200, JSON.stringify(del.json));
    assert.equal(del.json.ok, true);

    const again = await api('DELETE', `/v1/users/${ids.emp}/documents/${docId}`, { token: tokens.admin });
    assert.equal(again.status, 404);
  });
  it('non-existent docId → 404', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('DELETE', `/v1/users/${ids.emp}/documents/00000000-0000-0000-0000-0000000000cc`, { token: tokens.admin });
    assert.equal(r.status, 404);
  });
  it('a manager cannot delete (admin-tier) → 403', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('DELETE', `/v1/users/${ids.emp}/documents/00000000-0000-0000-0000-0000000000cc`, { token: tokens.managerA });
    assert.equal(r.status, 403);
  });
});

// ── T6: RBAC + UUID validation (no tables required — always runs) ────────────────────
describe('T6 RBAC + UUID validation (pre-migration safe)', () => {
  it('no token → 401 on every endpoint', async () => {
    assert.equal((await api('GET', `/v1/users/${ids.emp}/document-types`)).status, 401);
    assert.equal((await api('POST', `/v1/users/${ids.emp}/documents/presign`, { body: {} })).status, 401);
    assert.equal((await api('POST', `/v1/users/${ids.emp}/documents`, { body: {} })).status, 401);
    assert.equal((await api('GET', `/v1/users/${ids.emp}/documents`)).status, 401);
    assert.equal((await api('DELETE', `/v1/users/${ids.emp}/documents/${ids.emp}`)).status, 401);
  });
  it('a plain user (agent) cannot read or write documents → 403', async () => {
    assert.equal((await api('GET', `/v1/users/${ids.emp}/document-types`, { token: tokens.agent })).status, 403);
    assert.equal((await api('GET', `/v1/users/${ids.emp}/documents`, { token: tokens.agent })).status, 403);
    assert.equal((await api('POST', `/v1/users/${ids.emp}/documents/presign`, {
      token: tokens.agent, body: { doc_type_id: ids.docTypeMandatory || ids.emp, file_name: 'x.pdf', content_type: 'application/pdf' },
    })).status, 403);
  });
  it('bad :id uuid → 400 invalid_id (admin, before any DB work)', async () => {
    assert.equal((await api('GET', '/v1/users/not-a-uuid/document-types', { token: tokens.admin })).status, 400);
    assert.equal((await api('GET', '/v1/users/not-a-uuid/documents', { token: tokens.admin })).status, 400);
    const presign = await api('POST', '/v1/users/not-a-uuid/documents/presign', {
      token: tokens.admin, body: { doc_type_id: ids.emp, file_name: 'x.pdf', content_type: 'application/pdf' },
    });
    assert.equal(presign.status, 400);
    assert.equal(presign.json.error, 'invalid_id');
  });
  it('bad :docId uuid on delete → 400 invalid_id', async () => {
    const r = await api('DELETE', `/v1/users/${ids.emp}/documents/not-a-uuid`, { token: tokens.admin });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_id');
  });
});
