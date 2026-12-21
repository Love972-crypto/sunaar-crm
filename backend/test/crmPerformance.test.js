// ============================================================================
// CRM performance — leaderboard, daily report, one CRM user's dashboard (21-Dec-2026) — tests.
// ============================================================================
// Real app + database, RLS roles active. One small lead book is built for two CRM users and every
// number the owner asked for is checked against it:
//   • connected = a call with talk time; a 0-second call is "dialled, not connected";
//   • an open lead with no outgoing call is "never called" (a missed incoming call does not count);
//   • leads that arrived yesterday / today and how many of those were called;
//   • first calls vs follow-up calls on a day; follow-up tasks due / done / overdue;
//   • owner/admin see everybody; a CRM user sees ONLY their own row and dashboard, no rank, no CSV;
//   • another company sees nothing;
//   • GET /v1/customers?call_state= lists exactly the leads behind the two unconnected numbers.
//
// SELF-SKIPS until db/migrate-lead-conversions.sql has run. Only `zzcp-` rows are created.

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const app = require('../src/server');
const { adminPool, pool } = require('../src/db');
const { signAccessToken } = require('../src/middleware/auth');
const { addDays, monthRange, isRealYmd, rankRows, dropIdleOverseers, buildDailyCsv, hhmmss } = require('../src/services/crmPerformance');

const PREFIX = 'zzcp-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SKIP = 'lead_conversions not migrated yet — run: npm run migrate:all';
const TZ = 'Asia/Kolkata';
const ids = {};
const tokens = {};
const lead = {};
let server;
let BASE;
let ready = false;
let TODAY;
// Every call created below, so the month figures can be worked out for whatever day this runs on.
const CALLS = [];

async function api(method, path, { token } = {}) {
  const h = { 'content-type': 'application/json' };
  if (token) h.authorization = `Bearer ${token}`;
  const res = await fetch(`${BASE}${path}`, { method, headers: h });
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = text; } }
  return { status: res.status, json, text, headers: res.headers };
}

const mint = (id, tenantId, role) => signAccessToken({
  id, tenant_id: tenantId, branch_id: null, role, name: role, email: `${role}@x`, token_version: 1,
});

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = `tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)`;
  await adminPool.query(`DELETE FROM anvatrix.call_logs WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tasks WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers WHERE ${inZz}`, like); // cascades conversions
  await adminPool.query(`DELETE FROM anvatrix.users WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.branches WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.tenants WHERE slug LIKE $1`, like);
}

// Noon, `daysAgo` days before today, on the workspace's own calendar.
const noon = (daysAgo) => `${addDays(TODAY, -daysAgo)}T12:00:00+05:30`;

describe('helpers', () => {
  it('a team report leaves out an owner/admin/manager with nothing to show, never a CRM user', () => {
    const z = { bills: 0, calls: 0, open_leads: 0, incentive_amount: 0, followups_overdue: 0 };
    const kept = dropIdleOverseers([
      { name: 'Owner', role: 'super_admin', ...z },
      { name: 'Owner with only a task of their own', role: 'super_admin', ...z, followups_overdue: 1 },
      { name: 'Idle manager', role: 'manager', ...z, rank: 4 },
      { name: 'Manager with a lead', role: 'manager', ...z, open_leads: 1 },
      { name: 'Admin who called', role: 'admin', ...z, calls: 2 },
      { name: 'Idle CRM user', role: 'user', ...z },
    ]).map((r) => r.name);
    assert.deepEqual(kept, ['Manager with a lead', 'Admin who called', 'Idle CRM user']);
  });

  it('real calendar days only', () => {
    assert.equal(isRealYmd('2026-02-28'), true);
    assert.equal(isRealYmd('2026-02-30'), false);
    assert.equal(isRealYmd('2026-13-01'), false);
    assert.equal(isRealYmd('21-12-2026'), false);
  });

  it('month range and day arithmetic cross month and year ends', () => {
    assert.deepEqual(monthRange('2026-02'), { from: '2026-02-01', to: '2026-02-28' });
    assert.deepEqual(monthRange('2028-02'), { from: '2028-02-01', to: '2028-02-29' });
    assert.equal(addDays('2026-01-01', -1), '2025-12-31');
    assert.equal(addDays('2026-12-31', 1), '2027-01-01');
  });

  it('rank: bills first, then connected calls, then name', () => {
    const r = rankRows([
      { name: 'B', bills: 2, connected_calls: 1 },
      { name: 'A', bills: 2, connected_calls: 1 },
      { name: 'C', bills: 2, connected_calls: 9 },
      { name: 'D', bills: 5, connected_calls: 0 },
    ]);
    assert.deepEqual(r.map((x) => `${x.rank}${x.name}`), ['1D', '2C', '3A', '4B']);
  });

  it('daily CSV: one line per person, quoted, talk time as hh:mm:ss', () => {
    assert.equal(hhmmss(3725), '01:02:05');
    const csv = buildDailyCsv('2026-12-21', [{ name: '=Riya "R"', emp_code: 'E-1', talk_seconds: 65, calls: 3 }]);
    const lines = csv.replace(/^\uFEFF/, '').trim().split('\r\n');
    assert.equal(lines.length, 2);
    assert.ok(lines[0].startsWith('"Date","CRM user","Emp code","New leads"'));
    assert.ok(lines[1].includes('"\'=Riya ""R"""'));
    assert.ok(lines[1].includes('"00:01:05"'));
  });
});

