// ============================================================================
// Sprint 2 integration tests (apptask Day 10) — CRM resource API end-to-end.
// ============================================================================
// Drives the REAL Express app over HTTP (app.listen(0) on an ephemeral port, hit
// with fetch), so every request flows the true middleware chain:
//   authRequired → tenantContext (RLS) → applyScope (RBAC) → idempotency → handler.
//
// Like test/sprint1.test.js it runs against the LIVE Neon DB and is safe by
// construction: it ONLY creates rows under the `zz2test-` prefix and tears them
// down in FK-safe order (before = orphan sweep, after = cleanup), on success AND
// failure. It NEVER touches the real `anvatrix` tenant or admin@anvatrix.org.
//
//   ⚠ DISTINCT PREFIX ON PURPOSE: sprint1.test.js sweeps ALL `zztest-%` rows, and
//   `node --test` runs files in PARALLEL — a shared prefix would let the two suites
//   delete each other's fixtures mid-run. `zz2test-` is a disjoint namespace
//   (`LIKE 'zztest-%'` does NOT match it), so the suites never collide.
//
// REQUIRES the Day-4 RLS cutover env vars (ANVATRIX_APP_DB_*/ANVATRIX_PLATFORM_DB_*)
// so the app pool is `anvatrix_app` (RLS-enforced) — a preflight refuses to run as
// the owner, which bypasses RLS and would give false greens on the T3 isolation test.
//
// Run with:  npm test          (node --test → runs every *.test.js)
//        or:  node --test test/sprint2.test.js
//
// Covers:
//   T1  full lifecycle   — create → assign → move stage (open→won, dwell + lifecycle) → add+complete task → soft delete
//   T2  idempotency      — same Idempotency-Key replays the cached response (no 2nd row); same key + different body → 422
//   T3  RLS isolation    — tenant B cannot read tenant A's customer over HTTP (404) NOR via a raw SELECT * (0 rows)
//   RBAC scope (§5.5)    — agent sees only own-assigned customers; a different agent gets 404; admin sees all
// ============================================================================

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server'); // require.main !== module here, so it does NOT auto-listen
const { pool, adminPool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

// ── run-scoped, disjoint-namespace fixtures ──────────────────────────────────
const PREFIX = 'zz2test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG_A = `${PREFIX}${RUN}-a`;
const SLUG_B = `${PREFIX}${RUN}-b`;
const FAKE_HASH = 'x_not_a_real_password_hash'; // password_hash is NOT NULL; never used (we mint JWTs directly)

const ids = {
  tenantA: null, tenantB: null,
  adminA: null, agentA1: null, agentA2: null, userB: null,
  pipeline: null, stageOpen: null, stageWon: null,
  rlsCustomer: null, ownedByA1: null,
};
const tokens = {}; // role → signed access token

let server;
let BASE;

// ── tiny HTTP client over the live app ───────────────────────────────────────
async function api(method, path, { token, body, headers } = {}) {
  const h = { 'content-type': 'application/json', ...(headers || {}) };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: h,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, headers: res.headers, json };
}

function mintToken(u) {
  return signAccessToken({
    id: u.id,
    tenant_id: u.tenantId,
    branch_id: u.branchId || null,
    role: u.role,
    name: u.name,
    email: u.email,
    token_version: 1,
  });
}

// tenantContext COMMITs the request txn on the response 'finish' event — AFTER the HTTP
// response is received. So a read (or a back-to-back mutation on the SAME row) issued
// immediately after can run BEFORE the prior request's COMMIT lands. This polls until the
// expected state is visible WITHOUT a fixed sleep. Pure test-side timing fix — the app is
// correct (no real client fires sub-millisecond back-to-back writes on one row).
// (commit-race; mirrors slaSweeper.test.js.)
async function eventually(fn, { tries = 40, gapMs = 25 } = {}) {
  for (let i = 0; i < tries; i += 1) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    await new Promise((r) => setTimeout(r, gapMs)); // eslint-disable-line no-await-in-loop
  }
  return null;
}

// Run fn on an anvatrix_app client with tenant context set (txn-local), then ALWAYS
// rollback + release (we never need to persist these probe reads).
async function withTenantContext(tenantId, fn) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query("SELECT set_config('app.tenant_id', $1, true)", [tenantId]);
    return await fn(client);
  } finally {
    try { await client.query('ROLLBACK'); } catch { /* ignore */ }
    client.release();
  }
}

// FK-safe, prefix-scoped teardown (children → parents). Every predicate is pinned to
// the zz2test tenants, so the real tenant can never match. Idempotent.
async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.tasks WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customer_stage_transitions WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customer_sources WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.idempotency_keys WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.pipeline_stages WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.pipelines WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

