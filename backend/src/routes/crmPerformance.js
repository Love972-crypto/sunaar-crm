// ============================================================================
// CRM performance — leaderboard, daily report, one CRM user's dashboard (21-Dec-2026, owner request).
// ============================================================================
//   GET /v1/crm-performance?month=YYYY-MM       the month's leaderboard: one row per CRM user,
//                                               ranked by counted bills, with calls / connects /
//                                               follow-ups and the lead book as it stands now.
//   GET /v1/crm-performance/daily?date=         one day, one row per CRM user (&format=csv: the file)
//   GET /v1/crm-performance/user/:id?date=      one CRM user's whole dashboard (`me` = the caller)
//
// Who sees what — the owner's choice: super_admin / admin see everybody (scope "all"); every other
// role sees ONLY their own row and their own dashboard (scope "mine"), never another person's
// name or number, and never a rank. The CSV is the whole team's, so it is owner/admin only.
//
// All numbers are counted on read (services/crmPerformance.js holds the definitions); nothing is
// stored and there is no migration.

const express = require('express');

const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const perf = require('../services/crmPerformance');
const { monthByAgent } = require('../services/incentiveData');

const router = express.Router();

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const isAdmin = (req) => ['super_admin', 'admin'].includes(req.auth.role);

const LEADERBOARD_TOTALS = [
  'bills', 'incentive_amount', 'calls', 'outgoing', 'connected_calls', 'talk_seconds', 'leads_connected',
  'followups_done', 'followups_set', 'open_leads', 'never_called', 'not_connected',
];
const DAILY_TOTALS = [
  'new_today', 'new_today_called', 'new_today_connected', 'calls', 'outgoing', 'connected_calls',
  'talk_seconds', 'leads_called', 'first_call_leads', 'followup_calls', 'followups_due',
  'followups_due_done', 'followups_overdue', 'open_leads', 'never_called', 'not_connected',
];

const person = (u) => ({
  agent_id: u.id, name: u.name, emp_code: u.emp_code || null, role: u.role, branch_name: u.branch_name || '',
});