before(async () => {
  ready = (await adminPool.query(`SELECT to_regclass('anvatrix.lead_conversions') AS t`)).rows[0].t != null;
  if (!ready) return;
  const appUser = (await pool.query('SELECT current_user AS u')).rows[0].u;
  const adminUser = (await adminPool.query('SELECT current_user AS u')).rows[0].u;
  if (appUser !== 'anvatrix_app' || adminUser !== 'anvatrix_platform_app') {
    throw new Error(`RLS roles not active (app=${appUser}, admin=${adminUser}).`);
  }
  await sweep();
  TODAY = (await adminPool.query(`SELECT to_char(now() AT TIME ZONE $1, 'YYYY-MM-DD') AS d`, [TZ])).rows[0].d;

  const mkTenant = async (label) => (await adminPool.query(
    `INSERT INTO anvatrix.tenants (slug, name, billing_email, industry) VALUES ($1,$2,$3,$4) RETURNING id`,
    [`${PREFIX}${RUN}-${label}`, `ZZCP ${label}`, `${PREFIX}${RUN}-${label}@zzcp.invalid`, 'real_estate'],
  )).rows[0].id;
  ids.tenantA = await mkTenant('a');
  ids.tenantB = await mkTenant('b');

  let n = 0;
  const mkUser = async (tenant, role, label, crm) => {
    n += 1;
    return (await adminPool.query(
      `INSERT INTO anvatrix.users (tenant_id, role, name, mobile, email, password_hash, emp_code, is_crm_user)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING id`,
      [tenant, role, `ZZCP ${label}`, `94${String(Date.now() % 1e6).padStart(6, '0')}${String(n).padStart(2, '0')}`,
       `${PREFIX}${RUN}-${label}@zzcp.invalid`, 'x_not_a_real_password_hash', `ZC-${label}`, crm],
    )).rows[0].id;
  };
  ids.owner = await mkUser(ids.tenantA, 'super_admin', 'Owner', false);
  ids.admin = await mkUser(ids.tenantA, 'admin', 'Admin', false);
  ids.manager = await mkUser(ids.tenantA, 'manager', 'Manager', true);
  ids.riya = await mkUser(ids.tenantA, 'user', 'Riya', true);
  ids.karan = await mkUser(ids.tenantA, 'user', 'Karan', true);
  ids.ownerB = await mkUser(ids.tenantB, 'super_admin', 'OwnerB', false);

  let seq = 0;
  const mkLead = async (key, agent, { age, stage = 'lead', followUp = false }) => {
    seq += 1;
    lead[key] = (await adminPool.query(
      `INSERT INTO anvatrix.customers
         (tenant_id, name, phone_e164, assigned_agent_id, lifecycle_stage, created_at, next_follow_up_at)
       VALUES ($1,$2,$3,$4,$5,$6::timestamptz,$7::timestamptz) RETURNING id`,
      [ids.tenantA, `ZZCP ${key}`, `+9197${String(Date.now() % 1e5).padStart(5, '0')}${String(seq).padStart(3, '0')}`,
       agent, stage, noon(age), followUp ? noon(-1) : null])).rows[0].id;
  };
  let callSeq = 0;
  const mkCall = async (agent, leadKey, { age, type = 'outgoing', secs = 0 }) => {
    callSeq += 1;
    CALLS.push({ agent, leadKey, age, type, secs });
    await adminPool.query(
      `INSERT INTO anvatrix.call_logs
         (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id, call_type, occurred_at, duration_seconds)
       VALUES ($1,$2,$3,'zzcp-device',$4,$5,$6::timestamptz + make_interval(mins => $7),$8)`,
      [ids.tenantA, agent, leadKey ? lead[leadKey] : null, `zzcp-${RUN}-${callSeq}`, type, noon(age), callSeq, secs]);
  };
  const mkTask = async (agent, leadKey, { dueAge, createdAge, status = 'pending', doneAge = null, dueLate = false }) => {
    await adminPool.query(
      `INSERT INTO anvatrix.tasks (tenant_id, assigned_to_user_id, customer_id, due_at, status, type, title, completed_at, created_at)
       VALUES ($1,$2,$3,$4::timestamptz,$5,'call','ZZCP follow-up',$6::timestamptz,$7::timestamptz)`,
      // `dueLate`: the last minute of that day, so "due today" is not yet overdue whenever this runs.
      [ids.tenantA, agent, lead[leadKey], dueLate ? noon(dueAge).replace('T12:00:00', 'T23:59:30') : noon(dueAge),
       status, doneAge == null ? null : noon(doneAge), noon(createdAge)]);
  };

  // ── Riya's book ──
  await mkLead('L1', ids.riya, { age: 10 });                              // never called, waiting 10 days
  await mkLead('L2', ids.riya, { age: 10, stage: 'opportunity' });        // dialled once, nobody picked up
  await mkLead('L3', ids.riya, { age: 10, stage: 'opportunity', followUp: true }); // connected earlier; called again today
  await mkLead('L4', ids.riya, { age: 1, stage: 'opportunity' });         // arrived yesterday, first call today, connected
  await mkLead('L5', ids.riya, { age: 1 });                               // arrived yesterday, not called
  await mkLead('L6', ids.riya, { age: 0, stage: 'opportunity' });         // arrived today, dialled, not picked up
  await mkLead('L7', ids.riya, { age: 10, stage: 'won' });                // closed — not an open lead
  await mkLead('L8', ids.riya, { age: 2, stage: 'opportunity' });         // the customer called back and they talked
  await mkLead('L9', ids.riya, { age: 2 });                               // only a missed incoming call
  await mkCall(ids.riya, 'L2', { age: 5, secs: 0 });
  await mkCall(ids.riya, 'L3', { age: 3, secs: 40 });
  await mkCall(ids.riya, 'L8', { age: 1, type: 'incoming', secs: 15 });
  await mkCall(ids.riya, 'L9', { age: 1, type: 'missed' });
  // today:
  await mkCall(ids.riya, 'L3', { age: 0, secs: 20 });   // follow-up call
  await mkCall(ids.riya, 'L4', { age: 0, secs: 30 });   // first call, connected
  await mkCall(ids.riya, 'L6', { age: 0, secs: 0 });    // first call, not connected
  await mkCall(ids.riya, null, { age: 0, secs: 10 });   // a number that is not a lead
  await mkTask(ids.riya, 'L3', { dueAge: 0, createdAge: 3, status: 'completed', doneAge: 0 });
  await mkTask(ids.riya, 'L1', { dueAge: 2, createdAge: 5 });                      // overdue
  await mkTask(ids.riya, 'L5', { dueAge: 0, createdAge: 0, dueLate: true });       // due today, still open
  await mkTask(ids.riya, 'L5', { dueAge: 0, createdAge: 0, status: 'cancelled' }); // ignored

  // ── Karan's book ──
  await mkLead('K1', ids.karan, { age: 10, stage: 'opportunity' });       // Riya once spoke to this one
  await mkLead('K2', ids.karan, { age: 1 });                              // arrived yesterday, never called
  await mkLead('K3', ids.karan, { age: 0, stage: 'won' });                // the bill below
  await mkCall(ids.riya, 'K1', { age: 4, secs: 20 });

  ids.chk = (await adminPool.query(
    `INSERT INTO anvatrix.branches (tenant_id, name, code) VALUES ($1,$2,$3) RETURNING id`,
    [ids.tenantA, `ZZCP Chandigarh ${RUN}`, `ZCP${RUN}`.toUpperCase()])).rows[0].id;
  await adminPool.query(
    `INSERT INTO anvatrix.lead_conversions
       (tenant_id, customer_id, branch_id, showroom_name, conversion_type, store_customer_id, customer_mobile,
        kitty_entries, kitty_amount, invoices, purchase_amount, bill_date, agent_id, recorded_by)
     VALUES ($1,$2,$3,'ZZCP Chandigarh','purchase','ZC-001','9220595959','[]'::jsonb,0,$4::jsonb,50000,$5::date,$6,$6)`,
    [ids.tenantA, lead.K3, ids.chk, JSON.stringify([{ number: 'ZC-INV-1', amount: 50000 }]), TODAY, ids.karan]);

  tokens.owner = mint(ids.owner, ids.tenantA, 'super_admin');
  tokens.admin = mint(ids.admin, ids.tenantA, 'admin');
  tokens.manager = mint(ids.manager, ids.tenantA, 'manager');
  tokens.riya = mint(ids.riya, ids.tenantA, 'user');
  tokens.karan = mint(ids.karan, ids.tenantA, 'user');
  tokens.ownerB = mint(ids.ownerB, ids.tenantB, 'super_admin');

  await new Promise((resolve) => { server = app.listen(0, resolve); });
  BASE = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  try {
    if (server) await new Promise((resolve) => server.close(resolve));
    await new Promise((r) => setTimeout(r, 300));
    if (ready) await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

const row = (list, id) => list.find((a) => a.agent_id === id);

describe('GET /v1/crm-performance/user/:id — one CRM user\'s dashboard', () => {
  it('the lead book: stages, connected, never called, dialled-not-connected, how long waiting', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.equal(r.json.date, TODAY);
    assert.equal(r.json.user.name, 'ZZCP Riya');
    const b = r.json.book;
    assert.equal(b.leads_total, 9);
    assert.equal(b.open_leads, 8);                 // everything but the won one
    assert.equal(b.stage_lead, 3);                 // L1 L5 L9
    assert.equal(b.stage_opportunity, 5);          // L2 L3 L4 L6 L8
    assert.equal(b.stage_won, 1);
    assert.equal(b.connected_leads, 3);            // L3, L4, and L8 (the customer rang back)
    assert.equal(b.never_called, 3);               // L1, L5, L9 — a missed incoming call is not a call made
    assert.equal(b.not_connected, 2);              // L2, L6 — 0-second calls
    assert.deepEqual([b.wait_today, b.wait_1_3, b.wait_4_7, b.wait_8_plus], [1, 2, 0, 2]);
    assert.equal(b.oldest_wait_days, 10);
    assert.equal(b.no_follow_up, 7);               // only L3 has a next follow-up
  });

  it('leads that arrived today / yesterday, and how many of those were called', async (t) => {
    if (!ready) return t.skip(SKIP);
    const b = (await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.owner })).json.book;
    assert.deepEqual([b.new_today, b.new_today_called, b.new_today_connected], [1, 1, 0]);             // L6
    assert.deepEqual([b.new_yesterday, b.new_yesterday_called, b.new_yesterday_connected], [2, 1, 1]); // L4, L5
  });

  it('the day\'s phone work: first calls vs follow-up calls, connects, talk time', async (t) => {
    if (!ready) return t.skip(SKIP);
    const d = (await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.owner })).json.day;
    assert.equal(d.calls, 4);
    assert.equal(d.outgoing, 4);
    assert.equal(d.connected_calls, 3);            // 20s + 30s + the unknown number's 10s
    assert.equal(d.talk_seconds, 60);
    assert.equal(d.leads_called, 3);               // L3 L4 L6
    assert.equal(d.leads_connected, 2);            // L3 L4
    assert.equal(d.first_call_leads, 2);           // L4 L6 — never called before today
    assert.equal(d.followup_calls, 1);             // L3 — called on an earlier day too
    assert.equal(d.followup_leads, 1);
    assert.equal(d.unmatched_calls, 1);
  });

  it('follow-up tasks: due today, done, overdue — a cancelled one is ignored', async (t) => {
    if (!ready) return t.skip(SKIP);
    const d = (await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.owner })).json.day;
    assert.equal(d.followups_due, 2);
    assert.equal(d.followups_due_done, 1);
    assert.equal(d.followups_done, 1);
    assert.equal(d.followups_set, 1);
    assert.equal(d.followups_overdue, 1);
  });

  it('a past date shows that day\'s work; the 7-day series has every day', async (t) => {
    if (!ready) return t.skip(SKIP);
    const y = addDays(TODAY, -1);
    const r = await api('GET', `/v1/crm-performance/user/${ids.riya}?date=${y}`, { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.equal(r.json.date, y);
    assert.equal(r.json.day.calls, 2);             // the incoming 15s and the missed one
    assert.equal(r.json.day.connected_calls, 1);
    assert.equal(r.json.day.outgoing, 0);
    assert.equal(r.json.series.length, 7);
    assert.equal(r.json.series[6].day, y);
    assert.equal(r.json.series[6].calls, 2);
    const today = (await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.owner })).json.series;
    // 6 days ago … today: L2 (5 days ago), K1 (4), L3 (3), nothing, two yesterday, four today.
    assert.deepEqual(today.map((s) => s.calls), [0, 1, 1, 1, 0, 2, 4]);
  });

  it('a lead is connected whoever made the call — Karan\'s lead that Riya spoke to', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', `/v1/crm-performance/user/${ids.karan}`, { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.equal(r.json.book.leads_total, 3);
    assert.equal(r.json.book.open_leads, 2);
    assert.equal(r.json.book.connected_leads, 1);  // K1
    assert.equal(r.json.book.never_called, 1);     // K2
    assert.equal(r.json.day.calls, 0);             // Karan himself made none
    assert.equal(r.json.month.bills, 1);
    assert.equal(r.json.month.incentive_amount, 50);
  });

  it('everyone may read their own; only owner/admin may read someone else\'s', async (t) => {
    if (!ready) return t.skip(SKIP);
    const me = await api('GET', '/v1/crm-performance/user/me', { token: tokens.riya });
    assert.equal(me.status, 200);
    assert.equal(me.json.user.agent_id, ids.riya);
    assert.equal(me.json.book.never_called, 3);
    assert.equal((await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.riya })).status, 200);
    assert.equal((await api('GET', `/v1/crm-performance/user/${ids.karan}`, { token: tokens.riya })).status, 403);
    assert.equal((await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.manager })).status, 403);
    assert.equal((await api('GET', `/v1/crm-performance/user/${ids.riya}`)).status, 401);
  });

  it('bad input is refused; another company cannot open the person', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/crm-performance/user/not-a-uuid', { token: tokens.owner })).status, 400);
    assert.equal((await api('GET', `/v1/crm-performance/user/${ids.riya}?date=2026-02-30`, { token: tokens.owner })).status, 400);
    const future = await api('GET', `/v1/crm-performance/user/${ids.riya}?date=${addDays(TODAY, 2)}`, { token: tokens.owner });
    assert.equal(future.status, 400);
    assert.equal(future.json.error, 'date_in_future');
    assert.equal((await api('GET', `/v1/crm-performance/user/${ids.riya}`, { token: tokens.ownerB })).status, 404);
  });
});

