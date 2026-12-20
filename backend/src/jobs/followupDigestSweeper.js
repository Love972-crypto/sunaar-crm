// Morning follow-up list ("Today's follow-ups") — owner request, 20-Dec-2026.
//
// Once a day per company, at 09:30 in the company's own timezone, every active person who has
// open follow-ups (tasks) due that day gets ONE in-app notification + push:
//
//     Today's follow-ups
//     You have 4 follow-ups today. 2 more are overdue.
//
// A tap opens the Tasks list. The timed reminders for each follow-up (one hour before + at the
// time) are a different job (reminderSweeper.js) and are not touched here.
//
// An in-process setInterval loop like the other sweepers (NO Redis/BullMQ). Cross-tenant by
// design → adminPool, never a request's req.db. tick({ tenantId }) lets a TEST scope the sweep to
// its own fixtures; tick({ now }) lets a test pick the clock. Production passes neither.
//
// Fire-once without a new table (so this ships with NO migration): the company's
// settings carry `followup_digest_last_date` (its LOCAL date, 'YYYY-MM-DD'). One transaction
//   1. compare-and-sets that stamp to today   (0 rows → someone else already did today → stop)
//   2. counts each person's follow-ups
//   3. writes the notifications
// so two overlapping ticks / two server instances can never send a company's list twice, and a
// failure rolls the stamp back with the notifications — the next tick simply tries again.
// Every other writer of tenants.settings merges in SQL (`settings || patch` / jsonb_set), so the
// stamp cannot be lost to a concurrent settings save.
//
// The FCM push happens AFTER COMMIT (no row lock / idle-in-txn connection held across the
// network call) and is a logged soft-fail: the durable channel is the notifications row.
//
// Who gets one: a person with at least one follow-up due TODAY. Somebody with only overdue
// follow-ups is deliberately not nagged every morning; their overdue count is added to the line
// on days they do have something due.
const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const logger = require('../logger');
const { config } = require('../config');
const { pushAllowed } = require('../services/notifyPrefs');

const EVENT_TYPE = 'followup.reminder';
const DEEP_LINK = 'anvatrix://tasks';
const DEFAULT_TZ = 'Asia/Kolkata';
// A company that cannot be signed in to has nobody to read the list.
const DEAD_STATUSES = ['suspended', 'expired', 'archived', 'deleted'];

let timer = null;
let running = false; // in-process overlap guard
let active = null; // the in-flight tick() promise (so stop() can await it)

// The wall clock in `timeZone` at instant `now`: { date: 'YYYY-MM-DD', minutes: since midnight }.
// Returns null for a timezone name this runtime does not know (a typo in a company's settings),
// so the caller can fall back instead of throwing for every company behind it.
function localClock(now, timeZone) {
  try {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    }).formatToParts(now);
    const get = (type) => parts.find((p) => p.type === type).value;
    return {
      date: `${get('year')}-${get('month')}-${get('day')}`,
      minutes: Number(get('hour')) * 60 + Number(get('minute')),
    };
  } catch {
    return null;
  }
}

function plural(n, one, many) {
  return n === 1 ? one : many;
}

// The one line a person reads. Kept free of names: a lock-screen push must not leak a customer.
function digestBody(today, overdue) {
  let body = `You have ${today} ${plural(today, 'follow-up', 'follow-ups')} today.`;
  if (overdue > 0) body += ` ${overdue} more ${plural(overdue, 'is', 'are')} overdue.`;
  return body;
}

