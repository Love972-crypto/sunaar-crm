// ============================================================================
// CRM performance — the numbers behind the leaderboard, the daily report and one CRM user's
// dashboard (21-Dec-2026, owner request: "show me the data my CRM users are NOT connecting").
// ============================================================================
// Nothing here is stored: every read counts the live customers / call_logs / tasks rows, so there
// is no migration and nothing to keep in step. One set of definitions, used everywhere:
//
//   a CRM user's leads   customers.assigned_agent_id = that user (not deleted).
//                        OPEN = lifecycle_stage 'lead' or 'opportunity'.
//   connected            the lead has at least one incoming/outgoing call with talk time > 0 —
//                        the same rule as the Call report summary (routes/calls.js).
//   never called         an open lead with no outgoing call and no connected call.
//   not connected        an open lead that was dialled, but nobody ever picked up.
//   waiting since        the day the lead arrived (created_at). There is no "assigned at" column.
//   first / follow-up    a lead whose first-ever call falls inside the window is a FIRST call;
//                        a call to a lead that had already been called before the window is a
//                        FOLLOW-UP call. (A call cannot be linked to a task — no such column.)
//   follow-ups (tasks)   tasks assigned to the user that sit on a lead, not cancelled.
//
// Days are the workspace's own calendar days (tenants.settings.timezone, India by default).
// Every query takes the tenant id as $1 and runs on the caller's RLS-scoped connection.

const CONNECTED = `cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds > 0`;
const TZ_SQL = `COALESCE(NULLIF(t.settings->>'timezone', ''), 'Asia/Kolkata')`;

const YMD_RE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const MONTH_RE = /^\d{4}-(0[1-9]|1[0-2])$/;

function isRealYmd(v) {
  if (!YMD_RE.test(String(v || ''))) return false;
  const [y, m, d] = String(v).split('-').map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  return dt.getUTCFullYear() === y && dt.getUTCMonth() === m - 1 && dt.getUTCDate() === d;
}

function addDays(ymd, n) {
  const [y, m, d] = ymd.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
}

// 'YYYY-MM' → its first and last day.
function monthRange(month) {
  const [y, m] = month.split('-').map(Number);
  const last = new Date(Date.UTC(y, m, 0)).getUTCDate();
  return { from: `${month}-01`, to: `${month}-${String(last).padStart(2, '0')}` };
}

// A timestamptz column falls on the workspace days $from..$to (inclusive). Written as a range on
// the raw column so the (tenant, agent, occurred_at) indexes can be used.
const inWindow = (col, f, t) =>
  `${col} >= ($${f}::date::timestamp AT TIME ZONE $2::text) AND ${col} < (($${t}::date + 1)::timestamp AT TIME ZONE $2::text)`;

async function workspaceClock(db, tenantId) {
  const { rows } = await db.query(
    `SELECT ${TZ_SQL} AS tz, t.settings,
            to_char(now() AT TIME ZONE ${TZ_SQL}, 'YYYY-MM-DD') AS today
       FROM anvatrix.tenants t WHERE t.id = $1`,
    [tenantId],
  );
  return rows[0] || null;
}

// Everyone who works leads: flagged as a CRM user, or simply holding leads right now (so a lead
// book never disappears from the report because a flag is off).
async function crmUsers(db, tenantId, agentId = null) {
  const { rows } = await db.query(
    `SELECT u.id, u.name, u.emp_code, u.role, COALESCE(b.name, '') AS branch_name
       FROM anvatrix.users u
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
      WHERE u.tenant_id = $1 AND u.is_active = TRUE
        AND ($2::uuid IS NULL OR u.id = $2::uuid)
        AND ($2::uuid IS NOT NULL OR u.is_crm_user = TRUE OR EXISTS (
              SELECT 1 FROM anvatrix.customers c
               WHERE c.tenant_id = $1 AND c.assigned_agent_id = u.id AND c.deleted_at IS NULL))
      ORDER BY lower(u.name), u.id`,
    [tenantId, agentId],
  );
  return rows;
}

const EMPTY_BOOK = Object.freeze({
  leads_total: 0, stage_lead: 0, stage_opportunity: 0, stage_customer: 0, stage_won: 0, stage_lost: 0,
  open_leads: 0, connected_leads: 0, never_called: 0, not_connected: 0,
  wait_today: 0, wait_1_3: 0, wait_4_7: 0, wait_8_plus: 0, oldest_wait_days: 0, no_follow_up: 0,
  new_today: 0, new_today_called: 0, new_today_connected: 0,
  new_yesterday: 0, new_yesterday_called: 0, new_yesterday_connected: 0,
});