describe('GET /v1/crm-performance — the month\'s leaderboard', () => {
  it('ranks by bills, then connected calls; carries calls and the unconnected piles', async (t) => {
    if (!ready) return t.skip(SKIP);
    const month = TODAY.slice(0, 7);
    const r = await api('GET', '/v1/crm-performance', { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.equal(r.json.scope, 'all');
    assert.equal(r.json.month, month);
    // The two people who work leads, and nobody else: the owner and admin are not CRM users, and
    // the manager — flagged as a CRM user but with no lead, call, follow-up or bill — is a row of
    // zeros that a team report leaves out.
    assert.deepEqual(r.json.agents.map((a) => a.name), ['ZZCP Karan', 'ZZCP Riya']);
    assert.deepEqual(r.json.agents.map((a) => a.rank), [1, 2]);

    const karan = row(r.json.agents, ids.karan);
    assert.equal(karan.bills, 1);
    assert.equal(karan.incentive_amount, 50);
    assert.equal(karan.never_called, 1);

    // Riya's month, worked out from the calls made above (they may straddle a month end).
    const mine = CALLS.filter((c) => c.agent === ids.riya && addDays(TODAY, -c.age).startsWith(month));
    const talking = (c) => ['incoming', 'outgoing'].includes(c.type) && c.secs > 0;
    const riya = row(r.json.agents, ids.riya);
    assert.equal(riya.bills, 0);
    assert.equal(riya.calls, mine.length);
    assert.equal(riya.outgoing, mine.filter((c) => c.type === 'outgoing').length);
    assert.equal(riya.connected_calls, mine.filter(talking).length);
    assert.equal(riya.talk_seconds, mine.filter(talking).reduce((n, c) => n + c.secs, 0));
    assert.equal(riya.leads_connected, new Set(mine.filter((c) => talking(c) && c.leadKey).map((c) => c.leadKey)).size);
    assert.equal(riya.open_leads, 8);
    assert.equal(riya.never_called, 3);
    assert.equal(riya.not_connected, 2);
    assert.equal(riya.followups_done, 1);

    assert.equal(r.json.agents.some((a) => a.agent_id === ids.manager), false);
    assert.equal(r.json.totals.never_called, 4);
    assert.equal(r.json.totals.bills, 1);
  });

  it('an admin sees the same board; a month with nothing is all zeros', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/crm-performance', { token: tokens.admin })).json.agents.length, 2);
    const old = await api('GET', '/v1/crm-performance?month=2020-01', { token: tokens.owner });
    assert.equal(old.status, 200);
    assert.equal(old.json.totals.calls, 0);
    assert.equal(old.json.totals.bills, 0);
    assert.equal(old.json.totals.never_called, 4); // the lead book is "now", whatever month is shown
    assert.equal((await api('GET', '/v1/crm-performance?month=2026-13', { token: tokens.owner })).status, 400);
  });

  it('a CRM user sees only their own row — no rank, no totals, nobody else', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/crm-performance', { token: tokens.riya });
    assert.equal(r.status, 200);
    assert.equal(r.json.scope, 'mine');
    assert.equal(r.json.agents.length, 1);
    assert.equal(r.json.agents[0].agent_id, ids.riya);
    assert.equal(r.json.agents[0].rank, null);
    assert.equal(r.json.totals, null);
    assert.equal(r.text.includes(ids.karan), false);
    assert.equal(r.text.includes('ZZCP Karan'), false);
    const m = await api('GET', '/v1/crm-performance', { token: tokens.manager });
    assert.equal(m.json.scope, 'mine');
    assert.deepEqual(m.json.agents.map((a) => a.agent_id), [ids.manager]);
  });

  it('needs a login; another company sees none of it', async (t) => {
    if (!ready) return t.skip(SKIP);
    assert.equal((await api('GET', '/v1/crm-performance')).status, 401);
    const b = await api('GET', '/v1/crm-performance', { token: tokens.ownerB });
    assert.equal(b.status, 200);
    assert.equal(b.text.includes('ZZCP Riya'), false);
    assert.equal(b.json.totals.never_called, 0);
  });
});

