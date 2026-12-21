// LOCAL DEV ONLY — dummy leads, calls and follow-ups so the Performance screens
// (leaderboard, daily report, one CRM user's dashboard) have something to show.
//
//   python local.py node ../local-dev/seed-perf-demo.js
//
// Writes ONLY to the local dummy database (sunaar_dev on 127.0.0.1) and refuses to
// run against anything else. Safe to run again: it removes its own earlier rows
// ("Perf Demo …" leads, device "perf-demo" calls, "Perf demo: …" tasks) and puts
// them back relative to today, so the screens always show a fresh week.
//
// The story it paints (three dummy CRM users from seed-demo.js):
//   Riya   — works her leads: most are called and connected, follow-ups done.
//   Karan  — a pile nobody touched: many leads never called, some for two weeks.
//   Simran — dials a lot, few pick up.

const path = require('node:path');

const backend = path.resolve(__dirname, '..', 'backend');
const { Client } = require(path.join(backend, 'node_modules', 'pg'));

if (process.env.PGHOST !== '127.0.0.1' || process.env.PGDATABASE !== 'sunaar_dev') {
  throw new Error('refusing to seed: not the local sunaar_dev database');
}

const TZ = 'Asia/Kolkata';
const FIRST = ['Aman', 'Bhavna', 'Charu', 'Deepak', 'Esha', 'Farhan', 'Gauri', 'Hitesh', 'Ishita', 'Jatin',
  'Kiran', 'Lokesh', 'Mansi', 'Nikhil', 'Ojas', 'Payal', 'Rajat', 'Sonal', 'Tarun', 'Uma'];
const LAST = ['Mehta', 'Kapoor', 'Bedi', 'Sodhi', 'Chawla', 'Dhillon', 'Jain', 'Khanna', 'Luthra', 'Malhotra'];

// One lead: [days ago it arrived, calls]. A call: [days ago, seconds talked, type].
// 0 seconds on an outgoing call = dialled, nobody picked up.
const O = 'outgoing';
const BOOKS = {
  'crm1@sunaar.test': [ // Riya — worked
    [0, [[0, 95, O]]], [0, [[0, 0, O], [0, 140, O]]], [0, [[0, 60, O]]], [0, []],
    [1, [[1, 180, O], [0, 75, O]]], [1, [[1, 0, O], [0, 210, O]]], [1, [[0, 45, O]]], [1, [[1, 120, O]]],
    [2, [[2, 90, O], [0, 30, O]]], [3, [[3, 0, O], [2, 150, O]]], [4, [[4, 240, O], [1, 80, O]]],
    [5, [[5, 60, O]]], [6, [[6, 0, O], [5, 0, O]]], [9, [[8, 300, O], [3, 110, O], [0, 20, 'incoming']]],
  ],
  'crm2@sunaar.test': [ // Karan — pile nobody touched
    [0, []], [0, []], [0, []], [0, [[0, 50, O]]], [0, []],
    [1, []], [1, []], [1, [[1, 0, O]]], [1, []],
    [2, []], [3, []], [3, [[3, 0, O]]], [5, []], [6, []],
    [9, []], [11, []], [12, [[10, 0, O]]], [14, []], [15, []], [4, [[4, 130, O]]],
  ],
  'crm3@sunaar.test': [ // Simran — dials, few pick up
    [0, [[0, 0, O]]], [0, [[0, 0, O], [0, 0, O]]], [0, [[0, 85, O]]],
    [1, [[1, 0, O], [0, 0, O]]], [1, [[1, 0, O]]], [1, [[0, 160, O]]],
    [2, [[2, 0, O], [1, 0, O], [0, 0, O]]], [4, [[4, 0, O], [2, 70, O]]],
    [6, [[5, 0, O]]], [8, [[7, 0, O], [3, 0, O]]], [10, []], [2, []],
  ],
};

// Follow-up tasks: [lead index in the book, due days ago (0 = today, negative = future), done?]
const TASKS = {
  'crm1@sunaar.test': [[0, 0, true], [4, 0, true], [5, 0, true], [8, 0, false], [10, 2, true], [13, 3, false], [2, -1, false]],
  'crm2@sunaar.test': [[3, 0, false], [7, 0, false], [19, 0, false], [11, 4, false], [16, 9, false]],
  'crm3@sunaar.test': [[2, 0, true], [5, 0, false], [7, 3, false]],
};