// ── GET /v1/crm-performance ───────────────────────────────────────�
router.get('/', authRequired, tenantContext, async (req, res, next) => {
  const asked = req.query.month;
  if (asked !== undefined && !perf.MONTH_RE.test(String(asked))) {
    return res.status(400).json({ error: 'invalid_month' });
  }
  try {
    const tenantId = req.auth.tenantId;
    const clock = await perf.workspaceClock(req.db, tenantId);
    if (!clock) return res.status(404).json({ error: 'not_found' });
    const month = asked ? String(asked) : clock.today.slice(0, 7);
    const mine = !isAdmin(req);
    const only = mine ? req.auth.userId : null;
    const { from, to } = perf.monthRange(month);
    const q = { tenantId, tz: clock.tz, agentId: only };

    const users = await perf.crmUsers(req.db, tenantId, only);
    const bills = await monthByAgent(req.db, tenantId, month, clock.settings);
    const calls = await perf.callStats(req.db, { ...q, from, to });
    const tasks = await perf.taskStats(req.db, { ...q, from, to });
    const book = await perf.leadBook(req.db, { ...q, day: clock.today });

    const rows = users.map((u) => {
      const inc = bills.get(u.id);
      const c = perf.pick(calls, u.id, perf.EMPTY_CALLS);
      const t = perf.pick(tasks, u.id, perf.EMPTY_TASKS);
      const b = perf.pick(book, u.id, perf.EMPTY_BOOK);
      return {
        ...person(u),
        bills: inc ? inc.bills : 0,
        incentive_amount: inc ? inc.amount : 0,
        calls: c.calls,
        outgoing: c.outgoing,
        connected_calls: c.connected_calls,
        talk_seconds: c.talk_seconds,
        leads_connected: c.leads_connected,
        followups_done: t.followups_done,
        followups_set: t.followups_set,
        open_leads: b.open_leads,
        never_called: b.never_called,
        not_connected: b.not_connected,
      };
    });

    const base = { month, today: clock.today, scope: mine ? 'mine' : 'all' };
    if (mine) {
      // A personal view carries no rank: a rank would say how many people are above them.
      return res.json({ ...base, agents: rows.map((r) => ({ rank: null, ...r })), totals: null });
    }
    const team = perf.dropIdleOverseers(rows);
    return res.json({ ...base, agents: perf.rankRows(team), totals: perf.sumRows(team, LEADERBOARD_TOTALS) });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/crm-performance/daily ───────────────────────────────────�
router.get('/daily', authRequired, tenantContext, async (req, res, next) => {
  const asked = req.query.date;
  if (asked !== undefined && !perf.isRealYmd(asked)) {
    return res.status(400).json({ error: 'invalid_date' });
  }
  const wantCsv = String(req.query.format || '') === 'csv';
  if (wantCsv && !isAdmin(req)) return res.status(403).json({ error: 'forbidden' });
  try {
    const tenantId = req.auth.tenantId;
    const clock = await perf.workspaceClock(req.db, tenantId);
    if (!clock) return res.status(404).json({ error: 'not_found' });
    const date = asked ? String(asked) : clock.today;
    if (date > clock.today) return res.status(400).json({ error: 'date_in_future' });
    const mine = !isAdmin(req);
    const only = mine ? req.auth.userId : null;
    const q = { tenantId, tz: clock.tz, agentId: only };

    const users = await perf.crmUsers(req.db, tenantId, only);
    const calls = await perf.callStats(req.db, { ...q, from: date, to: date });
    const tasks = await perf.taskStats(req.db, { ...q, from: date, to: date });
    const book = await perf.leadBook(req.db, { ...q, day: date });

    const all = users.map((u) => {
      const c = perf.pick(calls, u.id, perf.EMPTY_CALLS);
      const t = perf.pick(tasks, u.id, perf.EMPTY_TASKS);
      const b = perf.pick(book, u.id, perf.EMPTY_BOOK);
      return {
        ...person(u),
        new_today: b.new_today,
        new_today_called: b.new_today_called,
        new_today_connected: b.new_today_connected,
        calls: c.calls,
        outgoing: c.outgoing,
        connected_calls: c.connected_calls,
        talk_seconds: c.talk_seconds,
        leads_called: c.leads_called,
        first_call_leads: c.first_call_leads,
        followup_calls: c.followup_calls,
        followups_due: t.followups_due,
        followups_due_done: t.followups_due_done,
        followups_overdue: t.followups_overdue,
        open_leads: b.open_leads,
        never_called: b.never_called,
        not_connected: b.not_connected,
      };
    }).sort((a, b) => (b.never_called + b.not_connected) - (a.never_called + a.not_connected)
      || String(a.name || '').localeCompare(String(b.name || '')));
    const rows = mine ? all : perf.dropIdleOverseers(all);

    if (wantCsv) {
      res.setHeader('Content-Type', 'text/csv; charset=utf-8');
      res.setHeader('Content-Disposition', `attachment; filename="crm-daily-report-${date}.csv"`);
      return res.send(perf.buildDailyCsv(date, rows));
    }
    return res.json({
      date, today: clock.today, scope: mine ? 'mine' : 'all', agents: rows,
      totals: mine ? null : perf.sumRows(rows, DAILY_TOTALS),
    });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/crm-performance/user/:id ─────────────────────────────────�
router.get('/user/:id', authRequired, tenantContext, async (req, res, next) => {
  const raw = String(req.params.id || '');
  const id = raw === 'me' ? req.auth.userId : raw;
  if (!UUID_RE.test(id)) return res.status(400).json({ error: 'invalid_id' });
  // Everyone may read their own dashboard; only owner/admin may read somebody else's.
  if (id !== req.auth.userId && !isAdmin(req)) return res.status(403).json({ error: 'forbidden' });
  const asked = req.query.date;
  if (asked !== undefined && !perf.isRealYmd(asked)) {
    return res.status(400).json({ error: 'invalid_date' });
  }
  try {
    const tenantId = req.auth.tenantId;
    const clock = await perf.workspaceClock(req.db, tenantId);
    if (!clock) return res.status(404).json({ error: 'not_found' });
    const date = asked ? String(asked) : clock.today;
    if (date > clock.today) return res.status(400).json({ error: 'date_in_future' });
    const [user] = await perf.crmUsers(req.db, tenantId, id);
    if (!user) return res.status(404).json({ error: 'not_found' });

    const q = { tenantId, tz: clock.tz, agentId: id };
    const month = date.slice(0, 7);
    const { from: monthFrom } = perf.monthRange(month);
    const book = perf.pick(await perf.leadBook(req.db, { ...q, day: date }), id, perf.EMPTY_BOOK);
    const day = perf.pick(await perf.callStats(req.db, { ...q, from: date, to: date }), id, perf.EMPTY_CALLS);
    const dayTasks = perf.pick(await perf.taskStats(req.db, { ...q, from: date, to: date }), id, perf.EMPTY_TASKS);
    // Month to date: from the 1st up to the day being looked at.
    const mCalls = perf.pick(await perf.callStats(req.db, { ...q, from: monthFrom, to: date }), id, perf.EMPTY_CALLS);
    const mTasks = perf.pick(await perf.taskStats(req.db, { ...q, from: monthFrom, to: date }), id, perf.EMPTY_TASKS);
    const inc = (await monthByAgent(req.db, tenantId, month, clock.settings)).get(id);
    const series = await perf.dailySeries(req.db, { ...q, from: perf.addDays(date, -6), to: date });

    return res.json({
      date,
      today: clock.today,
      user: person(user),
      // The lead book is always "as it stands now" — a past date changes only the day's work.
      book,
      day: { ...day, ...dayTasks },
      month: {
        month,
        calls: mCalls.calls,
        outgoing: mCalls.outgoing,
        connected_calls: mCalls.connected_calls,
        talk_seconds: mCalls.talk_seconds,
        leads_connected: mCalls.leads_connected,
        followups_done: mTasks.followups_done,
        followups_set: mTasks.followups_set,
        bills: inc ? inc.bills : 0,
        incentive_amount: inc ? inc.amount : 0,
      },
      series,
    });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