describe('GET /v1/crm-performance/daily — the daily report', () => {
  it('one row per CRM user, the biggest unconnected pile first', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/crm-performance/daily', { token: tokens.owner });
    assert.equal(r.status, 200);
    assert.equal(r.json.date, TODAY);
    assert.deepEqual(r.json.agents.map((a) => a.name), ['ZZCP Riya', 'ZZCP Karan']);
    const riya = row(r.json.agents, ids.riya);
    assert.deepEqual(
      [riya.new_today, riya.new_today_called, riya.calls, riya.connected_calls, riya.talk_seconds,
       riya.first_call_leads, riya.followup_calls, riya.followups_due, riya.followups_due_done,
       riya.followups_overdue, riya.never_called, riya.not_connected],
      [1, 1, 4, 3, 60, 2, 1, 2, 1, 1, 3, 2],
    );
    assert.equal(r.json.totals.calls, 4);
    assert.equal(r.json.totals.new_today, 2); // Riya's L6 and Karan's K3
  });

  it('the CSV is the same rows, owner/admin only', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/crm-performance/daily?format=csv', { token: tokens.admin });
    assert.equal(r.status, 200);
    assert.match(r.headers.get('content-type'), /text\/csv/);
    assert.match(r.headers.get('content-disposition'), new RegExp(`crm-daily-report-${TODAY}\\.csv`));
    const lines = r.text.replace(/^\uFEFF/, '').trim().split('\r\n');
    assert.equal(lines.length, 3);
    assert.ok(lines[1].startsWith(`"${TODAY}","ZZCP Riya","ZC-Riya","1","1","0","4","4","3","00:01:00"`));
    assert.equal((await api('GET', '/v1/crm-performance/daily?format=csv', { token: tokens.riya })).status, 403);
  });

  it('a CRM user gets their own day only; bad dates are refused', async (t) => {
    if (!ready) return t.skip(SKIP);
    const r = await api('GET', '/v1/crm-performance/daily', { token: tokens.karan });
    assert.equal(r.status, 200);
    assert.equal(r.json.scope, 'mine');
    assert.deepEqual(r.json.agents.map((a) => a.agent_id), [ids.karan]);
    assert.equal(r.text.includes('ZZCP Riya'), false);
    assert.equal((await api('GET', '/v1/crm-performance/daily?date=nope', { token: tokens.owner })).status, 400);
    assert.equal((await api('GET', `/v1/crm-performance/daily?date=${addDays(TODAY, 1)}`, { token: tokens.owner })).status, 400);
    assert.equal((await api('GET', '/v1/crm-performance/daily')).status, 401);
  });
});

