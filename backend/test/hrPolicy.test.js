// ============================================================================
// Phase-4 Day 2 — HR Policy config (GET/PATCH /v1/settings/hr-policy) + the
// corrections_enabled gate on POST /v1/attendance/correction-request.
// ============================================================================
// Drives the REAL Express app over HTTP (authRequired → tenantContext → requireRole → handler).
// Live Neon, zz44test- prefix, FK-safe teardown. Seeds via adminPool; needs NODE_ENV=test
// (`npm test`) so the attendance readLimiter is relaxed. SELF-SKIPS the corrections-gate block
// until attendance_corrections is migrated; the policy GET/PATCH tests run regardless.
//
// Covers (per Day-2 acceptance + R8/R13):
//   - no-op PATCH ({}) → 400 empty_update
//   - changed-fields-only merge: PATCH one key, the rest of tenants.settings is untouched
//   - defaults: a fresh tenant reads today's baseline (corrections on, OT off, auto-approve null)
//   - range validation server-side: cap=0 / window=0 / negative OT cap → 400 invalid_body
//   - role gate: a plain member cannot PATCH (403); can READ (200)
//   - corrections_enabled=false ⇒ create-correction → 403 corrections_disabled (gate)
//   - corrections_enabled=true (baseline/unset) ⇒ create works again

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');

const PREFIX = 'zz44test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const FAKE_HASH = 'x_not_a_real_password_hash';
const TZ = 'Asia/Kolkata';

let server;
let BASE;
let corrReady = false;
let seq = 0;
const ids = { tenant: null, branch: null, admin: null, member: null, shift: null };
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

// tenantContext COMMITs on the response 'finish' event — a chained read can race it. Poll
// adminPool (sees only committed rows) so a follow-up never reads a half-committed write.
async function eventually(fn, tries = 60, gapMs = 20) {
  for (let i = 0; i < tries; i += 1) {
    const v = await fn(); // eslint-disable-line no-await-in-loop
    if (v) return v;
    await new Promise((r) => setTimeout(r, gapMs)); // eslint-disable-line no-await-in-loop
  }
  return null;
}

// Read the raw settings JSON for assertions about which keys were (un)touched.
async function rawSettings() {
  const { rows } = await adminPool.query(
    'SELECT settings FROM anvatrix.tenants WHERE id = $1', [ids.tenant]
  );
  return rows[0].settings || {};
}