// Send one company's list. Returns the number of people notified (0 when it was already sent
// today, or nobody has a follow-up due). Throws on a database error — the caller logs it and
// moves on to the next company.
async function digestTenant(tenant, localDate) {
  const client = await adminPool.connect();
  const pushes = [];
  try {
    await client.query('BEGIN');

    // 1. Claim today for this company. The WHERE makes it a compare-and-set: a concurrent tick
    //    blocks on the row lock, then matches 0 rows once the winner has committed.
    const claim = await client.query(
      `UPDATE anvatrix.tenants
          SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb),
                                   '{followup_digest_last_date}', to_jsonb($2::text), true)
        WHERE id = $1
          AND COALESCE(settings->>'followup_digest_last_date', '') <> $2
        RETURNING id`,
      [tenant.id, localDate]
    );
    if (claim.rowCount === 0) {
      await client.query('ROLLBACK');
      return 0;
    }

    // 2. Each active person's open follow-ups: due today (local day) and still-open older ones.
    //    The day's bounds are computed by Postgres in the company's timezone, so a DST change
    //    cannot shift them. The explicit tenant_id is mandatory on adminPool (no SET LOCAL).
    const { rows } = await client.query(
      `WITH day AS (
         SELECT ($2::date)::timestamp AT TIME ZONE $3 AS starts,
                (($2::date + 1))::timestamp AT TIME ZONE $3 AS ends
       )
       SELECT t.assigned_to_user_id AS user_id,
              count(*) FILTER (WHERE t.due_at >= day.starts)::int AS today,
              count(*) FILTER (WHERE t.due_at <  day.starts)::int AS overdue
         FROM anvatrix.tasks t
         CROSS JOIN day
         JOIN anvatrix.users u
           ON u.id = t.assigned_to_user_id AND u.tenant_id = t.tenant_id AND u.is_active = TRUE
        WHERE t.tenant_id = $1
          AND t.status IN ('pending', 'in_progress')
          AND t.due_at < day.ends
        GROUP BY t.assigned_to_user_id
       HAVING count(*) FILTER (WHERE t.due_at >= day.starts) > 0`,
      [tenant.id, localDate, tenant.tz]
    );

    // 3. The durable in-app notifications.
    const title = "Today's follow-ups";
    for (const r of rows) {
      const body = digestBody(r.today, r.overdue);
      await client.query(
        `INSERT INTO anvatrix.notifications
           (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
         VALUES ($1, $2, $3, $4, $5, $6, $7, 'MED')`,
        [tenant.id, r.user_id, EVENT_TYPE, title, body, DEEP_LINK,
         { digest_date: localDate, today: r.today, overdue: r.overdue }]
      );
      pushes.push({ userId: r.user_id, title, body });
    }

    await client.query('COMMIT');
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }

  // ── post-commit, best-effort push (lock + connection already released) ──
  for (const p of pushes) {
    try {
      // eslint-disable-next-line no-await-in-loop
      if (!(await pushAllowed(adminPool, tenant.id, p.userId, EVENT_TYPE))) continue;
      // eslint-disable-next-line no-await-in-loop
      const tk = await adminPool.query(
        `SELECT fcm_token FROM anvatrix.device_tokens
          WHERE tenant_id = $1 AND user_id = $2 AND is_active = TRUE`,
        [tenant.id, p.userId]
      );
      const tokens = tk.rows.map((x) => x.fcm_token);
      if (tokens.length === 0) continue;
      // eslint-disable-next-line no-await-in-loop
      const result = await sendToTokens({
        tokens,
        title: p.title,
        body: p.body,
        data: { type: EVENT_TYPE, deep_link: DEEP_LINK },
      });
      if (result.dead && result.dead.length > 0) {
        // eslint-disable-next-line no-await-in-loop
        await adminPool.query(
          `UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`,
          [result.dead]
        );
      }
    } catch (e) {
      logger.warn({ err: e.message }, '[followup-digest] FCM send failed (soft)');
    }
  }
  return pushes.length;
}

// One sweep over every company whose local clock is inside the send window and whose list has
// not gone out today. Returns the number of people notified. One company failing never stops
// the others. Pass { tenantId } to scope to one company and { now } to pick the clock (tests).
async function tick({ tenantId, now = new Date() } = {}) {
  if (running) return 0;
  running = true;
  let notified = 0;
  try {
    const params = [DEAD_STATUSES];
    let tenantClause = '';
    if (tenantId) {
      params.push(tenantId);
      tenantClause = ` AND t.id = $${params.length}`;
    }
    const { rows } = await adminPool.query(
      `SELECT t.id,
              COALESCE(NULLIF(t.settings->>'timezone', ''), '${DEFAULT_TZ}') AS tz,
              t.settings->>'followup_digest_last_date' AS last_date
         FROM anvatrix.tenants t
        WHERE NOT (t.status::text = ANY($1::text[]))${tenantClause}`,
      params
    );

    const { sendAtMinutes, untilMinutes } = config.followupDigest;
    for (const tenant of rows) {
      let clock = localClock(now, tenant.tz);
      if (!clock) {
        tenant.tz = DEFAULT_TZ;
        clock = localClock(now, DEFAULT_TZ);
      }
      if (clock.minutes < sendAtMinutes || clock.minutes >= untilMinutes) continue; // not morning there
      if (tenant.last_date === clock.date) continue; // already sent today (cheap pre-check)
      try {
        // eslint-disable-next-line no-await-in-loop
        notified += await digestTenant(tenant, clock.date);
      } catch (e) {
        logger.error({ err: e.message, tenantId: tenant.id }, '[followup-digest] company failed');
      }
    }
  } finally {
    running = false;
  }
  return notified;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (timer || !config.followupDigest.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return; // skip an overlapping tick without clobbering `active`
    active = tick().catch((e) => logger.error({ err: e.message }, '[followup-digest] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.followupDigest.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.followupDigest.sweepIntervalMs }, '[followup-digest] sweeper started');
}

// Stop the interval AND await any in-flight tick so shutdown never races pool.end().
async function stop() {
  if (timer) {
    clearInterval(timer);
    timer = null;
  }
  const inFlight = active;
  if (inFlight) {
    try {
      await inFlight;
    } catch {
      /* already logged by the interval .catch */
    }
  }
  running = false;
}

module.exports = { tick, start, stop, _test: { localClock, digestBody } };