describe('GET /v1/customers?call_state= — the leads behind the unconnected numbers', () => {
  const names = (r) => r.json.data.map((c) => c.name).sort();

  it('never_called / not_connected list exactly those open leads', async (t) => {
    if (!ready) return t.skip(SKIP);
    const never = await api('GET', `/v1/customers?call_state=never_called&assigned_to=${ids.riya}&limit=100`, { token: tokens.owner });
    assert.equal(never.status, 200);
    assert.deepEqual(names(never), ['ZZCP L1', 'ZZCP L5', 'ZZCP L9']);
    assert.equal(never.json.total, 3);
    const notConn = await api('GET', `/v1/customers?call_state=not_connected&assigned_to=${ids.riya}&limit=100`, { token: tokens.owner });
    assert.deepEqual(names(notConn), ['ZZCP L2', 'ZZCP L6']);
    const all = await api('GET', '/v1/customers?call_state=never_called&limit=100', { token: tokens.owner });
    assert.deepEqual(names(all), ['ZZCP K2', 'ZZCP L1', 'ZZCP L5', 'ZZCP L9']);
  });

  it('a CRM user gets only their own; a wrong value is refused; without it the list is unchanged', async (t) => {
    if (!ready) return t.skip(SKIP);
    const mine = await api('GET', '/v1/customers?call_state=never_called&limit=100', { token: tokens.karan });
    assert.deepEqual(names(mine), ['ZZCP K2']);
    assert.equal((await api('GET', '/v1/customers?call_state=whatever', { token: tokens.owner })).status, 400);
    const plain = await api('GET', '/v1/customers?limit=100', { token: tokens.owner });
    assert.equal(plain.json.total, 12);
  });
});