// The lead book as it stands NOW, per CRM user, plus the leads that arrived on `day` and the day
// before it (and whether those have been called since).
async function leadBook(db, { tenantId, tz, day, agentId = null }) {
  const { rows } = await db.query(
    `WITH book AS (
       SELECT c.id, c.assigned_agent_id AS agent_id, c.lifecycle_stage AS stage, c.next_follow_up_at,
              (c.created_at AT TIME ZONE $2::text)::date AS created_day
         FROM anvatrix.customers c
        WHERE c.tenant_id = $1 AND c.deleted_at IS NULL AND c.assigned_agent_id IS NOT NULL
          AND ($4::uuid IS NULL OR c.assigned_agent_id = $4::uuid)
     ), lc AS (
       SELECT cl.customer_id,
              bool_or(cl.call_type = 'outgoing') AS dialled,
              bool_or(${CONNECTED}) AS connected
         FROM anvatrix.call_logs cl
        WHERE cl.tenant_id = $1 AND cl.customer_id IS NOT NULL
          AND ($4::uuid IS NULL OR cl.customer_id IN (SELECT id FROM book))
        GROUP BY cl.customer_id
     ), f AS (
       SELECT b.agent_id, b.stage, b.next_follow_up_at, b.created_day,
              COALESCE(lc.dialled, FALSE) AS dialled, COALESCE(lc.connected, FALSE) AS connected,
              (b.stage IN ('lead', 'opportunity')) AS open,
              ($3::date - b.created_day) AS age
         FROM book b LEFT JOIN lc ON lc.customer_id = b.id
     )
     SELECT agent_id,
            count(*)::int AS leads_total,
            count(*) FILTER (WHERE stage = 'lead')::int AS stage_lead,
            count(*) FILTER (WHERE stage = 'opportunity')::int AS stage_opportunity,
            count(*) FILTER (WHERE stage = 'customer')::int AS stage_customer,
            count(*) FILTER (WHERE stage = 'won')::int AS stage_won,
            count(*) FILTER (WHERE stage = 'lost')::int AS stage_lost,
            count(*) FILTER (WHERE open)::int AS open_leads,
            count(*) FILTER (WHERE open AND connected)::int AS connected_leads,
            count(*) FILTER (WHERE open AND NOT connected AND NOT dialled)::int AS never_called,
            count(*) FILTER (WHERE open AND NOT connected AND dialled)::int AS not_connected,
            count(*) FILTER (WHERE open AND NOT connected AND age <= 0)::int AS wait_today,
            count(*) FILTER (WHERE open AND NOT connected AND age BETWEEN 1 AND 3)::int AS wait_1_3,
            count(*) FILTER (WHERE open AND NOT connected AND age BETWEEN 4 AND 7)::int AS wait_4_7,
            count(*) FILTER (WHERE open AND NOT connected AND age >= 8)::int AS wait_8_plus,
            COALESCE(max(age) FILTER (WHERE open AND NOT connected), 0)::int AS oldest_wait_days,
            count(*) FILTER (WHERE open AND next_follow_up_at IS NULL)::int AS no_follow_up,
            count(*) FILTER (WHERE created_day = $3::date)::int AS new_today,
            count(*) FILTER (WHERE created_day = $3::date AND (dialled OR connected))::int AS new_today_called,
            count(*) FILTER (WHERE created_day = $3::date AND connected)::int AS new_today_connected,
            count(*) FILTER (WHERE created_day = $3::date - 1)::int AS new_yesterday,
            count(*) FILTER (WHERE created_day = $3::date - 1 AND (dialled OR connected))::int AS new_yesterday_called,
            count(*) FILTER (WHERE created_day = $3::date - 1 AND connected)::int AS new_yesterday_connected
       FROM f GROUP BY agent_id`,
    [tenantId, tz, day, agentId],
  );
  return byAgent(rows);
}

const EMPTY_CALLS = Object.freeze({
  calls: 0, outgoing: 0, incoming: 0, missed: 0, connected_calls: 0, talk_seconds: 0,
  leads_called: 0, leads_connected: 0, first_call_leads: 0, followup_calls: 0, followup_leads: 0,
  unmatched_calls: 0,
});