async function mkUser({ role = 'user', branchId } = {}) {
  seq += 1;
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.users
       (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_active)
     VALUES ($1,$2,$3,$4,$5,$6,$7,TRUE,TRUE) RETURNING id`,
    [ids.tenant, branchId ?? null, role, `${SLUG}-u${seq}`, `9440${String(seq).padStart(6, '0')}`,
     `${SLUG}-u${seq}@zz44.invalid`, FAKE_HASH]
  )).rows[0].id;
  const token = signAccessToken({
    id, tenant_id: ids.tenant, branch_id: branchId ?? null, role,
    name: `u${seq}`, email: `${SLUG}-u${seq}@zz44.invalid`, token_version: 1,
  });
  return { id, token };
}

// A completed record (in 09:00 / out 17:00 local) `daysAgo` days back; returns numeric id.
async function mkRecord(userId, daysAgo = 1) {
  const r = (await adminPool.query(
    `INSERT INTO anvatrix.attendance_records
       (tenant_id, user_id, branch_id, shift_id, attendance_date, punch_in_at, punch_out_at, status, worked_minutes)
     VALUES ($1,$2,$3,$4,
       ((now() AT TIME ZONE $5)::date - make_interval(days => $6)),
       (((now() AT TIME ZONE $5)::date - make_interval(days => $6)) + time '09:00') AT TIME ZONE $5,
       (((now() AT TIME ZONE $5)::date - make_interval(days => $6)) + time '17:00') AT TIME ZONE $5,
       'present', 420)
     RETURNING id::text AS id`,
    [ids.tenant, userId, ids.branch, ids.shift, TZ, daysAgo]
  )).rows[0];
  return Number(r.id);
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inT = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  for (const t of ['notifications', 'device_tokens', 'attendance_corrections',
    'attendance_records', 'users', 'shifts', 'branches']) {
    // some tables may not exist on an un-migrated DB — ignore those.
    await adminPool.query(`DELETE FROM anvatrix.${t} WHERE ${inT}`, like).catch(() => {});
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  await sweep();

  // Seed with one PRE-EXISTING unrelated settings key so the changed-fields-only test can prove
  // the merge never clobbers the rest of the blob.
  ids.tenant = (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, settings)
     VALUES ($1,$2,$3,'{"timezone":"Asia/Kolkata"}'::jsonb) RETURNING id`,
    [SLUG, 'ZZ44 HR Policy', `${SLUG}@zz44.invalid`]
  )).rows[0].id;

  ids.branch = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code, latitude, longitude, timezone)
     VALUES ($1,$2,$3,12.97,77.59,$4) RETURNING id`,
    [ids.tenant, `${SLUG}-br`, 'ZZ44', TZ]
  )).rows[0].id;

  const adminU = await mkUser({ role: 'admin' });
  const memberU = await mkUser({ role: 'user', branchId: ids.branch });
  ids.admin = adminU.id; tokens.admin = adminU.token;
  ids.member = memberU.id; tokens.member = memberU.token;

  // The corrections gate needs a shift + record + the corrections table. Skip just that block if
  // the Phase-3 attendance_corrections table isn't migrated on this DB. Phase-4 Day-5 also requires
  // the additive `reason_category` column (create-correction now INSERTs it), so gate on both.
  const corrTable = (await adminPool.query(
    "SELECT to_regclass('anvatrix.attendance_corrections') AS t"
  )).rows[0].t != null;
  corrReady = corrTable && (await adminPool.query(
    "SELECT 1 FROM information_schema.columns WHERE table_schema='anvatrix' AND table_name='attendance_corrections' AND column_name='reason_category'"
  )).rowCount > 0;
  if (corrReady) {
    ids.shift = (await adminPool.query(
      `INSERT INTO anvatrix.shifts (tenant_id, name, start_time, end_time)
       VALUES ($1,$2,'09:00','17:00') RETURNING id`,
      [ids.tenant, `${SLUG}-shift`]
    )).rows[0].id;
  }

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

// ── GET: defaults reproduce today's baseline ──────────────────────────────────
describe('GET /v1/settings/hr-policy — defaults', () => {
  it('a fresh tenant reads the baseline (corrections on, OT off, auto-approve null)', async () => {
    const r = await api('GET', '/v1/settings/hr-policy', { token: tokens.admin });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    const p = r.json.hr_policy;
    assert.equal(p.corrections_enabled, true, 'baseline: corrections ON');
    assert.equal(p.correction_max_per_month, 5);
    assert.equal(p.correction_window_days, 7);
    assert.equal(p.correction_auto_approve_max_min, null, 'auto-approve ships UNSET/off');
    assert.equal(p.overtime_enabled, false);
    assert.equal(p.overtime_threshold_min, null);
    assert.equal(p.overtime_pre_approval, false);
    assert.equal(p.overtime_monthly_cap_hours, null);
    assert.equal(p.compoff_enabled, false);
    assert.equal(p.photo_punch_enabled, true);
    assert.equal(p.daily_wage_basis_default, 'calendar_days');
  });
  it('a plain member can READ the policy (employee CTA reads corrections_enabled)', async () => {
    const r = await api('GET', '/v1/settings/hr-policy', { token: tokens.member });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.hr_policy.corrections_enabled, true);
  });
  it('no token → 401', async () => {
    assert.equal((await api('GET', '/v1/settings/hr-policy')).status, 401);
  });
});

// ── PATCH: empty / changed-fields-only / role gate ────────────────────────────
describe('PATCH /v1/settings/hr-policy — merge + role gate', () => {
  it('empty body → 400 empty_update (no-op PATCH is rejected)', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', { token: tokens.admin, body: {} });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'empty_update');
  });

  it('a plain member CANNOT write → 403', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.member, body: { overtime_enabled: true },
    });
    assert.equal(r.status, 403);
  });

  it('changed-fields-only: PATCH one key leaves the rest of tenants.settings untouched', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { overtime_enabled: true, overtime_threshold_min: 60 },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.hr_policy.overtime_enabled, true);
    assert.equal(r.json.hr_policy.overtime_threshold_min, 60);
    // Other HR keys still read their defaults (only the two changed keys were written).
    assert.equal(r.json.hr_policy.corrections_enabled, true);
    assert.equal(r.json.hr_policy.compoff_enabled, false);

    // Raw blob: the pre-existing unrelated key survives; only the two keys were added.
    const seen = await eventually(async () => {
      const s = await rawSettings();
      return (s.overtime_enabled === true && s.overtime_threshold_min === 60) ? s : null;
    });
    assert.ok(seen, 'patch committed');
    assert.equal(seen.timezone, 'Asia/Kolkata', 'unrelated settings key untouched');
    assert.equal(seen.corrections_enabled, undefined, 'unchanged HR keys NOT written (stay unset → default)');
  });

  it('a second PATCH merges without clobbering the first', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { compoff_enabled: true },
    });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.hr_policy.compoff_enabled, true);
    assert.equal(r.json.hr_policy.overtime_enabled, true, 'earlier change preserved');
    const seen = await eventually(async () => {
      const s = await rawSettings();
      return (s.compoff_enabled === true && s.overtime_enabled === true) ? s : null;
    });
    assert.ok(seen, 'both keys coexist in the blob');
  });

  it('nullable key: auto-approve can be set then cleared (null → off)', async () => {
    const set = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { correction_auto_approve_max_min: 10 },
    });
    assert.equal(set.status, 200, JSON.stringify(set.json));
    assert.equal(set.json.hr_policy.correction_auto_approve_max_min, 10);
    const clear = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { correction_auto_approve_max_min: null },
    });
    assert.equal(clear.status, 200, JSON.stringify(clear.json));
    assert.equal(clear.json.hr_policy.correction_auto_approve_max_min, null, 'null clears → off');
  });
});

// ── PATCH: server-side range validation (R13) ─────────────────────────────────
describe('PATCH /v1/settings/hr-policy — range validation', () => {
  it('cap=0 → 400 invalid_body (R13: cap=0 would brick self-corrections)', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { correction_max_per_month: 0 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('window=0 → 400 invalid_body', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { correction_window_days: 0 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('negative OT monthly cap → 400 invalid_body', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { overtime_monthly_cap_hours: -1 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('negative OT threshold → 400 invalid_body', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { overtime_threshold_min: -5 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('unknown key → 400 (strict schema)', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { late_fine_per_day: 50 },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
  it('bad daily_wage_basis_default → 400', async () => {
    const r = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { daily_wage_basis_default: 'lunar_cycle' },
    });
    assert.equal(r.status, 400);
    assert.equal(r.json.error, 'invalid_body');
  });
});

// ── corrections_enabled gate on create-correction (R8) ────────────────────────
describe('corrections_enabled gate — POST /v1/attendance/correction-request', () => {
  it('corrections_enabled=false ⇒ create → 403 corrections_disabled', async (t) => {
    if (!corrReady) return t.skip('attendance_corrections not migrated');
    const recId = await mkRecord(ids.member, 1);

    // Turn corrections OFF via the HR-policy endpoint, then attempt to create.
    const off = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { corrections_enabled: false },
    });
    assert.equal(off.status, 200, JSON.stringify(off.json));
    // wait for the deferred commit so the gate sees the new flag.
    await eventually(async () => {
      const s = await rawSettings();
      return s.corrections_enabled === false ? s : null;
    });

    const blocked = await api('POST', '/v1/attendance/correction-request', {
      token: tokens.member,
      body: { attendance_record_id: recId, requested_punch_in_at: isoDaysAgo(1, 10), reason_category: 'forgot_punch', reason: 'forgot to punch on time' },
    });
    assert.equal(blocked.status, 403, JSON.stringify(blocked.json));
    assert.equal(blocked.json.error, 'corrections_disabled');
  });

  it('corrections_enabled=true (re-enabled) ⇒ create works again', async (t) => {
    if (!corrReady) return t.skip('attendance_corrections not migrated');
    const recId = await mkRecord(ids.member, 2);

    const on = await api('PATCH', '/v1/settings/hr-policy', {
      token: tokens.admin, body: { corrections_enabled: true },
    });
    assert.equal(on.status, 200, JSON.stringify(on.json));
    await eventually(async () => {
      const s = await rawSettings();
      return s.corrections_enabled === true ? s : null;
    });

    const ok = await api('POST', '/v1/attendance/correction-request', {
      token: tokens.member,
      body: { attendance_record_id: recId, requested_punch_in_at: isoDaysAgo(2, 10), reason_category: 'forgot_punch', reason: 'forgot to punch on time' },
    });
    assert.equal(ok.status, 201, JSON.stringify(ok.json));
    assert.ok(ok.json.id, 'a correction row was created');
  });
});

// A corrected punch-in time `daysAgo` days back at `hour`:00 local, as an ISO offset string.
function isoDaysAgo(daysAgo, hour) {
  const now = new Date();
  const d = new Date(now.getTime() - daysAgo * 86400000);
  // IST is +05:30 (TZ const); build a wall-clock IST time so it lands inside the window + past.
  const y = d.getUTCFullYear();
  const m = String(d.getUTCMonth() + 1).padStart(2, '0');
  const day = String(d.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${day}T${String(hour).padStart(2, '0')}:00:00+05:30`;
}