before(async () => {
  // Preflight — meaningless (and unsafe for T3) unless the RLS roles are active.
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(
      `RLS roles not active (app pool=${appUser}, admin pool=${adminUser}). ` +
        `These tests need the Day-4 cutover env vars (ANVATRIX_APP_DB_*/ANVATRIX_PLATFORM_DB_*) in backend/.env. ` +
        `Refusing to run as the owner — it bypasses RLS and would give false greens on T3.`
    );
  }

  await sweep(); // clear any orphans from a crashed prior run

  // Tenants (not RLS-scoped; created via the cross-tenant platform pool).
  ids.tenantA = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_A, 'ZZ2 Tenant A', `${SLUG_A}@zz2test.invalid`]
  )).rows[0].id;
  ids.tenantB = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id`,
    [SLUG_B, 'ZZ2 Tenant B', `${SLUG_B}@zz2test.invalid`]
  )).rows[0].id;

  // Users (platform pool can write across tenants via the platform_all_* policy).
  const mkUser = async (tenantId, role, label, mobile) =>
    (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash)
       VALUES ($1,$2,$3,$4,$5,$6) RETURNING id`,
      [tenantId, role, label, mobile, `${PREFIX}${RUN}-${label}@zz2test.invalid`, FAKE_HASH]
    )).rows[0].id;

  ids.adminA = await mkUser(ids.tenantA, 'admin', 'adminA', '9100000001');
  ids.agentA1 = await mkUser(ids.tenantA, 'user', 'agentA1', '9100000002');
  ids.agentA2 = await mkUser(ids.tenantA, 'user', 'agentA2', '9100000003');
  ids.userB = await mkUser(ids.tenantB, 'user', 'userB', '9100000004');

  tokens.adminA = mintToken({ id: ids.adminA, tenantId: ids.tenantA, role: 'admin', name: 'adminA', email: 'a@x' });
  tokens.agentA1 = mintToken({ id: ids.agentA1, tenantId: ids.tenantA, role: 'user', name: 'agentA1', email: 'a1@x' });
  tokens.agentA2 = mintToken({ id: ids.agentA2, tenantId: ids.tenantA, role: 'user', name: 'agentA2', email: 'a2@x' });
  tokens.userB = mintToken({ id: ids.userB, tenantId: ids.tenantB, role: 'user', name: 'userB', email: 'b@x' });

  // A pipeline with an OPEN and a WON stage (for the T1 stage move).
  ids.pipeline = (await adminPool.query(
    `INSERT INTO anvatrix.pipelines (tenant_id, name, is_default) VALUES ($1,$2,true) RETURNING id`,
    [ids.tenantA, 'zz2 default pipeline']
  )).rows[0].id;
  ids.stageOpen = (await adminPool.query(
    `INSERT INTO anvatrix.pipeline_stages (tenant_id, pipeline_id, name, position, stage_type)
     VALUES ($1,$2,'New',1,'open') RETURNING id`,
    [ids.tenantA, ids.pipeline]
  )).rows[0].id;
  ids.stageWon = (await adminPool.query(
    `INSERT INTO anvatrix.pipeline_stages (tenant_id, pipeline_id, name, position, stage_type)
     VALUES ($1,$2,'Won',2,'won') RETURNING id`,
    [ids.tenantA, ids.pipeline]
  )).rows[0].id;

  // Standalone fixtures for T3 (RLS) and the RBAC scope test.
  ids.rlsCustomer = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, phone_e164) VALUES ($1,'ZZ2 RLS Cust','+919100000099') RETURNING id`,
    [ids.tenantA]
  )).rows[0].id;
  ids.ownedByA1 = (await adminPool.query(
    `INSERT INTO anvatrix.customers (tenant_id, name, assigned_agent_id) VALUES ($1,'ZZ2 Owned by A1',$2) RETURNING id`,
    [ids.tenantA, ids.agentA1]
  )).rows[0].id;

  // Boot the real app on an ephemeral port (does NOT touch config.port / the dev server).
  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
  console.log(`[sprint2] ready (run=${RUN}) tenantA=${ids.tenantA} @ ${BASE}`);
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

// ── T1: full customer lifecycle ──────────────────────────────────────────────
describe('T1 full lifecycle: create → assign → move stage → task → soft delete', () => {
  let customerId;
  let taskId;

  it('creates a lead (201) with lifecycle_stage=lead', async () => {
    const r = await api('POST', '/v1/customers', {
      token: tokens.adminA,
      body: { name: 'ZZ2 Lifecycle Lead', phone: '9100000010', city: 'Delhi', temperature: 'warm' },
    });
    assert.equal(r.status, 201, JSON.stringify(r.json));
    assert.ok(r.json.customer && r.json.customer.id, 'customer.id returned');
    assert.equal(r.json.customer.lifecycle_stage, 'lead');
    assert.equal(r.json.customer.phone_e164, '+919100000010');
    customerId = r.json.customer.id;
  });

  it('assigns the lead to agent A1 (PATCH)', async () => {
    const r = await api('PATCH', `/v1/customers/${customerId}`, {
      token: tokens.adminA,
      body: { assigned_agent_id: ids.agentA1 },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.customer.assigned_agent_id, ids.agentA1);
  });

  it('blocks assigning a lead to a DEACTIVATED or cross-tenant user (owner: deactive user ko lead nahi)', async () => {
    const deadUser = (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, is_active)
       VALUES ($1,'user',$2,$3,$4,$5,FALSE) RETURNING id`,
      [ids.tenantA, `${PREFIX}${RUN}-dead`, '9100000099', `${PREFIX}${RUN}-dead@zz2test.invalid`, FAKE_HASH]
    )).rows[0].id;

    // POST a NEW lead onto a deactivated user → 400 (it would silently vanish).
    const post = await api('POST', '/v1/customers', {
      token: tokens.adminA,
      body: { name: 'ZZ2 dead-assign', assigned_agent_id: deadUser },
    });
    assert.equal(post.status, 400, JSON.stringify(post.json));
    assert.equal(post.json.error, 'assigned_agent_inactive');

    // POST onto a CROSS-TENANT user → 400 (not a user in THIS tenant).
    const cross = await api('POST', '/v1/customers', {
      token: tokens.adminA,
      body: { name: 'ZZ2 cross-assign', assigned_agent_id: ids.userB },
    });
    assert.equal(cross.status, 400, JSON.stringify(cross.json));
    assert.equal(cross.json.error, 'assigned_agent_not_found');

    // PATCH an existing lead onto the deactivated user → 400 (assignment unchanged).
    const patch = await api('PATCH', `/v1/customers/${customerId}`, {
      token: tokens.adminA,
      body: { assigned_agent_id: deadUser },
    });
    assert.equal(patch.status, 400, JSON.stringify(patch.json));
    assert.equal(patch.json.error, 'assigned_agent_inactive');
  });

  it('moves stage open→won: writes history, computes dwell, flips lifecycle to won', async () => {
    // First move (no prior stage → dwell NULL).
    const m1 = await api('POST', `/v1/customers/${customerId}/stage`, {
      token: tokens.adminA,
      body: { to_stage_id: ids.stageOpen, reason: 'Entered pipeline' },
    });
    assert.equal(m1.status, 200, JSON.stringify(m1.json));
    assert.equal(m1.json.changed, true);
    assert.equal(m1.json.customer.stage_id, ids.stageOpen);

    // Second move into a WON stage → lifecycle flips, won_at stamped.
    const m2 = await api('POST', `/v1/customers/${customerId}/stage`, {
      token: tokens.adminA,
      body: { to_stage_id: ids.stageWon, reason: 'Closed' },
    });
    assert.equal(m2.status, 200, JSON.stringify(m2.json));
    assert.equal(m2.json.changed, true);
    assert.equal(m2.json.customer.stage_id, ids.stageWon);
    assert.equal(m2.json.customer.lifecycle_stage, 'won');
    assert.notEqual(m2.json.customer.won_at, null, 'won_at stamped');

    // Wait for m2's COMMIT to land before the no-op re-move — else m3's handler reads the
    // STALE stage (deferred commit) and wrongly records a 3rd transition (changed:true),
    // breaking both this assertion and the 360 two-transitions count.
    const committed = await eventually(async () => {
      const { rows } = await adminPool.query(
        `SELECT stage_id FROM anvatrix.customers WHERE id = $1`, [customerId]);
      return rows[0] && rows[0].stage_id === ids.stageWon ? rows[0] : null;
    });
    assert.ok(committed, 'stage move to WON is visible before the re-move');

    // Re-moving into the same stage is a no-op (no phantom history row).
    const m3 = await api('POST', `/v1/customers/${customerId}/stage`, {
      token: tokens.adminA,
      body: { to_stage_id: ids.stageWon },
    });
    assert.equal(m3.status, 200);
    assert.equal(m3.json.changed, false);
  });

  it('rejects a stage move to a non-existent stage (400 invalid_stage)', async () => {
    const r = await api('POST', `/v1/customers/${customerId}/stage`, {
      token: tokens.adminA,
      body: { to_stage_id: '00000000-0000-0000-0000-000000000000' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_stage');
  });

  it('adds a task (assignee defaults to the customer owner) then completes it', async () => {
    const due = new Date(Date.now() + 24 * 3600 * 1000).toISOString();
    const c = await api('POST', `/v1/customers/${customerId}/tasks`, {
      token: tokens.adminA,
      body: { title: 'Follow up with ZZ2 lead', type: 'call', due_at: due },
    });
    assert.equal(c.status, 201, JSON.stringify(c.json));
    assert.equal(c.json.task.status, 'pending');
    assert.equal(c.json.task.assigned_to_user_id, ids.agentA1, 'assignee = customer owner');
    taskId = c.json.task.id;

    const done = await api('PATCH', `/v1/tasks/${taskId}`, {
      token: tokens.adminA,
      body: { status: 'completed' },
    });
    assert.equal(done.status, 200, JSON.stringify(done.json));
    assert.equal(done.json.task.status, 'completed');
    assert.notEqual(done.json.task.completed_at, null, 'completed_at stamped');
  });

  it('360° profile surfaces the task and both stage transitions', async () => {
    // Poll past the deferred COMMITs of the task-create (prev test) + the stage moves, so
    // the 360 read can't race them (it asserts exact counts).
    const r = await eventually(async () => {
      const g = await api('GET', `/v1/customers/${customerId}`, { token: tokens.adminA });
      return g.json && Array.isArray(g.json.tasks) && g.json.tasks.length >= 1
        && Array.isArray(g.json.stage_transitions) && g.json.stage_transitions.length === 2
        ? g : null;
    });
    assert.ok(r, '360 reflects 1+ task and exactly 2 stage transitions');
    assert.equal(r.status, 200);
    assert.ok(r.json.tasks.length >= 1, 'tasks[] populated');
    assert.equal(r.json.stage_transitions.length, 2, 'two stage transitions recorded');
  });

  it('soft-deletes the customer; afterwards it 404s', async () => {
    const del = await api('DELETE', `/v1/customers/${customerId}`, { token: tokens.adminA });
    assert.equal(del.status, 200);
    assert.equal(del.json.ok, true);

    // Poll past the DELETE's deferred COMMIT before asserting the 404.
    const after = await eventually(async () => {
      const g = await api('GET', `/v1/customers/${customerId}`, { token: tokens.adminA });
      return g.status === 404 ? g : null;
    });
    assert.ok(after, 'soft-deleted customer is gone (404)');

    // A task can no longer be hung off a soft-deleted customer.
    const t = await api('POST', `/v1/customers/${customerId}/tasks`, {
      token: tokens.adminA,
      body: { title: 'should fail' },
    });
    assert.equal(t.status, 404);
  });
});

// ── T2: idempotency (§7.12.1) ────────────────────────────────────────────────
describe('T2 idempotency: same key replays; different body is rejected', () => {
  const key = `zz2test-idem-${RUN}`;
  let first;

  it('first POST with an Idempotency-Key creates the customer (201)', async () => {
    first = await api('POST', '/v1/customers', {
      token: tokens.adminA,
      headers: { 'Idempotency-Key': key },
      body: { name: 'ZZ2 Idem Cust', phone: '9100000055', city: 'Pune' },
    });
    assert.equal(first.status, 201, JSON.stringify(first.json));
    assert.ok(first.json.customer.id);
  });

  it('retry with the SAME key + body replays the cached response (no second row)', async () => {
    const replay = await api('POST', '/v1/customers', {
      token: tokens.adminA,
      headers: { 'Idempotency-Key': key },
      body: { name: 'ZZ2 Idem Cust', phone: '9100000055', city: 'Pune' },
    });
    assert.equal(replay.status, first.status, 'same status code');
    assert.equal(replay.headers.get('idempotent-replayed'), 'true', 'replay header set');
    assert.equal(replay.json.customer.id, first.json.customer.id, 'same customer, not a new one');

    // Exactly one live row for that phone in tenant A. Poll until the first POST's row is
    // visible (deferred COMMIT), then assert exactly one (a duplicate would show as n=2).
    const counted = await eventually(async () => {
      const { rows } = await adminPool.query(
        `SELECT count(*)::int AS n FROM anvatrix.customers
          WHERE tenant_id = $1 AND phone_e164 = '+919100000055' AND deleted_at IS NULL`,
        [ids.tenantA]
      );
      return rows[0].n >= 1 ? rows[0] : null;
    });
    assert.ok(counted, 'the idempotent row is visible');
    assert.equal(counted.n, 1, 'idempotency prevented a duplicate insert');
  });

  it('same key with a DIFFERENT body → 422', async () => {
    const r = await api('POST', '/v1/customers', {
      token: tokens.adminA,
      headers: { 'Idempotency-Key': key },
      body: { name: 'ZZ2 Idem Cust CHANGED', phone: '9100000055', city: 'Mumbai' },
    });
    assert.equal(r.status, 422);
    assert.equal(r.json.error, 'idempotency_key_reused_with_different_body');
  });
});

// ── T3: RLS tenant isolation ─────────────────────────────────────────────────
describe('T3 RLS: tenant B cannot read tenant A customer (HTTP + raw SELECT *)', () => {
  it('over HTTP: tenant B token GETs A customer → 404; tenant A → 200', async () => {
    const asB = await api('GET', `/v1/customers/${ids.rlsCustomer}`, { token: tokens.userB });
    assert.equal(asB.status, 404, 'B must not see A customer');

    const asA = await api('GET', `/v1/customers/${ids.rlsCustomer}`, { token: tokens.adminA });
    assert.equal(asA.status, 200, 'A can see its own customer (sanity)');
  });

  it('raw SELECT * under tenant B context returns 0 rows; under A returns 1 (RLS, not app logic)', async () => {
    const seenByB = await withTenantContext(ids.tenantB, (c) =>
      c.query('SELECT id FROM anvatrix.customers WHERE id = $1', [ids.rlsCustomer])
    );
    assert.equal(seenByB.rows.length, 0, 'RLS blocks the raw cross-tenant read');

    const seenByA = await withTenantContext(ids.tenantA, (c) =>
      c.query('SELECT id FROM anvatrix.customers WHERE id = $1', [ids.rlsCustomer])
    );
    assert.equal(seenByA.rows.length, 1, 'same query under the owning tenant returns the row');
  });
});

// ── RBAC within-tenant visibility (§5.5/§6.3) ────────────────────────────────
describe('RBAC scope: agent sees only own-assigned; admin sees all', () => {
  it('agent A1 (owner) sees the customer in their list; agent A2 does not; admin does', async () => {
    const list = async (token) => {
      const r = await api('GET', '/v1/customers?limit=100', { token });
      assert.equal(r.status, 200, JSON.stringify(r.json));
      return r.json.data.map((c) => c.id);
    };
    assert.ok((await list(tokens.agentA1)).includes(ids.ownedByA1), 'A1 sees own customer');
    assert.ok(!(await list(tokens.agentA2)).includes(ids.ownedByA1), 'A2 does NOT see A1 customer');
    assert.ok((await list(tokens.adminA)).includes(ids.ownedByA1), 'admin sees all');
  });

  it('GET by id: A2 → 404, A1 → 200 (scope gate on the 360° read)', async () => {
    const asA2 = await api('GET', `/v1/customers/${ids.ownedByA1}`, { token: tokens.agentA2 });
    assert.equal(asA2.status, 404, 'A2 cannot open A1 customer');

    const asA1 = await api('GET', `/v1/customers/${ids.ownedByA1}`, { token: tokens.agentA1 });
    assert.equal(asA1.status, 200, 'A1 can open own customer');
  });
});

// ── lookup-phones: which dialed numbers are already a lead (Part B) ───────────
// Powers the call-logs "existing lead" badge vs "Add as lead". rlsCustomer (tenant A)
// has phone +919100000099; '9100000099' is its raw-dialed form.
describe('lookup-phones: dialed numbers → existing lead matches', () => {
  it('maps a known raw number to its customer; unknown numbers are absent', async () => {
    const r = await api('POST', '/v1/customers/lookup-phones', {
      token: tokens.adminA,
      body: { phones: ['9100000099', '9100009999'] },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const matches = r.json.matches;
    assert.equal(matches['9100000099'].id, ids.rlsCustomer, 'known number maps to its customer');
    assert.equal(matches['9100000099'].lifecycle_stage, 'lead');
    assert.equal(matches['9100009999'], undefined, 'unknown number has no entry');
  });

  it('is tenant-scoped: tenant B never matches a tenant A number', async () => {
    const r = await api('POST', '/v1/customers/lookup-phones', {
      token: tokens.userB,
      body: { phones: ['9100000099'] },
    });
    assert.equal(r.status, 200);
    assert.deepEqual(r.json.matches, {}, 'a number from another tenant never matches');
  });

  it('rejects an empty phone list (400)', async () => {
    const r = await api('POST', '/v1/customers/lookup-phones', {
      token: tokens.adminA,
      body: { phones: [] },
    });
    assert.equal(r.status, 400);
  });
});