// What each CRM user did on the phone on the days from..to.
async function callStats(db, { tenantId, tz, from, to, agentId = null }) {
  const { rows } = await db.query(
    `WITH win AS (
       SELECT cl.agent_user_id, cl.customer_id, cl.call_type, cl.duration_seconds
         FROM anvatrix.call_logs cl
        WHERE cl.tenant_id = $1 AND ${inWindow('cl.occurred_at', 3, 4)}
          AND ($5::uuid IS NULL OR cl.agent_user_id = $5::uuid)
     ), firsts AS (
       SELECT cl.customer_id, min(cl.occurred_at) AS first_at
         FROM anvatrix.call_logs cl
        WHERE cl.tenant_id = $1
          AND cl.customer_id IN (SELECT DISTINCT customer_id FROM win WHERE customer_id IS NOT NULL)
        GROUP BY cl.customer_id
     ), w AS (
       SELECT win.*, (f.first_at < ($3::date::timestamp AT TIME ZONE $2::text)) AS called_before
         FROM win LEFT JOIN firsts f ON f.customer_id = win.customer_id
     )
     SELECT agent_user_id AS agent_id,
            count(*)::int AS calls,
            count(*) FILTER (WHERE call_type = 'outgoing')::int AS outgoing,
            count(*) FILTER (WHERE call_type = 'incoming')::int AS incoming,
            count(*) FILTER (WHERE call_type = 'missed')::int AS missed,
            count(*) FILTER (WHERE call_type IN ('incoming','outgoing') AND duration_seconds > 0)::int AS connected_calls,
            COALESCE(sum(duration_seconds) FILTER (WHERE call_type IN ('incoming','outgoing')), 0)::int AS talk_seconds,
            count(DISTINCT customer_id) FILTER (WHERE call_type = 'outgoing')::int AS leads_called,
            count(DISTINCT customer_id) FILTER (WHERE call_type IN ('incoming','outgoing') AND duration_seconds > 0)::int AS leads_connected,
            count(DISTINCT customer_id) FILTER (WHERE call_type = 'outgoing' AND called_before IS FALSE)::int AS first_call_leads,
            count(*) FILTER (WHERE call_type = 'outgoing' AND called_before)::int AS followup_calls,
            count(DISTINCT customer_id) FILTER (WHERE call_type = 'outgoing' AND called_before)::int AS followup_leads,
            count(*) FILTER (WHERE customer_id IS NULL)::int AS unmatched_calls
       FROM w GROUP BY agent_user_id`,
    [tenantId, tz, from, to, agentId],
  );
  return byAgent(rows);
}

const EMPTY_TASKS = Object.freeze({
  followups_due: 0, followups_due_done: 0, followups_done: 0, followups_set: 0, followups_overdue: 0,
});

// Follow-ups (tasks on a lead): due in the window and how many of those got done, how many were
// completed / created in the window, and how many are overdue right now.
async function taskStats(db, { tenantId, tz, from, to, agentId = null }) {
  const { rows } = await db.query(
    `SELECT t.assigned_to_user_id AS agent_id,
            count(*) FILTER (WHERE ${inWindow('t.due_at', 3, 4)})::int AS followups_due,
            count(*) FILTER (WHERE ${inWindow('t.due_at', 3, 4)} AND t.status = 'completed')::int AS followups_due_done,
            count(*) FILTER (WHERE t.status = 'completed' AND ${inWindow('t.completed_at', 3, 4)})::int AS followups_done,
            count(*) FILTER (WHERE ${inWindow('t.created_at', 3, 4)})::int AS followups_set,
            count(*) FILTER (WHERE t.status IN ('pending','in_progress') AND t.due_at < now())::int AS followups_overdue
       FROM anvatrix.tasks t
      WHERE t.tenant_id = $1 AND t.assigned_to_user_id IS NOT NULL AND t.customer_id IS NOT NULL
        AND t.status <> 'cancelled'
        AND ($5::uuid IS NULL OR t.assigned_to_user_id = $5::uuid)
      GROUP BY t.assigned_to_user_id`,
    [tenantId, tz, from, to, agentId],
  );
  return byAgent(rows);
}

// One CRM user's phone work, day by day (every day of from..to is present, quiet days as zeros).
async function dailySeries(db, { tenantId, tz, from, to, agentId }) {
  const { rows } = await db.query(
    `SELECT to_char((cl.occurred_at AT TIME ZONE $2::text)::date, 'YYYY-MM-DD') AS day,
            count(*)::int AS calls,
            count(*) FILTER (WHERE cl.call_type = 'outgoing')::int AS outgoing,
            count(*) FILTER (WHERE ${CONNECTED})::int AS connected_calls,
            COALESCE(sum(cl.duration_seconds) FILTER (WHERE cl.call_type IN ('incoming','outgoing')), 0)::int AS talk_seconds,
            count(DISTINCT cl.customer_id) FILTER (WHERE cl.call_type = 'outgoing')::int AS leads_called
       FROM anvatrix.call_logs cl
      WHERE cl.tenant_id = $1 AND cl.agent_user_id = $5::uuid AND ${inWindow('cl.occurred_at', 3, 4)}
      GROUP BY 1`,
    [tenantId, tz, from, to, agentId],
  );
  const seen = new Map(rows.map((r) => [r.day, r]));
  const out = [];
  for (let d = from; d <= to; d = addDays(d, 1)) {
    out.push(seen.get(d) || { day: d, calls: 0, outgoing: 0, connected_calls: 0, talk_seconds: 0, leads_called: 0 });
  }
  return out;
}