(async () => {
  const db = new Client();
  await db.connect();
  try {
    await db.query('BEGIN');
    await db.query('SET LOCAL search_path = anvatrix, public');

    const agents = (await db.query(
      'SELECT id, tenant_id, email, name FROM users WHERE email = ANY($1::text[])',
      [Object.keys(BOOKS)]
    )).rows;
    if (agents.length !== 3) throw new Error('run seed-demo.js first: the three dummy CRM users are missing');
    const tenantId = agents[0].tenant_id;

    // Remove this script's earlier rows.
    await db.query("DELETE FROM call_logs WHERE tenant_id = $1 AND device_install_id = 'perf-demo'", [tenantId]);
    await db.query("DELETE FROM tasks WHERE tenant_id = $1 AND title LIKE 'Perf demo: %'", [tenantId]);
    await db.query("DELETE FROM customers WHERE tenant_id = $1 AND name LIKE 'Perf Demo %'", [tenantId]);

    // "d days ago at hh:mm" in the workspace's timezone, never in the future.
    const stamp = (d, hh, mm) =>
      `LEAST(now() - interval '2 minutes', (((now() AT TIME ZONE '${TZ}')::date - ${Number(d)})::timestamp ` +
      `+ interval '${Number(hh)} hours ${Number(mm)} minutes') AT TIME ZONE '${TZ}')`;

    let n = 0; let callNo = 0; let leads = 0; let calls = 0; let tasks = 0;
    for (const agent of agents) {
      const book = BOOKS[agent.email];
      const ids = [];
      for (const [arrived, callList] of book) {
        n += 1;
        const name = `Perf Demo ${FIRST[n % FIRST.length]} ${LAST[(n * 7) % LAST.length]} ${n}`;
        const phone = '+9198222' + String(10000 + n).slice(-5);
        const touched = callList.length > 0; // the app moves a lead on at its first call
        const { rows } = await db.query(
          `INSERT INTO customers (tenant_id, name, phone_e164, lifecycle_stage, assigned_agent_id, created_at, updated_at)
           VALUES ($1, $2, $3, $4, $5, ${stamp(arrived, 9, 30 + (n % 20))}, now()) RETURNING id`,
          [tenantId, name, phone, touched ? 'opportunity' : 'lead', agent.id]
        );
        ids.push({ id: rows[0].id, name });
        leads += 1;
        let slot = 0;
        for (const [d, seconds, type] of callList) {
          callNo += 1; slot += 1;
          await db.query(
            `INSERT INTO call_logs (tenant_id, agent_user_id, customer_id, device_install_id, device_call_id,
                                    raw_number, phone_e164, call_type, occurred_at, duration_seconds)
             VALUES ($1, $2, $3, 'perf-demo', $4, $5, $5, $6, ${stamp(d, 10 + ((n + slot) % 8), (n * 13 + slot * 7) % 60)}, $7)`,
            [tenantId, agent.id, rows[0].id, 'perfdemo-' + String(callNo).padStart(5, '0'), phone, type, seconds]
          );
          calls += 1;
        }
      }
      for (const [idx, dueAgo, done] of TASKS[agent.email]) {
        const lead = ids[idx];
        const due = dueAgo >= 0
          ? `(((now() AT TIME ZONE '${TZ}')::date - ${dueAgo})::timestamp + interval '23 hours 30 minutes') AT TIME ZONE '${TZ}'`
          : `(((now() AT TIME ZONE '${TZ}')::date + ${-dueAgo})::timestamp + interval '11 hours') AT TIME ZONE '${TZ}'`;
        await db.query(
          `INSERT INTO tasks (tenant_id, title, type, status, assigned_to_user_id, customer_id, due_at, completed_at, created_at)
           VALUES ($1, $2, 'call', $3, $4, $5, ${due}, ${done ? "now() - interval '5 minutes'" : 'NULL'},
                   now() - interval '${Math.max(dueAgo, 0) + 1} days')`,
          [tenantId, 'Perf demo: follow up ' + lead.name, done ? 'completed' : 'pending', agent.id, lead.id]
        );
        tasks += 1;
      }
    }
    await db.query('COMMIT');
    console.log(`perf demo seeded: ${leads} leads, ${calls} calls, ${tasks} follow-ups for ${agents.map((a) => a.name).join(', ')}`);
  } catch (e) {
    await db.query('ROLLBACK').catch(() => {});
    console.error('perf demo seed FAILED, nothing saved:', e.message);
    process.exitCode = 1;
  } finally {
    await db.end();
  }
})();