function byAgent(rows) {
  const m = new Map();
  for (const { agent_id: id, ...rest } of rows) m.set(id, rest);
  return m;
}

const pick = (map, id, empty) => ({ ...empty, ...(map.get(id) || {}) });

// The leaderboard order the owner chose: most bills first; then whoever connected more calls; then
// the name, so equal rows never swap places between two reads.
function rankRows(rows) {
  const sorted = [...rows].sort((a, b) => (b.bills - a.bills)
    || (b.connected_calls - a.connected_calls)
    || String(a.name || '').localeCompare(String(b.name || '')));
  return sorted.map((r, i) => ({ rank: i + 1, ...r }));
}

// The owner, admins and managers are usually flagged as CRM users without working a lead book.
// With no lead book, no call and no bill, their row is noise on a team report (a stray task of
// the owner's own is not CRM work), so the team views leave it out. Anyone who holds a lead, made
// a call or has a counted bill stays, whatever their role — and a plain CRM user always stays:
// "has nothing and did nothing" is exactly what the owner wants to see.
const WORK_KEYS = ['bills', 'calls', 'open_leads', 'new_today', 'never_called', 'not_connected'];
function dropIdleOverseers(rows) {
  return rows.filter((r) => r.role === 'user' || WORK_KEYS.some((k) => Number(r[k]) > 0));
}

function sumRows(rows, keys) {
  const t = {};
  for (const k of keys) t[k] = rows.reduce((n, r) => n + (Number(r[k]) || 0), 0);
  return t;
}

// Formula-injection-safe, always-quoted cell (the house csvCell).
function csvCell(v) {
  let s = v == null ? '' : String(v);
  if (/^[=+\-@\t\r]/.test(s) && !/^-?\d+(\.\d+)?$/.test(s)) s = `'${s}`;
  return `"${s.replace(/"/g, '""')}"`;
}

function hhmmss(seconds) {
  const s = Math.max(0, Number(seconds) || 0);
  const p = (n) => String(n).padStart(2, '0');
  return `${p(Math.floor(s / 3600))}:${p(Math.floor((s % 3600) / 60))}:${p(s % 60)}`;
}

const DAILY_CSV_COLUMNS = [
  ['Date', (r, d) => d],
  ['CRM user', (r) => r.name],
  ['Emp code', (r) => r.emp_code || ''],
  ['New leads', (r) => r.new_today],
  ['New leads called', (r) => r.new_today_called],
  ['New leads connected', (r) => r.new_today_connected],
  ['Calls', (r) => r.calls],
  ['Outgoing calls', (r) => r.outgoing],
  ['Connected calls', (r) => r.connected_calls],
  ['Talk time', (r) => hhmmss(r.talk_seconds)],
  ['Leads called', (r) => r.leads_called],
  ['First-call leads', (r) => r.first_call_leads],
  ['Follow-up calls', (r) => r.followup_calls],
  ['Follow-ups due', (r) => r.followups_due],
  ['Follow-ups done', (r) => r.followups_due_done],
  ['Follow-ups overdue now', (r) => r.followups_overdue],
  ['Open leads now', (r) => r.open_leads],
  ['Never called now', (r) => r.never_called],
  ['Called, not connected now', (r) => r.not_connected],
];

function buildDailyCsv(date, rows) {
  const lines = [DAILY_CSV_COLUMNS.map(([h]) => csvCell(h)).join(',')];
  for (const r of rows) lines.push(DAILY_CSV_COLUMNS.map(([, get]) => csvCell(get(r, date))).join(','));
  return `\uFEFF${lines.join('\r\n')}\r\n`;
}

module.exports = {
  CONNECTED, MONTH_RE, isRealYmd, addDays, monthRange,
  workspaceClock, crmUsers, leadBook, callStats, taskStats, dailySeries,
  EMPTY_BOOK, EMPTY_CALLS, EMPTY_TASKS, pick, rankRows, dropIdleOverseers, sumRows, buildDailyCsv, hhmmss,
};
